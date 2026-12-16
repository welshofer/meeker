variable "project_id" {
  type        = string
  description = "Existing Google Cloud / Firebase project ID for Meeker."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "GCP region for Cloud Run, Firestore, Artifact Registry, and Vertex AI Memory Bank."
}

variable "gemini_model" {
  type        = string
  default     = "gemini-4-hydrogen"
  description = "Default Gemini model for the ADK orchestrator."
}

variable "gcp_services" {
  type = list(string)
  default = [
    "aiplatform.googleapis.com",
    "run.googleapis.com",
    "cloudbuild.googleapis.com",
    "artifactregistry.googleapis.com",
    "firestore.googleapis.com",
    "firebase.googleapis.com",
    "identitytoolkit.googleapis.com",
    "speech.googleapis.com",
    "calendar-json.googleapis.com",
    "tasks.googleapis.com",
    "drive.googleapis.com",
    "docs.googleapis.com",
    "slides.googleapis.com",
    "sheets.googleapis.com",
    "secretmanager.googleapis.com",
  ]
}
