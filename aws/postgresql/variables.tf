variable "primary_region"       { type = string; default = "us-east-1" }
variable "dr_region"            { type = string; default = "us-west-2" }
variable "cluster_name"         { type = string; default = "pg-prod" }
variable "environment"          { type = string; default = "production" }
variable "pg_version"           { type = string; default = "16" }
variable "instance_type"        { type = string; default = "r6i.4xlarge" }
variable "node_count"           { type = number; default = 3 }
variable "etcd_node_count"      { type = number; default = 3 }
variable "data_disk_size_gb"    { type = number; default = 500 }
variable "postgres_password"    { type = string; sensitive = true }
variable "replication_password" { type = string; sensitive = true }
variable "primary_vpc_cidr"     { type = string; default = "10.50.0.0/16" }
variable "dr_vpc_cidr"          { type = string; default = "10.60.0.0/16" }
variable "primary_azs"          { type = list(string); default = ["us-east-1a","us-east-1b","us-east-1c"] }
variable "dr_azs"               { type = list(string); default = ["us-west-2a","us-west-2b","us-west-2c"] }
variable "key_name"             { type = string }
variable "allowed_cidr_blocks"  { type = list(string); default = ["10.0.0.0/8"] }
variable "backup_bucket_primary" { type = string }
variable "backup_bucket_dr"     { type = string }
variable "alert_email"          { type = string }
variable "tags" { type = map(string); default = { ManagedBy = "terraform", Application = "postgresql-ha" } }
