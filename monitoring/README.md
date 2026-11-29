# monitoring/

The alert rules and the dashboards of the platform. **Git is the source of truth**: a change is a pull request, and merging publishes it to Grafana Cloud
(`scripts/load-grafana.sh`, run by `.github/workflows/monitoring.yml`). The cluster is not touched: the agent (Grafana Alloy) is the role `alloy`, see the
"Monitoring" section of the repository README.

```
monitoring/
  rules/<name>.yaml          plain rule groups (Prometheus format); one Grafana rule namespace per file
  dashboards/<name>.json     one dashboard per file; "uid" = the file name, "id": null, a `datasource` variable
  tests/*_test.yaml          promtool tests of the rules (not published)
```

| File | What |
|---|---|
| `rules/platform.yaml` | Everything generic, written over labels (`job`, `namespace`, `pod`, `route`, `grpc_service`), never over a service name: `ServiceDown`, `GRPCErrorRatioHigh`, `GRPCLatencyHigh`, `HTTP5xxRatioHigh` (services and ingress), `JobFailed` (bvchain, bvreport), `PodRestarting`, `PodNotReady`, `PodNearResourceLimit` (memory and CPU throttling, only where a limit exists), `AutoscalerAtMax`, `NodeDiskFilling`, `NodeMemoryHigh` |
| `rules/courier.yaml` | The queue and the deliveries (`courier_*`), `CourierMetricsMissing`, `CourierWorkerRestarting` |
| `dashboards/platform.json` | **One generic dashboard for every service**, picked with the `service` variable (RED, pods against requests and limits, replicas, autoscaler, ingress). A new service appears as soon as its chart sets `application.metrics.enabled` |
| `dashboards/{courier,identity,gatekeeper,dictionary-worker}.json` | Only for a service with metrics of its own |

## Severity and notifications

Every rule carries a `severity` label. Grafana Cloud routes on it (set up in the UI, once; README "Monitoring"): `critical` goes to Telegram and email, `warning` to email only.
`critical`: `ServiceDown`, `GRPCErrorRatioHigh`, `HTTP5xxRatioHigh`, `JobFailed`, `NodeDiskFilling`, `CourierDeliveryDead`, `CourierQueueStuck`, `CourierDependencyDown`, `CourierMetricsMissing`.
`warning`: latency, restarts, not ready, near a limit, autoscaler at max, memory high, the rest of courier's.

## Rule of use

- **Edit the files in git, not in the Grafana UI.** The next publish overwrites the UI copy, and the weekly drift check reports hand edits to rules.
- A dashboard built in the UI is exported (*Share > Export*, as JSON), saved as `dashboards/<name>.json` with `"uid": "<name>"`,
  `"id": null` and a `datasource` variable (`{"name": "datasource", "type": "datasource", "query": "prometheus"}`, panels use `"datasource": {"type": "prometheus", "uid": "${datasource}"}`), and committed.
- **Removing a rule or a dashboard is a deliberate manual step**: the script never deletes. Delete the file, then remove it in Grafana Cloud (a whole rule namespace:
  `mimirtool rules delete <file name> --address ... --id ... --key ...`; a dashboard: the UI or `DELETE /api/dashboards/uid/<uid>`).

## Add a rule or a dashboard

1. Copy the closest file, change it. A rule needs `severity` (`critical` or `warning`), a `summary`, and should use labels, not names.
2. `make lint` (runs `scripts/check-monitoring.sh`: `promtool check rules`, `promtool test rules`, the dashboard JSON checks; `promtool` is optional locally). Add a case to `tests/` for a new expression.
3. `make load-grafana ARGS=--dry-run` (needs the tokens in the environment) shows what would change; or open the pull request: the Monitoring workflow comments the diff.
4. Merge: the workflow publishes. The first publish of a namespace also creates it; check with `mimirtool rules list`.

A new **service** with no metrics of its own needs no file here. A service with its own metrics (`<service>_<thing>_<unit>`, `gocommon/README.md`) adds `rules/<service>.yaml` and `dashboards/<service>.json`.

## The dashboards' data source

Each dashboard has a `datasource` variable. The loader sets its default to the stack's metrics data source (`grafanacloud-<stack>-prom`, the stack taken from `GRAFANA_URL`, or `GRAFANA_DATASOURCE_NAME`).
A dashboard with a Logs row also has a `loki` variable (`{"name": "loki", "type": "datasource", "query": "loki"}`, panels use `"uid": "${loki}"`), defaulted to `grafanacloud-<stack>-logs` (`GRAFANA_LOKI_DATASOURCE_NAME`).
`platform.json` has one: log volume by pod and the lines of the chosen service, filtered by the `search` text box.
Dashboards are placed in the folder `Platform` (created when missing, `GRAFANA_FOLDER_UID`/`GRAFANA_FOLDER_TITLE` change it).

## Series budget

Free tier: about 10,000 active series. The panels and rules use only metrics that are kept by default (`kube_*`, `container_*`, `node_*`, the application metrics).
Logs have a volume budget instead: about 50 GB a month on the free tier (Loki usage page). Log panels select by `namespace` and `pod`, never by line content, so they cost nothing to ingest.
A histogram costs 8 buckets + sum + count per label set, so keep `grpc_method` and `route` to the real ones.
