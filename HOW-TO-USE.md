# How to use cloud-poc — step-by-step guide

This is a walkthrough. For reference details (file layout, what each script
does, confirmed findings) see `README.md`. Everything here assumes you're
running commands from `C:\workspace\yld\cloud-poc` in Git Bash.

## 0. First-time setup (skip if already running)

```bash
docker compose up -d --build gitea
bash scripts/bootstrap-gitea.sh
docker compose up -d atlantis
```

Check both are healthy:
```bash
docker compose ps
```
You want to see `healthy` for `gitea` and `Up` for `atlantis`. Gitea UI:
http://localhost:3000 (login printed by the bootstrap script). Atlantis UI:
http://localhost:4141.

If you've already done this before and just came back to the lab, jump
straight to step 1.

## 1. Decide what you're testing

| Goal | How |
|---|---|
| Quick iteration on the Terraform module / Terragrunt config | Step 2 (local, no PR) |
| Test a fresh deploy under Option 1 or Option 2 | Step 3 (PR-driven) |
| Test migrating *existing* state from real Terraform to OpenTofu | Step 4 (the two-phase test) |

## 2. Quick local testing (no Gitea, no PR, no Atlantis)

Fastest way to check a module/Terragrunt change works at all:

```bash
bash scripts/local-plan.sh          # plan
bash scripts/local-plan.sh apply    # apply (auto-approved)
```

This always uses the Option 1 binary (`/usr/local/bin/tofu` baked into the
image) - it's a plain Terragrunt run, no Atlantis involved, so it can't tell
you anything about Option 2's install location or Atlantis workflow config.

Afterwards, clean up the artifacts it leaves behind before pushing anything
to Gitea:
```bash
rm -rf repo-content/live/random-string/.terragrunt-cache \
       repo-content/live/random-string/.terraform.lock.hcl
```

## 3. PR-driven testing (Option 1 or Option 2, fresh deploy)

**a. Pick a mode.** Edit `.env`:
```
# Option 1 - self-installed OpenTofu (mirrors the real repo today)
ATLANTIS_MODE=option1
TF_DISTRIBUTION=terraform

# Option 2 - Atlantis's own native OpenTofu distribution management
ATLANTIS_MODE=option2
TF_DISTRIBUTION=opentofu
```
Then recreate (not just restart) so Atlantis picks up the new env:
```bash
docker compose up -d atlantis
```

**b. Clone the lab repo and make a change:**
```bash
TOKEN=$(grep '^GITEA_ATLANTIS_TOKEN=' .env | cut -d= -f2)
git clone http://atlantis-bot:${TOKEN}@localhost:3000/lab/infra.git /tmp/infra-test
cd /tmp/infra-test
git checkout -b my-test
# edit modules/random-string/variables.tf or anything under live/
git -c user.email=t@t -c user.name=t add -A
git -c user.email=t@t -c user.name=t commit -m "test change"
git push -u origin my-test
```

**c. Open the PR** (via the Gitea UI at http://localhost:3000/lab/infra, or
the API):
```bash
curl -s -X POST http://localhost:3000/api/v1/repos/lab/infra/pulls \
  -H "Authorization: token ${TOKEN}" -H "Content-Type: application/json" \
  -d '{"base":"main","head":"my-test","title":"test change"}'
```

**d. Watch it plan** (autoplans on open), then drive it with PR comments -
same commands as real Atlantis:
```bash
# note the PR number from the previous step's response
curl -s -X POST http://localhost:3000/api/v1/repos/lab/infra/issues/<PR_NUMBER>/comments \
  -H "Authorization: token ${TOKEN}" -H "Content-Type: application/json" \
  -d '{"body":"atlantis plan"}'
# then, once you like the plan:
  -d '{"body":"atlantis apply"}'
```
Or just type these as comments directly in the Gitea PR UI - easier if
you're doing this interactively rather than scripting it.

**e. Read the result** - check the PR's comments, or:
```bash
docker compose logs -f atlantis
```
Look for the plan output's banner: it says `OpenTofu used the selected
providers...` or `Terraform used the selected providers...` depending on
what actually ran - that's your ground truth for which binary was used.

**f. Close or merge the PR when done.** This releases the project lock -
otherwise the *next* PR touching the same unit gets blocked with "This
project is currently locked by an unapplied plan from pull #N."
```bash
curl -s -X PATCH http://localhost:3000/api/v1/repos/lab/infra/pulls/<PR_NUMBER> \
  -H "Authorization: token ${TOKEN}" -H "Content-Type: application/json" \
  -d '{"state":"closed"}'
```

## 4. The migration test: real Terraform state, then switch to OpenTofu

This is the rigorous version - it proves whether *existing* infrastructure
survives the cutover, not just a fresh deploy.

**a. Switch to baseline mode** (genuine Terraform, not OpenTofu at all):
```bash
sed -i 's/^ATLANTIS_MODE=.*/ATLANTIS_MODE=baseline/; s/^TF_DISTRIBUTION=.*/TF_DISTRIBUTION=terraform/' .env
docker compose up -d atlantis
```

**b. Open a PR and apply it** (steps 3b-3d above). Confirm the plan output
says `Terraform used the selected providers...`. Comment `atlantis apply`.
This creates real state using genuine HashiCorp Terraform.

**c. Leave that PR open** - do not merge or push new commits. Switch modes:
```bash
sed -i 's/^ATLANTIS_MODE=.*/ATLANTIS_MODE=option2/; s/^TF_DISTRIBUTION=.*/TF_DISTRIBUTION=opentofu/' .env
docker compose up -d atlantis
```

**d. Comment `atlantis plan` on the SAME PR again.** Atlantis reuses the
same clone directory (logged as `"repo is at correct commit ... so will not
re-clone (fast path)"`) as long as the branch hasn't changed - so this
re-plans against the exact same state file Terraform just wrote.

**e. Expect (and fix) a lock file error.** The first plan after switching
will likely fail with:
```
Error: Inconsistent dependency lock file
  - provider registry.opentofu.org/hashicorp/random: required but no version is selected
```
This is real and expected - OpenTofu defaults to `registry.opentofu.org`
instead of Terraform's `registry.terraform.io`. Fix it by running an
upgrade-init inside the container, in that PR's checked-out directory:
```bash
docker compose exec atlantis sh -c '
cd /home/atlantis/.atlantis/repos/lab/infra/<PR_NUMBER>/default/live/random-string
export TG_TF_PATH=$(ls -t /home/atlantis/.atlantis/bin/tofu* | head -1)
terragrunt init -upgrade -no-color
'
```

**f. Comment `atlantis plan` again.** You should now see `No changes. Your
infrastructure matches the configuration.` - confirming OpenTofu picked up
the exact same state Terraform created, no drift, no destruction.

**g. Close the PR** to release the lock when you're done.

## Switching modes recap

Always change `ATLANTIS_MODE` and `TF_DISTRIBUTION` in `.env` together, then
`docker compose up -d atlantis` (recreate, not `restart` - a plain restart
won't pick up new env vars).

## Troubleshooting

- **"This project is currently locked by an unapplied plan from pull #N"** -
  close or merge that PR (step 3f), or comment `atlantis unlock` on it.
- **"Pull request must be mergeable before running apply"** - Gitea's
  mergeable check failed, often because an earlier failed plan/apply set a
  commit status to `failed`. Comment `atlantis plan` again to refresh it, or
  just proceed with `atlantis plan`/inspecting output without applying.
- **Atlantis silently skips its own OpenTofu download in Option 2 mode** -
  if the `--terraform-version` you're testing happens to match the version
  baked into the image for Option 1 (`atlantis/Dockerfile`'s
  `TOFU_VERSION`), Atlantis finds it already on `PATH` and never exercises
  its own download path. Pick a different, real OpenTofu version to test
  Option 2 cleanly.

## Tear down

```bash
docker compose down       # keep state, come back later with `docker compose up -d`
docker compose down -v    # full wipe - re-run step 0 from scratch
```
