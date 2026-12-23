#!/usr/bin/env bash
# Generates the passwords of the per-service databases (postgres.yml: <svc>-user-{migration,rw,ro}) and prints the two
# YAML blocks to paste into the vault files. Nothing is written to disk and no existing vault file is touched.
# The same value goes into both files (the Postgres user and the k8s Secret must agree).
#
#   scripts/gen-split-db-secrets.sh | pbcopy   # then: make vault-edit F=postgres_vault.yml        (paste block 1 under vault_postgres_user_passwords:)
#                                              #       make vault-edit F=k8s_secrets_vault.yml     (paste block 2 under vault_k8s_secrets:)
# Run it once: it makes new passwords every time. Use the copy for both files; never paste two different runs.
set -euo pipefail
command -v openssl >/dev/null || { echo "openssl is required" >&2; exit 1; }

services="identity workspace finance billing integration calendar dictionary courier audit chess library utilities agenda timeline transcoder"
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
# one line per user: <svc> <kind> <password> (bash 3.2 on macOS has no associative arrays)
for s in $services; do
  for kind in migration rw ro; do
    echo "$s $kind $(openssl rand -base64 36 | tr -d '/+=\n' | cut -c1-40)" >>"$tmp"
  done
done

echo "# ---- Block 1: postgres_vault.yml, add under vault_postgres_user_passwords: ----"
awk '{printf "  %s-user-%s: \"%s\"\n", $1, $2, $3}' "$tmp"
echo
echo "# ---- Block 2: k8s_secrets_vault.yml, add under vault_k8s_secrets: ----"
awk '$2 != "ro" {printf "  application-postgres-%s-%s-credentials:\n    password: \"%s\"\n", $1, $2, $3}' "$tmp"