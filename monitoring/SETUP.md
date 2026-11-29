# Monitoring setup: Grafana Cloud (Prometheus + Loki) and Alloy

End-to-end guide, in deploy order. Metrics and pod logs go to **Grafana Cloud** (Prometheus = Mimir, Loki, Grafana). The only
thing running in the cluster is the agent, **Grafana Alloy** (role `alloy`, tag `alloy`).

Reference: the "Monitoring" section of the repository `README.md`, `roles/alloy/README.md`, `monitoring/README.md`.

```
1 Collect URLs/IDs → 2 Create tokens → 3 Vault + Secret → 4 Set variables → 5 Check logs
→ 6 Deploy Alloy → 7 Verify → 8 Publish rules/dashboards → 9 GitHub environment → 10 Alert notifications
```

## 0. Prerequisites

On your machine:

```bash
cd mm-ansible
python3 -m venv .venv && . .venv/bin/activate
make deps
cp .env.example .env            # edit: ANSIBLE_HOST, ANSIBLE_USER, ANSIBLE_SSH_PORT
printf '%s' 'a-long-passphrase' > .vault_pass && chmod 600 .vault_pass   # skip if it already exists
```

`.env` and `.vault_pass` are gitignored. The passphrase must be the one that encrypted the existing `*_vault.yml` files.

For publishing by hand (step 8) you also need `mimirtool`, `curl` and `jq` (`brew install mimirtool jq`). **Not needed** if only
the GitHub Monitoring workflow publishes: the runner installs `mimirtool` itself and has `curl` and `jq`.

The server needs MicroK8s with the `helm3` addon and outbound HTTPS to `*.grafana.net`.

## 1. Collect URLs and IDs from Grafana Cloud

grafana.com > My Account > your stack > Details. Note:

| Item | Where | Example | Used as |
|---|---|---|---|
| Remote write URL | Prometheus > Details | `https://prometheus-prod-13-prod-us-east-0.grafana.net/api/prom/push` | `alloy_remote_write_url` |
| Prometheus instance ID | Prometheus > Details | `1234567` | vault key `username` |
| Ruler URL | Prometheus > Details (the host, no path) | `https://prometheus-prod-13-prod-us-east-0.grafana.net` | `GRAFANA_RULER_URL` |
| Loki push URL | Loki > Details (add `/loki/api/v1/push`) | `https://logs-prod-006.grafana.net/loki/api/v1/push` | `alloy_loki_url` |
| Loki user ID | Loki > Details | `987654` | vault key `logs-username` |
| Stack URL | the stack | `https://acme.grafana.net` | `GRAFANA_URL` |

The Prometheus instance ID and the Loki user ID are **different numbers**.

## 2. Create the tokens

Four credentials, none shared. Only the first one goes into the cluster.

| Name | Kind and scope | Lives in |
|---|---|---|
| `alloy-<cluster>` | Access Policy, scopes `metrics:write` + `logs:write` | the vault, then the cluster Secret |
| `rules-admin` | Access Policy, `rules:read` + `rules:write` | your machine, GitHub environment `monitoring` |
| `rules-read` | Access Policy, `rules:read` | GitHub environment `monitoring` |
| `dashboards-admin` | Grafana service account, role Editor (token `glsa_...`) | your machine, GitHub environment `monitoring` |

How:

1. grafana.com > My Account > Security > **Access Policies** > Create access policy. Pick the stack as the realm and the scopes above,
   then **Add token** and copy it (it is shown once). Repeat for the three policies.
2. `dashboards-admin`: in the stack's Grafana, Administration > Users and access > **Service accounts** > Add service account (role Editor)
   > Add service account token.

## 3. Vault and the cluster Secret

The Secret `grafana-cloud` (namespace `monitoring`) is already declared in
`inventories/production/group_vars/all/k8s_secrets.yml`. Only its values are missing.

**3a. Edit the vault**

```bash
make vault-edit F=k8s_secrets_vault.yml     # opens $EDITOR (export EDITOR=vim, or "code --wait")
```

Add the entry under the **existing** `vault_k8s_secrets:` key (do not create a second key of that name):

```yaml
vault_k8s_secrets:
  # ... existing entries stay ...
  monitoring-grafana-cloud:
    username: "1234567"        # Prometheus instance ID
    password: "glc_xxxxxxxx"   # the alloy-<cluster> token
    logs-username: "987654"    # Loki user ID
```

**3b. Check without printing other secrets**

```bash
make vault-view F=k8s_secrets_vault.yml | grep -A3 monitoring-grafana-cloud
```

**3c. Create the Secret in the cluster**

```bash
make check TAGS=secrets
make deploy TAGS=secrets
```

**3d. Confirm (key names only, not values)**

```bash
microk8s kubectl -n monitoring get secret grafana-cloud
microk8s kubectl -n monitoring get secret grafana-cloud -o jsonpath='{.data}' \
  | python3 -c "import sys,json; print(sorted(json.load(sys.stdin)))"
# expected: ['logs-username', 'password', 'username']
```

## 4. Set the variables

`inventories/production/group_vars/all/alloy.yml` (URLs are not secrets):

```yaml
alloy_cluster_name: production
alloy_remote_write_url: "https://prometheus-prod-13-prod-us-east-0.grafana.net/api/prom/push"
alloy_loki_url: "https://logs-prod-006.grafana.net/loki/api/v1/push"
```

Optional: `alloy_logs_enabled: false` (metrics only), `alloy_logs_exclude_namespaces` (default `kube-system`, `kube-public`,
`kube-node-lease`, `monitoring`), `alloy_kubelet_address_format: proxy`. See `roles/alloy/README.md`.

## 5. Check the logs before turning them on

Logs leave the cluster and are kept 14 days on the free tier (about 50 GB/month). Services already log JSON to stdout.

```bash
microk8s kubectl -n application logs deploy/identity --since=1h | head -50    # look for e-mail addresses
microk8s kubectl -n application logs deploy/courier  --since=1h | head -50
microk8s kubectl -n application logs deploy/identity --since=1h | wc -c       # rough bytes/hour
```

If personal data must not leave the cluster: exclude the namespace, add a redaction stage (`logProcessingStages`), or set
`alloy_logs_enabled: false`.

## 6. Deploy Alloy

```bash
make check TAGS=alloy      # helm and rollout are not simulated in check mode; variables and the Secret are checked
make deploy TAGS=alloy
```

The role stops with a message if `alloy_remote_write_url`, `alloy_loki_url`, the Secret or its `logs-username` key is
missing. Then it runs `helm upgrade --install` of `grafana/k8s-monitoring` (pinned `4.6.2`) and waits for the StatefulSet
`monitoring-alloy-metrics` (a few minutes).

## 7. Verify

In the cluster:

```bash
microk8s kubectl -n monitoring get pods     # operator, kube-state-metrics, node-exporter, monitoring-alloy-metrics-0: Ready
microk8s kubectl -n monitoring logs monitoring-alloy-metrics-0 | grep -i -E "error|401|403|429" | head
microk8s kubectl -n monitoring port-forward monitoring-alloy-metrics-0 12345    # http://localhost:12345
```

In the Alloy UI the `loki.source.kubernetes` targets list application pods and none from the excluded namespaces.

In Grafana Cloud > Explore:

- data source `grafanacloud-<stack>-prom`: `up` lists every service pod, kubelet, cAdvisor and the ingress controller;
  `grpc_server_handled_total` has data.
- data source `grafanacloud-<stack>-logs`: `{namespace="application"}` shows identity, gatekeeper, courier and dictionary lines.
- Usage pages: series well under 10,000; Loki GB/day extrapolates under 50 GB/month.

Troubleshooting:

| Symptom | Fix |
|---|---|
| `401` on remote write | Wrong instance ID, or the token lacks `metrics:write` |
| `401` from Loki | Wrong `logs-username`, or the token lacks `logs:write` |
| `429` from Loki | Free tier limit: reduce the scope or drop lines |
| Alloy complains about a missing key (`tenantId`, `ca`, `cert`, `key`) | Add that key with value `""` to the vault entry, then `make deploy TAGS=secrets` and `TAGS=alloy` |
| kubelet or cAdvisor targets 401/403 | `alloy_kubelet_address_format: proxy`, redeploy |
| No log lines for a service | Check the namespace is not excluded; `kubectl -n monitoring logs monitoring-alloy-metrics-0` |

## 8. Publish alert rules and dashboards (by hand, once)

Skip this if the GitHub workflow (step 9) will do it. Read the tokens without leaving them in the shell history:

```bash
read -rs GRAFANA_RULES_TOKEN;      export GRAFANA_RULES_TOKEN
read -rs GRAFANA_DASHBOARDS_TOKEN; export GRAFANA_DASHBOARDS_TOKEN
export GRAFANA_RULER_URL=https://prometheus-prod-13-prod-us-east-0.grafana.net
export GRAFANA_INSTANCE_ID=1234567
export GRAFANA_URL=https://acme.grafana.net

make load-grafana ARGS=--dry-run     # what would change
make load-grafana                    # publish
```

The dashboard `Platform: services` appears in the folder `Platform`. Its `datasource` variable defaults to
`grafanacloud-<stack>-prom` and `loki` to `grafanacloud-<stack>-logs` (override with `GRAFANA_DATASOURCE_NAME` and
`GRAFANA_LOKI_DATASOURCE_NAME`). Pick a service and check the Logs row.

## 9. Let GitHub publish from now on

Create the environment `monitoring` (repository Settings > Environments), then, inside the repository after `gh auth login`:

```bash
gh variable set GRAFANA_URL         --env monitoring --body "https://acme.grafana.net"
gh variable set GRAFANA_RULER_URL   --env monitoring --body "https://prometheus-prod-13-prod-us-east-0.grafana.net"
gh variable set GRAFANA_INSTANCE_ID --env monitoring --body "1234567"

gh secret set GRAFANA_RULES_TOKEN      --env monitoring    # rules-admin; paste when asked
gh secret set GRAFANA_RULES_READ_TOKEN --env monitoring    # rules-read
gh secret set GRAFANA_DASHBOARDS_TOKEN --env monitoring    # dashboards-admin

gh variable list --env monitoring
gh secret list   --env monitoring
```

From then on a pull request touching `monitoring/**` gets a comment with the diff, and a merge to `main` publishes (one run at a
time); a weekly job reports hand edits made in Grafana. These tokens can change monitoring but nothing in the cluster. If you
do not want GitHub to hold them, skip this step and use step 8.

## 10. Alert notifications (Grafana Cloud UI, not in git)

1. Alerting > Contact points: `email` (your address).
2. Contact point `telegram`: a **new bot and a new chat made for alerts** (BotFather token and chat id stay in Grafana Cloud; not
   the bot of courier or bvchain).
3. Notification policy on the `severity` label: `critical` to telegram + email, `warning` to email only; group by `alertname` and
   `namespace`, repeat every several hours, short group wait.
4. Press **Test** on each contact point.

## Operations

- **Rotate the agent token**: create a new token (step 2), `make vault-edit F=k8s_secrets_vault.yml` (change `password`),
  `make deploy TAGS=secrets`, then
  `microk8s kubectl -n monitoring rollout restart statefulset/monitoring-alloy-metrics`, then delete the old token in Grafana Cloud.
- **Turn logs off**: `alloy_logs_enabled: false`, `make deploy TAGS=alloy`.
- **Log volume too high**: exclude a namespace (`alloy_logs_exclude_namespaces`) or add a drop rule (`logProcessingStages`). If
  API streaming gets too heavy, switch to file tailing (`podLogsViaLoki`), see `roles/alloy/README.md`.
- **Upgrade the chart**: read the changelog, compare `helm show values grafana/k8s-monitoring --version X` with
  `roles/alloy/templates/values.yaml.j2`, render with `helm template`, change `alloy_chart_version`, `make check TAGS=alloy`, deploy.
- **A new service** needs nothing here: metrics are found by `prometheus.io/scrape` annotations, logs by namespace.
