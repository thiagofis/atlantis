# cloud-poc — local Atlantis + Terragrunt + OpenTofu lab

A 100%-local sandbox (Docker Compose, no cloud credentials, no cloud provider)
for testing changes to the real `cloud` repo's Atlantis/Terragrunt setup
before touching production. It deploys a single trivial resource
(`random_string`) via Terragrunt, driven by a real Atlantis instance reacting
to real PRs in a locally-hosted Gitea.

Primary purpose right now: empirically test relying on Atlantis's own native
OpenTofu distribution management (`ATLANTIS_DEFAULT_TF_DISTRIBUTION=opentofu`)
instead of the self-installed binary approach the real repo currently
implements — and confirm exactly where Atlantis installs the `tofu` binary.
This lab's `Dockerfile` no longer installs OpenTofu itself; the only `tofu`
binary present out of the box is the default one bundled by the upstream
`ghcr.io/runatlantis/atlantis` image (`/usr/local/bin/tofu`, currently
`v1.12.3`) - any other version requested via `--terraform-version` is
downloaded by Atlantis itself into `<data-dir>/bin/`.

Versions mirror the real repo (`aws/core/eu-west-2/eks/core/manifests/apps/atlantis.yaml`):
Atlantis `v0.46.0` (the appVersion pinned by Helm chart `runatlantis/atlantis` v6.9.3),
Terragrunt `v0.98.0`, `terragrunt-atlantis-config` `1.20.0`. OpenTofu isn't
pinned here - it's whatever version `repos-option2.yaml`'s
`--terraform-version` requests, downloaded by Atlantis itself.
All binaries here are `linux_amd64` (this lab runs on Docker Desktop, not
prod's arm64 EKS nodes) — an intentional difference, since the point is
testing Atlantis/Terragrunt/OpenTofu logic, not CPU-arch packaging.

## Prerequisites

- Docker Desktop with Compose v2 (`docker compose ...`)
- `curl`, `git`, `jq`, `openssl` (all present in Git Bash on this machine)

## Quickstart

```bash
cd cloud-poc
docker compose up -d --build gitea
bash scripts/bootstrap-gitea.sh
docker compose up -d atlantis
```

Then:
- Gitea UI: http://localhost:3000 (admin login printed by the bootstrap script)
- Atlantis UI: http://localhost:4141
- Repo pushed to: http://localhost:3000/lab/infra

## Triggering a plan/apply

1. In the Gitea UI, edit a file under `live/random-string/` on a new branch
   (e.g. tweak `variables.tf`'s default length) and open a PR against `main`.
2. Atlantis should autoplan — check the PR's comments, or http://localhost:4141.
3. Comment `atlantis apply` on the PR to apply it.
4. State is written locally to `repo-content`'s copy inside the pushed repo
   (`live/random-string/terraform.tfstate`), inside Atlantis's own clone in
   the `atlantis-data` volume — not in your local `repo-content/` folder,
   since Atlantis always clones the repo itself from Gitea (matching how it
   behaves in prod).

## Switching between baseline and OpenTofu modes

Edit `.env`:

```
# baseline (genuine Terraform, matching the real repo before any OpenTofu migration)
ATLANTIS_MODE=baseline
TF_DISTRIBUTION=terraform

# option2 (Atlantis's native OpenTofu distribution management)
ATLANTIS_MODE=option2
TF_DISTRIBUTION=opentofu
```

Both variables must change together — `TF_DISTRIBUTION` must match what the
active `repos-<mode>.yaml`'s `--terraform-version` value actually is (a real
Terraform version for `baseline`/`terraform`, a real OpenTofu version for
`option2`/`opentofu`). Mismatching them will make Atlantis try to download a
nonexistent release and error out.

After editing `.env`, recreate (not just restart) the container so it picks
up the new environment:

```bash
docker compose up -d atlantis
```

## Finding where Atlantis installs OpenTofu (Option 2 experiment)

**Confirmed empirically (2026-07-13) end-to-end in this lab**: with
`ATLANTIS_DEFAULT_TF_DISTRIBUTION=opentofu`, Atlantis downloads OpenTofu to
`/home/atlantis/.atlantis/bin/tofu<version>` — the same `<data-dir>/bin/`
pattern it already documents for Terraform. Verified both via `docker exec`
(`ls -la /home/atlantis/.atlantis/bin/` showed `tofu1.11.11` after a plan)
and via Atlantis's own logs:

```
could not find tofu version 1.11.11 in PATH or /home/atlantis/.atlantis/bin
downloading tofu version 1.11.11 from download URL https://releases.hashicorp.com
Downloaded tofu 1.11.11 to /home/atlantis/.atlantis/bin/tofu1.11.11
```

The subsequent `terragrunt plan` succeeded, and its output banner confirmed
`OpenTofu used the selected providers to generate the following execution
plan` - i.e. Terragrunt correctly picked up and used that freshly-downloaded
binary via `repos-option2.yaml`'s dynamically-resolved `TG_TF_PATH`
(`ls -t /home/atlantis/.atlantis/bin/tofu* | head -1`).

**Gotcha**: the upstream Atlantis image bundles a default OpenTofu binary at
`/usr/local/bin/tofu<version>` (currently `1.12.3` - see `docker exec
<container> tofu version`). If the `--terraform-version` you request in
`repos-option2.yaml` happens to match that bundled version, Atlantis finds
it already on `PATH`, considers the version satisfied, and **skips its own
download entirely** - silently invalidating the experiment (it "works" but
isn't testing what you think). Always pick a version different from the
bundled one to exercise Atlantis's own download path. Also worth knowing:
Atlantis's custom `run` steps trigger this version resolution/download
*unconditionally*, even though our workflow never calls Atlantis's own
resolved binary directly - only `TG_TF_PATH` - which is also why the
`--terraform-version` metadata field can't be treated as purely cosmetic
(it must always resolve to a real release of whichever distribution is
currently active, `terraform` or `opentofu`).

To rerun this discovery yourself after triggering a plan in `option2` mode:

```bash
bash scripts/find-tofu.sh
```

## Migration test: provisioning with real Terraform, then switching to OpenTofu

`repos-baseline.yaml` (`ATLANTIS_MODE=baseline` / `TF_DISTRIBUTION=terraform`)
uses genuine HashiCorp Terraform (Atlantis downloads it the same way it
downloads OpenTofu for Option 2, just the original distribution) - use this
to provision state first, matching what the real cloud repo looked like
before any OpenTofu migration. Then switch to `option2` **without closing or
pushing to the same PR** - Atlantis reuses the same per-PR clone dir (and
therefore the same local state file) as long as the branch's commit doesn't
change, so re-running `atlantis plan`/`apply` there is a genuine test of
migrating that exact state to OpenTofu, not a fresh deploy.

**Confirmed finding (2026-07-13) - a real migration snag, not a lab bug**:
after switching distributions on the same PR, the first `atlantis plan`
failed with:
```
Error: Inconsistent dependency lock file
  - provider registry.opentofu.org/hashicorp/random: required by this
    configuration but no version is selected
```
This happens because OpenTofu defaults to `registry.opentofu.org` for
provider addresses, while the `.terraform.lock.hcl` written during the
Terraform phase is pinned to `registry.terraform.io`. Running
`terragrunt init -upgrade` (with `TG_TF_PATH` pointing at the tofu binary)
fixes it - and OpenTofu explains exactly what it did:
```
OpenTofu automatically rewrote some entries in your dependency lock file:
  - registry.terraform.io/hashicorp/random => registry.opentofu.org/hashicorp/random
The version selections were preserved, but the hashes were not because the
OpenTofu project's provider releases are not byte-for-byte identical.
```
After that, a re-plan showed `No changes. Your infrastructure matches the
configuration.` - full state continuity confirmed, same resource `id` as
under Terraform.

**Actionable implication for the real `cloud` repo**: it has one committed
lock file, `modules/github-repositories/.terraform.lock.hcl`, generated by
Terraform. That project will hit this exact same "Inconsistent dependency
lock file" error on its first plan/apply after the OpenTofu migration lands,
regardless of how the `tofu` binary gets installed, since this is a
lock-file/registry issue, not specific to that. Handle this by either
regenerating that lock file (`tofu init -upgrade`) as part of the migration
PR, or adding an explicit `init -upgrade` step to the `terragrunt` workflow
as a one-time safety net.

## Tear down

```bash
docker compose down          # keep state (gitea-data, atlantis-data volumes)
docker compose down -v       # full reset - re-run the Quickstart from scratch
```

## Extending this lab

- Add more Terragrunt units under `repo-content/live/` — `terragrunt-atlantis-config`
  will auto-discover them per PR, same as prod's `pre_workflow_hook`.
- Add more modules under `repo-content/modules/`.
- To test other Atlantis/Terragrunt version combinations, adjust the `ARG`
  values in `atlantis/Dockerfile` and rebuild (`docker compose up -d --build atlantis`).
