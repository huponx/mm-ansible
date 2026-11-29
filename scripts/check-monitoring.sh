#!/usr/bin/env bash
# Checks monitoring/ without a network or a Grafana: the rule files (promtool check rules), the rule tests
# (promtool test rules) and the dashboards (valid JSON, a fixed uid that is the file name, a `datasource` variable, no
# leftover `id`, panel ids unique). Used by `make lint` and the monitoring workflow. promtool is optional locally.
set -euo pipefail
cd "$(dirname "$0")/../monitoring"
fail=0

if command -v promtool > /dev/null; then
  promtool check rules rules/*.y*ml || fail=1
  promtool test rules tests/*_test.yaml || fail=1
else
  echo "promtool not found: the rules are not checked (https://prometheus.io/download/)" >&2
fi

command -v jq > /dev/null || { echo "jq is required" >&2; exit 1; }
for f in dashboards/*.json; do
  name="$(basename "$f" .json)"
  jq -e . "$f" > /dev/null || { echo "$f: not valid JSON" >&2; fail=1; continue; }
  jq -e --arg name "$name" '
    (.uid == $name)
    and (.id == null)
    and ([.templating.list[]? | select(.name == "datasource" and .type == "datasource")] | length == 1)
    and ([.panels[]?.id] | (length == (unique | length)))
  ' "$f" > /dev/null || {
    echo "$f: needs uid \"$name\" (the file name), \"id\": null, one datasource variable and unique panel ids" >&2
    fail=1
  }
done

[ "$fail" = 0 ] && echo "monitoring: ok"
exit "$fail"
