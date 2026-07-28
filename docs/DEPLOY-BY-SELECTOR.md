# DEPLOY-BY-SELECTOR — Deploy từng tool qua selector

Deploy **một** release bằng `-l name=<x>`. Mọi lệnh chạy trong `release/`.

```bash
cd release
export ENV=dev                                  # dev | staging | prod
export CHART_PATH=../charts/application           # cần cho app (bỏ nếu pull OCI)
helmfile -e $ENV deps                             # chạy 1 lần (kéo chart repos)
```

> **Quy tắc `needs`:** `-l name=X sync` chỉ cài X — các release trong cột *Needs*
> **phải deploy trước**. Muốn kéo luôn dependency: thêm `--include-needs`.
> Luôn `diff` trước `sync`: `helmfile -e $ENV -l name=X diff`.

---

## Thứ tự deploy từ đầu (from scratch)

```bash
# 1) FOUNDATION — kube-prometheus-stack TRƯỚC TIÊN (tạo CRDs + ns observability)
helmfile -e $ENV -l name=kube-prometheus-stack sync
helmfile -e $ENV -l name=metrics-server        sync
helmfile -e $ENV -l name=cert-manager          sync
helmfile -e $ENV -l name=ingress-nginx         sync
helmfile -e $ENV -l name=external-secrets      sync

# 2) OBSERVABILITY
helmfile -e $ENV -l name=loki                    sync
helmfile -e $ENV -l name=tempo                   sync
helmfile -e $ENV -l name=opentelemetry-collector sync
helmfile -e $ENV -l name=alloy                   sync
helmfile -e $ENV -l name=opensearch              sync
helmfile -e $ENV -l name=opensearch-dashboards   sync

# 3) DELIVERY / OPS
helmfile -e $ENV -l name=argocd    sync
helmfile -e $ENV -l name=velero    sync
helmfile -e $ENV -l name=reloader  sync

# 4) GOVERNANCE / SECURITY
helmfile -e $ENV -l name=kyverno         sync
helmfile -e $ENV -l name=trivy-operator  sync
helmfile -e $ENV -l name=karpenter       sync          # chỉ EKS

# 5) APPS  (cần CHART_PATH hoặc OCI)
helmfile -e $ENV -l name=be-payment      sync
helmfile -e $ENV -l name=be-user         sync
helmfile -e $ENV -l name=be-notification sync
helmfile -e $ENV -l name=kong-ingress    sync
```

---

## Bảng tra: mỗi tool → selector + needs

| # | Tool | Lệnh (thêm `diff`/`sync`) | Needs (phải có trước) |
|---|---|---|---|
| 1 | kube-prometheus-stack | `-l name=kube-prometheus-stack` | — (deploy đầu tiên) |
| 2 | metrics-server | `-l name=metrics-server` | kube-prometheus-stack |
| 3 | cert-manager | `-l name=cert-manager` | kube-prometheus-stack |
| 4 | ingress-nginx | `-l name=ingress-nginx` | kube-prometheus-stack |
| 5 | external-secrets | `-l name=external-secrets` | kube-prometheus-stack |
| 6 | loki | `-l name=loki` | kube-prometheus-stack |
| 7 | tempo | `-l name=tempo` | kube-prometheus-stack |
| 8 | opentelemetry-collector | `-l name=opentelemetry-collector` | kps, tempo, loki |
| 9 | alloy | `-l name=alloy` | kps, loki |
| 10 | opensearch | `-l name=opensearch` | kube-prometheus-stack |
| 11 | opensearch-dashboards | `-l name=opensearch-dashboards` | opensearch |
| 12 | argocd | `-l name=argocd` | kube-prometheus-stack |
| 13 | velero | `-l name=velero` | kube-prometheus-stack |
| 14 | reloader | `-l name=reloader` | kube-prometheus-stack |
| 15 | kyverno | `-l name=kyverno` | kube-prometheus-stack |
| 16 | trivy-operator | `-l name=trivy-operator` | kube-prometheus-stack |
| 17 | karpenter | `-l name=karpenter` | kube-prometheus-stack |
| 18 | be-payment | `-l name=be-payment` | ingress-nginx, metrics-server |
| 19 | be-user | `-l name=be-user` | ingress-nginx, metrics-server |
| 20 | be-notification | `-l name=be-notification` | ingress-nginx, metrics-server |
| 21 | kong-ingress | `-l name=kong-ingress` | ingress-nginx |

Deploy 1 tool **kèm dependency** (tự kéo needs):
```bash
helmfile -e $ENV -l name=opentelemetry-collector sync --include-needs
```

---

## Deploy theo nhóm (selector gộp)

```bash
# Theo tier
helmfile -e $ENV -l tier=infra sync        # 18 (17 tools + kong-ingress)
helmfile -e $ENV -l tier=backend sync      # 3 app (be-payment/user/notification)

# Theo component
helmfile -e $ENV -l component=metrics sync     # kube-prometheus-stack
helmfile -e $ENV -l component=logs sync        # loki + alloy
helmfile -e $ENV -l component=traces sync      # tempo + opentelemetry-collector
helmfile -e $ENV -l component=search sync      # opensearch + dashboards
helmfile -e $ENV -l component=tls sync         # cert-manager
helmfile -e $ENV -l component=ingress sync     # ingress-nginx
helmfile -e $ENV -l component=secrets sync     # external-secrets
helmfile -e $ENV -l component=delivery sync    # argocd
helmfile -e $ENV -l component=backup sync      # velero
helmfile -e $ENV -l component=policy sync      # kyverno
helmfile -e $ENV -l component=security sync    # trivy-operator
helmfile -e $ENV -l component=autoscaling sync # karpenter
helmfile -e $ENV -l component=platform sync    # metrics-server + reloader

# Nhiều selector = OR
helmfile -e $ENV -l name=loki -l name=tempo sync

# Loại trừ (on-prem: bỏ karpenter)
helmfile -e $ENV -l 'name!=karpenter' sync
```

## Thao tác khác trên 1 tool

```bash
helmfile -e $ENV -l name=<x> diff             # xem trước
helmfile -e $ENV -l name=<x> template          # render manifest (không đụng cluster)
helmfile -e $ENV -l name=<x> apply             # sync chỉ khi có thay đổi
helmfile -e $ENV -l name=<x> destroy           # gỡ
helmfile -e $ENV -l name=<x> status            # trạng thái
```
