# ─────────────────────────────────────────────────────────────────────────────
# GCP MySQL HA — Multi-region active-passive + Hot standby DR
# Primary: us-central1  |  DR: us-east1
# Instance: n2-highmem-16 (16 vCPU / 128 GB RAM)
# ─────────────────────────────────────────────────────────────────────────────

locals {
  common_labels = merge(var.labels, { cluster = var.cluster_name, env = var.environment })
  primary_zones = ["${var.primary_region}-a", "${var.primary_region}-b", "${var.primary_region}-c"]
  dr_zones      = ["${var.dr_region}-a", "${var.dr_region}-b", "${var.dr_region}-c"]
}

# ── VPC ───────────────────────────────────────────────────────────────────────
resource "google_compute_network" "mysql_vpc" {
  project                 = var.project_id
  name                    = "${var.cluster_name}-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "mysql_primary" {
  project       = var.project_id
  name          = "${var.cluster_name}-primary-subnet"
  ip_cidr_range = var.primary_subnet_cidr
  region        = var.primary_region
  network       = google_compute_network.mysql_vpc.id
}

resource "google_compute_subnetwork" "mysql_dr" {
  project       = var.project_id
  name          = "${var.cluster_name}-dr-subnet"
  ip_cidr_range = var.dr_subnet_cidr
  region        = var.dr_region
  network       = google_compute_network.mysql_vpc.id
}

# ── Firewall Rules ────────────────────────────────────────────────────────────
resource "google_compute_firewall" "mysql_allow" {
  project = var.project_id
  name    = "${var.cluster_name}-allow-mysql"
  network = google_compute_network.mysql_vpc.name
  allow { protocol = "tcp"; ports = ["3306", "33061"] }
  source_ranges = concat(var.allowed_source_ranges, [var.primary_subnet_cidr, var.dr_subnet_cidr])
  target_tags   = ["mysql-node"]
}

resource "google_compute_firewall" "mysql_allow_ssh" {
  project       = var.project_id
  name          = "${var.cluster_name}-allow-ssh"
  network       = google_compute_network.mysql_vpc.name
  allow         { protocol = "tcp"; ports = ["22"] }
  source_ranges = ["35.235.240.0/20"] # IAP range
  target_tags   = ["mysql-node"]
}

# ── Service Account for backups ───────────────────────────────────────────────
resource "google_service_account" "mysql_sa" {
  project      = var.project_id
  account_id   = "${var.cluster_name}-sa"
  display_name = "MySQL HA Service Account"
}

resource "google_project_iam_member" "mysql_gcs_writer" {
  project = var.project_id
  role    = "roles/storage.objectAdmin"
  member  = "serviceAccount:${google_service_account.mysql_sa.email}"
}

resource "google_project_iam_member" "mysql_monitoring" {
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.mysql_sa.email}"
}

# ── GCS Backup Bucket ─────────────────────────────────────────────────────────
resource "google_storage_bucket" "mysql_backup" {
  project                     = var.project_id
  name                        = var.backup_bucket
  location                    = "US"
  uniform_bucket_level_access = true
  versioning { enabled = true }
  lifecycle_rule {
    action { type = "SetStorageClass"; storage_class = "NEARLINE" }
    condition { age = 7 }
  }
  lifecycle_rule {
    action { type = "Delete" }
    condition { age = 30 }
  }
  labels = local.common_labels
}

# ── Primary Compute Instances ─────────────────────────────────────────────────
resource "google_compute_disk" "mysql_data_primary" {
  count   = var.node_count
  project = var.project_id
  name    = "${var.cluster_name}-data-${count.index}"
  type    = "pd-ssd"
  zone    = local.primary_zones[count.index]
  size    = var.data_disk_size_gb
  labels  = local.common_labels
}

resource "google_compute_instance" "mysql_primary" {
  count        = var.node_count
  project      = var.project_id
  name         = "${var.cluster_name}-primary-${count.index}"
  machine_type = var.machine_type
  zone         = local.primary_zones[count.index]
  tags         = ["mysql-node"]
  labels       = merge(local.common_labels, { role = count.index == 0 ? "writer" : "replica" })

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2204-lts"
      size  = 100
      type  = "pd-ssd"
    }
  }

  attached_disk {
    source      = google_compute_disk.mysql_data_primary[count.index].self_link
    device_name = "mysql-data"
    mode        = "READ_WRITE"
  }

  network_interface {
    subnetwork = google_compute_subnetwork.mysql_primary.id
    access_config {} # Remove for private-only
  }

  service_account {
    email  = google_service_account.mysql_sa.email
    scopes = ["cloud-platform"]
  }

  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/mysql_gcp.sh.tpl", {
      cluster_name         = var.cluster_name
      node_index           = count.index
      mysql_version        = var.mysql_version
      root_password        = var.root_password
      replication_password = var.replication_password
      backup_bucket        = var.backup_bucket
      is_dr                = false
      primary_host         = ""
    })
  }
}

# ── DR Compute Instances ──────────────────────────────────────────────────────
resource "google_compute_disk" "mysql_data_dr" {
  count   = var.node_count
  project = var.project_id
  name    = "${var.cluster_name}-dr-data-${count.index}"
  type    = "pd-ssd"
  zone    = local.dr_zones[count.index]
  size    = var.data_disk_size_gb
  labels  = merge(local.common_labels, { role = "dr" })
}

resource "google_compute_instance" "mysql_dr" {
  count        = var.node_count
  project      = var.project_id
  name         = "${var.cluster_name}-dr-${count.index}"
  machine_type = var.machine_type
  zone         = local.dr_zones[count.index]
  tags         = ["mysql-node"]
  labels       = merge(local.common_labels, { role = "dr-standby" })

  boot_disk {
    initialize_params { image = "ubuntu-os-cloud/ubuntu-2204-lts"; size = 100; type = "pd-ssd" }
  }
  attached_disk {
    source = google_compute_disk.mysql_data_dr[count.index].self_link; device_name = "mysql-data"
  }
  network_interface {
    subnetwork = google_compute_subnetwork.mysql_dr.id; access_config {}
  }
  service_account { email = google_service_account.mysql_sa.email; scopes = ["cloud-platform"] }
  metadata = {
    ssh-keys       = "ubuntu:${var.ssh_public_key}"
    startup-script = templatefile("${path.module}/scripts/mysql_gcp.sh.tpl", {
      cluster_name         = var.cluster_name; node_index = count.index
      mysql_version        = var.mysql_version
      root_password        = var.root_password; replication_password = var.replication_password
      backup_bucket        = var.backup_bucket; is_dr = true
      primary_host         = google_compute_instance.mysql_primary[0].network_interface[0].network_ip
    })
  }
}

# ── Internal Load Balancer (TCP) ──────────────────────────────────────────────
resource "google_compute_instance_group" "mysql_primary" {
  project   = var.project_id
  name      = "${var.cluster_name}-ig"
  zone      = local.primary_zones[0]
  instances = [for i in google_compute_instance.mysql_primary : i.self_link]
  named_port { name = "mysql"; port = 3306 }
}

resource "google_compute_health_check" "mysql_tcp" {
  project = var.project_id; name = "${var.cluster_name}-health-check"
  tcp_health_check { port = 3306 }
  check_interval_sec = 10; timeout_sec = 5; healthy_threshold = 2; unhealthy_threshold = 3
}

resource "google_compute_region_backend_service" "mysql_backend" {
  project               = var.project_id; name = "${var.cluster_name}-backend"
  region                = var.primary_region; protocol = "TCP"; load_balancing_scheme = "INTERNAL"
  backend { group = google_compute_instance_group.mysql_primary.self_link }
  health_checks = [google_compute_health_check.mysql_tcp.id]
}

resource "google_compute_forwarding_rule" "mysql_ilb" {
  project               = var.project_id; name = "${var.cluster_name}-ilb"
  region                = var.primary_region; load_balancing_scheme = "INTERNAL"
  backend_service       = google_compute_region_backend_service.mysql_backend.id
  ports                 = ["3306"]; subnetwork = google_compute_subnetwork.mysql_primary.id
  allow_global_access   = true
}

# ── Cloud Monitoring Alert ────────────────────────────────────────────────────
resource "google_monitoring_notification_channel" "email" {
  project      = var.project_id; display_name = "${var.cluster_name} DBA Alert"
  type         = "email"
  labels       = { email_address = var.alert_email }
}

resource "google_monitoring_alert_policy" "mysql_cpu" {
  project      = var.project_id; display_name = "${var.cluster_name} High CPU"
  combiner     = "OR"
  conditions {
    display_name = "CPU > 80%"
    condition_threshold {
      filter          = "resource.type=\"gce_instance\" AND metric.type=\"compute.googleapis.com/instance/cpu/utilization\""
      comparison      = "COMPARISON_GT"; threshold_value = 0.80
      duration        = "60s"
      aggregations { alignment_period = "60s"; per_series_aligner = "ALIGN_MEAN" }
    }
  }
  notification_channels = [google_monitoring_notification_channel.email.id]
}
