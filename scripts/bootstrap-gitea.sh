#!/usr/bin/env bash
# Idempotent bootstrap for the local Gitea instance: creates an admin user,
# a bot user (used by Atlantis), an org/repo, pushes repo-content/ into it,
# and registers a webhook pointing at the atlantis service.
#
# Run from the cloud-poc/ directory, after `docker compose up -d gitea`:
#   bash scripts/bootstrap-gitea.sh
set -euo pipefail

GITEA_URL="http://localhost:3000"
ADMIN_USER="giteaadmin"
ADMIN_PASS="ChangeMe123!"
ADMIN_EMAIL="admin@lab.local"
BOT_USER="atlantis-bot"
BOT_EMAIL="atlantis-bot@lab.local"
BOT_PASS="ChangeMe123!bot"
ORG_NAME="lab"
REPO_NAME="infra"
TOKEN_NAME="atlantis-lab"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
REPO_CONTENT_DIR="${ROOT_DIR}/repo-content"

echo "==> Waiting for Gitea to become healthy..."
until curl -sf "${GITEA_URL}/api/healthz" >/dev/null 2>&1; do
  sleep 2
done
echo "Gitea is up."

echo "==> Ensuring admin user (${ADMIN_USER})..."
if ! docker compose exec -T -u git gitea gitea admin user list 2>/dev/null | grep -q "${ADMIN_USER}"; then
  docker compose exec -T -u git gitea gitea admin user create \
    --username "${ADMIN_USER}" --password "${ADMIN_PASS}" \
    --email "${ADMIN_EMAIL}" --admin --must-change-password=false
else
  echo "already exists."
fi

echo "==> Ensuring bot user (${BOT_USER})..."
if ! docker compose exec -T -u git gitea gitea admin user list 2>/dev/null | grep -q "${BOT_USER}"; then
  docker compose exec -T -u git gitea gitea admin user create \
    --username "${BOT_USER}" --password "${BOT_PASS}" \
    --email "${BOT_EMAIL}" --must-change-password=false
else
  echo "already exists."
fi

EXISTING_TOKEN="$(grep -m1 '^GITEA_ATLANTIS_TOKEN=' "${ENV_FILE}" 2>/dev/null | cut -d= -f2- || true)"
if [ -n "${EXISTING_TOKEN}" ]; then
  echo "==> Reusing existing bot access token from .env"
  BOT_TOKEN="${EXISTING_TOKEN}"
else
  echo "==> Generating bot access token..."
  TOKEN_OUT=$(docker compose exec -T -u git gitea gitea admin user generate-access-token \
    --username "${BOT_USER}" --token-name "${TOKEN_NAME}" --scopes all 2>&1)
  echo "${TOKEN_OUT}"
  BOT_TOKEN=$(echo "${TOKEN_OUT}" | grep -oE '[a-f0-9]{40}' | tail -1)
  if [ -z "${BOT_TOKEN}" ]; then
    echo "ERROR: could not parse access token from Gitea output above." >&2
    echo "If a token named '${TOKEN_NAME}' already exists, delete it via the Gitea UI" >&2
    echo "(Site Admin > Users > ${BOT_USER}) and re-run this script." >&2
    exit 1
  fi
fi

AUTH_HEADER="Authorization: token ${BOT_TOKEN}"

echo "==> Ensuring org (${ORG_NAME})..."
if ! curl -sf -H "${AUTH_HEADER}" "${GITEA_URL}/api/v1/orgs/${ORG_NAME}" >/dev/null 2>&1; then
  curl -sf -X POST "${GITEA_URL}/api/v1/orgs" \
    -H "${AUTH_HEADER}" -H "Content-Type: application/json" \
    -d "{\"username\":\"${ORG_NAME}\"}" >/dev/null
else
  echo "already exists."
fi

echo "==> Ensuring repo (${ORG_NAME}/${REPO_NAME})..."
if ! curl -sf -H "${AUTH_HEADER}" "${GITEA_URL}/api/v1/repos/${ORG_NAME}/${REPO_NAME}" >/dev/null 2>&1; then
  curl -sf -X POST "${GITEA_URL}/api/v1/orgs/${ORG_NAME}/repos" \
    -H "${AUTH_HEADER}" -H "Content-Type: application/json" \
    -d "{\"name\":\"${REPO_NAME}\",\"auto_init\":false,\"private\":false}" >/dev/null
else
  echo "already exists."
fi

echo "==> Pushing repo-content/ into ${ORG_NAME}/${REPO_NAME}..."
WORKDIR=$(mktemp -d)
cp -r "${REPO_CONTENT_DIR}/." "${WORKDIR}/"
(
  cd "${WORKDIR}"
  git init -q -b main
  git -c user.email="${BOT_EMAIL}" -c user.name="${BOT_USER}" add -A
  git -c user.email="${BOT_EMAIL}" -c user.name="${BOT_USER}" commit -q -m "Initial lab content"
  git remote add origin "http://${BOT_USER}:${BOT_TOKEN}@localhost:3000/${ORG_NAME}/${REPO_NAME}.git"
  git push -q -u origin main --force
)
rm -rf "${WORKDIR}"

EXISTING_SECRET="$(grep -m1 '^GITEA_WEBHOOK_SECRET=' "${ENV_FILE}" 2>/dev/null | cut -d= -f2- || true)"
if [ -n "${EXISTING_SECRET}" ]; then
  WEBHOOK_SECRET="${EXISTING_SECRET}"
else
  WEBHOOK_SECRET=$(openssl rand -hex 20)
fi

echo "==> Registering webhook -> http://atlantis:4141/events ..."
EXISTING_HOOKS=$(curl -sf -H "${AUTH_HEADER}" "${GITEA_URL}/api/v1/repos/${ORG_NAME}/${REPO_NAME}/hooks")
echo "${EXISTING_HOOKS}" | jq -r '.[] | select(.config.url | test("atlantis")) | .id' | while read -r hook_id; do
  [ -n "${hook_id}" ] && curl -sf -X DELETE -H "${AUTH_HEADER}" \
    "${GITEA_URL}/api/v1/repos/${ORG_NAME}/${REPO_NAME}/hooks/${hook_id}" >/dev/null
done

curl -sf -X POST "${GITEA_URL}/api/v1/repos/${ORG_NAME}/${REPO_NAME}/hooks" \
  -H "${AUTH_HEADER}" -H "Content-Type: application/json" \
  -d "{\"type\":\"gitea\",\"config\":{\"url\":\"http://atlantis:4141/events\",\"content_type\":\"json\",\"secret\":\"${WEBHOOK_SECRET}\"},\"events\":[\"pull_request\",\"issue_comment\",\"push\"],\"active\":true}" >/dev/null

echo "==> Writing token/secret into .env ..."
TMP_ENV=$(mktemp)
grep -v '^GITEA_ATLANTIS_TOKEN=' "${ENV_FILE}" | grep -v '^GITEA_WEBHOOK_SECRET=' > "${TMP_ENV}"
{
  echo "GITEA_ATLANTIS_TOKEN=${BOT_TOKEN}"
  echo "GITEA_WEBHOOK_SECRET=${WEBHOOK_SECRET}"
} >> "${TMP_ENV}"
mv "${TMP_ENV}" "${ENV_FILE}"

cat <<EOF

Bootstrap complete.
  Gitea UI:  ${GITEA_URL}  (admin: ${ADMIN_USER} / ${ADMIN_PASS})
  Repo:      ${GITEA_URL}/${ORG_NAME}/${REPO_NAME}
  Next:      docker compose up -d atlantis   (recreates the container so it picks up the new token/secret)
EOF
