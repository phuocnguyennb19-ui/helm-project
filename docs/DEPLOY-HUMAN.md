# DEPLOY — Hướng dẫn cho Human (walkthrough)

Guide tuần tự để một người tự deploy toàn bộ stack (apps + 17 infra tools) lên cluster.
Đây là bản dành cho **người** — có checklist, kiểm chứng, và xử lý sự cố.

> Cần bảng lệnh gọn + chính sách cho AI? Xem [DEPLOY.md](DEPLOY.md).
> Chi tiết từng tool infra? Xem [release/README.md](release/README.md).

---

## 0. Bức tranh tổng thể

Bạn sẽ deploy theo thứ tự (không được đảo):

```
  ┌─ 1. Chuẩn bị (tool, cluster access, SOPS key, cloud prereqs)
  ├─ 2. Namespaces + PSA labels        (bootstrap)
  ├─ 3. Secrets                        (SOPS hoặc External Secrets)
  ├─ 4. INFRA (17 tools)               cd release && helmfile sync
  ├─ 5. Standalone CRs                 (ClusterIssuer, policies, nodepool...)
  ├─ 6. DNS + TLS                      (trỏ domain → ingress LB)
  ├─ 7. NetworkPolicy zero-trust
  └─ 8. APPS (be-*)                    cd release && helmfile sync
```

**Vì sao thứ tự này:** apps cần ingress-nginx (traffic), metrics-server (HPA),
opentelemetry-collector (telemetry) — tất cả nằm ở infra → **infra trước, apps sau**.

---

## 1. Chuẩn bị (một lần)

### 1.1 Cài tool

**macOS**
```bash
brew install helm helmfile sops age kubectl awscli
helm plugin install https://github.com/jkroepke/helm-secrets
```
**Windows (PowerShell)**
```powershell
winget install Helm.Helm Mozilla.SOPS FiloSottile.age Kubernetes.kubectl Amazon.AWSCLI
scoop install helmfile
helm plugin install https://github.com/jkroepke/helm-secrets
```

### 1.2 Kết nối cluster
```bash
# EKS
aws eks update-kubeconfig --name <cluster> --region ap-southeast-1
kubectl get nodes            # phải thấy node Ready
```

### 1.3 SOPS key (để giải mã secret)
```bash
export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt   # macOS/Linux
# Windows: $env:SOPS_AGE_KEY_FILE="$HOME\.config\sops\age\keys.txt"
```

### ✅ Checklist chuẩn bị
- [ ] `helm/helmfile/sops/kubectl` chạy được (`--version`)
- [ ] `kubectl get nodes` thấy cluster đúng
- [ ] Có SOPS age private key
- [ ] (cloud) Đã tạo: S3 bucket (velero/loki/tempo), IRSA roles, DNS zone
- [ ] Biết domain sẽ dùng (grafana/argocd/dashboards/be-*.<domain>)

---

## 2. Namespaces + Pod Security Admission

```bash
kubectl apply -f release/bootstrap/namespaces.yaml
kubectl get ns --show-labels | grep pod-security      # kiểm PSA labels
```

---

## 3. Secrets

Chọn **1 trong 2** cách:

### Cách A — SOPS (đơn giản, hợp dev/staging)
```bash
# App secret (hiện đang plaintext — điền giá trị thật rồi mã hoá)
sops -e -i release/be-payment/env.secret.yaml

# Infra secret: điền password → mã hoá → apply
sops -e -i release/kube-prometheus-stack/secret.grafana-admin.yaml
sops -e -i release/opensearch/secret.opensearch-admin.yaml
sops -d release/kube-prometheus-stack/secret.grafana-admin.yaml | kubectl apply -f -
sops -d release/opensearch/secret.opensearch-admin.yaml        | kubectl apply -f -
```

### Cách B — External Secrets (chuẩn prod, từ AWS SM/Vault)
```bash
# 1) đưa secret lên AWS Secrets Manager:
#    observability/grafana-admin    = {"admin-user":"admin","admin-password":"..."}
#    observability/opensearch-admin = {"username":"admin","password":"..."}
# 2) sau khi ESO chạy (bước 4), apply:
kubectl apply -f release/external-secrets/example-secretstore.yaml
```

### ✅ Checklist secrets
- [ ] `release/be-payment/env.secret.yaml` đã **encrypt** (mở ra thấy `ENC[...]`)
- [ ] Secret `grafana-admin`, `opensearch-admin` tồn tại trong ns `observability`
      (`kubectl -n observability get secret`)

---

## 4. Deploy INFRA (17 tools)

```bash
cd release
helmfile -e $ENV deps         # kéo 13 chart repos
helmfile -e $ENV diff         # xem trước những gì sẽ đổi (nên đọc kỹ)
helmfile -e $ENV sync         # cài theo đúng thứ tự (CRDs → foundation → obs → delivery → governance)
cd ..
```
> Lần đầu ~5–15 phút (kube-prometheus-stack + CRDs nặng nhất, cài đầu tiên).
> **On-prem** (không AWS): bỏ Karpenter → thêm `-l 'name!=karpenter'` vào lệnh.

### ✅ Kiểm chứng infra
```bash
kubectl top nodes                                # metrics-server OK → HPA chạy được
kubectl get pods -A | grep -vE 'Running|Completed'   # phải rỗng (không pod lỗi)
kubectl -n ingress-nginx get svc                 # lấy EXTERNAL-IP của LoadBalancer
```

---

## 5. Standalone CRs (sau khi operator Ready)

```bash
# TLS issuers (sửa email thật trong file trước)
kubectl apply -f release/cert-manager/clusterissuer.yaml
# Policy engine
kubectl apply -f release/kyverno/policies.yaml
kubectl apply -f release/kyverno/policies-supplychain.yaml
# Chỉ cloud/EKS (sửa clusterName/role/tag trước)
kubectl apply -f release/karpenter/nodepool.yaml
```

---

## 6. DNS + TLS

1. Lấy địa chỉ LoadBalancer: `kubectl -n ingress-nginx get svc ingress-nginx-controller`
2. Trỏ DNS (A/CNAME) về địa chỉ đó cho: `grafana.<domain>`, `argocd.<domain>`,
   `dashboards.<domain>`, `be-payment.<env>.viettq.com`, ...
3. DNS resolve xong, cert-manager tự cấp cert:
```bash
kubectl get certificate -A         # đợi READY=True
```

---

## 7. NetworkPolicy zero-trust (sau khi mọi thứ healthy)

```bash
kubectl apply -f release/bootstrap/network-policies.yaml
```

---

## 8. Deploy APPS

```bash
cd release
export IMAGE_TAG=v2.0.1                       # tag ảnh cần deploy
export CHART_PATH=../charts/application        # dùng chart local; bỏ dòng này nếu pull OCI

helmfile -e $ENV diff                          # xem trước
helmfile -e $ENV sync                           # deploy cả 4 service
# hoặc 1 service:  helmfile -e $ENV -l name=be-payment sync
cd ..
```

### ✅ Kiểm chứng apps
```bash
kubectl -n $ENV get pods,hpa,ingress,certificate
kubectl -n $ENV rollout status deploy -l tier=backend
curl -I https://be-payment.$ENV.viettq.com/healthz
```

---

## 9. Xử lý sự cố thường gặp

| Triệu chứng | Nguyên nhân | Cách xử lý |
|---|---|---|
| `sops: metadata not found` khi sync apps | `env.secret.yaml` chưa encrypt | `sops -e -i release/<svc>/env.secret.yaml` |
| Pod `CreateContainerConfigError` (grafana/opensearch) | thiếu secret `grafana-admin`/`opensearch-admin` | tạo secret ở **bước 3** rồi `rollout restart` |
| HPA `unknown/<target>` | thiếu metrics-server | kiểm `kubectl top nodes`; EKS self-signed → bật `--kubelet-insecure-tls` trong values |
| Ingress không có ADDRESS | LoadBalancer chưa cấp / sai class | kiểm `svc ingress-nginx`; class app phải khớp `nginx-<env>` |
| Certificate mãi `READY=False` | DNS chưa trỏ / sai issuer | resolve DNS trước; xem `kubectl describe certificate` |
| Pod bị Kyverno chặn (`blocked due to policy`) | vi phạm policy Enforce (no-latest / require-limits...) | sửa manifest cho đúng, hoặc tạm hạ policy về Audit |
| Webhook timeout khi apply | NetworkPolicy chặn webhook | **không** áp default-deny lên ns cert-manager/kyverno/ESO/ingress (đã loại sẵn) |
| `helmfile sync` treo ở 1 release | `wait: true` đợi pod Ready | `kubectl -n <ns> get pods` xem pod nào pending → fix nguyên nhân (PVC/quota/image) |

---

## 10. Vận hành Day-2

**Upgrade 1 tool infra**
```bash
# sửa version của <tool> trong release/helmfile.yaml.gotmpl (khối releases)
cd release && helmfile -e $ENV -l name=<tool> diff && helmfile -e $ENV -l name=<tool> apply
```

**Deploy version app mới**
```bash
cd release && IMAGE_TAG=<new> helmfile -e $ENV -l name=be-payment apply
```

**Rollback**
```bash
helm -n $ENV history be-payment
helm -n $ENV rollback be-payment <REV>
```

**Thêm service mới** (vd be-order)
```bash
mkdir release/be-order
# tạo values.yaml.gotmpl (+ env.yaml, env.secret.yaml nếu cần) — xem release/be-payment làm mẫu
# rồi thêm 1 khối release cho be-order vào release/helmfile.yaml.gotmpl
helmfile -e $ENV -l name=be-order sync     # helmfile tự phát hiện folder mới
```

**Xoay secret**
```bash
sops release/be-payment/env.secret.yaml       # sửa → tự lưu mã hoá
helmfile -e $ENV -l name=be-payment apply  # Reloader tự rollout khi Secret đổi
```

---

## 11. Cheat sheet

```bash
# Xem tất cả release + version
cd release && helmfile -e $ENV list
cd release  && helmfile -e $ENV list

# Render manifest để debug (không đụng cluster)
helmfile -e $ENV -l name=<tool> template

# Trạng thái tổng
kubectl get pods -A | grep -vE 'Running|Completed'
kubectl get certificate,ingress -A
kubectl top nodes && kubectl top pods -A --sort-by=memory | head
```

---

## Môi trường khác nhau

| | dev | staging | prod |
|---|---|---|---|
| Scale | 1 replica, ephemeral | 2 replica + persistence | HA + HPA + PDB + redis-HA |
| TLS | LE staging / self-signed | LE staging | **LE prod**, verify full |
| Secrets | SOPS | SOPS / ESO | **ESO (AWS SM/Vault)** |
| Policy | Audit | Audit | **Enforce** (sau khi report sạch) |
| Ingress class | `nginx-dev` | `nginx-staging` | `nginx-prod` |
