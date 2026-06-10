#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# ── Install PostgreSQL ${pg_version} + Patroni + etcd ───────────────────────
apt-get update -qq
apt-get install -y postgresql-${pg_version} postgresql-client-${pg_version} \
  patroni etcd-client python3-psycopg2

PGDATA=/etc/postgresql/${pg_version}/main
PATRONI_CFG=/etc/patroni/config.yml
NODE_NAME=$(hostname)
NODE_IP=$(hostname -I | awk '{print $1}')

# ── Patroni configuration ────────────────────────────────────────────────────
mkdir -p /etc/patroni
cat > $PATRONI_CFG << PATRONI
scope: ${cluster_name}
namespace: /db/
name: $NODE_NAME

etcd3:
  hosts: ${etcd_endpoints}

bootstrap:
  dcs:
    ttl: 30
    loop_wait: 10
    retry_timeout: 30
    maximum_lag_on_failover: 1048576
    postgresql:
      use_pg_rewind: true
      use_slots: true
      parameters:
        wal_level: replica
        hot_standby: "on"
        max_wal_senders: 10
        max_replication_slots: 10
        wal_log_hints: "on"
        archive_mode: "on"
        archive_command: "cp %p /var/lib/postgresql/wal_archive/%f"
        shared_buffers: "16GB"
        effective_cache_size: "48GB"
        maintenance_work_mem: "2GB"
        checkpoint_completion_target: "0.9"
        wal_buffers: "256MB"
        max_connections: 500
  initdb:
    - encoding: UTF8
    - data-checksums

postgresql:
  listen: 0.0.0.0:5432
  connect_address: $NODE_IP:5432
  data_dir: $PGDATA
  bin_dir: /usr/lib/postgresql/${pg_version}/bin
  authentication:
    replication:
      username: ${replication_user}
      password: "${replication_password}"
    superuser:
      username: postgres
      password: "${postgres_password}"

%{ if is_dr }
standby_cluster:
  host: ${primary_host}
  port: 5432
  create_replica_methods:
    - basebackup
  restore_command: "cp /var/lib/postgresql/wal_archive/%f %p"
%{ endif }

tags:
  nofailover: false
  noloadbalance: false
  clonefrom: false
  nosync: false
PATRONI

mkdir -p /var/lib/postgresql/wal_archive
chown postgres:postgres /var/lib/postgresql/wal_archive

systemctl enable patroni && systemctl start patroni

%{ if backup_enabled }
# ── Nightly base backup ──────────────────────────────────────────────────────
cat > /usr/local/bin/pg_backup.sh << 'BKPEOF'
#!/bin/bash
DATE=$(date +%Y%m%d_%H%M%S)
OUT=/var/backups/postgresql/$DATE
mkdir -p $OUT
pg_basebackup -h localhost -U ${replication_user} -D $OUT \
  --wal-method=stream --compress=9 --checkpoint=fast
# Cloud upload handled by wrapper
BKPEOF
chmod +x /usr/local/bin/pg_backup.sh
echo "0 1 * * * postgres /usr/local/bin/pg_backup.sh" >> /etc/crontab
%{ endif }
