# be-user — Deploy

User / identity backend.

| | |
|---|---|
| Chart | `charts/application` |
| Release / Namespace | `be-user` / `<env>` |
| Selector | `-l name=be-user` |
| Labels | `layer=app, tier=backend` |
| Ports | service 80 → container 8080; metrics 9090 |
| Values | `values.yaml.gotmpl` only (`hasEnv: false`, `hasSecret: false`) |

Config shape differs from `be-payment`: non-secret settings are **inlined as `env:`** in
the values file, and credentials are expected in a Secret named `be-user` provisioned
externally (ESO or Sealed Secrets), pulled in via `extraEnvFrom`.

---

## 1. Prerequisites

| Requirement | Why |
|---|---|
| `ingress-nginx` + cert-manager | ingress host + TLS |
| `postgresql` (`appdb`) | primary store |
| `opentelemetry-collector` | OTLP telemetry |
| **Secret `be-user` exists in `<env>`** | referenced by `extraEnvFrom`; the release does **not** create it |
| Image in Harbor for the env | Kyverno `require-trusted-registry` is Enforce |

Create the Secret before the first sync — otherwise pods fail with
`CreateContainerConfigError`:

```bash
# interim (until ESO owns it)
kubectl -n $ENV create secret generic be-user \
  --from-literal=DB_PASSWORD=... --from-literal=JWT_SECRET=...
```

Prefer an `ExternalSecret` (`external-secrets`) or a `SealedSecret`
(`sealed-secrets`) so it is reproducible rather than hand-created.

---

## 2. Deploy

```bash
export ENV=dev
export APP_TIER_OWNER=helmfile
export IMAGE_TAG=abc1234
export CHART_PATH=charts/application     # dev only

helmfile -e $ENV -l name=be-user diff
helmfile -e $ENV -l name=be-user sync
```

---

## 3. Verify

```bash
kubectl -n $ENV rollout status deploy/be-user --timeout=300s
kubectl -n $ENV get pods -l app.kubernetes.io/instance=be-user

kubectl -n $ENV port-forward deploy/be-user 8080:8080 &
curl -s localhost:8080/healthz; curl -s localhost:8080/readyz

kubectl -n $ENV get servicemonitor be-user
kubectl -n $ENV get ingress
```

Confirm the env the container actually got (names only, never dump secret values):

```bash
kubectl -n $ENV get deploy be-user -o jsonpath='{.spec.template.spec.containers[0].envFrom}' | jq
```

---

## 4. Rollback

```bash
helm history be-user -n $ENV
helm rollback be-user <REVISION> -n $ENV --wait --timeout 5m
```

Nothing rolls back automatically (`atomic: false`, `cleanupOnFail: false`). Since this
service has no migration initContainer, a code rollback is clean — unless a schema change
was applied out-of-band by another service sharing `appdb`.

---

## 5. Monitoring

`serviceMonitor` enabled on the `metrics` port.

| Signal | What to watch |
|---|---|
| Availability | `kube_deployment_status_replicas_unavailable{deployment="be-user"}` |
| Error rate | 5xx ratio from the app's `http_requests_total` |
| Latency | p99 `http_request_duration_seconds` |
| Auth failures | login/token failure counters — spikes indicate credential stuffing |
| Restarts | OOMKilled → raise limits or fix a leak |

No `prometheusRule` ships with this service. Add SLO alerts mirroring `be-payment`'s once it
takes real traffic — an identity service failing silently is worse than a payment one.

---

## 6. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `CreateContainerConfigError` | Secret `be-user` missing in the namespace — create it (see §1). |
| `ImagePullBackOff` | Image absent from `harbor.<env>.viettq.com`, or the wrong `IMAGE_TAG`. |
| Pod rejected at admission | Image not from a trusted registry (Kyverno Enforce). |
| Read-only filesystem errors | Write outside `/tmp`; add a volume rather than relaxing `readOnlyRootFilesystem`. |
| DB connection refused | NetworkPolicy egress, or Postgres not up. |
| SSL error on the ingress host | Missing `tls:` block / certificate not issued. |

---

## 7. Notes

- `hasEnv: false` / `hasSecret: false` in `helmfile.yaml.gotmpl`. If this service
  outgrows inline `env:`, flip those flags and add `env.yaml` + `secret.yaml.gotmpl`
  — the layering is already wired.
- Inline `env:` values end up **in the Deployment manifest**. That is fine for
  non-sensitive config only; anything secret must stay in the referenced Secret.
