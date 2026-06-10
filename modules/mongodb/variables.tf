variable "cluster_name"          { type = string }
variable "node_count"            { type = number; default = 3 }
variable "mongodb_version"       { type = string; default = "7.0" }
variable "admin_user"            { type = string; default = "mongoadmin" }
variable "admin_password"        { type = string; sensitive = true }
variable "replication_key"       { type = string; sensitive = true }
variable "backup_enabled"        { type = bool;   default = true }
variable "is_dr_cluster"         { type = bool;   default = false }
variable "primary_region_hosts"  { type = list(string); default = [] }
variable "data_disk_size_gb"     { type = number; default = 500 }
variable "oplog_size_mb"         { type = number; default = 51200 }
variable "tags"                  { type = map(string); default = {} }
