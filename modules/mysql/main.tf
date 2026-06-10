# ─────────────────────────────────────────────────────────────────────────────
# MySQL HA Module
# Topology  : Multi-region active-passive (Group Replication)
# DR        : Hot standby — full-size replica cluster in DR region
# BCP       : Daily snapshots shipped to object storage
# ─────────────────────────────────────────────────────────────────────────────

locals {
  role   = var.is_dr_cluster ? "dr" : "primary"
  labels = merge(var.tags, { db = "mysql", role = local.role, cluster = var.cluster_name })
}

# Cloud-init script injected by each cloud module via templatefile()
# This module exposes the rendered script as a local so cloud wrappers consume it.

locals {
  mysql_init_script = templatefile("${path.module}/scripts/mysql_init.sh.tpl", {
    cluster_name         = var.cluster_name
    node_count           = var.node_count
    mysql_version        = var.mysql_version
    replication_user     = var.replication_user
    replication_password = var.replication_password
    root_password        = var.root_password
    is_dr                = var.is_dr_cluster
    primary_host         = var.primary_host
    backup_enabled       = var.backup_enabled
  })
}
