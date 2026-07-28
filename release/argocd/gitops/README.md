# GitOps với Argo CD — App-of-Apps (app-tier)

Mô hình **tối ưu** cho repo này: **ranh giới rõ ràng giữa 2 công cụ**, không để
cả hai cùng quản một release (tránh tranh chấp ownership với Helm release secret).

| Tầng | Công cụ | Lý do |
|---|---|---|
| **Hạ tầng** (`release/*`: observability, security, data stores, ingress…) | **helmfile** | Cài 1 lần / hiếm đổi, cross-namespace `needs`, dùng gotmpl + SOPS mà Argo CD core không render được. |
| **App-tier** (`charts/application`: be-payment, be-user…) | **Argo CD** | Deploy thường xuyên, cần rollback/auto-sync/drift-detection — đúng thế mạnh CD của Argo. |

> Vì sao KHÔNG để Argo CD quản luôn hạ tầng: values của hạ tầng là
> `*.yaml.gotmpl` + SOPS — Argo CD chỉ hiểu Helm/Kustomize/YAML thuần, **không
> chạy `helmfile` hay `.gotmpl`**. Muốn Argo quản cả hạ tầng thì cần **helmfile
> CMP** (xem cuối file) — nhiều rủi ro/việc hơn, không khuyến nghị cho bước đầu.

## Cấu trúc

```
release/argocd/gitops/
├── root-app.yaml                       # App-of-Apps ROOT — apply 1 lần
├── bootstrap/                          # root-app sync thư mục này
│   ├── appproject-platform.yaml        # AppProject "platform" (hàng rào an toàn)
│   └── applicationset-apps.yaml        # sinh 1 Application / thư mục apps/*
└── apps/                               # mỗi app = 1 thư mục values plain
    ├── be-payment/values.yaml
    └── be-user/values.yaml
```

**Thêm app mới** = tạo `apps/<tên>/values.yaml` rồi commit. ApplicationSet tự
sinh Application tương ứng. Không phải sửa bootstrap.

## Cách hoạt động

```
git push ──► Argo CD
              │  root-app (App-of-Apps) sync bootstrap/
              │     ├─ AppProject "platform"  (giới hạn repo/ns/resource)
              │     └─ ApplicationSet         (git directory generator: apps/*)
              │            └─ sinh Application: be-payment, be-user, …
              └─ mỗi Application = MULTI-SOURCE (cùng 1 repo git):
                   (1) chart charts/application       (path)
                   (2) apps/<app>/values.yaml         (ref: values)
```

- **Values plain** (không gotmpl) → Argo render native, không cần CMP.
- **Secret app KHÔNG nằm trong values** — dùng ESO / SealedSecrets tạo Secret
  trong ns đích, app nạp qua `extraEnvFrom` (xem `be-payment/values.yaml`).

## Bootstrap (chạy 1 lần)

```bash
# 0. Sửa placeholder CÒN LẠI trong apps/*/values.yaml: image repo, host.
#    (repoURL git đã điền: github.com/phuocnguyennb19-ui/helm-project @ master-v1)

# 1. (CHỈ khi repo private) đăng ký repo cho Argo CD:
argocd repo add https://github.com/phuocnguyennb19-ui/helm-project.git \
  --username <user> --password <token>
#    Repo public → bỏ qua. Chart charts/application đọc THẲNG từ repo (không OCI).

# 2. Apply ROOT (self-managing từ đây):
kubectl apply -f release/argocd/gitops/root-app.yaml

# 3. Kiểm tra:
argocd app list
argocd app get platform-bootstrap
argocd cluster get https://kubernetes.default.svc     # → status Successful (đã có app)
```

## ⚠ Bàn giao ownership: gỡ app-tier khỏi helmfile

Khi Argo CD đã quản app-tier, **phải bỏ chúng khỏi helmfile** để hai bên không
đè nhau. Trong [../../helmfile.yaml.gotmpl](../../helmfile.yaml.gotmpl) khối
`$apps` (be-payment, be-user, be-notification…): xoá hoặc để `installed: false`.
Hạ tầng (`release/*` còn lại) vẫn do helmfile quản như cũ.

> Nếu một release đã cài bằng helmfile trước đó, lần sync đầu Argo sẽ **adopt**
> (gắn label `app.kubernetes.io/instance`) chứ không tạo lại — miễn manifest
> khớp. Có thể còn Helm release Secret cũ (vô hại) → dọn sau bằng
> `helm uninstall --no-hooks` hoặc xoá secret `sh.helm.release.*` thủ công.

## Multi-environment

Bản này nhắm **in-cluster / ns `dev`**. Lên nhiều env, chọn 1 trong 2:

1. **Nhiều cluster** (khuyến nghị prod): thêm cluster staging/prod vào Argo
   (`argocd cluster add`), đổi generator sang **matrix** (git dirs × cluster
   list), set `destination.server`/`namespace` theo từng cluster.
2. **1 cluster nhiều ns**: dùng generator **list** cho env, ns = `{{.env}}`,
   `className: nginx-{{.env}}`, và tách `apps/<env>/<app>/values.yaml`.

## (Tuỳ chọn) Muốn Argo CD quản LUÔN hạ tầng → helmfile CMP

Cắm **Config Management Plugin** chạy `helmfile template` trong argocd
repo-server (sidecar), mount age key (SOPS) qua Secret. Khi đó Argo render đúng
bộ `release/` gotmpl hiện có, **không rewrite**. Đánh đổi:

- Rủi ro bảo mật: age key nằm trong repo-server.
- Mất `needs` ordering của helmfile → phải dùng **argocd sync-waves**
  (annotation `argocd.argoproj.io/sync-wave`) thay thế.
- Phải NGỪNG `helmfile sync` từ CLI cho các release đó (Argo thành nơi apply duy nhất).

→ Chỉ làm khi thực sự cần Argo là source-of-truth cho cả hạ tầng. Mặc định:
**helmfile giữ hạ tầng, Argo giữ app.**
