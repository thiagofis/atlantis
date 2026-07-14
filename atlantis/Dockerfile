# Mirrors the tool versions pinned in the real cloud repo's Atlantis deployment
# (aws/core/eu-west-2/eks/core/manifests/apps/atlantis.yaml), adapted for local
# amd64 Docker instead of the prod arm64/EKS + Helm/initConfig setup.
FROM ghcr.io/runatlantis/atlantis:v0.46.0

ARG TERRAGRUNT_VERSION=v0.98.0
ARG TAC_VERSION=1.20.0
ARG TOFU_VERSION=1.12.3

USER root

RUN apk add --no-cache curl tar

RUN curl -sSL -o /usr/local/bin/terragrunt \
      "https://github.com/gruntwork-io/terragrunt/releases/download/${TERRAGRUNT_VERSION}/terragrunt_linux_amd64" \
    && chmod 755 /usr/local/bin/terragrunt

RUN curl -sSL -o /usr/local/bin/terragrunt-atlantis-config \
      "https://github.com/transcend-io/terragrunt-atlantis-config/releases/download/v${TAC_VERSION}/terragrunt-atlantis-config_${TAC_VERSION}_linux_amd64" \
    && chmod 755 /usr/local/bin/terragrunt-atlantis-config

# Option 1 test mode: OpenTofu installed here at a known, explicit path.
# Option 2 test mode ignores this and relies on Atlantis's own
# --default-tf-distribution=opentofu to download tofu itself elsewhere.
RUN curl -sSL -o /tmp/tofu.tar.gz \
      "https://github.com/opentofu/opentofu/releases/download/v${TOFU_VERSION}/tofu_${TOFU_VERSION}_linux_amd64.tar.gz" \
    && tar -xzf /tmp/tofu.tar.gz -C /usr/local/bin tofu \
    && chmod 755 /usr/local/bin/tofu \
    && rm /tmp/tofu.tar.gz

# Pre-create the data-dir with correct ownership so Docker seeds the named
# volume mounted here (docker-compose.yml) with the right permissions on
# first use - an empty root-owned volume would otherwise block the
# non-root atlantis user from creating subdirectories under it.
RUN mkdir -p /home/atlantis/.atlantis && chown -R atlantis:atlantis /home/atlantis/.atlantis

USER atlantis
