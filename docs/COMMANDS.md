# Commands — helm-project-v3

> v3 layout: **no more `release/`** — domains are top-level (`k8s/ infra/
> security/ observability/ data/ delivery/ apps/`). The root helmfile includes
> them. argocd runs in namespace **`infra`** (not `argocd`).

## 0. Prerequisites

```bash
# SOPS age key (decrypts secrets/<env>.yaml)
export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt
# (alternative: export SOPS_AGE_KEY="$(grep AGE-SECRET-KEY ~/.config/sops/age/keys.txt)")

cd ~/Dylan/project/helm-project-v3
helmfile -e dev deps            # pull chart deps (each domain has its own lock)
```

## 1. Namespaces (PSA) — ALWAYS first

```bash
kubectl apply -f k8s/bootstrap/namespaces.yaml         # infra, observability, database, vault, harbor, falco, keda...
# (network policies — after the sync completes)
kubectl apply -f k8s/bootstrap/network-policies.yaml
```

## 2. Deploy infrastructure (helmfile)

```bash
# Whole platform (in include order: k8s→data→observability→infra→security→delivery→apps)
helmfile -e dev diff                 # review first
helmfile -e dev sync

# A single domain (standalone — cd into the domain)
cd infra && helmfile -e dev sync && cd -

# A single tool via selector (from root, no -n needed)
helmfile -e dev -l name=kube-prometheus-stack sync     # kps provides CRDs → run first
helmfile -e dev -l name=loki  sync
helmfile -e dev -l name=grafana sync
helmfile -e dev -l name=tempo sync --include-needs     # pull in needs (intra-domain)

# By group
helmfile -e dev -l component=logs sync                 # loki + alloy
helmfile -e prod -l tier=infra sync                    # infrastructure only
```

> ⚠ **Do NOT use `-n <ns>`** with helmfile to "choose the deploy namespace" — `-n`
> is a different flag and is easy to misuse. The namespace is declared by each
> release. Filter with `-l` (selector).

## 3. Argo CD

### Install / uninstall (via helmfile — ns `infra`)
```bash
helmfile -e dev -l name=argocd sync
helm uninstall argocd -n infra          # CLEAN removal (also cleans cluster-scoped RBAC)
```

### Get the initial admin password (ns infra)
```bash
kubectl -n infra get secret argocd-initial-admin-secret \
  -o jsonpath="{.data.password}" | base64 -d ; echo
```

### Access the UI
```bash
kubectl -n infra port-forward svc/argocd-server 8080:443
# → https://localhost:8080  (user: admin)

# CLI login
argocd login localhost:8080 --username admin --password '<password>' --insecure
```

### Exec into a pod (select dynamically, don't hardcode names; distroless image → no bash)
```bash
kubectl -n infra exec -it deploy/argocd-server -- /bin/sh   # or: -- argocd version
```

### GitOps — App-of-Apps (the right way, NOT `argocd app create --path release`)
```bash
# a private repo needs credentials registered first:
argocd repo add https://github.com/phuocnguyennb19-ui/helm-project.git \
  --username <u> --password <token>

# apply the root App-of-Apps → Argo pulls the app-tier from git on its own
kubectl apply -f delivery/argocd/gitops/root-app.yaml
argocd app list
```

> ❌ **Do NOT** run: `argocd app create grafana --path release ...` — `release/`
> is gone in v3, and grafana is an **upstream chart + gotmpl/SOPS values** that
> Argo CD core cannot render. Grafana is managed by **helmfile** (`observability/`).
> Argo CD only manages the **app-tier** (`charts/application` + plain values).

## 4. App-tier (local chart for dev)

```bash
# CHART_PATH is relative to apps/ (where the release is declared). Unset → uses the OCI placeholder.
export ENV=dev CHART_PATH=../charts/application
helmfile -e $ENV -l tier=backend sync            # be-payment, be-user...
```

## 5. Destroy a single release

```bash
helmfile -e dev -l name=grafana destroy
```

## 6. kubectl aliases (~/.zshrc)

```bash
alias k='kubectl'
alias kga='kubectl get pod -A'
alias kl='kubectl logs'
alias kd='kubectl describe'

# per frequently-used namespace
alias kli='kubectl logs -n infra'            # argocd, cert-manager, ingress, vault...
alias klo='kubectl logs -n observability'    # grafana, loki, tempo, prometheus...
alias kdi='kubectl describe -n infra'
alias kdo='kubectl describe -n observability'
```
