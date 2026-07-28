# DEPLOY-CMD — Lệnh deploy manual (copy-paste)

Chuỗi lệnh tuần tự để tự deploy stack `release/`. Chạy lần lượt từ trên xuống.
(Giải thích chi tiết: [DEPLOY-HUMAN.md](DEPLOY-HUMAN.md) · gate cho AI: [DEPLOY.md](DEPLOY.md))

---

## 0. Biến

```bash
export ENV=dev                                 # dev | staging | prod
export KUBECONFIG=$HOME/.kube/config
export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt
export CHART_PATH=../charts/application         # app chart local; BỎ dòng này nếu pull OCI
export IMAGE_TAG=v2.0.1                          # tag ảnh app
```

## 1. Kiểm tra tiền đề

```bash
helm version && helmfile version && sops --version && kubectl version --client
kubectl get nodes
```

## 2. Namespaces + Pod Security Admission

```bash
kubectl apply -f release/bootstrap/namespaces.yaml
```

## 3. Secrets (mã hoá rồi apply)

```bash
# App (điền giá trị thật trước khi mã hoá)
sops -e -i release/be-payment/env.secret.yaml

# Infra (điền password → mã hoá → apply vào ns observability)
sops -e -i release/kube-prometheus-stack/secret.grafana-admin.yaml
sops -e -i release/opensearch/secret.opensearch-admin.yaml
sops -d release/kube-prometheus-stack/secret.grafana-admin.yaml | kubectl apply -f -
sops -d release/opensearch/secret.opensearch-admin.yaml        | kubectl apply -f -
```

## 4. Deploy toàn bộ (21 release, đúng thứ tự needs)

```bash
cd release
helmfile -e $ENV deps
helmfile -e $ENV diff        # xem trước
helmfile -e $ENV sync        # deploy tất cả (infra + apps)
cd ..
```

**On-prem (không AWS):** thêm `-l 'name!=karpenter'` vào `diff`/`sync`.

## 5. Standalone CRs (sau khi operator Ready)

```bash
kubectl apply -f release/cert-manager/clusterissuer.yaml
kubectl apply -f release/kyverno/policies.yaml
kubectl apply -f release/kyverno/policies-supplychain.yaml
kubectl apply -f release/karpenter/nodepool.yaml            # chỉ EKS
```

## 6. DNS + TLS

```bash
kubectl -n ingress-nginx get svc ingress-nginx-controller  # lấy EXTERNAL-IP
# → trỏ DNS grafana/argocd/dashboards/be-*.<domain> về IP này
kubectl get certificate -A                                  # đợi READY=True
```

## 7. Zero-trust + ESO (sau khi stack healthy)

```bash
kubectl apply -f release/bootstrap/network-policies.yaml
kubectl apply -f release/external-secrets/example-secretstore.yaml   # nếu dùng ESO
```

## 8. Kiểm chứng

```bash
kubectl top nodes
kubectl get pods -A | grep -vE 'Running|Completed'          # phải rỗng
kubectl -n $ENV get pods,hpa,ingress,certificate
kubectl -n $ENV rollout status deploy -l tier=backend
```

---

## Lệnh chọn lọc

```bash
cd release
helmfile -e $ENV -l name=loki sync           # 1 tool
helmfile -e $ENV -l name=be-payment sync     # 1 app
helmfile -e $ENV -l tier=infra sync          # chỉ tools (18)
helmfile -e $ENV -l tier=backend sync        # chỉ app (3)
helmfile -e $ENV -l component=logs sync      # loki + alloy
helmfile -e $ENV template                     # render (không đụng cluster)
helmfile -e $ENV list                         # liệt kê + label
```

## Day-2

```bash
# Upgrade 1 tool: sửa version trong release/helmfile.yaml.gotmpl rồi:
helmfile -e $ENV -l name=<tool> diff && helmfile -e $ENV -l name=<tool> apply

# Deploy version app mới:
IMAGE_TAG=<new> helmfile -e $ENV -l name=be-payment apply

# Rollback:
helm -n $ENV history be-payment
helm -n $ENV rollback be-payment <REV>

# Destroy 1 service:
helmfile -e $ENV -l name=<name> destroy
```

## Local test (kind — ephemeral)

```bash
kind create cluster --name htest
cd release && helm repo update && helmfile -e dev deps
# subset nhẹ cho laptop:
CHART_PATH=../charts/application helmfile -e dev \
  -l name=metrics-server -l name=cert-manager -l name=ingress-nginx \
  -l name=kube-prometheus-stack sync
CHART_PATH=../charts/application helmfile -e dev -l name=be-user sync
kind delete cluster --name htest
```
