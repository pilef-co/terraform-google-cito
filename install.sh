#!/bin/bash
# Install or upgrade cito in a project with Infrastructure Manager, as the gcloud account that runs
# it. Run it in a terminal with gcloud, jq and curl, signed in as an Owner of the project:
#
#   curl -fsS https://raw.githubusercontent.com/pilef-co/terraform-google-cito/main/install.sh |
#     bash -s PROJECT REGION [VERSION]
#
# Without PROJECT and REGION it reads CITO_PROJECT and CITO_REGION, else asks for them.
#
# It enables the APIs Infrastructure Manager needs, makes the cito-deployer account the apply runs
# as, and applies the module at tag VERSION of github.com/pilef-co/terraform-google-cito, the
# newest without it. A first install makes the account that runs it the panel's admin; on an
# existing install it keeps the deployment's inputs, so the panel's Settings screen gives this
# command, with the version it previewed, as the upgrade.
#
# From a checkout, CITO_MODULE=DIR IMAGE_TAG=TAG applies the module in DIR instead of a release,
# with the images tagged TAG.
set -euo pipefail

bootstrap_only=false
upgrade_only=false
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bootstrap-only) bootstrap_only=true; shift ;;
    --upgrade-only) upgrade_only=true; shift ;;
    *) break ;;
  esac
done
usage='usage: install.sh PROJECT REGION [VERSION], or set CITO_PROJECT and CITO_REGION'
for tool in gcloud jq curl; do
  command -v "$tool" >/dev/null || { echo "install.sh needs $tool" >&2; exit 1; }
done
A=$(gcloud config get account 2>/dev/null)
[ -n "$A" ] || { echo 'gcloud has no account: run gcloud auth login' >&2; exit 1; }
domain=$(echo "${A#*@}" | tr '[:upper:]' '[:lower:]')
case $domain in
  gmail.com | googlemail.com)
    echo "cito does not install as a personal Google account ($A)." \
      "Run gcloud auth login with your organization's account." >&2
    exit 1 ;;
esac

# ask PROMPT [DEFAULT] reads the terminal, as curl | bash gives stdin to bash. No terminal, no value.
ask() {
  (: </dev/tty) 2>/dev/null || return 0
  local v
  read -rp "$1${2:+ [$2]}: " v </dev/tty || true
  echo "${v:-${2:-}}"
}
P=${1:-${CITO_PROJECT:-}}
[ -n "$P" ] || P=$(ask 'Project ID' "$(gcloud config get project 2>/dev/null)")
R=${2:-${CITO_REGION:-}}
[ -n "$R" ] || R=$(ask Region)
: "${P:?$usage}" "${R:?$usage}"
REPO=${CITO_RELEASES:-https://github.com/pilef-co/terraform-google-cito}
if [ "$bootstrap_only" = true ]; then
  V=
elif [ -n "${CITO_MODULE:-}" ]; then
  V=${IMAGE_TAG:?CITO_MODULE needs IMAGE_TAG}
  SOURCE=("--local-source=$CITO_MODULE")
else
  # The newest vX.Y.Z tag, from the list of refs git reads before a fetch.
  V=${3:-$(curl -fsS "$REPO/info/refs?service=git-upload-pack" |
    grep -ao 'refs/tags/v[0-9]*\.[0-9]*\.[0-9]*$' | sed 's,^refs/tags/,,' | sort -uV | tail -1)}
  : "${V:?no release tag in $REPO}"
  SOURCE=("--git-source-repo=$REPO" "--git-source-ref=$V")
fi
DEPLOYER=${CITO_DEPLOYER:-cito-deployer}
D=$DEPLOYER@$P.iam.gserviceaccount.com
DEP=projects/$P/locations/$R/deployments/cito
export CLOUDSDK_CORE_DISABLE_PROMPTS=1

echo "Enabling the APIs Infrastructure Manager needs in $P"
# Compute and billing too: the plan reads the region's zones and checks billing is on.
gcloud services enable config.googleapis.com cloudresourcemanager.googleapis.com \
  compute.googleapis.com iam.googleapis.com cloudbilling.googleapis.com --project="$P"

echo "Granting $D the roles the apply needs"
gcloud iam service-accounts describe "$D" --project="$P" >/dev/null 2>&1 ||
  gcloud iam service-accounts create "$DEPLOYER" --project="$P"
# What the plan creates, and the grants it gives. Cloud Run also checks the deployer's access to
# private images in this project before it creates a service or job.
for role in config.admin config.agent serviceusage.serviceUsageAdmin iam.serviceAccountAdmin \
  iam.serviceAccountUser iam.roleAdmin resourcemanager.projectIamAdmin run.admin \
  cloudtasks.admin cloudscheduler.admin bigquery.admin secretmanager.admin \
  parametermanager.admin iap.admin orgpolicy.policyViewer compute.viewer storage.admin \
  artifactregistry.reader; do
  # A new account takes a few seconds to be found.
  for try in 1 2 3 4 5; do
    gcloud projects add-iam-policy-binding "$P" --member="serviceAccount:$D" \
      --role="roles/$role" --condition=None >/dev/null && break
    [ "$try" = 5 ] && exit 1
    sleep 5
  done
done

[ "$bootstrap_only" = false ] || exit 0

inputs=$(mktemp)
trap 'rm -f "$inputs" "$inputs.json" "$inputs.err" "$inputs.after"' EXIT
# In a project made minutes ago, the read is denied until the new API and the owner's grant reach
# every server, so a denial counts only after a minute of tries.
for try in 1 2 3 4 5 6 7; do
  if gcloud infra-manager deployments describe "$DEP" --project="$P" --format=json \
    >"$inputs.json" 2>"$inputs.err"; then
    found=yes
    break
  elif grep -q NOT_FOUND "$inputs.err"; then
    found=no
    break
  elif ! grep -q PERMISSION_DENIED "$inputs.err" || [ "$try" = 7 ]; then
    # Any other failure, such as a lasting denial, must not turn an upgrade into a first install.
    cat "$inputs.err" >&2
    exit 1
  fi
  sleep 10
done
if [ "$found" = yes ]; then
  echo "Upgrading cito in $P, $R, to $V"
  # The deployment's inputs, but its image tag: the release's own goes with its module. JSON
  # values are HCL too.
  jq -r '.terraformBlueprint.inputValues // {} | del(.image_tag) | to_entries[]
    | "\(.key) = \(.value.inputValue | tojson)"' "$inputs.json" >"$inputs"
else
  if [ "$upgrade_only" = true ]; then
    echo 'Upgrade requires an existing Infrastructure Manager installation' >&2
    exit 1
  fi
  echo "Installing cito $V into $P, $R"
  # A reinstall's queue takes a new name: Cloud Tasks keeps a deleted queue's for days.
  printf 'project_id = "%s"\nregion = "%s"\n' "$P" "$R" >"$inputs"
  if [ -n "${CITO_ADMINS:-}" ]; then
    admins=$(jq -ce 'if type == "array" then . else error("CITO_ADMINS must be an array") end' <<<"$CITO_ADMINS")
    printf 'admins = %s\n' "$admins" >>"$inputs"
  else
    case "$A" in
      *.gserviceaccount.com) echo "set CITO_ADMINS explicitly for a fresh CI install (use [] for e2e)" >&2; exit 1 ;;
    esac
    printf 'admins = ["user:%s"]\n' "$A" >>"$inputs"
    printf 'panel_domain = "%s"\n' "$domain" >>"$inputs"
  fi
  printf 'queue_suffix = "%s"\n' "$(date -u +%y%m%d%H%M)" >>"$inputs"
  if [ -n "${CITO_INPUTS_FILE:-}" ]; then cat "$CITO_INPUTS_FILE" >>"$inputs"; fi
fi

# A release's module names its own images; the repository's names none.
[ -z "${CITO_MODULE:-}" ] || printf 'image_tag = "%s"\n' "$V" >>"$inputs"

if [ -n "${CITO_PREVIEW_ID:-}" ]; then
  preview=projects/$P/locations/$R/previews/$CITO_PREVIEW_ID
  echo "Preview: $preview" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
  gcloud infra-manager previews create "$preview" --project="$P" --deployment="$DEP" \
    --preview-mode=DEFAULT --labels=cito_preview=main-upgrade \
    --service-account="projects/$P/serviceAccounts/cito-previewer@$P.iam.gserviceaccount.com" \
    "${SOURCE[@]}" --inputs-file="$inputs"
  state=$(gcloud infra-manager previews describe "$preview" --project="$P" --format='value(state)')
  [ "$state" = SUCCEEDED ] || { echo "Preview failed: $state" >&2; exit 1; }
  echo 'Preview: SUCCEEDED; source and inputs shared with apply' >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
fi

# CI holds its per-installation concurrency slot through preview, apply and verification. Check
# main again here: a newer commit can arrive during the remote preview or image builds.
if [ -n "${CITO_EXPECTED_SHA:-}" ]; then
  head=$(gh api "repos/${GITHUB_REPOSITORY:?}/commits/main" --jq .sha)
  if [ "$head" != "$CITO_EXPECTED_SHA" ]; then
    echo "Skipped superseded commit $CITO_EXPECTED_SHA; main is $head" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
    echo 'superseded=true' >>"${GITHUB_OUTPUT:?}"
    exit 0
  fi
fi

echo "Infrastructure Manager applies the plan as $D, in about 5 minutes"
gcloud infra-manager deployments apply "$DEP" \
  --project="$P" --service-account="projects/$P/serviceAccounts/$D" \
  "${SOURCE[@]}" --inputs-file="$inputs"

if [ "$upgrade_only" = true ]; then
  gcloud infra-manager deployments describe "$DEP" --project="$P" --format=json >"$inputs.after"
  before=$(jq -cS '.terraformBlueprint.inputValues | del(.image_tag)' "$inputs.json")
  after=$(jq -cS '.terraformBlueprint.inputValues | del(.image_tag)' "$inputs.after")
  [ "$before" = "$after" ] || { echo 'Installation inputs changed during upgrade' >&2; exit 1; }
  echo 'Apply: completed; existing installation inputs preserved' >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
fi

# What runs and holds data, not the grants and APIs between them.
echo "Deployed in $P:"
gcloud infra-manager resources list --project="$P" \
  --revision="$(gcloud infra-manager deployments describe "$DEP" --project="$P" --format='value(latestRevision)')" \
  --format='value(terraformInfo.type,terraformInfo.id)' |
  awk -F'\t' '$1 !~ /_iam_|project_service|^random_|^time_|terraform_data|_version$|bigquery_job|custom_role/ {
    t = $1; sub(/^google_/, "", t); n = split($2, id, "/"); printf "  %-28s %s\n", t, id[n] }' | sort ||
  echo "  (could not list them: see What the install creates in the docs)"

N=$(gcloud projects describe "$P" --format='value(projectNumber)')
echo "Panel: https://cito-panel-$N.$R.run.app"
