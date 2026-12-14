output "project_id" {
  value = var.project_id
}

output "region" {
  value = var.region
}

output "cloud_run_service_account" {
  value = google_service_account.cloud_run_sa.email
}

output "artifact_registry_url" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.meeker_repo.repository_id}"
}
