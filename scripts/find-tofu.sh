#!/usr/bin/env bash
# Convenience script for the Option 2 experiment: inspects the running
# atlantis container's data-dir for any OpenTofu binaries Atlantis itself
# downloaded, and greps its logs for the download event.
set -euo pipefail

echo "==> Searching /home/atlantis/.atlantis for downloaded tofu binaries..."
docker compose exec atlantis sh -c 'find /home/atlantis/.atlantis -iname "tofu*" -type f 2>/dev/null' || true

echo ""
echo "==> Falling back to a full filesystem search (in case data-dir differs)..."
docker compose exec atlantis sh -c "find / -xdev -iname 'tofu*' -type f 2>/dev/null" || true

echo ""
echo "==> Recent atlantis log lines mentioning downloads / tofu..."
docker compose logs atlantis 2>&1 | grep -i "download\|tofu\|EnsureVersion" || echo "(no matches yet - trigger a plan first)"
