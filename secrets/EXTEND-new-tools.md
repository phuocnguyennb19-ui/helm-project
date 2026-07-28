# SOPS secret keys required by the new tool modules

The new releases reference `.Values.secrets.<tool>.*`. Those keys **must exist**
in each `secrets/<env>.yaml` **before** `helmfile -e <env> sync`, or gotmpl
rendering fails with a nil lookup.

## How to add (per env)

```bash
# decrypt-edit-reencrypt in place (uses .sops.yaml age recipient)
sops release/secrets/dev.yaml        # repeat for staging.yaml, prod.yaml
```

Add the following block under the existing `secrets:` map (values shown are
**placeholders** — generate strong per-env secrets, e.g. `openssl rand -base64 24`):

```yaml
secrets:
  # ── object store ──
  minio:
    rootUser: minioadmin
    rootPassword: CHANGE_ME_ROOT
    mimirSecretKey: CHANGE_ME_MIMIR      # access key "mimir"
    lokiSecretKey: CHANGE_ME_LOKI        # access key "loki"
    tempoSecretKey: CHANGE_ME_TEMPO      # access key "tempo"
    harborSecretKey: CHANGE_ME_HARBOR    # access key "harbor"
  # ── data stores ──
  postgresql:
    postgresPassword: CHANGE_ME_PG_SUPER
    password: CHANGE_ME_PG_APP           # user "appuser" / db "appdb" (+ Harbor db "registry")
    replicationPassword: CHANGE_ME_PG_REPL
  redis:
    password: CHANGE_ME_REDIS
  kafka:
    clientPassword: CHANGE_ME_KAFKA_CLIENT
    interBrokerPassword: CHANGE_ME_KAFKA_BROKER
    controllerPassword: CHANGE_ME_KAFKA_CTRL
  clickhouse:
    password: CHANGE_ME_CLICKHOUSE
  # ── registry ──
  harbor:
    adminPassword: CHANGE_ME_HARBOR_ADMIN
```

## Notes

- **Reused keys**: Harbor consumes `postgresql.password`, `redis.password`, and
  `minio.harborSecretKey` — keep them consistent across those tools per env.
- **Loki/Tempo prod S3**: when you switch Loki/Tempo to MinIO in prod, wire
  `minio.lokiSecretKey` / `minio.tempoSecretKey` into their configs the same way
  Mimir does (`global.extraEnv` → `${AWS_SECRET_ACCESS_KEY}`).
- **Vault / Sealed Secrets / Falco / KEDA / ExternalDNS / Kong / cluster-autoscaler**
  need **no** deploy-time secrets here:
  - Vault generates its own root/unseal material (`vault operator init`).
  - Sealed Secrets controller generates its own sealing keypair (back it up via Velero).
  - Falco sidekick webhook tokens (Slack/PagerDuty) are optional — add under
    `secrets.falco.*` and reference from `falcosidekick.config` only if used.
  - ExternalDNS / cluster-autoscaler use **IRSA** (SA annotation) — no static keys.
- **Prod hardening**: move from age to AWS KMS in `.sops.yaml`, and prefer
  External Secrets Operator + Vault over committing these at all (see
  `external-secrets/example-secretstore.yaml`).
```
