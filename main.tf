# The core of one install: receiver, control plane, panel, queue, schedule, error runner, job
# history dataset, cache bucket, cito.yaml, and the accounts and grants they run with. No
# network: runner VMs go into a subnet that already exists.

data "google_project" "this" {}

locals {
  number = data.google_project.this.number
  # One install per project, the one whose jobs name no env=: webhook.Service names it cito, the
  # control plane's env is default. The accounts, roles, secrets and receiver are one per project.
  env     = "default"
  service = "cito"
  dataset = replace(local.service, "-", "_")
  queue   = var.queue_suffix == "" ? local.service : "${local.service}-${var.queue_suffix}"
  # Cloud Run's deterministic URLs, known before the services exist. CITO_URL is also the
  # audience every OIDC token to the control plane is checked against.
  url          = "https://${local.service}-${local.number}.${var.region}.run.app"
  panel_url    = "https://${local.service}-panel-${local.number}.${var.region}.run.app"
  receiver_url = "https://cito-webhook-${local.number}.${var.region}.run.app"

  labels = { cito_env = local.env }
  zones  = length(var.zones) > 0 ? var.zones : slice(sort(data.google_compute_zones.region.names), 0, 3)
}

data "google_compute_zones" "region" {
  region = var.region
}

# What the control plane's /readyz checks, and orgpolicy.
resource "google_project_service" "apis" {
  for_each = toset([
    "artifactregistry.googleapis.com",
    "bigquery.googleapis.com",
    "cloudbilling.googleapis.com",
    "cloudscheduler.googleapis.com",
    "cloudtasks.googleapis.com",
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "iap.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "orgpolicy.googleapis.com",
    "parametermanager.googleapis.com",
    "run.googleapis.com",
    "secretmanager.googleapis.com",
    "storage.googleapis.com",
    "sts.googleapis.com",
  ])
  service            = each.value
  disable_on_destroy = false
  depends_on         = [terraform_data.preflight]
}

# Accounts

resource "google_service_account" "sa" {
  for_each   = toset(["controlplane", "runner", "error-runner", "webhook", "panel"])
  account_id = "cito-${each.value}"
  depends_on = [google_project_service.apis]
}

locals {
  control  = google_service_account.sa["controlplane"].email
  runner   = google_service_account.sa["runner"].email
  error_sa = google_service_account.sa["error-runner"].email
  webhook  = google_service_account.sa["webhook"].email
  panel_sa = google_service_account.sa["panel"].email
}

# networkUser on the whole project lets runner VMs into any subnet of the install's own project.
# A subnet elsewhere needs grants its owner gives by hand.
resource "google_project_iam_member" "control" {
  for_each = toset([
    "roles/compute.instanceAdmin.v1",
    "roles/compute.networkUser",
    "roles/orgpolicy.policyViewer",
    "roles/cloudscheduler.viewer",
    "roles/monitoring.viewer",
    "roles/logging.viewer",
    "roles/bigquery.jobUser",
    "roles/parametermanager.parameterViewer",
    "roles/parametermanager.parameterVersionAdder",
  ])
  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${local.control}"
}

resource "google_service_account_iam_member" "control_acts_as" {
  for_each           = { control = "controlplane", runner = "runner" }
  service_account_id = google_service_account.sa[each.value].name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${local.control}"
}

# Settings and /readyz read which team project's Compute Engine Service Agent may run VMs as the
# runner account.
resource "google_service_account_iam_member" "control_reads_runner" {
  service_account_id = google_service_account.sa["runner"].name
  role               = "roles/iam.serviceAccountViewer"
  member             = "serviceAccount:${local.control}"
}

resource "google_service_account_iam_member" "control_signs" {
  service_account_id = google_service_account.sa["controlplane"].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${local.control}"
}

resource "google_project_iam_member" "webhook_enqueues" {
  project = var.project_id
  role    = "roles/cloudtasks.enqueuer"
  member  = "serviceAccount:${local.webhook}"
}

resource "google_service_account_iam_member" "webhook_acts_as" {
  service_account_id = google_service_account.sa["webhook"].name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${local.webhook}"
}

# IAM takes up to a couple of minutes to grant what it has just recorded, and a control plane that
# cannot read cito.yaml does not start, so a first install's services wait for their grants.
resource "time_sleep" "grants" {
  create_duration = "90s"
  depends_on = [
    google_project_iam_member.control,
    google_project_iam_member.webhook_enqueues,
    google_secret_manager_secret_iam_member.secrets,
  ]
}

# The App's secrets. The ID and key start as "unset", which the control plane reports as "GitHub
# App not connected". Connect GitHub on the panel adds a version to each, and the control plane
# reads them mounted as files, at their latest version. The App's private key never passes through
# Terraform.
#
# ponytail: the webhook secret is made here, so the receiver starts with the value it keeps, and it
# is in the state. Connect GitHub sets it on the App (PATCH /app/hook/config). A secret made
# outside Terraform would keep it out of the state.

resource "google_secret_manager_secret" "app" {
  for_each  = toset(["cito-github-app-id", "cito-github-app-private-key", "cito-github-webhook-secret"])
  secret_id = each.value
  replication {
    auto {}
  }
  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_version" "unset" {
  for_each    = toset(["cito-github-app-id", "cito-github-app-private-key"])
  secret      = google_secret_manager_secret.app[each.value].id
  secret_data = "unset"
}

resource "random_password" "webhook" {
  length  = 40
  special = false
}

resource "google_secret_manager_secret_version" "webhook" {
  secret      = google_secret_manager_secret.app["cito-github-webhook-secret"].id
  secret_data = random_password.webhook.result
}

locals {
  id_secret   = google_secret_manager_secret.app["cito-github-app-id"].secret_id
  key_secret  = google_secret_manager_secret.app["cito-github-app-private-key"].secret_id
  hook_secret = google_secret_manager_secret.app["cito-github-webhook-secret"].secret_id
}

# The receiver reads only the webhook secret. The control plane also adds the App's ID and key,
# when an admin connects it.
resource "google_secret_manager_secret_iam_member" "secrets" {
  for_each = {
    control_id       = [local.id_secret, local.control, "secretAccessor"]
    control_key      = [local.key_secret, local.control, "secretAccessor"]
    control_hook     = [local.hook_secret, local.control, "secretAccessor"]
    webhook_hook     = [local.hook_secret, local.webhook, "secretAccessor"]
    control_adds_id  = [local.id_secret, local.control, "secretVersionAdder"]
    control_adds_key = [local.key_secret, local.control, "secretVersionAdder"]
  }
  secret_id = each.value[0]
  role      = "roles/secretmanager.${each.value[2]}"
  member    = "serviceAccount:${each.value[1]}"
}

# Queue and schedule

resource "google_cloud_tasks_queue" "queue" {
  name     = local.queue
  location = var.region
  retry_config {
    max_attempts = 14
  }
  rate_limits {
    max_concurrent_dispatches = 50
  }
  depends_on = [google_project_service.apis]
}

resource "google_cloud_tasks_queue_iam_member" "control" {
  for_each = toset(["roles/cloudtasks.enqueuer", "roles/cloudtasks.viewer", "roles/cloudtasks.taskDeleter"])
  name     = google_cloud_tasks_queue.queue.name
  location = var.region
  role     = each.value
  member   = "serviceAccount:${local.control}"
}

resource "google_cloud_scheduler_job" "reconcile" {
  name     = "${local.service}-reconcile"
  region   = var.region
  schedule = "* * * * *"
  http_target {
    uri         = "${local.url}/cron/reconcile"
    http_method = "POST"
    oidc_token {
      service_account_email = local.control
      audience              = local.url
    }
  }
  depends_on = [google_service_account_iam_member.control_acts_as]
}

# Job history: the dataset, and the tables and views of history.sql.

resource "google_bigquery_dataset" "history" {
  dataset_id = local.dataset
  # An uninstall takes the job history with it.
  delete_contents_on_destroy = true
  location                   = var.region
  labels                     = local.labels
  depends_on                 = [google_project_service.apis]
}

# ponytail: the tables and views come from a query job that runs again when history.sql changes.
# Once the control plane applies its own schema at start-up, this job goes.
locals {
  history = templatefile("${path.module}/history.sql", { ds = "${var.project_id}.${local.dataset}" })
}

# A job ID is never free again, also after an uninstall, so a new one comes with each new script.
resource "random_id" "history" {
  byte_length = 6
  keepers     = { sql = sha1(local.history) }
}

resource "google_bigquery_job" "history" {
  job_id   = "cito-history-${random_id.history.hex}"
  location = var.region
  query {
    query          = local.history
    use_legacy_sql = false
    # A script of DDL statements takes neither.
    create_disposition = ""
    write_disposition  = ""
  }
  depends_on = [google_bigquery_dataset.history]
}

resource "google_bigquery_dataset_iam_member" "control" {
  dataset_id = google_bigquery_dataset.history.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = "serviceAccount:${local.control}"
}

# The cache bucket. Every runner VM downloads cito-runner from it, through a URL the control plane
# signs, and cache jobs keep their cache in it. No soft delete or versioning: they would keep
# expired cache data and charge for it.

resource "google_storage_bucket" "cache" {
  name                        = "cache-${local.number}-${local.env}"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  # uninstall.sh releases the temporary holds on the release objects first.
  force_destroy = true
  labels        = local.labels
  soft_delete_policy {
    retention_duration_seconds = 0
  }
  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age            = 14
      matches_prefix = ["repos/"]
    }
  }
  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age            = 3
      matches_prefix = ["staging/", "vms/seals/", "runner-configs/"]
    }
  }
  lifecycle_rule {
    action {
      type = "AbortIncompleteMultipartUpload"
    }
    condition {
      age            = 3
      matches_prefix = ["staging/"]
    }
  }
  depends_on = [google_project_service.apis]
}

resource "google_storage_bucket_iam_member" "cache_control" {
  bucket = google_storage_bucket.cache.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${local.control}"
}

# cito.yaml. Its first version only: after that it is the customer's, edited from the panel.

resource "google_parameter_manager_parameter" "config" {
  parameter_id = local.service
  format       = "YAML"
  depends_on   = [google_project_service.apis]
}

resource "google_parameter_manager_parameter_version" "first" {
  parameter            = google_parameter_manager_parameter.config.id
  parameter_version_id = "v1"
  parameter_data = yamlencode({
    admins  = [for m in var.admins : split(":", m)[1] if startswith(m, "user:")]
    install = {}
  })
  lifecycle {
    ignore_changes = [parameter_data]
  }
}
