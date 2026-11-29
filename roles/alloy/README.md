# Role: alloy

Installs [Grafana Alloy](https://grafana.com/docs/alloy/) with the Helm chart `grafana/k8s-monitoring` on MicroK8s. It sends the metrics and pod logs of the cluster and of every application to **Grafana Cloud** (nothing is
self-hosted). It is the platform's only collector: a service needs no change here, it is found by its pod annotations (metrics) or its namespace (logs).

What it collects (see `templates/values.yaml.j2`, written against the pinned `alloy_chart_version`):

- `clusterMetrics`: kubelet, cAdvisor, kube-state-metrics (default allow lists), minus `alloy_ksm_exclude_metrics` (ReplicaSets, ConfigMaps, Secrets and a few deployment conditions that nothing uses).
- `hostMetrics.linuxHosts`: node-exporter.
- `annotationAutodiscovery`: **every pod in `alloy_autodiscovery_namespaces` (`application`, `ingress`; empty = all) that has `prometheus.io/scrape: "true"`** (with `prometheus.io/port` and `/path`). The `go-application` chart adds them with `metrics.enabled: true`.
  An unready pod is scraped too (so `up` is 0 instead of the series vanishing). The ingress controller is scraped when its pods carry the same annotations (verify at deploy:
  `nginx_ingress_controller_requests` in Explore).
- `podLogsViaKubernetesApi` (`alloy_logs_enabled`): the logs of **every pod in every namespace but `alloy_logs_exclude_namespaces`**, to Grafana Cloud Loki, streamed through the API server
  (no hostPath, one pod). Labels: `namespace`, `pod`, `container`, `job`, `service_name`. Fallback if the log volume or the API load grows: `podLogsViaLoki` (tails `/var/log/pods` on
  each node; needs a DaemonSet with the presets `filesystem-log-reader` and `daemonset`, and on MicroK8s extra mounts for the symlinks into the snap's containerd directory).
- No cluster events.

## Requirements

- MicroK8s with the `helm3` addon (the `microk8s` role) and outbound HTTPS to `*.grafana.net`.
- The Secret `grafana-cloud` (keys `username`, `password`, and `logs-username` when logs are on) in `alloy_namespace`, made by the `k8s-secrets` role from the vault entry `monitoring-grafana-cloud`. The role stops with a message when it is missing,
  so it runs **after `k8s-secrets`** (`playbooks/cluster.yml`) and the tag `secrets` must have been deployed first.

## Variables

| Variable | Default | Description |
|---|---|---|
| `alloy_namespace` | `monitoring` | Namespace of the release |
| `alloy_helm_release` | `monitoring` | Release name (the collector StatefulSet is `<release>-alloy-metrics`) |
| `alloy_helm_repo_name` / `alloy_helm_repo_url` | `grafana` / `https://grafana.github.io/helm-charts` | Helm repository |
| `alloy_chart` | `grafana/k8s-monitoring` | Chart |
| `alloy_chart_version` | `4.6.2` | **Pinned**; the values schema changes between majors |
| `alloy_cluster_name` | `production` | Label `cluster` on every series |
| `alloy_remote_write_url` | `""` (required) | Grafana Cloud remote write URL (`.../api/prom/push`) |
| `alloy_scrape_interval` | `60s` | Scrape interval |
| `alloy_logs_enabled` | `true` | Ship pod logs to Loki |
| `alloy_loki_url` | `""` (required with logs) | Loki push URL (`.../loki/api/v1/push`) |
| `alloy_logs_exclude_namespaces` | `kube-system`, `kube-public`, `kube-node-lease`, `monitoring` | Namespaces whose logs are not shipped (a per-namespace opt-out: add it here) |
| `alloy_logs_username_key` | `logs-username` | Secret key with the Loki user ID |
| `alloy_secret_name` | `grafana-cloud` | Secret with the credentials |
| `alloy_kubelet_address_format` | `direct` | `direct` or `proxy` (through the API server) |
| `alloy_wait_timeout` | `600` | Seconds helm and the rollout check wait |

Override them in `inventories/production/group_vars/all/alloy.yml`.

## Usage

```bash
make deploy TAGS=secrets   # the Secret grafana-cloud (after the vault entry exists)
make check TAGS=alloy      # the helm and rollout commands are not simulated in check mode
make deploy TAGS=alloy
kubectl -n monitoring get pods
```

Full set up (Grafana Cloud credentials, notifications, rules and dashboards): the "Monitoring" section of the repository README.

## Troubleshooting

- **No series in Grafana Cloud**: `kubectl -n monitoring logs monitoring-alloy-metrics-0`. `401` from the remote write = wrong instance ID or token (scope `metrics:write`); a log line about a missing key of the Secret
  means the chart reads an optional key (`tenantId`, `ca`, `cert`, `key`) that the Secret does not have: add it with an empty value to the vault entry.
- **No logs in Loki**: `kubectl -n monitoring logs monitoring-alloy-metrics-0`. `401` from Loki = wrong Loki user ID (`logs-username`) or a token without `logs:write`; `429` = a rate or volume limit of the
  free tier (reduce the scope, drop lines with `logProcessingStages`). Same optional-key caveat as above for the loki destination. In the Alloy UI the `loki.source.kubernetes` targets must list application pods and none of the excluded namespaces.
- **kubelet or cAdvisor targets show 401/403 or connection refused** (MicroK8s): set `alloy_kubelet_address_format: proxy`.
- **node-exporter pod pending**: it needs hostNetwork/hostPID and hostPath mounts; check `kubectl -n monitoring describe pod`.
- **Targets**: port-forward the Alloy UI, `kubectl -n monitoring port-forward monitoring-alloy-metrics-0 12345` and open `http://localhost:12345`.
