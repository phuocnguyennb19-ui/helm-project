# Helm Project — Tài liệu hướng dẫn

## Mục lục

- [Cấu trúc thư mục](#cấu-trúc-thư-mục)
- [Cách hoạt động](#cách-hoạt-động)
- [Thêm service mới](#thêm-service-mới)
- [Cách sử dụng](#cách-sử-dụng)
- [Nguyên tắc quản lý](#nguyên-tắc-quản-lý)
- [Lưu ý quan trọng](#lưu-ý-quan-trọng)

---

## Cấu trúc thư mục

```
k8s/
├── Template Chart/                    ← Helm chart dùng CHUNG cho mọi app
│   ├── Chart.yaml
│   ├── values.yaml                    ← Default values (fallback cuối cùng)
│   └── templates/
│       ├── _helpers.tpl
│       ├── deployment.yaml
│       ├── service.yaml
│       ├── ingress.yaml
│       ├── configmap.yaml
│       ├── secret.yaml
│       ├── hpa.yaml
│       ├── pdb.yaml
│       ├── networkpolicy.yaml
│       └── serviceaccount.yaml
│
└── helmfile/
    ├── helmfile.yaml                  ← Entry point — khai báo tất cả releases
    │
    ├── common/
    │   └── common.yaml                ← Default values chung cho mọi app/env
    │
    ├── apps/                          ← Mỗi app có 1 thư mục riêng
    │   ├── nginx/
    │   │   ├── values.yaml            ← Config base (không đổi theo env)
    │   │   ├── dev.yaml               ← Override cho dev
    │   │   ├── staging.yaml           ← Override cho staging
    │   │   └── prod.yaml              ← Override cho prod
    │   ├── frontend/
    │   ├── backend/
    │   └── database/
    │
    └── envs/                          ← Biến môi trường (namespace, domain...)
        ├── dev/env.yaml
        ├── staging/env.yaml
        └── prod/env.yaml
```

---

## Cách hoạt động

### Thứ tự merge values (thấp → cao ưu tiên)

```
Template Chart/values.yaml     (1) fallback — thấp nhất
         ↓
common/common.yaml             (2) default chung mọi app
         ↓
apps/<app>/values.yaml         (3) config base riêng từng app
         ↓
apps/<app>/<env>.yaml          (4) override theo môi trường — cao nhất
```

Key khai báo ở file **sau** sẽ override file **trước**.
Key không khai báo sẽ giữ nguyên giá trị từ file trước.

### Ví dụ merge

`common/common.yaml`:
```yaml
deployment:
  replicaCount: 1
  container:
    resources:
      requests:
        cpu: "50m"
```

`apps/backend/values.yaml`:
```yaml
deployment:
  container:
    image:
      repository: "my-registry/backend"
      tag: "latest"
```

`apps/backend/prod.yaml`:
```yaml
deployment:
  replicaCount: 3        # ← override
  container:
    image:
      tag: "1.2.0"       # ← override
```

Kết quả cuối:
```yaml
deployment:
  replicaCount: 3                      # từ prod.yaml
  container:
    image:
      repository: "my-registry/backend"  # từ values.yaml
      tag: "1.2.0"                        # từ prod.yaml
    resources:
      requests:
        cpu: "50m"                       # từ common.yaml (giữ nguyên)
```

---

## Thêm service mới

> Ví dụ thêm service tên `payment-service`

### Bước 1 — Tạo thư mục config

```bash
mkdir -p helmfile/apps/payment-service
```

### Bước 2 — Tạo `values.yaml` (config base)

Chứa những thứ **không thay đổi** theo môi trường: image repository, port, probe path, tier label.

```yaml
# helmfile/apps/payment-service/values.yaml

deployment:
  enabled: true
  replicaCount: 1
  container:
    image:
      repository: "your-registry/payment-service"
      tag: "latest"
      pullPolicy: IfNotPresent
    ports:
      - name: http
        containerPort: 8080
        protocol: TCP
    livenessProbe:
      httpGet:
        path: /health
        port: http
      initialDelaySeconds: 15
      periodSeconds: 20
      failureThreshold: 3
    readinessProbe:
      httpGet:
        path: /ready
        port: http
      initialDelaySeconds: 10
      periodSeconds: 10
      failureThreshold: 3

service:
  enabled: true
  type: ClusterIP
  ports:
    - name: http
      port: 80
      targetPort: 8080
      protocol: TCP

ingress:
  enabled: false
```

### Bước 3 — Tạo `dev.yaml`

Chứa config đặc thù cho môi trường **dev**: replica thấp, log debug, secret có thể plaintext.

```yaml
# helmfile/apps/payment-service/dev.yaml

deployment:
  replicaCount: 1
  container:
    image:
      tag: "dev"
    env:
      - name: LOG_LEVEL
        value: "debug"
      - name: DB_HOST
        value: "database.dev.svc.cluster.local"

configmap:
  enabled: true
  data:
    ENV: "development"
    LOG_LEVEL: "debug"

secret:
  enabled: true
  stringData:
    DB_PASSWORD: "dev_password"
    API_KEY: "dev_api_key"
```

### Bước 4 — Tạo `staging.yaml`

```yaml
# helmfile/apps/payment-service/staging.yaml

deployment:
  replicaCount: 2
  container:
    image:
      tag: "staging"
    env:
      - name: LOG_LEVEL
        value: "info"

configmap:
  enabled: true
  data:
    ENV: "staging"
    LOG_LEVEL: "info"

secret:
  enabled: true
  stringData:
    DB_PASSWORD: "staging_password"   # nên dùng sealed-secrets
    API_KEY: "staging_api_key"
```

### Bước 5 — Tạo `prod.yaml`

Chứa config production: replica cao, HPA, PDB, pin image tag, không dùng secret plaintext.

```yaml
# helmfile/apps/payment-service/prod.yaml

deployment:
  replicaCount: 3
  container:
    image:
      tag: "1.0.0"                    # ← luôn pin tag cụ thể ở prod
    resources:
      requests:
        cpu: "200m"
        memory: "256Mi"
      limits:
        cpu: "1000m"
        memory: "1Gi"

hpa:
  enabled: true
  minReplicas: 3
  maxReplicas: 10
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70

pdb:
  enabled: true
  minAvailable: 2

configmap:
  enabled: true
  data:
    ENV: "production"
    LOG_LEVEL: "warn"

secret:
  enabled: true
  stringData:
    DB_PASSWORD: "REPLACE_WITH_SEALED_SECRET"   # ← dùng sealed-secrets
    API_KEY: "REPLACE_WITH_SEALED_SECRET"
```

### Bước 6 — Đăng ký vào `helmfile.yaml`

Mở file `helmfile/helmfile.yaml` và thêm release mới:

```yaml
releases:
  # ... các release hiện có ...

  # ── PAYMENT SERVICE ──────────────────────────────────────
  - name: payment-service
    namespace: {{ .Values.namespace }}
    chart: ../Template Chart
    labels:
      app: payment-service
      tier: api
    values:
      - common/common.yaml
      - apps/payment-service/values.yaml
      - apps/payment-service/{{ .Environment.Name }}.yaml
    installed: true
```

### Bước 7 — Test trước khi deploy

```bash
# Render template xem output có đúng không
helmfile -e dev -l app=fe_page_0001 template

helm template fe-page-0001 "./Template Chart" \
  -f helmfile/common/common.yaml \
  -f helmfile/apps/fe_page_0001/values.yaml \
  -f helmfile/apps/fe_page_0001/dev.yaml \
  --debug

# Xem diff so với cluster
helmfile -e dev -l app=payment-service diff

# Deploy lên dev
helmfile -e dev -l app=fe_page_0001 sync
```

### Checklist hoàn chỉnh

```
✅ Bước 1 — mkdir -p helmfile/apps/<tên-app>
✅ Bước 2 — Tạo values.yaml  (image repo, port, probe — không đổi theo env)
✅ Bước 3 — Tạo dev.yaml     (replica=1, tag=dev, log=debug)
✅ Bước 4 — Tạo staging.yaml (replica=2, tag=staging)
✅ Bước 5 — Tạo prod.yaml    (replica≥3, HPA, PDB, pin tag, sealed-secrets)
✅ Bước 6 — Thêm release vào helmfile.yaml
✅ Bước 7 — helmfile -e dev -l app=<tên-app> template  (test render)
✅ Bước 8 — helmfile -e dev -l app=<tên-app> sync      (deploy)
```

---

## Cách sử dụng

```bash
# Deploy tất cả app lên dev
helmfile -e dev sync

# Deploy tất cả app lên prod
helmfile -e prod sync

# Chỉ deploy 1 app cụ thể
helmfile -e staging -l app=payment-service sync

# Deploy theo tier (nhóm app)
helmfile -e prod -l tier=api sync
helmfile -e prod -l tier=web sync

# Render template xem trước (không apply)
helmfile -e dev template
helmfile -e dev -l app=payment-service template

# Xem diff so với cluster hiện tại
helmfile -e prod diff

# Xóa release khỏi cluster
helmfile -e dev -l app=payment-service destroy
```

---

## Nguyên tắc quản lý

| File | Chứa gì |
|------|---------|
| `Template Chart/values.yaml` | Default fallback — hiếm khi sửa |
| `common/common.yaml` | Feature flags mặc định (`enabled: false`), resource defaults chung |
| `apps/<app>/values.yaml` | Image repo, port, probe path — không thay đổi theo env |
| `apps/<app>/dev.yaml` | `replicaCount=1`, `tag=dev`, `log=debug`, secret plaintext OK |
| `apps/<app>/staging.yaml` | `replicaCount=2`, `tag=staging`, TLS staging cert |
| `apps/<app>/prod.yaml` | `replicaCount≥3`, HPA, PDB, pin tag cụ thể, sealed-secrets |
| `envs/<env>/env.yaml` | `namespace`, `domain` — inject vào `helmfile.yaml` template |

---

## Lưu ý quan trọng

- **Không commit secret plaintext** lên git ở staging/prod → dùng [Sealed Secrets](https://github.com/bitnami-labs/sealed-secrets) hoặc [External Secrets Operator](https://external-secrets.io/)
- **Luôn pin image tag** ở prod, không dùng `latest`
- **Database prod** nên dùng managed service (RDS, CloudSQL) thay vì tự host bằng Deployment
- Chạy `helmfile -e prod diff` trước khi `sync` để review thay đổi
- Tên file `dev.yaml / staging.yaml / prod.yaml` phải khớp với tên environment trong `helmfile.yaml`