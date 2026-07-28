# release/ — Deploy home (tools + apps)

Một chỗ duy nhất deploy **cả platform**: 17 infra tools + 4 app services = **21 release**.

**Mô hình:** mỗi service (tool hoặc app) là 1 folder `release/<name>/` **chỉ chứa values**.
File `helmfile.yaml.gotmpl` là **map** duy nhất: `service → chart + version + namespace`.

```
release/
├── helmfile.yaml.gotmpl     # MAP: 21 releases (chart+version+namespace+needs)
├── environments.yaml        # env knobs (namespace/storageClass/ingress/domain)  [base]
├── repositories.yaml        # 13 chart repos + helm defaults                      [base]
├── common/                  # baseline values cho APP services (common+dev/staging/prod)
├── bootstrap/               # namespaces(PSA) + network-policies (apply bằng kubectl)
├── <infra-tool>/values.yaml.gotmpl     # ví dụ: loki/, tempo/, argocd/, cert-manager/...
└── <app-service>/           # be-payment/ (values + env.yaml + env.secret.yaml + <env>.yaml)
```

## Deploy

```bash
helmfile -e dev deps                                   # kéo mọi chart repo
helmfile -e dev diff                                   # xem trước 21 release
CHART_PATH=../charts/application helmfile -e dev sync   # deploy tất cả (chart app local)
# prod/CI: bỏ CHART_PATH → app chart pull từ OCI
```

Thứ tự cài đảm bảo bằng `needs` (cùng 1 helmfile → cross-namespace hoạt động):
`kube-prometheus-stack` (CRDs) trước → foundation/observability/... → apps cần
`ingress-nginx` + `metrics-server`.

## Selector

```bash
helmfile -e prod -l name=loki sync         # 1 tool
helmfile -e prod -l name=be-payment sync   # 1 app
helmfile -e prod -l tier=infra sync        # 18 (17 tools + kong-ingress)
helmfile -e prod -l tier=backend sync      # 3 app backend
helmfile -e prod -l component=logs sync    # loki + alloy
helmfile -e prod list                       # tất cả + label
```

## Upgrade một tool

Sửa `version:` của tool đó trong khối `releases:` của `helmfile.yaml.gotmpl`, rồi:
```bash
helmfile -e $ENV -l name=<tool> diff && helmfile -e $ENV -l name=<tool> apply
```
Kiểm version mới: `helm search repo <repo>/<chart> --versions`.

## Thêm service mới

1. `mkdir release/<name>` + tạo `values.yaml.gotmpl` (app: thêm env.yaml/env.secret.yaml).
2. Thêm 1 khối `- name: <name>` vào `releases:` (chart/version/namespace/needs/values).
3. `helmfile -e $ENV -l name=<name> sync`.

---

## Tool inventory (21 = 17 tools + 4 apps)

| Tool | Namespace | Chart | Nhóm |
|---|---|---|---|
| kube-prometheus-stack | observability | prometheus-community/kube-prometheus-stack | metrics (Operator CRDs — cài đầu) |
| metrics-server | kube-system | metrics-server/metrics-server | HPA + `kubectl top` |
| cert-manager | cert-manager | jetstack/cert-manager | TLS |
| ingress-nginx | ingress-nginx | ingress-nginx/ingress-nginx | ingress (class `nginx-<env>`) |
| external-secrets | external-secrets | external-secrets/external-secrets | secrets |
| loki | observability | grafana/loki | logs |
| tempo | observability | grafana/tempo | traces |
| opentelemetry-collector | observability | open-telemetry/opentelemetry-collector | OTLP gateway |
| alloy | observability | grafana/alloy | log collector |
| opensearch (+dashboards) | observability | opensearch/opensearch(-dashboards) | search |
| argocd | argocd | argo/argo-cd | GitOps CD |
| velero | velero | vmware-tanzu/velero | backup/DR |
| reloader | kube-system | stakater/reloader | roll-on-config-change |
| kyverno | kyverno | kyverno/kyverno | policy |
| trivy-operator | trivy-system | aqua/trivy-operator | vuln scan |
| karpenter | kube-system | oci://public.ecr.aws/karpenter/karpenter | node autoscaling (EKS) |
| **be-payment · be-user · be-notification** | `<env>` | charts/application | app backend |
| **kong-ingress** | `<env>` | charts/application | app (infra tier) |

## Standalone manifests (apply bằng kubectl, không qua helm)

| File | Nội dung | Khi nào |
|---|---|---|
| `bootstrap/namespaces.yaml` | namespaces + **Pod Security Admission** labels | **TRƯỚC** `helmfile sync` |
| `bootstrap/network-policies.yaml` | **zero-trust** default-deny-ingress (leaf ns) | sau khi stack healthy |
| `cert-manager/clusterissuer.yaml` | Let's Encrypt ClusterIssuers | sau cert-manager; sửa email |
| `kyverno/policies.yaml` | baseline policies (no `:latest`, limits, no-privileged, ro-rootfs, PSS) | sau kyverno; 4 Enforce + PSS Audit |
| `kyverno/policies-supplychain.yaml` | trusted-registry + digest + **cosign verifyImages** | sau kyverno |
| `external-secrets/example-secretstore.yaml` | ClusterSecretStore + ExternalSecret (thay SOPS-apply) | sau external-secrets |
| `karpenter/nodepool.yaml` | NodePool + EC2NodeClass | sau karpenter; sửa clusterName/role/tags |

## Security posture (prod-hardened)

| Control | Trạng thái |
|---|---|
| Ingress snippet annotations | **tắt** (RCE surface); headers global qua controller `addHeaders` + HSTS/TLS1.2+ |
| Pod Security Admission | per-ns `enforce` (restricted nơi có thể; privileged chỉ cho DaemonSet hostPath), `warn/audit=restricted` |
| NetworkPolicy | default-deny-ingress leaf ns (ns webhook cố ý loại trừ) |
| Policy engine | Kyverno: no-`latest`/limits/no-privileged/ro-rootfs (**Enforce**); PSS restricted + digest + cosign (**Audit**) |
| Secrets | SOPS **hoặc** External Secrets (AWS SM/Vault) — không plaintext; `.gitignore` chặn bản giải mã/keys |
| TLS → OpenSearch | `verify=full`/`tlsSkipVerify=false` ở staging+prod (chỉ dev bỏ qua) |

> Thứ tự deploy đầy đủ (secrets/DNS/bootstrap): [../DEPLOY-HUMAN.md](../DEPLOY-HUMAN.md).
