# ─────────────────────────────────────────────────────────────────────────────
# GCP MongoDB HA — Replica Set + Hot standby DR
# Primary: us-central1  |  DR: us-east1  |  n2-highmem-16
# ─────────────────────────────────────────────────────────────────────────────
locals {
  labels        = merge(var.labels, { cluster = var.cluster_name, env = var.environment })
  primary_zones = ["${var.primary_region}-a", "${var.primary_region}-b", "${var.primary_region}-c"]
  dr_zones      = ["${var.dr_region}-a", "${var.dr_region}-b", "${var.dr_region}-c"]
}

resource "google_compute_network" "mongo_vpc" {
  project = var.project_id; name = "${var.cluster_name}-vpc"; auto_create_subnetworks = false
}
resource "google_compute_subnetwork" "mongo_primary" {
  project = var.project_id; name = "${var.cluster_name}-primary-subnet"
  ip_cidr_range = var.primary_subnet_cidr; region = var.primary_region; network = google_compute_network.mongo_vpc.id
}
resource "google_compute_subnetwork" "mongo_dr" {
  project = var.project_id; name = "${var.cluster_name}-dr-subnet"
  ip_cidr_range = var.dr_subnet_cidr; region = var.dr_region; network = google_compute_network.mongo_vpc.id
}
resource "google_compute_firewall" "mongo_allow" {
  project = var.project_id; name = "${var.cluster_name}-allow"; network = google_compute_network.mongo_vpc.name
  allow { protocol = "tcp"; ports = ["27017"] }
  source_ranges = concat(var.allowed_source_ranges, [var.primary_subnet_cidr, var.dr_subnet_cidr])
  target_tags = ["mongo-node"]
}
resource "google_service_account" "mongo_sa" {
  project = var.project_id; account_id = "${var.cluster_name}-sa"; display_name = "MongoDB HA SA"
}
resource "google_project_iam_member" "mongo_gcs" {
  project = var.project_id; role = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.mongo_sa.email}"
}
resource "google_storage_bucket" "mongo_backup" {
  project = var.project_id; name = var.backup_bucket; location = "US"
  uniform_bucket_level_access = true; versioning { enabled = true }
  lifecycle_rule { action { type = "Delete" }; condition { age = 30 } }
  labels = local.labels
}

resource "google_compute_disk" "mongo_data_primary" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-data-${count.index}"; type = "pd-ssd"
  zone = local.primary_zones[count.index]; size = var.data_disk_size_gb; labels = local.labels
}
resource "google_compute_instance" "mongo_primary" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-primary-${count.index}"; machine_type = var.machine_type
  zone = local.primary_zones[count.index]; tags = ["mongo-node"]; labels = local.labels
  boot_disk { initialize_params { image = "ubuntu-os-cloud/ubuntu-2204-lts"; size = 100; type = "pd-ssd" } }
  attached_disk { source = google_compute_disk.mongo_data_primary[count.index].self_link; device_name = "mongo-data" }
  network_interface { subnetwork = google_compute_subnetwork.mongo_primary.id; access_config {} }
  service_account { email = google_service_account.mongo_sa.email; scopes = ["cloud-platform"] }
  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/mongodb_gcp.sh.tpl", {
      cluster_name = var.cluster_name; node_index = count.index; mongodb_version = var.mongodb_version
      admin_password = var.admin_password; replication_key = var.replication_key
      backup_bucket = var.backup_bucket; is_dr = false
    })
  }
}

resource "google_compute_disk" "mongo_data_dr" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-dr-data-${count.index}"; type = "pd-ssd"
  zone = local.dr_zones[count.index]; size = var.data_disk_size_gb
  labels = merge(local.labels, { role = "dr" })
}
resource "google_compute_instance" "mongo_dr" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-dr-${count.index}"; machine_type = var.machine_type
  zone = local.dr_zones[count.index]; tags = ["mongo-node"]
  labels = merge(local.labels, { role = "dr" })
  boot_disk { initialize_params { image = "ubuntu-os-cloud/ubuntu-2204-lts"; size = 100; type = "pd-ssd" } }
  attached_disk { source = google_compute_disk.mongo_data_dr[count.index].self_link; device_name = "mongo-data" }
  network_interface { subnetwork = google_compute_subnetwork.mongo_dr.id; access_config {} }
  service_account { email = google_service_account.mongo_sa.email; scopes = ["cloud-platform"] }
  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/mongodb_gcp.sh.tpl", {
      cluster_name = var.cluster_name; node_index = count.index; mongodb_version = var.mongodb_version
      admin_password = var.admin_password; replication_key = var.replication_key
      backup_bucket = var.backup_bucket; is_dr = true
    })
  }
}
