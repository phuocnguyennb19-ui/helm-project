# be-payment — Deploy

Payment backend. The most sensitive app-tier service: it holds gateway credentials, signing
keys, and runs a database migration on every start.

| | |
|---|---|
| Chart | `charts/application` (local via `CHART_PATH`, or OCI) |
| Release / Namespace | `be-payment` / `<env>` |
| Selector | `-l name=be-payment` |
| Labels | `layer=app, tier=backend` |
| Ingress | `payment.<ingressDomain>` (TLS outside dev, Secret `be-payment-tls`) |
| Ports | service 80 → container 8080; metrics 9090 |
| Values | `values.yaml.gotmpl`, `config.yaml`, `config/<env>.yaml`, `secrets.yaml.gotmpl` |

The only app here with **both** a ConfigMap (`config.yaml`) and a SOPS Secret (`secrets.yaml.gotmpl`).

---

## 1. Prerequisites

| Requirement | Why |
|---|---|
| `ingress-nginx` + cert-manager | ingress + `be-payment-tls` |
| `postgresql` reachable, db `appdb` | the migration initContainer runs on every start |
| `redis`, `kafka` | runtime dependencies |
| `opentelemetry-collector` | OTLP endpoint in `config.yaml` |
| SOPS keys `secrets.be-payment.*` | 8 keys — see below |
| Image in Harbor for this env | Kyverno enforces the trusted registry |

Secret keys consumed (`secrets.yaml.gotmpl` → Secret → `envFrom.secretRef`):
`DB_USERNAME`, `DB_PASSWORD`, `REDIS_PASSWORD`, `JWT_SECRET`, `JWT_REFRESH_SECRET`,
`PAYMENT_GATEWAY_API_KEY`, `PAYMENT_GATEWAY_SECRET`, `WEBHOOK_SIGNING_KEY`.

They are mounted via `envFrom`, never inlined as `value:` — so they do not appear in the
Deployment manifest or in `kubectl describe pod`.

---

## 2. Deploy

```bash
export ENV=dev
export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt
export APP_TIER_OWNER=helmfile
export IMAGE_TAG=abc1234
export CHART_PATH=charts/application     # dev only

helmfile -e $ENV -l name=be-payment diff
helmfile -e $ENV -l name=be-payment sync
```

---

## 3. The migration initContainer

```yaml
initContainers:
  - name: migrate
    command: ["./app"]
    args: ["migrate", "--up"]
```

It reuses the application image and tag, and runs **before every pod starts**. Consequences
you must design for:

- The migration must be **idempotent** and **backward compatible** with the currently
  running version — during a rolling update, old and new pods share one database.
- A failing migration blocks the rollout (pods stay in `Init:Error`). The old ReplicaSet
  keeps serving, so there is no outage — but the deploy is stuck until it is fixed.
- Never put a destructive migration (drop column, rename) in the same release as the code
  that stops using it. Split it across two deploys.

---

## 4. Verify

```bash
kubectl -n $ENV rollout status deploy/be-payment --timeout=300s
kubectl -n $ENV logs deploy/be-payment -c migrate --tail=30

# health endpoints used by the probes
kubectl -n $ENV port-forward deploy/be-payment 8080:8080 &
curl -s localhost:8080/healthz && curl -s localhost:8080/readyz

# metrics + ingress
kubectl -n $ENV get servicemonitor be-payment
curl -I https://payment.$INGRESS_DOMAIN

# secret wiring (names only — never print values)
kubectl -n $ENV get secret be-payment -o jsonpath='{.data}' | jq 'keys'
```

Probes: startup `/readyz` (30×5s), liveness `/healthz`, readiness `/readyz`. They are
mandatory here — `common/prod.yaml.gotmpl` sets `rollingUpdate.maxUnavailable: 0`, so
without readiness, traffic hits cold pods.

---

## 5. Rollback

```bash
helm history be-payment -n $ENV
helm rollback be-payment <REVISION> -n $ENV --wait --timeout 5m
```

⚠ **A rollback rolls back the code, not the database.** If the previous release ran an
`--up` migration, the schema stays migrated. Only roll back to a version that can still
read the current schema — that is exactly why migrations must be backward compatible.

For a bad deploy where the schema also changed, the safe order is: restore/patch the data
first (see `postgresql/README.md`), then roll the app back.

---

## 6. Monitoring & SLOs

`serviceMonitor` on port `metrics` (`/metrics`, 30s). In **prod**, a `prometheusRule`
ships with the release:

| Alert | Expression | For | Severity |
|---|---|---|---|
| `BePaymentHighErrorRate` | 5xx ratio > 5% | 10m | critical |
| `BePaymentHighLatency` | p99 `http_request_duration_seconds` > 1s | 10m | warning |

Also watch: pod restarts (OOM), migration initContainer failures, DB connection saturation
(`postgresql`), and Kafka publish errors.

---

## 7. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Pods `Init:Error` | Migration failed — `kubectl logs <pod> -c migrate`. Fix forward; the old pods keep serving. |
| `CreateContainerConfigError` | The `be-payment` Secret or ConfigMap does not exist — SOPS render failed, or `secrets.yaml.gotmpl` / `config.yaml` was removed from the directory. |
| `readOnlyRootFilesystem` write errors | The app writes outside `/tmp`. `/tmp` is a memory-backed volume from `common/common.yaml.gotmpl`; add a volume rather than disabling the setting. |
| SSL error on `payment.<domain>` | `tls:` block missing or the certificate is not issued — `kubectl get certificate -n $ENV`. |
| DB auth failures | `secrets.be-payment.DB_PASSWORD` out of sync with the Postgres user's actual password. |
| Cannot reach Postgres/Redis/Kafka | NetworkPolicy egress — see `README.md`. |
| Pod rejected at admission | Image not from Harbor (`require-trusted-registry`, Enforce). |

---

## 8. Notes / migration path

- **Target state is ESO + Vault.** Once a `SecretStore` works, delete `secrets.yaml.gotmpl`,
  set `externalSecret.enabled: true` in `values.yaml.gotmpl`, and let ESO populate the same
  Secret name. The app needs no change — it still reads through `envFrom`.
  See `external-secrets/README.md`.
- Non-secret config belongs in `config.yaml` / `config/<env>.yaml` (ConfigMap). Never put credentials
  there — it is plaintext.
- `DB_SSLMODE: require` is set in `config.yaml`, but Postgres only enables `ssl` in prod. Keep
  that in mind when debugging connection errors in dev.
