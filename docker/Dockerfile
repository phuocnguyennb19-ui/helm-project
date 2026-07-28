FROM alpine:3.20

ARG HELM_VERSION=3.15.4
ARG HELMFILE_VERSION=0.167.1
ARG HELM_SECRETS_VERSION=4.6.0
ARG HELM_DIFF_VERSION=3.9.9
ARG SOPS_VERSION=3.9.0
ARG KUBECTL_VERSION=1.30.3
ARG AWS_CLI_VERSION=2.17.20

# Single RUN layer: install system deps → download + install tools → cleanup
RUN apk add --no-cache \
        bash \
        curl \
        git \
        gnupg \
        age \
        ca-certificates \
        jq \
        unzip \
    # ── aws-cli v2 (official binary — alpine's aws-cli package is v1 only) ──
    && curl -fsSL \
        "https://awscli.amazonaws.com/awscli-exe-linux-x86_64-${AWS_CLI_VERSION}.zip" \
        -o /tmp/awscli.zip \
    && unzip -q /tmp/awscli.zip -d /tmp/awscli \
    && /tmp/awscli/aws/install \
    && rm -rf /tmp/awscli.zip /tmp/awscli \
    # ── helm ──────────────────────────────────────────────────────────────────
    && curl -fsSL \
        "https://get.helm.sh/helm-v${HELM_VERSION}-linux-amd64.tar.gz" \
        | tar xz -C /usr/local/bin --strip-components=1 linux-amd64/helm \
    # ── helmfile ──────────────────────────────────────────────────────────────
    && curl -fsSL \
        "https://github.com/helmfile/helmfile/releases/download/v${HELMFILE_VERSION}/helmfile_linux_amd64.tar.gz" \
        | tar xz -C /usr/local/bin helmfile \
    # ── sops ──────────────────────────────────────────────────────────────────
    && curl -fsSL \
        "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.amd64" \
        -o /usr/local/bin/sops \
    && chmod +x /usr/local/bin/sops \
    # ── kubectl ───────────────────────────────────────────────────────────────
    && curl -fsSL \
        "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
        -o /usr/local/bin/kubectl \
    && chmod +x /usr/local/bin/kubectl \
    # ── helm plugins (pinned versions for supply-chain integrity) ─────────────
    && helm plugin install \
        https://github.com/jkroepke/helm-secrets \
        --version "v${HELM_SECRETS_VERSION}" \
    && helm plugin install \
        https://github.com/databus23/helm-diff \
        --version "v${HELM_DIFF_VERSION}" \
    # ── cleanup ───────────────────────────────────────────────────────────────
    && rm -rf /tmp/* /root/.cache /var/cache/apk/*

# Sanity-check all binaries are on PATH and functional
RUN aws --version \
    && helm version --short \
    && helmfile version \
    && sops --version \
    && kubectl version --client \
    && helm plugin list

# Run as non-root; write access not required for deploy-only operations
RUN addgroup -S deploy && adduser -S deploy -G deploy
USER deploy

ENTRYPOINT ["/bin/bash"]
