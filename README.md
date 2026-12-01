# terraform-google-cito

cito runs your GitHub Actions jobs on short-lived Compute Engine VMs in your own Google Cloud
project. This Terraform module is the install. `install.sh` applies it with Infrastructure
Manager, so you need no Terraform state, backend or CLI of your own.

The module creates, in the project you install in:

- `cito-webhook`, the receiver of the GitHub App's webhooks, and `cito`, the control plane, which
  turns each queued job into a VM. Both are Cloud Run services.
- `cito-panel`, the panel, a Cloud Run service behind IAP.
- `cito-error`, a Cloud Run job that fails a job cito cannot run, with the reason.
- A Cloud Tasks queue, a Cloud Scheduler job, a BigQuery dataset of job history, a Cloud Storage
  bucket for the runner and the cache, the GitHub App's secrets, and `cito.yaml` in Parameter
  Manager.
- The service accounts these run as, and their roles.

It creates no network. Runner VMs go into a subnet you choose in the panel. The images come from
`prj-cito-images`, which anyone can read.

## Before you install

- A Google Cloud project with billing on.
- You are an Owner of the project, signed in to `gcloud` with your organization's Google account.
  The install refuses `gmail.com` and `googlemail.com` accounts.
- `gcloud`, `jq` and `curl`.
- Organization policies that let runner VMs launch: `compute.vmExternalIpAccess` allows an
  external IP on new VMs, `compute.trustedImageProjects` trusts `prj-cito-images`, and
  `compute.requireShieldedVm` is not enforced.
- A GitHub organization that you own.

## Install

```bash
curl -fsS https://raw.githubusercontent.com/pilef-co/terraform-google-cito/main/install.sh | bash
```

It asks for the project ID and the region. To skip the questions, run `bash -s PROJECT REGION` in
place of `bash`, or set `CITO_PROJECT` and `CITO_REGION`. It installs the newest release; add
`VERSION` after the region to install another one.

`install.sh`:

1. Enables the APIs Infrastructure Manager needs.
2. Creates the service account `cito-deployer` and grants it the roles the apply needs. These
   roles let it grant roles in the project, so treat `cito-deployer` like an owner.
3. Applies this module at the release's tag, as the Infrastructure Manager deployment `cito`,
   running as `cito-deployer`. A first install makes you the panel's admin, and lets your
   organization's domain sign in to the panel.
4. Prints the panel's URL. Open it to connect your GitHub organization and choose the subnet.

The plan stops before it creates anything when billing is off, `cito-deployer` lacks a role, or an
organization policy refuses what the install needs. The message names the cause. Fix it and run
the install again.

`install.sh` also reads these:

| Variable | Meaning |
|---|---|
| `CITO_ADMINS` | The panel's admins on a first install, as a JSON list, such as `["group:ops@example.com"]`. A service account that installs must set it |
| `CITO_INPUTS_FILE` | A file of more first-install inputs, in HCL |
| `CITO_DEPLOYER` | The ID of the account to create and grant, `cito-deployer` by default |

## Upgrade and roll back

In the panel, **Settings** shows **Preview upgrade** when a newer release exists. The preview
lists what changes and gives the command, the install with the version it previewed:

```bash
curl -fsS https://raw.githubusercontent.com/pilef-co/terraform-google-cito/VERSION/install.sh |
  bash -s PROJECT REGION VERSION
```

An older `VERSION` rolls back to it. The install keeps the deployment's inputs.

## Uninstall

```bash
curl -fsS https://raw.githubusercontent.com/pilef-co/terraform-google-cito/main/uninstall.sh |
  bash -s PROJECT REGION
```

It asks you to type the project ID, then deletes the deployment and everything it made, job history
included, the runner VMs, the panel's previews and `cito-deployer`. It keeps your network, the
APIs, Infrastructure Manager's buckets and the GitHub App. Delete the App on GitHub yourself.

After an uninstall, Google keeps some names for a while:

- A deleted queue's name, about 7 days. Each first install gives the queue a new name.
- A deleted service account's tokens, up to an hour. Wait an hour before you install again.
- A deleted custom role's ID, 37 days. Within 7 days, Terraform restores the role.

## Inputs

| Name | Meaning | Default |
|---|---|---|
| `project_id` | The project cito runs in | |
| `admins` | Who signs in to the panel and edits `cito.yaml` there: `user:EMAIL` or `group:EMAIL` | |
| `panel_domain` | The Workspace domain that may sign in to the panel, beside the admins. `cito.yaml` gives each person a role | `""` |
| `region` | Where the services, queue and job history are | `us-east1` |
| `zones` | The zones runner VMs launch in, all in `region`. Empty: the region's first three | `[]` |
| `queue_suffix` | Ends the queue's name. `install.sh` sets a new one on each first install | `""` |
| `registry` | Where the container images are | `us-east1-docker.pkg.dev/prj-cito-images/cito` |
| `image_tag` | The cito version of the images | the release's |
| `image_project` | Where the runner VM images are | `prj-cito-images` |
| `releases` | This repository. The panel offers its newest tag as the upgrade | this repository |

Infrastructure Manager runs Terraform 1.5.7, so the module needs nothing newer.

## Versions

The module has its own version. Each release installs one version of cito, through the default of
`image_tag`. [CHANGELOG.md](CHANGELOG.md) says what each release changes.

| Module | cito |
|---|---|
| v0.2.0 | v0.3.0 |
| v0.1.0 | v0.2.0 |

## Contributing

We develop the module in a private repository and copy each release here as one commit, with its
tag. Open an issue for a bug or a question. A pull request is welcome: we copy its change into our
repository by hand, and it comes back here with the next release.

## License

Apache License 2.0. See [LICENSE](LICENSE).
