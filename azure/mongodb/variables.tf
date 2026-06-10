variable "subscription_id"     { type = string }
variable "primary_location"    { type = string; default = "eastus" }
variable "dr_location"         { type = string; default = "westus2" }
variable "cluster_name"        { type = string; default = "mongodb-prod" }
variable "environment"         { type = string; default = "production" }
variable "mongodb_version"     { type = string; default = "7.0" }
variable "vm_size"             { type = string; default = "Standard_E16s_v3" }
variable "node_count"          { type = number; default = 3 }
variable "data_disk_size_gb"   { type = number; default = 500 }
variable "admin_username"      { type = string; default = "azureuser" }
variable "admin_ssh_key"       { type = string }
variable "admin_password"      { type = string; sensitive = true }
variable "replication_key"     { type = string; sensitive = true }
variable "primary_vnet_cidr"   { type = string; default = "10.150.0.0/16" }
variable "dr_vnet_cidr"        { type = string; default = "10.160.0.0/16" }
variable "primary_subnet_cidr" { type = string; default = "10.150.1.0/24" }
variable "dr_subnet_cidr"      { type = string; default = "10.160.1.0/24" }
variable "allowed_ip_ranges"   { type = list(string); default = ["10.0.0.0/8"] }
variable "backup_storage_account" { type = string }
variable "alert_email"         { type = string }
variable "tags" { type = map(string); default = { ManagedBy = "terraform", Application = "mongodb-ha" } }
