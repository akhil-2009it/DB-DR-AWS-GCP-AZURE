variable "project_id"           { type = string }
variable "primary_region"       { type = string; default = "us-central1" }
variable "dr_region"            { type = string; default = "us-east1" }
variable "cluster_name"         { type = string; default = "mongodb-prod" }
variable "environment"          { type = string; default = "production" }
variable "mongodb_version"      { type = string; default = "7.0" }
variable "machine_type"         { type = string; default = "n2-highmem-16" }
variable "node_count"           { type = number; default = 3 }
variable "data_disk_size_gb"    { type = number; default = 500 }
variable "admin_password"       { type = string; sensitive = true }
variable "replication_key"      { type = string; sensitive = true }
variable "primary_subnet_cidr"  { type = string; default = "10.90.0.0/24" }
variable "dr_subnet_cidr"       { type = string; default = "10.100.0.0/24" }
variable "allowed_source_ranges" { type = list(string); default = ["10.0.0.0/8"] }
variable "backup_bucket"        { type = string }
variable "alert_email"          { type = string }
variable "ssh_public_key"       { type = string }
variable "labels" { type = map(string); default = { managed_by = "terraform", app = "mongodb-ha" } }
