variable "cluster_name"        { type = string }
variable "node_count"          { type = number; default = 3 }
variable "mysql_version"       { type = string; default = "8.0" }
variable "replication_user"    { type = string; default = "repl_user" }
variable "replication_password" { type = string; sensitive = true }
variable "root_password"       { type = string; sensitive = true }
variable "backup_enabled"      { type = bool;   default = true }
variable "backup_retention_days" { type = number; default = 7 }
variable "is_dr_cluster"       { type = bool;   default = false }
variable "primary_host"        { type = string; default = "" }
variable "data_disk_size_gb"   { type = number; default = 500 }
variable "tags"                { type = map(string); default = {} }
