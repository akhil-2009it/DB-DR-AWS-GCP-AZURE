# ─────────────────────────────────────────────────────────────────────────────
# PostgreSQL HA Module  (Patroni + etcd)
# Topology  : Patroni cluster — automatic primary election via etcd DCS
# DR        : Standby cluster in DR region via pg_basebackup / streaming
# BCP       : pg_basebackup + WAL archival to cloud object storage
# ─────────────────────────────────────────────────────────────────────────────

locals {
  role   = var.is_dr_cluster ? "dr" : "primary"
  labels = merge(var.tags, { db = "postgresql", role = local.role, cluster = var.cluster_name })

  pg_init_script = templatefile("${path.module}/scripts/pg_init.sh.tpl", {
    cluster_name         = var.cluster_name
    node_count           = var.node_count
    pg_version           = var.pg_version
    replication_user     = var.replication_user
    replication_password = var.replication_password
    postgres_password    = var.postgres_password
    is_dr                = var.is_dr_cluster
    primary_host         = var.primary_host
    etcd_endpoints       = join(",", var.etcd_endpoints)
    backup_enabled       = var.backup_enabled
  })
}
