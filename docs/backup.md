# PostgreSQL backup to Cloudflare R2 (restic)

This document describes the mm-ansible `backup` role: how the backup runs, the offsite copy to R2, cleanup of old backups, restore, and day-to-day operations. The README only keeps a summary.

## 1. Overview

```
systemd timer (daily at 03:00)
  └─ mm-backup.service ─ /usr/local/sbin/mm-backup
       1. pg_dumpall --globals-only      -> /var/backups/mm/postgres-globals-<stamp>.sql.gz
       2. pg_dump of every database      -> /var/backups/mm/postgres-<db>-<stamp>.dump
       3. Redis RDB (if enabled)         -> /var/backups/mm/redis-<stamp>.rdb
       4. PVC tarball (if enabled)       -> /var/backups/mm/<pvc>-<stamp>.tar.gz
       5. find ... -mtime +backup_keep_days -delete          (cleans LOCAL files)
       6. restic backup  (only the PostgreSQL files just made) -> R2
       7. restic forget --prune (14 daily / 8 weekly / 6 monthly) (cleans R2)
```

- Every database is backed up (except templates and `postgres`), plus the globals (roles and grants).
- Only **PostgreSQL** goes to R2. Redis and the PVC tarball stay on the server.
- restic encrypts and deduplicates on the server, so R2 only sees ciphertext.
- The upload is the last step. If it fails, the local files are kept and the script exits non-zero, so `mm-backup.service` ends in the failed state.

## 2. Components

| File | Role |
|---|---|
| `roles/backup/defaults/main.yml` | Default variables (remote off) |
| `roles/backup/tasks/main.yml` | Installs restic, writes the env file, initialises the repository, installs the script, service and timer |
| `roles/backup/templates/mm-backup.sh.j2` | The backup script |
| `roles/backup/tasks/restore.yml` | The restore steps |
| `playbooks/backup-restore.yml` | Playbook that runs the restore |
| `.github/workflows/backup.yml` | Manual workflow: backup, restore, check |
| `inventories/production/group_vars/all/backup.yml` | Non-secret configuration |
| `inventories/production/group_vars/all/backup_vault.yml` | Secrets (ansible-vault) |
| `/etc/mm-backup-restic.env` (on the server, mode 0600) | Environment for restic |

## 3. Configuration

### 3.1 Variables (`backup.yml`)

| Variable | Default | Meaning |
|---|---|---|
| `backup_enabled` | `false` (on in the inventory) | Turns the whole role on |
| `backup_schedule` | `*-*-* 03:00:00` | systemd `OnCalendar`, server time |
| `backup_dir` | `/var/backups/mm` | Directory of the local files |
| `backup_keep_days` | `14` | Days to keep the local files |
| `backup_remote_enabled` | `false` (on in the inventory) | Push PostgreSQL to R2 |
| `backup_remote_repository` | `""` | `s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/mm` |
| `backup_remote_keep_daily/weekly/monthly` | `14 / 8 / 6` | restic snapshots to keep |

### 3.2 Secrets (`backup_vault.yml`)

Create it with `ansible-vault create inventories/production/group_vars/all/backup_vault.yml`, run from the `mm-ansible` directory so `ansible.cfg` uses `.vault_pass`. If it asks "New Vault password", quit (Ctrl+C): the new vault file must use the same password as `.vault_pass`.

```yaml
vault_backup_remote_access_key_id: "<R2 Access Key ID>"
vault_backup_remote_secret_access_key: "<R2 Secret Access Key>"
vault_backup_remote_password: "<restic password>"
```

Three different passwords, do not mix them up:

| Value | What it is | Used for |
|---|---|---|
| Access Key ID and Secret Access Key | S3 keys issued by Cloudflare | Signing in to the R2 bucket |
| `vault_backup_remote_password` | The restic password, chosen by you (`openssl rand -base64 32`) | Encrypting and decrypting the restic repository |
| `.vault_pass` / `ANSIBLE_VAULT_PASS` | The ansible-vault password | Opening the `*_vault.yml` files |

> **Keep the restic password and the vault password in a password manager, off the server.** Without the restic password the data on R2 cannot be read. Do not change the restic password after the repository was initialised.

## 4. First setup

1. **Cloudflare R2.** Create a bucket (for example `mm-backup`). Go to R2 → Manage API Tokens → **Create Account API token** (an Account token keeps working after its creator leaves the organization). Permission **Object Read & Write**, limited to that bucket. Copy the Access Key ID and Secret Access Key (the secret is shown once). Do not add lifecycle rules to the bucket: restic manages the lifecycle.
2. **Vault.** Create `backup_vault.yml` as in section 3.2.
3. **Repository.** Set `backup_remote_repository` in `backup.yml`, for example
   `s3:https://<account-id>.r2.cloudflarestorage.com/mm-backup/mm`. The `s3:` prefix is required. `mm-backup` is the bucket, `mm` a prefix inside it.
4. **Commit, push, merge.** The deploy applies the `backup` tag, or run the **Backup and restore** workflow with `action=backup`.
5. **Verify** (section 6).

The role checks that all values are set, installs `restic`, writes `/etc/mm-backup-restic.env`, runs `restic init` once if the repository does not exist, and installs the script, service and timer.

## 5. Cleanup of old backups

| Where | How | Setting |
|---|---|---|
| Server (`backup_dir`) | `find -mtime +N -delete` | `backup_keep_days` |
| R2 | `restic forget --prune` after every backup | `backup_remote_keep_daily/weekly/monthly` |

restic keeps the newest N snapshots per day, per week and per month. Data no snapshot refers to any more is deleted (`--prune`).

## 6. Operations

### Run a backup now

- GitHub: Actions → **Backup and restore** → Run workflow, `action=backup`. The snapshot list appears in the summary.
- On the server: `sudo systemctl start mm-backup.service`

### Check

```bash
systemctl list-timers mm-backup.timer      # next run
journalctl -u mm-backup.service -n 50       # log of the last run
sudo bash -c 'set -a; . /etc/mm-backup-restic.env; set +a; restic snapshots --tag postgres'
```

### Integrity check

The workflow runs `restic check` every Sunday at 04:00 UTC. By hand: `action=check`.

### Alerting

There is no automatic alert when a backup fails. If the upload fails, `mm-backup.service` is in the failed state. See `systemctl status mm-backup.service` or `journalctl`.

## 7. Restore

> The playbook does **not** stop the applications. Scale down the services that use the database before restoring, and bring them back afterwards. On a new server, restore `__globals__` first, then each database.

### 7.1 With the workflow (recommended)

Actions → **Backup and restore** → Run workflow:

| Input | Value |
|---|---|
| `action` | `restore` |
| `database` | the database name, or `__globals__` |
| `source` | `remote` (R2) or `local` (`backup_dir`) |
| `snapshot` | `latest` or a restic snapshot id |
| `confirm` | type the database name again |

The job runs in `environment: production`, which can require a reviewer. Steps: validate the inputs, fetch the file (restic restore into a private 0700 temporary directory, or read `backup_dir`), if the database exists take a safety dump to `backup_dir/pre-restore-<db>-<stamp>.dump`, create the database if missing, `pg_restore --clean --if-exists`, then remove the temporary directory.

### 7.2 With the playbook

```bash
ansible-playbook playbooks/backup-restore.yml -e restore_database=finance
ansible-playbook playbooks/backup-restore.yml -e restore_database=finance -e restore_source=local -e restore_stamp=20261222-030001
ansible-playbook playbooks/backup-restore.yml -e restore_database=__globals__
```

### 7.3 By hand on the server

```bash
set -a; . /etc/mm-backup-restic.env; set +a
restic snapshots --tag postgres
restic restore latest --tag postgres --target /tmp/r
sudo -u postgres pg_restore -d <database> --clean --if-exists < /tmp/r/var/backups/mm/postgres-<database>-<stamp>.dump
rm -rf /tmp/r
```

Roles and grants: `gunzip -c postgres-globals-<stamp>.sql.gz | sudo -u postgres psql postgres`.

### 7.4 Losing the whole server

1. Build a new server and run the playbooks to install PostgreSQL.
2. You need the vault password and the restic password (from the password manager).
3. Apply the `backup` role to get restic and the env file, or write the env file by hand.
4. Restore `__globals__`, then each database.

## 8. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| The deploy fails at the check in the `backup` role | `backup_remote_repository` or one of the 3 vault values is missing |
| `ansible-vault create` asks "New Vault password" | Wrong directory or `.vault_pass` not readable, see section 3.2 |
| `Access Denied` or `NoSuchBucket` | Token has the wrong permission or is not bound to the bucket, or wrong account id or bucket name |
| `Fatal: wrong password` | The restic password differs from the one used at `init`; it cannot be changed without migrating the repository |
| `unable to open config file` | Wrong repository (missing `s3:`), or the repository was not initialised |
| `mm-backup.service` failed but local files exist | The upload failed, see `journalctl`. The local files are kept, run again after the fix |
| Restore says no file found | Wrong database name, or the snapshot does not contain it. Use `restic snapshots` and `restic ls <id>` |
