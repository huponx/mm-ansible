#!/usr/bin/env bash
# Publishes the alert rules and the dashboards of monitoring/ to Grafana Cloud. Idempotent: a second run changes nothing.
# It only creates and updates: a file removed from git is NOT removed from Grafana (monitoring/README.md, "Removing").
#
#   scripts/load-grafana.sh [--dry-run] [--rules-only | --dashboards-only]
#
# --dry-run changes nothing: it prints what the rules diff shows and which dashboards would be created or updated.
#
# From the environment (the script stops when a required one is missing):
#   GRAFANA_RULER_URL          Mimir ruler, https://prometheus-prod-NN-<region>.grafana.net (no path)
#   GRAFANA_INSTANCE_ID        the Prometheus instance ID (the user of the ruler)
#   GRAFANA_RULES_TOKEN        Access Policy token: rules:read + rules:write (rules:read is enough for --dry-run)
#   GRAFANA_URL                the stack, https://<stack>.grafana.net
#   GRAFANA_DASHBOARDS_TOKEN   service account token (role Editor) of the stack's Grafana; with --dry-run it is optional
#                              (without it the dashboards are listed, not compared with the live ones)
# Optional:
#   GRAFANA_FOLDER_UID / GRAFANA_FOLDER_TITLE   folder of the dashboards (default platform / Platform), created when missing
#   GRAFANA_DATASOURCE_NAME    default of the `datasource` variable (default grafanacloud-<stack>-prom)
#   GRAFANA_LOKI_DATASOURCE_NAME  default of the `loki` variable (default grafanacloud-<stack>-logs)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
rules_dir="$root/monitoring/rules"
dash_dir="$root/monitoring/dashboards"

dry=false do_rules=true do_dash=true
for a in "$@"; do
  case "$a" in
    --dry-run) dry=true ;;
    --rules-only) do_dash=false ;;
    --dashboards-only) do_rules=false ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

need() { command -v "$1" > /dev/null || { echo "$1 is required" >&2; exit 1; }; }
require_env() {
  local missing=0 v
  for v in "$@"; do
    if [ -z "${!v:-}" ]; then echo "missing environment variable: $v" >&2; missing=1; fi
  done
  [ "$missing" = 0 ] || exit 1
}

if $do_rules; then
  need mimirtool
  require_env GRAFANA_RULER_URL GRAFANA_INSTANCE_ID GRAFANA_RULES_TOKEN
fi
if $do_dash; then
  need curl
  need jq
  require_env GRAFANA_URL
  $dry || require_env GRAFANA_DASHBOARDS_TOKEN
fi

# ── rules: one rule namespace per file (the file name), `diff` then `load` ─────────────────────────────────────────────
if $do_rules; then
  shopt -s nullglob
  files=("$rules_dir"/*.yaml "$rules_dir"/*.yml)
  [ "${#files[@]}" -gt 0 ] || { echo "no rule files in $rules_dir" >&2; exit 1; }
  # the connection flags go after the subcommand (mimirtool rules diff --address ...), not before it
  conn=(--address="$GRAFANA_RULER_URL" --id="$GRAFANA_INSTANCE_ID" --key="$GRAFANA_RULES_TOKEN")
  # run from the directory so that the namespace is the bare file name (platform.yaml), not a path
  cd "$rules_dir"
  for f in "${files[@]}"; do
    name="$(basename "$f")"
    echo "== rules: $name (namespace $name)"
    mimirtool rules diff "${conn[@]}" --rule-files="$name"
    if ! $dry; then
      mimirtool rules load "${conn[@]}" "$name"
    fi
  done
fi

# ── dashboards: POST /api/dashboards/db with a fixed uid, so a re-run updates instead of duplicating ──────────────────
if $do_dash; then
  folder_uid="${GRAFANA_FOLDER_UID:-platform}"
  folder_title="${GRAFANA_FOLDER_TITLE:-Platform}"
  stack="${GRAFANA_URL#*://}"
  stack="${stack%%.*}"
  ds_name="${GRAFANA_DATASOURCE_NAME:-grafanacloud-$stack-prom}"
  loki_name="${GRAFANA_LOKI_DATASOURCE_NAME:-grafanacloud-$stack-logs}"
  api() { # api METHOD PATH [data-file]; prints the body, fails on a status >= 400 except 404 (printed as {"status":404})
    local method="$1" path="$2" data="${3:-}" out code
    local args=(-sS -X "$method" -H "Content-Type: application/json" -w '\n%{http_code}')
    [ -z "${GRAFANA_DASHBOARDS_TOKEN:-}" ] || args+=(-H "Authorization: Bearer $GRAFANA_DASHBOARDS_TOKEN")
    [ -z "$data" ] || args+=(--data-binary "@$data")
    out="$(curl "${args[@]}" "${GRAFANA_URL%/}$path")"
    code="${out##*$'\n'}"
    out="${out%$'\n'*}"
    if [ "$code" = 404 ]; then echo '{"status":404}'; return 0; fi
    if [ "$code" -ge 400 ]; then echo "Grafana $method $path: HTTP $code: $out" >&2; return 1; fi
    echo "$out"
  }

  # what a person edits and Grafana keeps as it is: the comparison ignores what Grafana fills in on save
  fingerprint='{title, description, tags,
    vars: [.templating.list[]? | {name, query, definition}],
    panels: [.panels[]? | {type, title, gridPos, targets: [.targets[]? | {expr, legendFormat}]}]}'

  if ! $dry; then
    if [ "$(api GET "/api/folders/$folder_uid" | jq -r '.status // 200')" = 404 ]; then
      tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
      jq -n --arg uid "$folder_uid" --arg title "$folder_title" '{uid: $uid, title: $title}' > "$tmp"
      api POST /api/folders "$tmp" > /dev/null
      echo "== created the folder $folder_title ($folder_uid)"
    fi
  fi

  shopt -s nullglob
  for f in "$dash_dir"/*.json; do
    name="$(basename "$f")"
    uid="$(jq -er '.uid | select(type == "string" and length > 0)' "$f")" || { echo "$name: no uid" >&2; exit 1; }
    # the datasource variables default to the metrics and logs data sources of the stack
    body="$(jq --arg ds "$ds_name" --arg loki "$loki_name" '
      .id = null
      | .templating.list |= map(
          if .name == "datasource" then .current = {text: $ds, value: $ds}
          elif .name == "loki" then .current = {text: $loki, value: $loki}
          else . end)' "$f")"
    if [ -z "${GRAFANA_DASHBOARDS_TOKEN:-}" ]; then
      echo "== dashboard: $name (uid $uid): would be published (not compared, no GRAFANA_DASHBOARDS_TOKEN)"
      continue
    fi
    live="$(api GET "/api/dashboards/uid/$uid")"
    if [ "$(jq -r '.status // 200' <<< "$live")" = 404 ]; then
      state="would be created"
    elif [ "$(jq -S "$fingerprint" <<< "$body")" = "$(jq -S ".dashboard | $fingerprint" <<< "$live")" ]; then
      state="unchanged"
    else
      state="would be updated"
    fi
    if $dry; then
      echo "== dashboard: $name (uid $uid): $state"
      continue
    fi
    if [ "$state" = unchanged ]; then
      echo "== dashboard: $name (uid $uid): unchanged"
      continue
    fi
    tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
    jq -n --argjson d "$body" --arg folder "$folder_uid" --arg msg "load-grafana.sh" \
      '{dashboard: $d, folderUid: $folder, overwrite: true, message: $msg}' > "$tmp"
    api POST /api/dashboards/db "$tmp" | jq -r '"== dashboard: '"$name"' (uid '"$uid"'): \(.status // "ok") \(.url // "")"'
  done
fi
