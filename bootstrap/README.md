# bootstrap — Deploy (namespaces + NetworkPolicies)

Raw manifests, **not** Helm releases. They bracket the whole platform install:
namespaces go in **before everything**, NetworkPolicies go in **after everything**.

| File | When | Command |
|---|---|---|
| `namespaces.yaml` | **step 1** of any cluster build | `kubectl apply -f bootstrap/manifests/namespaces.yaml` |
| `network-policies.yaml` | **last**, once the stack is healthy | `kubectl apply -f bootstrap/manifests/network-policies.yaml` |

---

## 1. namespaces.yaml — Pod Security Admission

Helm's `--create-namespace` creates namespaces **without labels**, so PSA would be
enforced nowhere. Pre-creating them here is what makes Pod Security Admission real.
Charts keep `createNamespace: true` — a harmless no-op once the namespace exists.

PSA level per namespace, set to the tightest each workload actually supports:

| Namespace | enforce | Why |
|---|---|---|
| `infra` | `baseline` | ingress-nginx needs `NET_BIND_SERVICE`; argocd needs fsGroup |
| `observability` | `privileged` | node-exporter uses hostNetwork/hostPath |
| `velero` | `privileged` | node-agent mounts hostPath |
| `trivy-system` | `privileged` | node-collector mounts hostPath |
| `database` | restricted-leaning | stateful stores run rootless |

`warn` / `audit` are pinned to `restricted` everywhere so violations surface in API
responses and the audit log **without** breaking the workload.

```bash
kubectl apply -f bootstrap/manifests/namespaces.yaml
kubectl get ns -L pod-security.kubernetes.io/enforce
```

Skipping this step is the single most common cause of a build that "works" but has no
security boundary at all.

---

## 2. network-policies.yaml — zero-trust ingress

Default-deny **ingress** on the infra leaf namespaces, allowing only:

- traffic inside the same namespace,
- from `observability` (Prometheus scraping `/metrics`),
- from `infra` (ingress-nginx reaching UIs such as Grafana).

**Egress is deliberately left open** (phase 1). Restrict it only after the real flows
are mapped: S3/MinIO, ACME, Git, cloud APIs, DNS.

```bash
# apply LAST — after every domain is synced and healthy
kubectl apply -f bootstrap/manifests/network-policies.yaml
kubectl get netpol -A
```

> ⚠ The `infra` namespace intentionally has **no** default-deny policy: it hosts
> admission/conversion webhooks (cert-manager, external-secrets, kyverno, ingress-nginx)
> that the API server must reach. A default-deny there breaks the cluster control path.
> Harden `infra` separately with API-server-aware allow rules.

---

## 3. Verify

```bash
# PSA actually labelled
kubectl get ns infra observability database velero trivy-system \
  -o custom-columns=NS:.metadata.name,ENFORCE:.metadata.labels.pod-security\\.kubernetes\\.io/enforce

# Policies present and selecting pods
kubectl get netpol -A
kubectl -n observability describe netpol default-deny-ingress

# Nothing broke: Prometheus still scrapes, ingress still routes
kubectl -n observability port-forward svc/kube-prometheus-stack-prometheus 9090:9090 &
curl -s localhost:9090/api/v1/targets | jq '[.data.activeTargets[]|select(.health!="up")]|length'
```

---

## 4. Rollback

```bash
# NetworkPolicies — safe to remove; this only widens access
kubectl delete -f bootstrap/manifests/network-policies.yaml

# Namespaces — DO NOT delete. Deleting a namespace cascade-deletes every release in it.
```

To relax PSA on one namespace instead of deleting anything:

```bash
kubectl label ns <ns> pod-security.kubernetes.io/enforce=privileged --overwrite
```

Treat that as a temporary incident action and revert it.

---

## 5. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Pod rejected: `violates PodSecurity "restricted"` | Workload needs a looser level, or its securityContext is wrong. Fix the workload first; relax PSA only as a last resort. |
| Harbor core `CrashLoopBackOff` talking to Postgres | `database` default-deny blocking the `harbor` namespace — add an allow rule. |
| App cannot reach DB/Redis after applying policies | Missing `allow-apps-ingress`, or egress rules in `common/<env>.yaml.gotmpl`. |
| Webhook timeouts cluster-wide | A default-deny was applied to `infra`. Remove it. |
| Prometheus targets all down after apply | The `from observability` allow rule is missing on that namespace. |

---

## 6. Notes

- These manifests are env-agnostic — the same file applies to dev/staging/prod.
- They are not managed by helmfile on purpose: they must exist before helm runs (namespaces)
  or after it finishes (policies), which helmfile ordering cannot express.
- Consider moving both under Argo CD later so drift is detected; today they are apply-once.
