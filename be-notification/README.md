# be-notification — Deploy

Notification fan-out backend. Shape differs from the other services: an HTTP API **plus a
Kafka consumer worker**, and **no Ingress** — it is reached in-cluster by `be-payment` and
`be-user`.

| | |
|---|---|
| Chart | `charts/application` |
| Release / Namespace | `be-notification` / `<env>` |
| Selector | `-l name=be-notification` |
| Labels | `layer=app, tier=backend` |
| Values | `values.yaml.gotmpl` only (`hasEnv: false`, `hasSecret: false`) |
| Ingress | **none** — internal service |
| Kafka | topic `notifications`, consumer group `be-notification` |
| Scaling (prod) | worker scales on consumer lag via **KEDA** (HPA disabled there) |

---

## 1. Prerequisites

| Requirement | Why |
|---|---|
| `kafka` up, topic `notifications` exists | the worker consumes it |
| `keda` (prod) | lag-based scaling of the worker |
| `opentelemetry-collector` | OTLP telemetry |
| **Secret with SMTP / push provider credentials** | referenced via `extraEnvFrom` — ESO or Sealed Secrets |
| Image in Harbor | Kyverno enforces the trusted registry |

> `autoscaling` (HPA) and `keda` are **mutually exclusive** in `charts/application`.
> Enabling both makes two controllers own the same HPA object.

Create the topic if auto-creation is off:

```bash
kubectl -n database exec -it kafka-broker-0 -- \
  kafka-topics.sh --bootstrap-server localhost:9092 --create \
  --topic notifications --partitions 6 --replication-factor 3 --if-not-exists
```

Partition count caps worker parallelism: more consumers than partitions means idle pods.
Size partitions for the peak worker count you expect.

---

## 2. Deploy

```bash
export ENV=dev
export APP_TIER_OWNER=helmfile
export IMAGE_TAG=abc1234
export CHART_PATH=charts/application     # dev only

helmfile -e $ENV -l name=be-notification diff
helmfile -e $ENV -l name=be-notification sync
```

The chart renders two workloads from `workers:` (see
`charts/application/templates/worker-deployment.yaml`): the API `Deployment` and
`be-notification-<workerName>`, labelled `app.kubernetes.io/component: worker`.

KEDA config (**prod only** — `{{ if $isProd }}` in the values file):

| Setting | Value |
|---|---|
| trigger | `kafka` → `kafka.database.svc.cluster.local:9092` |
| consumer group / topic | `be-notification` / `notifications` |
| `lagThreshold` | `50` |
| replicas | min `2`, max `10` |
| `pollingInterval` / `cooldownPeriod` | `30s` / `300s` |

In dev/staging there is no KEDA object and `autoscaling.enabled: false`, so the worker runs
at its fixed `replicaCount` (1 non-prod, 2 in prod before scaling).

---

## 3. Verify

```bash
kubectl -n $ENV get deploy -l app.kubernetes.io/instance=be-notification
kubectl -n $ENV rollout status deploy/be-notification --timeout=300s

# worker actually consuming
kubectl -n $ENV get deploy -l app.kubernetes.io/component=worker
kubectl -n $ENV logs -l app.kubernetes.io/component=worker --tail=30

# consumer group registered and lag sane
kubectl -n database exec -it kafka-broker-0 -- \
  kafka-consumer-groups.sh --bootstrap-server localhost:9092 \
  --describe --group be-notification

# prod: KEDA driving the worker
kubectl -n $ENV get scaledobject,hpa
```

`kafka-consumer-groups.sh --describe` is the single most useful check here: it shows
members, partition assignment and lag in one view.

---

## 4. Rollback

```bash
helm history be-notification -n $ENV
helm rollback be-notification <REVISION> -n $ENV --wait --timeout 5m
```

Kafka-specific care:

- Offsets belong to the **consumer group**, not the pod. A rollback resumes from the
  committed offset — it does **not** replay already-processed messages.
- If a bad release committed offsets without processing (messages "lost"), reset the group
  deliberately after stopping the consumers:
  ```bash
  kubectl -n $ENV scale deploy be-notification-worker --replicas=0
  kafka-consumer-groups.sh --bootstrap-server ... --group be-notification \
    --topic notifications --reset-offsets --to-datetime 2026-08-03T00:00:00.000 --execute
  ```
- Consumers must be **idempotent**: after any rollback or rebalance, redelivery is normal.

---

## 5. Monitoring & alerting

| Signal | Metric |
|---|---|
| **Consumer lag** | `kafka_consumergroup_lag{consumergroup="be-notification"}` — the primary SLI |
| Processing errors | app error counter / DLQ depth |
| Worker availability | worker Deployment ready replicas |
| KEDA scaler health (prod) | `keda_scaler_errors_total` — a failing scaler freezes scaling |
| Rebalance churn | frequent group rebalances = unstable consumers |
| API side | 5xx rate + latency on the HTTP endpoints |

Alert on **sustained lag**, not on lag > 0. A service with no ingress and no user-facing
errors can fall arbitrarily far behind without anything else looking wrong.

---

## 6. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Worker idle, lag climbing | More workers than partitions, or the consumer crashed and left the group. Check the group description. |
| `SaslAuthenticationException` | Kafka SASL credentials mismatch — see `kafka/README.md`. |
| Constant rebalancing | `max.poll.interval.ms` too low for the processing time; the broker evicts slow consumers. |
| KEDA never scales | ScaledObject not Ready, or `TriggerAuthentication` missing the Kafka credentials. |
| Both HPA and KEDA present | Mutually exclusive — disable `autoscaling` when `keda` is on. |
| `CreateContainerConfigError` | The SMTP/push provider Secret referenced by `extraEnvFrom` does not exist. |
| Duplicate notifications sent | Non-idempotent consumer + redelivery after a rebalance. Fix the consumer, not Kafka. |

---

## 7. Notes

- No Ingress by design. If it ever needs external exposure, add `hosts` **and** `tls` in
  `values.yaml.gotmpl` — `common/<env>.yaml.gotmpl` enables `ssl-redirect` and a missing
  `tls:` block produces SSL errors on every request.
- The API and the worker share one image and one release but scale independently. Size them
  separately: API on request rate, worker on lag.
