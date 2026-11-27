# The panel previews a change to this deployment and never applies it: a person runs the apply as
# the deployer. The control plane makes the preview for the panel, and it runs as
# cito-previewer, which can read the project and writes only a preview's own files, so the
# grant cannot change infrastructure even if its token leaks.

resource "google_service_account" "previewer" {
  account_id = "cito-previewer"
  depends_on = [google_project_service.apis]
}

resource "google_project_iam_member" "previewer" {
  for_each = toset(["roles/viewer", "roles/iam.securityReviewer"])
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.previewer.email}"
}

# Apart from the for_each above: a custom role's ID is known only once it exists.
resource "google_project_iam_member" "previewer_runs" {
  project = var.project_id
  role    = google_project_iam_custom_role.previewer.id
  member  = "serviceAccount:${google_service_account.previewer.email}"
}

# roles/config.agent without what a preview of a GCS source does not need: it also holds
# config.deployments.updateState and deleteState, the Cloud Build repository reads, and storage.*
# on every bucket of the project. roles/viewer covers its other reads.
resource "google_project_iam_custom_role" "previewer" {
  role_id     = "citoPreviewer"
  title       = "cito previewer"
  description = "What Infrastructure Manager needs to run a preview as this account, and no write to the deployment's state."
  permissions = [
    "config.artifacts.import",
    "config.deployments.getLock",
    "config.deployments.getState",
    "config.previews.upload",
    "config.revisions.getState",
    "logging.logEntries.create",
  ]
}

# The preview's own files, in Infrastructure Manager's bucket of this region, which its first
# apply made. Cloud Build rewrites a preview's log object as the log grows, which needs delete.
resource "google_project_iam_custom_role" "previewer_artifacts" {
  role_id     = "citoPreviewerArtifacts"
  title       = "cito previewer artifacts"
  description = "Write and read objects in Infrastructure Manager's bucket, for a preview's run."
  permissions = [
    "storage.buckets.get", "storage.objects.create", "storage.objects.delete", "storage.objects.get",
    "storage.objects.list",
  ]
}

resource "google_project_iam_member" "previewer_artifacts" {
  project = var.project_id
  role    = google_project_iam_custom_role.previewer_artifacts.id
  member  = "serviceAccount:${google_service_account.previewer.email}"
  condition {
    title      = "Infrastructure Manager's bucket"
    expression = "resource.name.startsWith(\"projects/_/buckets/${local.number}-${var.region}-blueprint-config\")"
  }
}

# A preview reads the cache bucket's settings, which roles/viewer leaves out. Its IAM policy
# comes with roles/iam.securityReviewer. No object reads: cache objects are the jobs' data.
resource "google_project_iam_custom_role" "previewer_bucket" {
  role_id     = "citoPreviewerBucket"
  title       = "cito previewer bucket"
  description = "Read a bucket's settings, for a preview's refresh of the cache bucket."
  permissions = ["storage.buckets.get"]
}

resource "google_storage_bucket_iam_member" "previewer_cache" {
  bucket = google_storage_bucket.cache.name
  role   = google_project_iam_custom_role.previewer_bucket.id
  member = "serviceAccount:${google_service_account.previewer.email}"
}

resource "google_project_iam_custom_role" "panel_previews" {
  role_id     = "citoPanelPreviews"
  title       = "cito panel previews"
  description = "Create and read Infrastructure Manager previews, and read deployments. No apply."
  permissions = [
    "config.deployments.get",
    # A preview of a change to a deployment locks it and reads its state as the caller. A lock
    # stops an apply until it is released; it changes nothing.
    "config.deployments.getLock",
    "config.deployments.getState",
    "config.deployments.lock",
    "config.deployments.unlock",
    "config.deployments.list",
    "config.previews.create",
    "config.previews.get",
    "config.previews.list",
    "config.previews.export",
    "config.resourcechanges.get",
    "config.resourcechanges.list",
  ]
}

resource "google_project_iam_member" "control_previews" {
  project = var.project_id
  role    = google_project_iam_custom_role.panel_previews.id
  member  = "serviceAccount:${local.control}"
}

resource "google_service_account_iam_member" "control_acts_as_previewer" {
  service_account_id = google_service_account.previewer.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${local.control}"
}
