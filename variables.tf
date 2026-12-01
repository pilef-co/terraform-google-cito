variable "project_id" {
  description = "The project cito runs in."
  type        = string
}

variable "admins" {
  description = "Who IAP lets into the panel, and who edits cito.yaml there: user:a@example.com or group:g@example.com."
  type        = list(string)
  validation {
    condition     = alltrue([for m in var.admins : can(regex("^(user|group):", m))])
    error_message = "Each admin is user:EMAIL or group:EMAIL."
  }
}

variable "panel_domain" {
  description = "The Workspace domain IAP lets into the panel, beside the admins: cito.yaml then gives each person a role. Empty: the admins only."
  type        = string
  default     = ""
  validation {
    condition     = var.panel_domain == "" || can(regex("^[a-z0-9-]+(\\.[a-z0-9-]+)+$", var.panel_domain))
    error_message = "panel_domain is a domain, such as acme.com, or empty."
  }
  # A consumer domain is every Google account there is.
  validation {
    condition     = !contains(["gmail.com", "googlemail.com"], lower(var.panel_domain))
    error_message = "panel_domain cannot be gmail.com or googlemail.com: it would let in every Google account."
  }
}

variable "region" {
  description = "Where the services, queue and job history live."
  type        = string
  default     = "us-east1"
}

variable "zones" {
  description = "The zones runner VMs launch in, all inside region. Empty: the region's first three."
  type        = list(string)
  default     = []
}

variable "queue_suffix" {
  description = "Ends the Cloud Tasks queue's name, after a dash. Cloud Tasks keeps a deleted queue's name for about 7 days, so install.sh gives each first install a new one. Empty for installs made before it."
  type        = string
  default     = ""
  validation {
    condition     = can(regex("^[a-z0-9]{0,20}$", var.queue_suffix))
    error_message = "queue_suffix is up to 20 lowercase letters and digits."
  }
}

variable "registry" {
  description = "Where the controlplane, webhook and error-runner images are."
  type        = string
  default     = "us-east1-docker.pkg.dev/prj-cito-images/cito"
}

# release.sh sets the default to the release's version: module and images go together. From the
# repository, install.sh's IMAGE_TAG sets it.
variable "image_tag" {
  description = "One version for the three images."
  type        = string
  default     = "v0.3.0"
  validation {
    condition     = var.image_tag != ""
    error_message = "Set image_tag: a release's module sets it, an apply from the repository passes IMAGE_TAG to install.sh."
  }
}

variable "releases" {
  description = "The public git repository of this module's releases, one vX.Y.Z tag each. The panel offers the newest as the upgrade."
  type        = string
  default     = "https://github.com/pilef-co/terraform-google-cito"
}

variable "image_project" {
  description = "Where the runner VM images are."
  type        = string
  default     = "prj-cito-images"
}
