terraform {
  required_version = ">= 1.7"
  required_providers { google = { source = "hashicorp/google"; version = "~> 5.0" } }
  backend "gcs" {
    bucket = "YOUR_TFSTATE_BUCKET"
    prefix = "gcp/mysql"
  }
}
provider "google" { project = var.project_id; region = var.primary_region }
