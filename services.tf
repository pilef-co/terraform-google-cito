# The three Cloud Run services and the error runner job. None is in a VPC: every call to the control
# plane carries a Google-signed token, which Cloud Run checks against run.invoker before the control
# plane checks it again in code.

resource "google_cloud_run_v2_job" "error_runner" {
  name                = "${local.service}-error"
  location            = var.region
  labels              = local.labels
  deletion_protection = false
  template {
    template {
      service_account = local.error_sa
      timeout         = "120s"
      max_retries     = 0
      containers {
        image = "${var.registry}/error-runner:${var.image_tag}"
        resources {
          limits = { cpu = "1", memory = "1Gi" }
        }
      }
    }
  }
  depends_on = [google_project_service.apis]
}

resource "google_cloud_run_v2_job_iam_member" "control_runs_error" {
  name     = google_cloud_run_v2_job.error_runner.name
  location = var.region
  role     = "roles/run.jobsExecutorWithOverrides"
  member   = "serviceAccount:${local.control}"
}

resource "google_cloud_run_v2_service" "control" {
  name                 = local.service
  location             = var.region
  labels               = local.labels
  ingress              = "INGRESS_TRAFFIC_ALL"
  invoker_iam_disabled = false
  deletion_protection  = false
  template {
    service_account = local.control
    timeout         = "1800s" # the tasks' dispatch deadline
    containers {
      image = "${var.registry}/controlplane:${var.image_tag}"
      dynamic "env" {
        for_each = {
          CITO_URL             = local.url
          CITO_ENV             = local.env
          CITO_QUEUE           = google_cloud_tasks_queue.queue.id
          CITO_ZONES           = join(" ", local.zones)
          CITO_RUNNER_SA       = local.runner
          CITO_ERROR_RUNNER    = google_cloud_run_v2_job.error_runner.id
          CITO_ERROR_RUNNER_SA = local.error_sa
          CITO_IMAGE_PROJECT   = var.image_project
          CITO_WEBHOOK_SA      = local.webhook
          CITO_DATASET         = local.dataset
          CITO_CACHE_BUCKET    = google_storage_bucket.cache.name
          CITO_PANEL_SA        = local.panel_sa
          # IAP on Cloud Run itself, with no load balancer: the control plane checks this form.
          CITO_IAP_AUDIENCE           = "/projects/${local.number}/locations/${var.region}/services/${local.service}-panel"
          GITHUB_APP_ID_FILE          = "/github/id/value"
          GITHUB_APP_PRIVATE_KEY_FILE = "/github/key/value"
          # Where Connect GitHub keeps the App it makes.
          GITHUB_APP_ID_SECRET          = google_secret_manager_secret.app["cito-github-app-id"].id
          GITHUB_APP_PRIVATE_KEY_SECRET = google_secret_manager_secret.app["cito-github-app-private-key"].id
          # What the panel's Settings screen previews, and as whom.
          # install.sh and uninstall.sh name the deployment cito.
          CITO_DEPLOYMENT   = "projects/${var.project_id}/locations/${var.region}/deployments/cito"
          CITO_PREVIEWER_SA = google_service_account.previewer.email
          CITO_RELEASES     = var.releases
        }
        content {
          name  = env.key
          value = env.value
        }
      }
      env {
        name = "GITHUB_WEBHOOK_SECRET"
        value_source {
          secret_key_ref {
            secret  = local.hook_secret
            version = "latest"
          }
        }
      }
      dynamic "volume_mounts" {
        for_each = toset(["id", "key"])
        content {
          name       = "app-${volume_mounts.value}"
          mount_path = "/github/${volume_mounts.value}"
        }
      }
    }
    # Read at their latest version each time, so connecting the App needs no new revision.
    dynamic "volumes" {
      for_each = { id = local.id_secret, key = local.key_secret }
      content {
        name = "app-${volumes.key}"
        secret {
          secret = volumes.value
          items {
            version = "latest"
            path    = "value"
          }
        }
      }
    }
  }
  depends_on = [
    google_secret_manager_secret_version.unset,
    google_secret_manager_secret_version.webhook,
    google_parameter_manager_parameter_version.first,
    time_sleep.grants,
  ]
}

# Cloud Tasks and Scheduler call with the control plane's own token, the receiver's tasks with the
# receiver's, and runner VMs, the error runner and the panel with their own.
resource "google_cloud_run_v2_service_iam_member" "control_invokers" {
  for_each = {
    for kind, account in google_service_account.sa :
    "cito-${kind}@${var.project_id}.iam.gserviceaccount.com" => account.email
  }
  name     = google_cloud_run_v2_service.control.name
  location = var.region
  role     = "roles/run.invoker"
  member   = "serviceAccount:${each.value}"
}

# The panel: IAP on the service, no load balancer, domain or certificate.

resource "google_project_service_identity" "iap" {
  provider   = google-beta
  service    = "iap.googleapis.com"
  depends_on = [google_project_service.apis]
}

resource "google_cloud_run_v2_service" "panel" {
  name                 = "${local.service}-panel"
  location             = var.region
  labels               = local.labels
  ingress              = "INGRESS_TRAFFIC_ALL"
  invoker_iam_disabled = false
  iap_enabled          = true
  deletion_protection  = false
  template {
    service_account = local.panel_sa
    scaling {
      max_instance_count = 2
    }
    containers {
      image = "${var.registry}/controlplane:${var.image_tag}"
      args  = ["panel"]
      env {
        name  = "CITO_URL"
        value = local.url
      }
    }
  }
  depends_on = [google_project_service.apis]
}

resource "google_cloud_run_v2_service_iam_member" "iap_invokes_panel" {
  name     = google_cloud_run_v2_service.panel.name
  location = var.region
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_project_service_identity.iap.email}"
}

resource "google_iap_web_cloud_run_service_iam_member" "admins" {
  for_each               = toset(var.admins)
  location               = var.region
  cloud_run_service_name = google_cloud_run_v2_service.panel.name
  role                   = "roles/iap.httpsResourceAccessor"
  member                 = each.value
}

# The rest of the organization, whose role cito.yaml gives: admins, a team's members, or none.
resource "google_iap_web_cloud_run_service_iam_member" "domain" {
  count                  = var.panel_domain == "" ? 0 : 1
  location               = var.region
  cloud_run_service_name = google_cloud_run_v2_service.panel.name
  role                   = "roles/iap.httpsResourceAccessor"
  member                 = "domain:${var.panel_domain}"
}

# The receiver: one per project, the only service GitHub calls. GitHub presents no Google token, so
# the invoker check is off; it checks GitHub's source ranges and the webhook signature itself.

resource "google_cloud_run_v2_service" "receiver" {
  name                 = "cito-webhook"
  location             = var.region
  ingress              = "INGRESS_TRAFFIC_ALL"
  invoker_iam_disabled = true
  deletion_protection  = false
  template {
    service_account = local.webhook
    scaling {
      max_instance_count = 5
    }
    containers {
      image = "${var.registry}/webhook:${var.image_tag}"
      resources {
        limits = { cpu = "1", memory = "512Mi" }
      }
      env {
        name  = "CITO_QUEUE_SUFFIX"
        value = var.queue_suffix
      }
      env {
        name = "GITHUB_WEBHOOK_SECRET"
        value_source {
          secret_key_ref {
            secret  = local.hook_secret
            version = "latest"
          }
        }
      }
    }
  }
  depends_on = [
    google_secret_manager_secret_version.webhook,
    time_sleep.grants,
  ]
}
