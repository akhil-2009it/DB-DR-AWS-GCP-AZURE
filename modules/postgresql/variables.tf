variable "cluster_name"          { type = string }
variable "node_count"            { type = number; default = 3 }
variable "pg_version"            { type = string; default = "16" }
variable "replication_user"      { type = string; default = "replicator" }
variable "replication_password"  { type = string; sensitive = true }
variable "postgres_password"     { type = string; sensitive = true }
variable "backup_enabled"        { type = bool;   default = true }
variable "is_dr_cluster"         { type = bool;   default = false }
variable "primary_host"          { type = string; default = "" }
variable "etcd_endpoints"        { type = list(string); default = [] }
variable "data_disk_size_gb"     { type = number; default = 500 }
variable "tags"                  { type = map(string); default = {} }
