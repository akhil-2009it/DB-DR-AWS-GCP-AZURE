# ─────────────────────────────────────────────────────────────────────────────
# MongoDB HA Module
# Topology  : Replica Set (PSS) — 3 voting members per region
# DR        : 3-member hot standby replica set in DR region, delayed 1h
# BCP       : mongodump + cloud object storage nightly
# ─────────────────────────────────────────────────────────────────────────────

locals {
  role   = var.is_dr_cluster ? "dr" : "primary"
  labels = merge(var.tags, { db = "mongodb", role = local.role, cluster = var.cluster_name })

  mongo_init_script = templatefile("${path.module}/scripts/mongo_init.sh.tpl", {
    cluster_name        = var.cluster_name
    node_count          = var.node_count
    mongodb_version     = var.mongodb_version
    admin_user          = var.admin_user
    admin_password      = var.admin_password
    replication_key     = var.replication_key
    is_dr               = var.is_dr_cluster
    primary_hosts       = join(",", var.primary_region_hosts)
    oplog_size_mb       = var.oplog_size_mb
    backup_enabled      = var.backup_enabled
  })
}
