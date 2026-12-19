# Enable required Google Cloud, Vertex AI, Firebase, and Google Workspace APIs.
resource "google_project_service" "services" {
  for_each           = toset(var.gcp_services)
  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

# Dedicated least-privilege Service Account for Meeker Cloud Run service.
resource "google_service_account" "cloud_run_sa" {
  account_id   = "meeker-cloud-sa"
  display_name = "Meeker Cloud Run Runtime Service Account"
  project      = var.project_id
  depends_on   = [google_project_service.services]
}

locals {
  cloud_run_roles = toset([
    "roles/aiplatform.user",
    "roles/datastore.user",
    "roles/firebaseauth.viewer",
    "roles/speech.client",
    "roles/logging.logWriter",
    "roles/storage.objectAdmin",
    "roles/iam.serviceAccountTokenCreator",
  ])
}

resource "google_project_iam_member" "cloud_run_iam" {
  for_each = local.cloud_run_roles
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.cloud_run_sa.email}"
}

# Artifact Registry repository for Cloud Run container builds.
resource "google_artifact_registry_repository" "meeker_repo" {
  location      = var.region
  repository_id = "meeker"
  description   = "Meeker Cloud Run container images"
  format        = "DOCKER"
  project       = var.project_id
  depends_on    = [google_project_service.services]
}

# Default Cloud Firestore database (Native mode).
resource "google_firestore_database" "default" {
  project     = var.project_id
  name        = "(default)"
  location_id = var.region
  type        = "FIRESTORE_NATIVE"
  depends_on  = [google_project_service.services]

  lifecycle {
    ignore_changes = [location_id]
  }
}
