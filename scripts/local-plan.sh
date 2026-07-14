#!/usr/bin/env bash
# Runs terragrunt plan directly against repo-content, using the same
# terragrunt/tofu binaries baked into the lab's Atlantis image - no Gitea,
# no Atlantis server, no PR needed. Good for quick iteration on the
# module/Terragrunt config itself.
#
# Usage: bash scripts/local-plan.sh [apply]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CMD="${1:-plan}"

MSYS_NO_PATHCONV=1 docker run --rm \
  -v "${ROOT_DIR}/repo-content:/workspace" \
  -w /workspace/live/random-string \
  -e TG_TF_PATH=/usr/local/bin/tofu \
  --entrypoint sh \
  cloud-poc-atlantis:local \
  -c "terragrunt ${CMD} -no-color -input=false $([ "${CMD}" = "apply" ] && echo -auto-approve)"
