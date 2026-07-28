# DEPLOY — Runbook (human + AI)

Một tài liệu lệnh deploy duy nhất cho **3 target**: `local` (test trên Mac/Windows), `onprem`, `cloud`.
Cả **human** và **AI agent** đều theo được file này. Điểm khác biệt: **AI phải xin human approve
ở các bước có gate** (xem policy bên dưới).

---

## 0. Quy ước approval (đọc trước)

| Nhãn | Ý nghĩa | AI được phép? |
|---|---|---|
| 🟢 **AUTO** | Chỉ đọc / dựng thử / cục bộ, không đổi cluster thật | ✅ AI tự chạy |
| 🟡 **APPROVE** | Ghi vào cluster / tạo secret / mã hoá | ⚠️ AI **phải hỏi human** trước mỗi lần chạy |
| 🔴 **PROD/DESTRUCTIVE** | Chạm `prod`, `destroy`, `rollback`, đổi DNS | ⛔ AI **không tự chạy**; human chạy hoặc approve từng lệnh |

**Nguyên tắc cho AI:**
1. Luôn chạy bước 🟢 `diff`/`template` **trước** rồi dán kết quả cho human xem.
2. Chỉ chạy 🟡/🔴 sau khi human trả lời rõ ràng `APPROVE`.
3. Không bao giờ tự điền/đổi giá trị secret thật. Không tự đổi DNS. Không `destroy`.
4. Mỗi lệnh 🟡/🔴 xin approve **riêng** — approve lệnh này không suy ra lệnh khác.

> Human: bỏ qua các nhãn, chạy tuần tự bình thường.

---

## 1. Chọn target & môi trường

| Biến | Giá trị | Ghi chú |
|---|---|---|
| `TARGET` | `local` / `onprem` / `cloud` | hạ tầng đích |
| `ENV` | `dev` / `staging` / `prod` | môi trường helmfile (`-e`) |

**Khác biệt theo target:**

| Hạng mục | `local` (kind) | `onprem` | `cloud` (EKS) |
|---|---|---|---|
| LoadBalancer | NodePort / port-forward | MetalLB | AWS NLB (mặc định) |
| StorageClass | `standard` (kind) | Ceph/NFS/local-path | `gp3` (EBS) |
| TLS | self-signed / bỏ qua | LE DNS-01 hoặc CA nội bộ | LE HTTP-01 (mặc định) |
| Secrets backend | SOPS | SOPS / Vault | IRSA + AWS SM (ESO) |
| Velero / Karpenter | **tắt** | Velero (MinIO), **không Karpenter** | bật đầy đủ |
| Bộ tool cài | subset nhẹ | gần đủ | đầy đủ 17 |

---

## 2. Cài tool (một lần, theo OS)

### 🟢 macOS
```bash
brew install helm helmfile sops age kubectl awscli kind
helm plugin install https://github.com/jkroepke/helm-secrets
```

### 🟢 Windows (PowerShell + winget/scoop)
```powershell
winget install Helm.Helm Mozilla.SOPS FiloSottile.age Kubernetes.kubectl Amazon.AWSCLI
scoop install helmfile kind        # hoặc: choco install helmfile kind
helm plugin install https://github.com/jkroepke/helm-secrets
```

Kiểm tra: `helm version && helmfile version && sops --version && kubectl version --client`

---

## 3. Đặt biến môi trường

### 🟢 macOS / Linux (bash/zsh)
```bash
export KUBECONFIG="$HOME/.kube/config"
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
export ENV=dev
export CHART_PATH="../charts/application"     # dùng chart local (bỏ nếu deploy từ OCI)
export IMAGE_TAG="v2.0.1"                      # tag ảnh app cần deploy
```

### 🟢 Windows (PowerShell)
```powershell
$env:KUBECONFIG      = "$HOME\.kube\config"
$env:SOPS_AGE_KEY_FILE = "$HOME\.config\sops\age\keys.txt"
$env:ENV        = "dev"
$env:CHART_PATH = "../charts/application"
$env:IMAGE_TAG  = "v2.0.1"
```

---

## 4. Target = LOCAL (test trên Mac/Windows) — hầu hết 🟢

Cluster kind ephemeral, xoá thoải mái → **AI được tự chạy toàn bộ mục này**.

```bash
# 🟢 tạo cluster kind + expose 80/443
cat <<'EOF' | kind create cluster --name htest --config -
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    extraPortMappings:
      - { containerPort: 30080, hostPort: 80,  protocol: TCP }
      - { containerPort: 30443, hostPort: 443, protocol: TCP }
EOF

cd release
helm repo update >/dev/null            # 🟢
helmfile -e dev deps                    # 🟢

# 🟢 cài SUBSET nhẹ cho laptop (bỏ opensearch/velero/karpenter/argocd)
helmfile -e dev \
  -l name=metrics-server \
  -l name=cert-manager \
  -l name=ingress-nginx \
  -l name=kube-prometheus-stack \
  template                              # 🟢 xem trước
# ↓ sync lên kind là ephemeral, coi như 🟢 (không phải cluster thật)
helmfile -e dev \
  -l name=metrics-server -l name=cert-manager \
  -l name=ingress-nginx -l name=kube-prometheus-stack \
  --set controller.service.type=NodePort \
  sync

# 🟢 app: dùng chart local, secret placeholder (vẫn ở trong release/)
CHART_PATH=../charts/application helmfile -e dev -l name=be-user template   # 🟢
CHART_PATH=../charts/application helmfile -e dev -l name=be-user sync        # 🟢 (kind)

# 🟢 dọn
kind delete cluster --name htest
```
> Local bỏ qua Phase secrets/DNS thật. Nếu cần OTLP/Loki thì thêm `-l name=loki -l name=opentelemetry-collector`.

---

## 5. Target = ONPREM / CLOUD — deploy cluster thật

### Phase A — Chuẩn bị secrets & config  🟡/🔴
```bash
# 🟡 (a) tạo namespaces với PSA labels TRƯỚC (Pod Security Admission)
kubectl apply -f release/bootstrap/namespaces.yaml

# 🟡 (b) mã hoá secret app (hiện đang plaintext) — human điền giá trị thật trước
sops -e -i release/be-payment/env.secret.yaml

# 🟡 secret infra: điền password → mã hoá → apply
sops -e -i release/kube-prometheus-stack/secret.grafana-admin.yaml
sops -e -i release/opensearch/secret.opensearch-admin.yaml
kubectl create ns observability                                              # 🟡
sops -d release/kube-prometheus-stack/secret.grafana-admin.yaml | kubectl apply -f -   # 🟡
sops -d release/opensearch/secret.opensearch-admin.yaml        | kubectl apply -f -    # 🟡
```
Điền placeholder cluster-specific (human):
- **cloud**: S3 bucket + IRSA cho Velero/Loki/Tempo, `<ACCOUNT_ID>`, Karpenter (clusterName/role/SQS/tags), email ClusterIssuer.
- **onprem**: MinIO cho Velero, StorageClass thật, CA nội bộ hoặc LE DNS-01; **bỏ Karpenter** (AWS-only).

### Phase B — Deploy INFRA (nền) trước
```bash
cd release
helmfile -e $ENV deps                   # 🟢
helmfile -e $ENV diff                   # 🟢  ← AI chạy cái này, đưa human xem
helmfile -e $ENV sync                    # 🟡 (dev/staging) · 🔴 (prod)
# onprem: bỏ karpenter → thêm cho mọi lệnh:  -l 'name!=karpenter'
```
Sau khi operator Ready — apply CR cluster-specific:
```bash
kubectl apply -f release/cert-manager/clusterissuer.yaml             # 🟡
kubectl apply -f release/kyverno/policies.yaml                        # 🟡 (4 Enforce + PSS Audit)
kubectl apply -f release/kyverno/policies-supplychain.yaml            # 🟡 (registry + cosign, Audit)
# chỉ cloud/EKS:
kubectl apply -f release/karpenter/nodepool.yaml                      # 🟡
```

**Zero-trust hardening (sau khi stack Ready & healthy):**
```bash
# 🟡 default-deny-ingress + allow (monitoring/ingress/intra) cho leaf ns
kubectl apply -f release/bootstrap/network-policies.yaml
# 🟡 (thay SOPS-apply) đồng bộ secret từ AWS SM qua External Secrets
kubectl apply -f release/external-secrets/example-secretstore.yaml
```
> ⚠️ NetworkPolicy KHÔNG áp lên ns có admission webhook (cert-manager,
> external-secrets, kyverno, ingress-nginx) để tránh chặn webhook từ API server.

### Phase C — DNS + TLS  🔴
```bash
kubectl -n ingress-nginx get svc ingress-nginx-controller    # 🟢 lấy địa chỉ LB
# 🔴 human trỏ DNS (grafana/argocd/dashboards/be-*.<domain>) về địa chỉ trên
kubectl get certificate -A                                    # 🟢 kiểm tra cert cấp xong
```

### Phase D — Deploy APPS
```bash
cd release
IMAGE_TAG=$IMAGE_TAG CHART_PATH=$CHART_PATH \
  helmfile -e $ENV diff                  # 🟢  ← AI chạy trước, đưa human xem
IMAGE_TAG=$IMAGE_TAG CHART_PATH=$CHART_PATH \
  helmfile -e $ENV sync                   # 🟡 (dev/staging) · 🔴 (prod)
# 1 service:  thêm  -l name=be-payment
```
> `cloud/prod` thường deploy qua OCI (bỏ `CHART_PATH`, chart pull từ registry theo `.gitlab-ci.yml`).

---

## 6. Verify (sau mỗi lần deploy)  🟢
```bash
kubectl top nodes                                       # metrics-server → HPA sống
kubectl -n $ENV get pods,hpa,ingress,certificate
kubectl -n $ENV rollout status deploy -l tier=backend
kubectl -n observability get pods                       # infra
```

---

## 7. Rollback / Destroy  🔴 (chỉ human, hoặc approve từng lệnh)
```bash
helm -n $ENV history be-payment                         # 🟢
helm -n $ENV rollback be-payment <REV>                  # 🔴
helmfile -e $ENV -l name=be-payment destroy             # 🔴
```

---

## 8. GitOps (tuỳ chọn, sau khi Argo CD chạy)
Sau Phase B, Argo CD đã có trong cluster. Chuyển sang pull-based:
- Bootstrap **App-of-Apps** trỏ `apps/` + `infra/` → Argo CD tự sync, không cần `helmfile sync` tay.
- Khi đó gate của AI dời sang **PR/merge** (AI mở PR 🟢, human merge 🔴).

---

## Phụ lục — Bảng gate nhanh cho AI

| Lệnh | Gate |
|---|---|
| `helmfile ... deps / template / diff / lint / list`, `helm search`, `kubectl get/top/describe/logs` | 🟢 AUTO |
| `kind create/delete`, mọi thứ trên cluster `local` | 🟢 AUTO |
| `helmfile -e dev/staging sync`, `kubectl apply`, `kubectl create ns`, `sops -e/-d` | 🟡 APPROVE |
| `-e prod` bất kỳ (`sync`/`apply`), `rollback`, `destroy`, `kubectl delete`, đổi DNS, điền secret thật | 🔴 human-only |
