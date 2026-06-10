# ─────────────────────────────────────────────────────────────────────────────
# GCP PostgreSQL HA — Patroni + etcd + Hot standby DR
# Primary: us-central1  |  DR: us-east1  |  n2-highmem-16
# ─────────────────────────────────────────────────────────────────────────────
locals {
  labels        = merge(var.labels, { cluster = var.cluster_name, env = var.environment })
  primary_zones = ["${var.primary_region}-a", "${var.primary_region}-b", "${var.primary_region}-c"]
  dr_zones      = ["${var.dr_region}-a", "${var.dr_region}-b", "${var.dr_region}-c"]
}

resource "google_compute_network" "pg_vpc" {
  project = var.project_id; name = "${var.cluster_name}-vpc"; auto_create_subnetworks = false
}
resource "google_compute_subnetwork" "pg_primary" {
  project = var.project_id; name = "${var.cluster_name}-primary"; ip_cidr_range = var.primary_subnet_cidr
  region = var.primary_region; network = google_compute_network.pg_vpc.id
}
resource "google_compute_subnetwork" "pg_dr" {
  project = var.project_id; name = "${var.cluster_name}-dr"; ip_cidr_range = var.dr_subnet_cidr
  region = var.dr_region; network = google_compute_network.pg_vpc.id
}
resource "google_compute_firewall" "pg_allow" {
  project = var.project_id; name = "${var.cluster_name}-allow"; network = google_compute_network.pg_vpc.name
  allow { protocol = "tcp"; ports = ["5432", "8008", "2379", "2380"] }
  source_ranges = concat(var.allowed_source_ranges, [var.primary_subnet_cidr, var.dr_subnet_cidr])
  target_tags = ["pg-node", "etcd-node"]
}
resource "google_service_account" "pg_sa" {
  project = var.project_id; account_id = "${var.cluster_name}-sa"; display_name = "PG HA SA"
}
resource "google_project_iam_member" "pg_gcs" {
  project = var.project_id; role = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.pg_sa.email}"
}
resource "google_storage_bucket" "pg_backup" {
  project = var.project_id; name = var.backup_bucket; location = "US"
  uniform_bucket_level_access = true; versioning { enabled = true }
  lifecycle_rule { action { type = "Delete" }; condition { age = 30 } }
  labels = local.labels
}

# etcd nodes (primary)
resource "google_compute_instance" "etcd_primary" {
  count = var.etcd_node_count; project = var.project_id
  name = "${var.cluster_name}-etcd-${count.index}"; machine_type = var.etcd_machine_type
  zone = local.primary_zones[count.index]; tags = ["etcd-node"]; labels = local.labels
  boot_disk { initialize_params { image = "ubuntu-os-cloud/ubuntu-2204-lts"; size = 30; type = "pd-ssd" } }
  network_interface { subnetwork = google_compute_subnetwork.pg_primary.id; access_config {} }
  service_account { email = google_service_account.pg_sa.email; scopes = ["cloud-platform"] }
  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/etcd_gcp.sh.tpl", {
      cluster_name = var.cluster_name; node_index = count.index; node_count = var.etcd_node_count
    })
  }
}

# PG data disks
resource "google_compute_disk" "pg_data_primary" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-pg-data-${count.index}"; type = "pd-ssd"
  zone = local.primary_zones[count.index]; size = var.data_disk_size_gb; labels = local.labels
}

resource "google_compute_instance" "pg_primary" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-pg-${count.index}"; machine_type = var.machine_type
  zone = local.primary_zones[count.index]; tags = ["pg-node"]; labels = local.labels
  boot_disk { initialize_params { image = "ubuntu-os-cloud/ubuntu-2204-lts"; size = 100; type = "pd-ssd" } }
  attached_disk { source = google_compute_disk.pg_data_primary[count.index].self_link; device_name = "pg-data" }
  network_interface { subnetwork = google_compute_subnetwork.pg_primary.id; access_config {} }
  service_account { email = google_service_account.pg_sa.email; scopes = ["cloud-platform"] }
  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/pg_gcp.sh.tpl", {
      cluster_name         = var.cluster_name; node_index = count.index; pg_version = var.pg_version
      postgres_password    = var.postgres_password; replication_password = var.replication_password
      etcd_endpoints       = join(",", [for i in google_compute_instance.etcd_primary : "${i.network_interface[0].network_ip}:2379"])
      backup_bucket        = var.backup_bucket; is_dr = false; primary_host = ""
    })
  }
  depends_on = [google_compute_instance.etcd_primary]
}

# etcd DR
resource "google_compute_instance" "etcd_dr" {
  count = var.etcd_node_count; project = var.project_id
  name = "${var.cluster_name}-etcd-dr-${count.index}"; machine_type = var.etcd_machine_type
  zone = local.dr_zones[count.index]; tags = ["etcd-node"]; labels = merge(local.labels, { role = "dr" })
  boot_disk { initialize_params { image = "ubuntu-os-cloud/ubuntu-2204-lts"; size = 30; type = "pd-ssd" } }
  network_interface { subnetwork = google_compute_subnetwork.pg_dr.id; access_config {} }
  service_account { email = google_service_account.pg_sa.email; scopes = ["cloud-platform"] }
  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/etcd_gcp.sh.tpl", {
      cluster_name = "${var.cluster_name}-dr"; node_index = count.index; node_count = var.etcd_node_count
    })
  }
}

resource "google_compute_disk" "pg_data_dr" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-pg-dr-data-${count.index}"; type = "pd-ssd"
  zone = local.dr_zones[count.index]; size = var.data_disk_size_gb; labels = merge(local.labels, { role = "dr" })
}
resource "google_compute_instance" "pg_dr" {
  count = var.node_count; project = var.project_id
  name = "${var.cluster_name}-pg-dr-${count.index}"; machine_type = var.machine_type
  zone = local.dr_zones[count.index]; tags = ["pg-node"]; labels = merge(local.labels, { role = "dr" })
  boot_disk { initialize_params { image = "ubuntu-os-cloud/ubuntu-2204-lts"; size = 100; type = "pd-ssd" } }
  attached_disk { source = google_compute_disk.pg_data_dr[count.index].self_link; device_name = "pg-data" }
  network_interface { subnetwork = google_compute_subnetwork.pg_dr.id; access_config {} }
  service_account { email = google_service_account.pg_sa.email; scopes = ["cloud-platform"] }
  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/pg_gcp.sh.tpl", {
      cluster_name         = "${var.cluster_name}-dr"; node_index = count.index; pg_version = var.pg_version
      postgres_password    = var.postgres_password; replication_password = var.replication_password
      etcd_endpoints       = join(",", [for i in google_compute_instance.etcd_dr : "${i.network_interface[0].network_ip}:2379"])
      backup_bucket        = var.backup_bucket; is_dr = true
      primary_host         = google_compute_instance.pg_primary[0].network_interface[0].network_ip
    })
  }
  depends_on = [google_compute_instance.etcd_dr, google_compute_instance.pg_primary]
}

# Internal LB
resource "google_compute_instance_group" "pg_primary" {
  project = var.project_id; name = "${var.cluster_name}-ig"
  zone = local.primary_zones[0]
  instances = [for i in google_compute_instance.pg_primary : i.self_link]
  named_port { name = "postgres"; port = 5432 }
}
resource "google_compute_health_check" "pg_patroni" {
  project = var.project_id; name = "${var.cluster_name}-patroni-hc"
  http_health_check { port = 8008; request_path = "/primary" }
  check_interval_sec = 10; timeout_sec = 5
}
resource "google_compute_region_backend_service" "pg_backend" {
  project = var.project_id; name = "${var.cluster_name}-backend"
  region = var.primary_region; protocol = "TCP"; load_balancing_scheme = "INTERNAL"
  backend { group = google_compute_instance_group.pg_primary.self_link }
  health_checks = [google_compute_health_check.pg_patroni.id]
}
resource "google_compute_forwarding_rule" "pg_ilb" {
  project = var.project_id; name = "${var.cluster_name}-ilb"; region = var.primary_region
  load_balancing_scheme = "INTERNAL"; backend_service = google_compute_region_backend_service.pg_backend.id
  ports = ["5432"]; subnetwork = google_compute_subnetwork.pg_primary.id; allow_global_access = true
}
