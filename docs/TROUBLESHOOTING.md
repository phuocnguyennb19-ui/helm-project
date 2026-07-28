# Kubernetes Troubleshooting Log

Ghi lại các lỗi K8s đã gặp & cách fix. Mỗi entry theo format:

```
### <tiêu đề ngắn>
- Scope:      cluster | node | pod | tool:<tên>
- Issue:      triệu chứng quan sát được
- Root cause: nguyên nhân gốc (đã xác minh bằng bằng chứng, không đoán)
- Solution:   cách sửa (kèm lệnh)
```

> Quy tắc: **Scope** chọn theo tầng nơi nguyên nhân GỐC nằm, không phải nơi
> triệu chứng hiện ra. VD: pod `ImagePullBackOff` nhưng gốc là mạng node →
> Scope = node/cluster.

Mục lục:
- [cluster — Container không pull được image (proxy Docker Desktop + VPN)](#cluster--container-không-pull-được-image)
- [node — DNS nội bộ hỏng do kubelet `--cluster-dns` sai](#node--dns-nội-bộ-hỏng-do-kubelet---cluster-dns-sai)
- [tool:argocd — redis CreateContainerConfigError + server panic](#toolargocd--redis-createcontainerconfigerror--server-panic)
- [pod — lệnh `kubectl describe` sai cú pháp](#pod--lệnh-kubectl-describe-sai-cú-pháp)
- [tool:argocd — ReplicaSet cũ kẹt sau khi đổi chart version](#toolargocd--replicaset-cũ-kẹt-sau-khi-đổi-chart-version)

---

### cluster — Container không pull được image

- **Scope:** cluster (mạng egress của Docker Desktop / node)
- **Issue:**
  - Toàn bộ pod `ImagePullBackOff` / `ErrImagePull`.
  - Events: `Failed to pull image ".../...": ... Client.Timeout exceeded while
    awaiting headers` hoặc `context deadline exceeded` (timeout — KHÔNG phải sai
    tag/401).
  - `curl https://quay.io/v2/` từ macOS host **OK (401)** nhưng từ trong node
    **timeout `000`**.
- **Root cause:**
  - Docker Desktop cấu hình proxy nội bộ `http.docker.internal:3128`
    (=`192.168.65.1:3128`) đang **chết**; `docker pull` trên host cũng fail:
    `proxyconnect tcp: dial tcp 192.168.65.1:3128: i/o timeout`.
  - minikube chạy **docker driver** → node là container trong Docker Desktop →
    egress đi qua đúng proxy hỏng đó.
  - Host đang bật **VPN** (nhiều interface `utun*`) → chặn upstream của proxy.
- **Solution:**
  ```bash
  # 1. Xác minh gốc là proxy, không phải registry:
  docker info | grep -i proxy                     # thấy http.docker.internal:3128
  minikube ssh -- 'curl -sI --max-time 8 https://quay.io/v2/'   # timeout 000

  # 2. Restart Docker Desktop để đọc lại cấu hình mạng/VPN:
  osascript -e 'quit app "Docker"'; open -a Docker
  #    chờ daemon: until docker info; do sleep 3; done
  #    docker driver → node tắt theo, đưa lên lại:
  minikube start

  # 3. Test egress:
  docker pull busybox:latest                       # exit 0 = OK

  # 4. Pod pullPolicy=IfNotPresent nên chỉ cần trigger pull lại:
  kubectl -n <ns> delete pod -l <selector>
  ```
- **Phòng ngừa:** nếu buộc dùng VPN → Docker Desktop → Settings → Resources →
  Proxies chỉnh đúng/tắt manual proxy; hoặc **mirror image qua Harbor** để không
  phụ thuộc quay.io/ghcr khi VPN chặn.

---

### node — DNS nội bộ hỏng do kubelet `--cluster-dns` sai

- **Scope:** node (kubelet)
- **Issue:**
  - Pod chạy nhưng log đầy: `dial tcp: lookup <svc> on 8.8.8.8:53: no such host`.
  - Service nội bộ (vd `argocd-redis`) không resolve; app phụ thuộc DNS
    crash/loop.
  - Trong pod: `/etc/resolv.conf` → `nameserver 8.8.8.8` (đúng ra phải là
    ClusterIP của CoreDNS, vd `10.96.0.10`).
- **Root cause:**
  - kubelet nhận **flag `--cluster-dns=8.8.8.8`** (được set qua
    `minikube --extra-config=kubelet.cluster-dns=8.8.8.8` và lưu vào profile).
  - Flag command-line **ghi đè** `clusterDNS` trong `/var/lib/kubelet/config.yaml`
    → dù file config đúng `10.96.0.10`, kubelet vẫn phát `8.8.8.8` cho pod.
  - `8.8.8.8` là resolver public, không biết tên service trong cluster → `no such host`.
- **Solution:**
  ```bash
  # 1. Xác định giá trị THỰC kubelet đang dùng (flag > config.yaml):
  minikube ssh -- "cat /proc/\$(pgrep -x kubelet)/cmdline | tr '\0' '\n' | grep cluster-dns"
  minikube ssh -- 'sudo systemctl cat kubelet | grep -n cluster-dns'   # nguồn: 10-kubeadm.conf
  kubectl -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}'  # IP đúng, vd 10.96.0.10

  # 2. Sửa flag trong systemd drop-in + restart kubelet:
  minikube ssh -- '
    for f in $(sudo grep -rl "cluster-dns=8.8.8.8" /etc/systemd /var/lib/kubelet /etc/kubernetes 2>/dev/null); do
      sudo sed -i "s/cluster-dns=8.8.8.8/cluster-dns=10.96.0.10/g" "$f"
    done
    sudo systemctl daemon-reload && sudo systemctl restart kubelet'

  # 3. Đưa profile về đúng để lần start sau không tái lỗi:
  minikube start --extra-config=kubelet.cluster-dns=10.96.0.10
  #    (hoặc minikube delete && minikube start để bỏ hẳn override → dùng mặc định)

  # 4. resolv.conf set lúc TẠO pod → phải recreate pod mới nhận DNS mới:
  kubectl rollout restart deploy,statefulset,daemonset -A

  # 5. Verify từ 1 pod mới:
  kubectl -n <ns> exec <pod> -- sh -c 'grep nameserver /etc/resolv.conf; getent hosts <svc>'
  ```
- **Lưu ý:** lỗi này ảnh hưởng **CẢ cluster** (mọi pod), không riêng app báo lỗi.
  Restart container trong pod cũ KHÔNG đổi resolv.conf — bắt buộc recreate pod.

---

### tool:argocd — redis CreateContainerConfigError + server panic

- **Scope:** tool:argocd (Helm values)
- **Issue:**
  - Pod `argocd-redis` `CreateContainerConfigError`; describe:
    `Error: secret "argocd-redis" not found`.
  - `argocd-server` `CrashLoopBackOff` với `fatal error: sync: unlock of
    unlocked mutex` (goroutine dump ở `session.loadRevokedTokens` + redis
    healthcheck).
- **Root cause:**
  - Trong values đặt `redisSecretInit.enabled: false` (tắt job tự tạo secret,
    để né ImagePullBackOff của job lúc mạng hỏng).
  - → Secret `argocd-redis` (key `auth`) không được tạo → redis không start;
    server mất redis lúc khởi động → **panic** (bug đã biết của argocd v2).
- **Solution:**
  ```bash
  # Cách A (nhanh, được chart hỗ trợ khi redisSecretInit=false): tạo secret tay
  kubectl -n infra create secret generic argocd-redis \
    --from-literal=auth="$(openssl rand -base64 24)"
  kubectl -n infra rollout restart deploy/argocd-redis deploy/argocd-server

  # Cách B (GitOps đúng chuẩn, khi egress đã thông): bật lại init job
  #   release/argocd/values.yaml.gotmpl:  redisSecretInit.enabled: true
  helmfile -e <env> -l name=argocd sync     # cần SOPS_AGE_KEY_FILE
  ```
- **Ghi chú:** `fatal error: sync: unlock of unlocked mutex` chỉ là **hệ quả**
  của việc mất redis — luôn đọc dòng log NGAY TRƯỚC panic (ở đây là
  `lookup argocd-redis ... no such host`) để tìm gốc, đừng sa vào goroutine dump.

---

### pod — lệnh `kubectl describe` sai cú pháp

- **Scope:** pod (thao tác chẩn đoán)
- **Issue:**
  - `error: the server doesn't have a resource type "argocd-server-xxxx"`.
- **Root cause:**
  - Chạy `kubectl describe <pod-name>` thiếu resource type → kubectl hiểu tên
    pod là **kind**.
- **Solution:**
  ```bash
  kubectl describe pod -n <ns> <pod-name>
  kubectl describe pod -n <ns> -l <selector>        # theo label
  # xem nguyên nhân pull/crash nhanh:
  kubectl describe pod -n <ns> <pod> | grep -A6 Events:
  ```

---

### tool:argocd — ReplicaSet cũ kẹt sau khi đổi chart version

- **Scope:** tool:argocd (rollout)
- **Issue:**
  - Cùng lúc tồn tại 2 ReplicaSet với image khác version (vd `argocd:v3.4.5` và
    `v2.14.1`); pod nhân đôi; rollout không xong.
  - Có pod dùng host image **sai** `ecr-public.aws.com/...` (đúng phải
    `public.ecr.aws/...`).
- **Root cause:**
  - Đổi chart version (10.x→7.8.0) trong lúc pod không pull được → RS mới tạo ra
    nhưng không bao giờ Ready → Deployment **không scale RS cũ về 0** (rollout kẹt).
  - Host image sai chỉ nằm ở RS cũ (chart 10.x), **không bị commit** trong repo.
- **Solution:**
  ```bash
  # Sau khi đã sửa gốc (egress/DNS/secret), ép hội tụ về spec hiện tại:
  kubectl -n infra rollout restart deploy,statefulset -l app.kubernetes.io/part-of=argocd
  # RS cũ tự scale về 0 khi pod mới Ready. Kiểm tra:
  kubectl -n infra get rs -l app.kubernetes.io/part-of=argocd
  ```
- **Lưu ý:** không cần xoá tay RS/pod cũ — chỉ cần pod mới Ready là Deployment dọn.
```
