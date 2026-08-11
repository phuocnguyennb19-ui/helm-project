# kong-ingress — Deploy

DB-less Kong data plane running on the generic `charts/application` chart.

| | |
|---|---|
| Chart | `charts/application` |
| Release / Namespace | `kong-ingress` / `<env>` |
| Selector | `-l name=kong-ingress` |
| Labels | `layer=app`, **`tier=gateway`** |
| Image | `kong/kong:3.9` (OSS) |
| Ports | service 80 → container 8000; status 8100 |
| Ingress | disabled |

---

## 1. 🔴 Read this before deploying — it overlaps with `kong`

`helmfile.yaml.gotmpl` already deploys the **official** `kong/kong` chart (release
`kong`, namespace `infra`) **with** the ingress controller and Gateway API wiring. This
release is a second, hand-rolled Kong with **no controller and no Gateway API**. It predates
`kong` and is kept only for continuity.

Keep exactly one:

| Choice | Action |
|---|---|
| **Production-grade (recommended)** | Delete this release; use `kong`. Remove the `kong-ingress/` entry from the root `helmfile.yaml.gotmpl` include list. |
| Keep this one | Set `installed: false` on the `kong` release in `helmfile.yaml.gotmpl`. |

Running both means two gateways answering for the same services with different config
sources — one from CRDs, one from a ConfigMap.

> **Image note:** `kong/kong-gateway` is Kong **Enterprise** and refuses to start without
> `KONG_LICENSE_DATA`. This release uses the OSS image `kong/kong`. Only switch back if you
> hold a license.

> **Label note:** it is `tier: gateway`, **not** `tier: infra`. CI selects infrastructure
> with `-l layer=platform`; a `tier: infra` label here would leak an app release into the
> infrastructure pipeline.

---

## 2. Prerequisites

- Namespace `<env>` exists (created by the release).
- Image `kong/kong:3.9` reachable — note that Kyverno's `require-trusted-registry` is
  **Enforce** in `dev/staging/prod` and expects `harbor.*.viettq.com/*`. Mirror the Kong
  image into Harbor, or this pod is rejected at admission.
- A decision made on the overlap above.

---

## 3. Configuration

DB-less, configured entirely through the ConfigMap in `values.yaml.gotmpl`:

| Key | Value | Why |
|---|---|---|
| `KONG_DATABASE` | `off` | no PostgreSQL dependency |
| `KONG_STATUS_LISTEN` | `0.0.0.0:8100` | probes + ServiceMonitor |
| `KONG_ADMIN_LISTEN` | `127.0.0.1:8001` | **loopback only** — never expose the admin API on a Service |
| access/error logs | stdout/stderr | picked up by Alloy → Loki |

Without the controller, there is no CRD reconciliation: routes/plugins must come from a
declarative config file mounted into the pod.

---

## 4. Deploy

```bash
export ENV=dev
export APP_TIER_OWNER=helmfile
export CHART_PATH=charts/application     # dev only

helmfile -e $ENV -l name=kong-ingress diff
helmfile -e $ENV -l name=kong-ingress sync
```

---

## 5. Verify

```bash
kubectl -n $ENV rollout status deploy/kong-ingress --timeout=300s

kubectl -n $ENV port-forward deploy/kong-ingress 8100:8100 &
curl -s localhost:8100/status | jq

# admin API must NOT be reachable from outside the pod
kubectl -n $ENV get svc kong-ingress -o jsonpath='{.spec.ports[*].port}{"\n"}'   # no 8001
```

---

## 6. Rollback / removal

```bash
helm history kong-ingress -n $ENV
helm rollback kong-ingress <REVISION> -n $ENV --wait
```

To retire it in favour of `kong`:

```bash
# 1. make sure kong serves the affected routes
kubectl -n infra get svc kong-proxy
# 2. remove the kong-ingress/ entry from the root helmfile.yaml.gotmpl, then
helmfile -e $ENV -l name=kong-ingress destroy
```

Do the cutover with DNS/route changes first and the removal second, so there is a moment
where both serve traffic rather than neither.

---

## 7. Monitoring

| Signal | Where |
|---|---|
| Liveness/readiness | `/status` on :8100 |
| Request metrics | Kong's Prometheus plugin — **not** configured here (no controller); `kong` has it globally |
| Pod health | restarts, OOM |
| Access logs | stdout → Alloy → Loki |

Metrics coverage is a real gap in this release compared with `kong`. It is another
reason to consolidate on the official chart.

---

## 8. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Pod rejected at admission | Kyverno trusted-registry policy — mirror `kong/kong:3.9` into Harbor. |
| Container exits immediately | Enterprise image without a license (`kong/kong-gateway`). Use OSS `kong/kong`. |
| No routes served | DB-less with no declarative config mounted, and no controller to read CRDs. |
| Traffic hits the wrong gateway | Both this and `kong` are running. Pick one. |
| `/status` unreachable | `KONG_STATUS_LISTEN` changed, or the `status` port is not exposed. |

---

## 9. Notes

Recommendation: **consolidate on `kong`.** It has the ingress controller, Gateway API
support, declarative `KongClusterPlugin` CRs, ServiceMonitor metrics, HPA/PDB and hardened
security context — all of which this release lacks. See `kong/README.md`.
