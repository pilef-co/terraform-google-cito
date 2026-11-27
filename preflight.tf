# Preflight: what would break the apply halfway is checked during the plan, so a failure creates
# nothing. gcloud infra-manager previews create runs the plan alone.
#
# The permission check applies only when the deployer runs the plan. A preview as the read-only
# previewer, or a person's own plan, would otherwise fail it for lacking what only an apply needs.

data "google_client_config" "current" {}

data "google_client_openid_userinfo" "me" {}

locals {
  deployer    = "cito-deployer@${var.project_id}.iam.gserviceaccount.com"
  is_deployer = data.google_client_openid_userinfo.me.email == local.deployer
  auth        = { Authorization = "Bearer ${data.google_client_config.current.access_token}", "Content-Type" = "application/json" }
  crm         = "https://cloudresourcemanager.googleapis.com/v1/projects/${var.project_id}"

  # One permission per kind of resource the apply creates.
  needs = [
    "serviceusage.services.enable",
    "iam.serviceAccounts.create",
    "iam.roles.create",
    "resourcemanager.projects.setIamPolicy",
    "run.services.create",
    "run.jobs.create",
    "cloudtasks.queues.create",
    "cloudscheduler.jobs.create",
    "bigquery.datasets.create",
    "secretmanager.secrets.create",
    "parametermanager.parameters.create",
  ]
}

data "http" "permissions" {
  url             = "${local.crm}:testIamPermissions"
  method          = "POST"
  request_headers = local.auth
  request_body    = jsonencode({ permissions = local.needs })
}

# The receiver and the panel answer the internet, and the control plane takes runner VMs from any
# network, so all three need ingress all.
data "http" "ingress" {
  url             = "${local.crm}:getEffectiveOrgPolicy"
  method          = "POST"
  request_headers = local.auth
  request_body    = jsonencode({ constraint = "constraints/run.allowedIngress" })
}

# Every resource of the install lives in var.region.
data "http" "locations" {
  url             = "${local.crm}:getEffectiveOrgPolicy"
  method          = "POST"
  request_headers = local.auth
  request_body    = jsonencode({ constraint = "constraints/gcp.resourceLocations" })
}

# Each admin is granted IAP access to the panel, which Domain Restricted Sharing can refuse.
data "http" "domains" {
  url             = "${local.crm}:getEffectiveOrgPolicy"
  method          = "POST"
  request_headers = local.auth
  request_body    = jsonencode({ constraint = "constraints/iam.allowedPolicyMemberDomains" })
}

# install.sh enables cloudbilling.googleapis.com, which this needs, before the plan.
data "http" "billing" {
  url             = "https://cloudbilling.googleapis.com/v1/projects/${var.project_id}/billingInfo"
  request_headers = local.auth
}

locals {
  granted = try(jsondecode(data.http.permissions.response_body).permissions, [])
  missing = setsubtract(local.needs, local.granted)

  ingress        = try(jsondecode(data.http.ingress.response_body).listPolicy, {})
  ingress_values = [for v in try(local.ingress.allowedValues, []) : trimprefix(v, "is:")]
  ingress_all = (
    try(local.ingress.allValues, "") != "DENY" &&
    (length(local.ingress_values) == 0 || contains(local.ingress_values, "all"))
  )

  # A value is a region, a zone, or a group: in:us-locations, in:us-east1-locations,
  # in:americas-locations. A region matches its own name, its zones, and the groups it is in.
  # ponytail: only the groups named here; a region allowed through another group is refused.
  locations = try(jsondecode(data.http.locations.response_body).listPolicy, {})
  location_groups = concat(
    [var.region, regex("^[a-z]+", var.region)],
    can(regex("^(us|northamerica|southamerica)-", var.region)) ? ["americas"] : [],
    startswith(var.region, "europe-") ? ["eu"] : [],
  )
  location_matches = {
    for kind in ["allowedValues", "deniedValues"] : kind => [
      for v in try(local.locations[kind], []) : v
      if contains(local.location_groups, trimsuffix(trimprefix(trimprefix(v, "in:"), "is:"), "-locations")) ||
      startswith(trimprefix(trimprefix(v, "in:"), "is:"), "${var.region}-")
    ]
  }
  region_allowed = (
    try(local.locations.allValues, "") != "DENY" &&
    length(local.location_matches.deniedValues) == 0 &&
    (length(try(local.locations.allowedValues, [])) == 0 || length(local.location_matches.allowedValues) > 0)
  )

  # ponytail: an allowed domain is a Workspace customer ID, which no API maps to an email without
  # the Admin SDK. Only a consumer account is refused for sure; any other admin is left to the apply.
  restricted = length(try(jsondecode(data.http.domains.response_body).listPolicy.allowedValues, [])) > 0
  consumer   = [for m in var.admins : m if can(regex("@(gmail|googlemail)\\.com$", lower(m)))]

  billing_enabled = try(jsondecode(data.http.billing.response_body).billingEnabled, false)
}

resource "terraform_data" "preflight" {
  lifecycle {
    precondition {
      condition     = alltrue([for d in [data.http.permissions, data.http.ingress, data.http.locations, data.http.domains] : d.status_code == 200])
      error_message = "Preflight could not read the project: enable cloudresourcemanager.googleapis.com, and give the deployer roles/orgpolicy.policyViewer. Answers: ${join(", ", [for d in [data.http.permissions, data.http.ingress, data.http.locations, data.http.domains] : d.status_code])}."
    }
    precondition {
      condition     = local.billing_enabled
      error_message = "Billing is off on ${var.project_id}, or the plan could not read it (answer ${data.http.billing.status_code}). Link a billing account to the project, and enable cloudbilling.googleapis.com."
    }
    precondition {
      condition     = !local.is_deployer || length(local.missing) == 0
      error_message = "${local.deployer} lacks: ${join(", ", sort(local.missing))}. Run install.sh again: it grants them."
    }
    precondition {
      condition     = local.ingress_all
      error_message = "The organization policy run.allowedIngress does not allow ingress all, which the receiver, the panel and the control plane need. Ask an organization admin for an exception on ${var.project_id}."
    }
    precondition {
      condition     = local.region_allowed
      error_message = "The organization policy gcp.resourceLocations does not allow ${var.region}. Install in an allowed region, or ask an organization admin to allow ${var.region} on ${var.project_id}."
    }
    precondition {
      condition     = !local.restricted || length(local.consumer) == 0
      error_message = "The organization policy iam.allowedPolicyMemberDomains refuses ${join(", ", local.consumer)} as a panel admin. Install as an account of the organization's domain, or ask an organization admin for an exception on ${var.project_id}."
    }
  }
}
