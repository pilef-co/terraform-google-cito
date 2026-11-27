output "panel_url" {
  description = "Sign in with an account admins names."
  value       = local.panel_url
}

output "receiver_url" {
  description = "The GitHub App's webhook URL."
  value       = "${local.receiver_url}/webhook"
}

output "control_plane_url" {
  value = local.url
}

output "connect_github" {
  description = "The panel connects the App: Health, Get started, Connect GitHub. By hand instead: these."
  value       = <<-EOT
    Webhook URL ${local.receiver_url}/webhook, webhook secret: gcloud secrets versions access latest --secret=${local.hook_secret} --project=${var.project_id}
    Then: gcloud secrets versions add ${local.id_secret} --data-file=id.txt --project=${var.project_id}
          gcloud secrets versions add ${local.key_secret} --data-file=app.pem --project=${var.project_id}
  EOT
}
