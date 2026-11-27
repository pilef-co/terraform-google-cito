#!/bin/bash
# Uninstall cito from a project, as the gcloud account that runs it. The panel's Settings screen
# previews what it deletes and gives this command:
#
#   curl -fsS https://raw.githubusercontent.com/pilef-co/terraform-google-cito/main/uninstall.sh |
#     bash -s PROJECT REGION
#
# It deletes the Infrastructure Manager deployment and all it made, job history too; the runner VMs
# the control plane launched; the panel's previews; and the cito-deployer account install.sh made.
# It keeps the network and subnet, the APIs, Infrastructure Manager's buckets and the GitHub App.
set -euo pipefail

yes_flag=false
args=()
for arg in "$@"; do
  case "$arg" in
    --yes) yes_flag=true ;;
    -*) echo "unknown option: $arg" >&2; exit 1 ;;
    *) args+=("$arg") ;;
  esac
done
set -- "${args[@]}"
P=${1:?usage: uninstall.sh [--yes] PROJECT REGION}
R=${2:?usage: uninstall.sh [--yes] PROJECT REGION}
DEP=projects/$P/locations/$R/deployments/cito
D=cito-deployer@$P.iam.gserviceaccount.com

# Piped into bash, the script is stdin: ask the terminal.
if [ "$yes_flag" = false ]; then
  read -r -p "Delete cito and its job history from $P? Type $P to go on: " yes </dev/tty
  [ "$yes" = "$P" ] || { echo "Stopped, nothing deleted"; exit 1; }
fi
export CLOUDSDK_CORE_DISABLE_PROMPTS=1

err=$(mktemp)
trap 'rm -f "$err"' EXIT
if gcloud infra-manager deployments describe "$DEP" --project="$P" >/dev/null 2>"$err"; then
  # The control plane puts a temporary hold on each release object it publishes, and a held object
  # stops the bucket's delete.
  N=$(gcloud projects describe "$P" --format='value(projectNumber)')
  gcloud storage objects update "gs://cache-$N-default/runner/**" --no-temporary-hold 2>/dev/null || true
  # Each panel save is a version of cito.yaml Terraform doesn't know, and a parameter with
  # versions can't be deleted. Terraform deletes its own, v1.
  gcloud parametermanager parameters versions list --parameter=cito --location=global \
    --project="$P" --filter='-name~/versions/v1$' --format='value(name.basename())' |
    xargs -r -I{} gcloud parametermanager parameters versions delete {} --parameter=cito \
      --location=global --project="$P" --quiet
  gcloud infra-manager deployments delete "$DEP" --project="$P" --delete-policy=DELETE --quiet
elif ! grep -q NOT_FOUND "$err"; then
  cat "$err" >&2
  exit 1
fi

# After the deployment, so its control plane launches no more.
gcloud compute instances list --project="$P" --filter='labels.cito_env=default' \
  --format='value(uri())' | xargs -r gcloud compute instances delete --quiet
gcloud infra-manager previews list --project="$P" --location="$R" \
  --filter='labels.cito_preview:*' --format='value(name)' |
  xargs -r -n1 gcloud infra-manager previews delete --quiet

if gcloud iam service-accounts describe "$D" --project="$P" >/dev/null 2>&1; then
  for role in $(gcloud projects get-iam-policy "$P" --flatten=bindings \
    --filter="bindings.members:serviceAccount:$D" --format='value(bindings.role)'); do
    gcloud projects remove-iam-policy-binding "$P" --member="serviceAccount:$D" \
      --role="$role" --condition=None >/dev/null
  done
  gcloud iam service-accounts delete "$D" --project="$P" --quiet
fi
echo "Uninstalled cito from $P. Delete the GitHub App on GitHub if no other install uses it."
