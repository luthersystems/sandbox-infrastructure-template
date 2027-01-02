# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Luther Systems "Mars" infrastructure template. Deploys complete sandbox environments on AWS or GCP using Terraform and Ansible, orchestrated by the Mars CLI. Supports Hyperledger Fabric blockchain networks, EKS clusters, and application Helm charts.

**Languages/tools:** HCL (Terraform >= 1.7.5), YAML (Ansible), Bash, Mars CLI (pinned in `.mars-version`)

## Architecture

### Terraform Provisioning Stages (sequential)

Each stage lives in `tf/<stage>/` and is run via `tf/plan.sh` or `tf/apply.sh` from within that directory:

1. **account-provision** - AWS Organization account creation
2. **account-setup** - IAM role bootstrap
3. **cloud-provision** - Core networking, DNS, S3/GCS state bucket, KMS
4. **vm-provision** - EKS worker nodes, service-account IAM roles (reads cloud-provision state)
5. **k8s-provision** - EKS cluster config (namespaces, RBAC, aws-auth)
6. **custom-stack-provision** - Customer-specific overlay

Stages share data via `tf/auto-vars/*.json` (auto-loaded tfvars) and Terraform remote state data sources.

`tf/cloud-provision/repo.tf` creates the per-project `<short_project_id>-infra` repo in the GitHub org `repo_org` (default `luthersystems`). `terraform_data.repo_org_pin` keeps the org the repo was created in (for a project that predates the pin, the org of its recorded `repo_clone_ssh_url`), and a precondition fails a later run that sends another org, compared case-insensitively, so a redeploy never creates an empty repo in a new org (common-infrastructure#269). Usually the precondition is a backstop: the `repo_org` that `git_repo.auto.tfvars.json` records sorts after `common.auto.tfvars.json`, so an existing project already keeps its org; the precondition fires when that file has no `repo_org`. To move a project, use ui-core's `jobs move-infra-repo` command (ui-infrastructure#442): it transfers the repo and sets `repo_org` and `repo_clone_ssh_url` in the project's `tf/auto-vars/git_repo.auto.tfvars.json` (and `repo_org` in its stored tfvars). The pin's `triggers_replace` follows the recorded clone URL's org, so the next cloud-provision run re-pins it; a `repo_org` change without a new recorded URL still fails. By hand: transfer the repo and make the same file changes. `tests/test-repo-org-pin.sh` pins this.

On GCP, `tf/cloud-provision/gcp-resources.tf.tmpl` creates the read-only inspector service account `insideout-inspector-<short_project_id>` (roles/viewer, storage.objectViewer, secretmanager.viewer, run.viewer). Two identities may mint tokens for it (roles/iam.serviceAccountTokenCreator on the account): the deployment service account (client_email of the uploaded key), which ui-core keeps as a stored-key fallback, and, when ui-core sets `inspector_wif_principal_set` in `tf/auto-vars/common.auto.tfvars.json`, the InsideOut oracle's principal set in the platform workload identity pool (`principalSet://iam.googleapis.com/projects/<n>/locations/global/workloadIdentityPools/insideout-oracle-<env>/attribute.aws_role/<role ARN>`), so the oracle reaches the inspector with no stored key (ui-core#157). That grant has a count and no prevent_destroy: an empty value removes it. `tests/test-gcp-management-identity.sh` pins both.

### Dual-Cloud Pattern

Cloud selection via `cloud_provider` variable (`"aws"` or `"gcp"`). Resources use conditional `count`:
```hcl
locals {
  is_aws = var.cloud_provider == "aws"
  is_gcp = var.cloud_provider == "gcp"
}
resource "aws_thing" "x" { count = local.is_aws ? 1 : 0 }
resource "google_thing" "x" { count = local.is_gcp ? 1 : 0 }
```

### Ansible

Playbooks in `ansible/playbooks/`. Key ones: `app.yaml`, `site.yaml`, `k8s-setup.yaml`, `dlt-provision.yaml`.
Variables in `ansible/vars/` and `ansible/inventories/default/group_vars/all/`.

`ansible/vars/fabric_network_vars.yaml` completes the private data collections of `fabric.yaml` (`fabric_collections_base64`, which the plays pass to `k8s_fabric_cli`): it adds `connectorhub` when a project's file lacks it. The builder writes `fabric.yaml` once per project, and substrate needs the new collection (substrate#1298), so without this each existing project would need a change by hand. `tests/test-fabric-collections.sh` pins it.

The organizations of the Fabric network come from one list, `fabric_orgs` in `ansible/vars/fabric_network_vars.yaml`: never name an organization in a play. It has only the first organization unless the inventory sets `fabric_org_names`, so that an update of this repository never changes a running network. `phylum_propose.yaml`, `phylum_approve.yaml`, `phylum_vote.yaml` and `vote_portal.yaml` serve networks where the organizations vote on the phylum version (`docs/voting.md`). Their values come from `VOTE_*` environment variables, which the `mars` wrapper forwards. `tests/test-phylum-voting.sh` pins all of it, and that a network that sets nothing stays the same.

### Shell Utilities

`shell_utils.sh` provides: cloud provider detection (`getCloudProvider`, `isAWS`, `isGCP`), GCP credential management (`setupCloudEnv`/`cleanupCloudEnv`), the `marsInfra` call to the mars `infra-*` commands that hold every -infra repo git step (luthersystems/mars `docs/infra-repo.md`), and tfvar access (`getTfVar`, `mustGetTfVar`).

`tf/utils.sh` provides: `tfInit`, `tfPlan`, `tfApply`, `tfDestroy` wrappers that use Mars CLI. Also handles workspace setup, auto-vars copying, and plugin caching.

## Commands

### Terraform

```bash
# Plan (from within a stage directory, e.g. tf/cloud-provision)
cd tf/cloud-provision && bash ../plan.sh

# Apply (plans + applies + git commits + pushes to infra remote)
cd tf/cloud-provision && bash ../apply.sh

# Destroy
cd tf/cloud-provision && bash ../destroy.sh

# Enable debug logging
TF_LOG=DEBUG bash ../plan.sh
```

### Ansible (via GitHub Actions or locally)

```bash
# run-ansible.sh <playbook> <environment> <check_mode> <verbosity>
bash run-ansible.sh ansible/app.yaml default false 0

# Check mode (dry run) with verbose output
bash run-ansible.sh ansible/app.yaml default true 2
```

### Testing

```bash
# Validate GCP inspector IAM bindings (pass the principal set to require the WIF binding)
./test-inspector-iam.sh <gcp_project_id> <short_project_id> [<inspector_wif_principal_set>]
```

There is no general test suite. Validation happens through `terraform plan` (dry run), Ansible `--check` mode, and the inspector IAM test script.

The `tests/` scripts run in CI (`.github/workflows/validate.yml`). The ones that reach the -infra repo or run the stage scripts (`test-infra-push.sh`, `test-prepare-custom-stack.sh`, `test-plan-all.sh`, `test-apply-scripts.sh`, `test-drift-check.sh`, `test-drift-refresh-preflight-skip.sh`) need `MARS_BIN` set to a mars build with the `infra-*` and stage commands (v0.149.0+), for example `go build -o /tmp/mars ./cmd/mars` in a luthersystems/mars checkout; the git rules themselves are tested in mars (`internal/infrarepo`).

## CI/CD

GitHub Actions workflow (`.github/workflows/deploy.yml`):
- Triggers on push to `main` when `version.yaml` changes, or manual dispatch
- Uses AWS OIDC authentication (no static credentials)
- Required repository variables: `AWS_ROLE_ARN`, `AWS_REGION`
- Runs `run-ansible.sh` with configurable playbook, environment, check mode, and verbosity

## Key Files

| File | Purpose |
|------|---------|
| `shell_utils.sh` | Cloud detection, credential management, git helpers |
| `tf/utils.sh` | Terraform wrapper functions (init/plan/apply/destroy) |
| `tf/run-with-creds.sh` | Mars CLI credential injection wrapper |
| `mars-stages.yaml` | The stages and output file names for the mars stage commands (`plan-all`, `plan-stage`, `apply-stage`; mars v0.149.0+, mars `docs/stages.md`). The file names are the ones ui-core and reliable read; do not rename them (#114) |
| `tf/stages.sh` | `marsStages` and the per-stage setup the scripts share (stage files, credentials, -infra git steps around an apply) |
| `tf/stage-setup.sh` | Setup hook of `mars-stages.yaml`: stage files and bootstrap preflight for each stage mars runs |
| `tf/plan-all.sh`, `tf/plan.sh` | Entrypoints over `mars plan-all` and `mars plan-stage` |
| `tf/drift-check.sh` | Wrapper over `mars drift-check`: check a plan file for resource drift, write drift.json |
| `tf/drift-refresh.sh` | Refresh-only plan + drift check (`mars plan-stage --refresh-only --check-drift --strict`) |
| `tf/apply-with-outputs.sh` | Apply + capture terraform outputs (simple or drift-checked; `mars apply-stage --outputs`) |
| `tf/apply-plan.sh` | Apply saved .tfplan file + capture outputs (`mars apply-stage --plan`) |
| `tf/auto-vars/common.auto.tfvars.json` | Shared Terraform variables across stages, with the cloud credentials. ui-core writes it at deploy time; git does not track it (#160) |
| `ansible/inventories/default/group_vars/all/env.yaml` | Core Ansible environment config |
| `ansible/inventories/default/group_vars/all/version.yaml` | Version tracking (triggers CI deploys) |
| `.mars-version` | Pinned Mars CLI version |
| `mars` | Mars CLI executable wrapper. Runs the container as the caller's uid (mars v0.147.0+), except ansible commands (mars#367), `MARS_SHELL=true`, a pin that is not a release at or after v0.147.0 (including `latest`), and rootless Docker, userns-remap or podman, which run as root (#187) |

## Conventions

- Terraform modules sourced from `github.com/luthersystems/tf-modules.git` with pinned `?ref=vX.Y.Z` tags
- Sensitive variables marked with `sensitive = true` in Terraform
- Git identity: `Luther DevBot <devbot@luthersystems.com>` for automated commits
- `secrets/` directory is gitignored; deploy keys go in `secrets/infra_deploy_key.pem`
- Two git remotes: `origin` (template repo) and `infra` (customer infrastructure repo, configured via `repo_clone_ssh_url` tfvar)
- **Bash `SCRIPT_DIR`**: Always use `${BASH_SOURCE[0]}` (not `$0`) when computing `SCRIPT_DIR`. Scripts like `bootstrap.sh` are sourced (`. bootstrap.sh`) by `utils.sh`, so `$0` resolves to the *caller* and clobbers the parent's `SCRIPT_DIR`. Correct pattern: `SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"`

## Skills

Claude Code skills are prescriptive SOPs in `.claude/skills/<name>/SKILL.md`. Invoke with `/<name>`.

| Skill | Purpose |
|-------|---------|
| `/implement` | Foundation skill for any code change (TF, scripts, Ansible, docs) |
| `/verify` | CI gate: bash -n, shellcheck, terraform validate, JSON/YAML validation |
| `/pr` | Ship workflow: verify, push, create PR with summary and test plan |
| `/pickup-issue` | Full lifecycle: read issue, implement, verify, PR |
| `/add-terraform-resource` | Add a TF resource to the correct stage |
| `/add-cloud-resource` | Add dual-cloud resource pair (AWS + GCP) following inspector.tf pattern |
| `/terraform-plan` | Run `cd tf/<stage> && bash ../plan.sh` |
| `/terraform-apply` | Run `cd tf/<stage> && bash ../apply.sh` (plan + apply + commit + push) |
| `/run-ansible` | Execute a playbook locally or via CI dispatch |
| `/add-test` | Add integration test following tests/test-prepare-custom-stack.sh pattern |
| `/release` | Bump version.yaml to trigger CI deploy, monitor deployment |

### Skill Composition

Skills chain together for complex workflows:

```
/pickup-issue -> /implement -> /verify -> /pr
/implement -> /add-terraform-resource or /add-cloud-resource (for TF changes)
/add-cloud-resource extends /add-terraform-resource with dual-cloud pattern
/release -> /pr -> /verify (then monitors CI)
/terraform-plan, /terraform-apply, /run-ansible are standalone operations
```
