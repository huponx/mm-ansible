#!/usr/bin/env bash
# Self test of deploy-tags.sh: which changed files deploy what. The cases that matter most: a change under monitoring/
# deploys nothing (the files are published to Grafana by the monitoring workflow, not to the server), and the alloy role
# deploys only its tag instead of falling into "everything".
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../deploy-tags.sh"
fail=0

# expect "<mode>/<tags>" "file..."
expect() {
  local want="$1"; shift
  local out
  out="$(printf '%s\n' "$@" | GITHUB_OUTPUT=/dev/stdout bash "$script")"
  local got
  got="$(printf '%s' "$out" | sed -n 's/^mode=//p')/$(printf '%s' "$out" | sed -n 's/^tags=//p')"
  if [ "$got" != "$want" ]; then
    echo "FAIL: [$*] want $want, got $got"
    fail=1
  fi
}

expect "none/" monitoring/rules/platform.yaml
expect "none/" monitoring/dashboards/platform.json monitoring/README.md
expect "none/" scripts/load-grafana.sh .github/workflows/monitoring.yml
expect "tags/alloy" roles/alloy/templates/values.yaml.j2
expect "tags/alloy" inventories/production/group_vars/all/alloy.yml
expect "tags/alloy" roles/alloy/tasks/main.yml monitoring/rules/courier.yaml
expect "tags/alloy,secrets" inventories/production/group_vars/all/k8s_secrets.yml roles/alloy/defaults/main.yml
expect "tags/argocd" roles/argocd/tasks/main.yml
expect "all/" playbooks/cluster.yml
expect "all/" roles/alloy/defaults/main.yml playbooks/site.yml
expect "all/" some/unknown/path

[ "$fail" = 0 ] || exit 1
echo "deploy-tags self test: ok"
