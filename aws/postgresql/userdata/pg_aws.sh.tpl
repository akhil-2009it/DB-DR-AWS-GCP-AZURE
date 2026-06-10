#!/bin/bash
set -euo pipefail
while [ ! -b /dev/xvdb ]; do sleep 2; done
mkfs.xfs /dev/xvdb
mkdir -p /var/lib/postgresql/16/main
mount /dev/xvdb /var/lib/postgresql
echo "/dev/xvdb /var/lib/postgresql xfs defaults,noatime 0 2" >> /etc/fstab

apt-get update -qq
apt-get install -y postgresql-${pg_version} patroni etcd-client python3-psycopg2 awscli

NODE_IP=$(hostname -I | awk '{print $1}')
NODE_NAME=$(hostname)

mkdir -p /etc/patroni /var/lib/postgresql/wal_archive
chown -R postgres:postgres /var/lib/postgresql

cat > /etc/patroni/config.yml << PATRONI
scope: ${cluster_name}
namespace: /db/
name: $NODE_NAME
etcd3:
  hosts: ${etcd_endpoints}
bootstrap:
  dcs:
    ttl: 30; loop_wait: 10; retry_timeout: 30; maximum_lag_on_failover: 1048576
    postgresql:
      use_pg_rewind: true; use_slots: true
      parameters:
        wal_level: replica; hot_standby: "on"; max_wal_senders: 10
        max_replication_slots: 10; wal_log_hints: "on"; archive_mode: "on"
        archive_command: "aws s3 cp %p s3://${backup_bucket}/wal/%f --region ${aws_region}"
        shared_buffers: "32GB"; effective_cache_size: "96GB"; maintenance_work_mem: "2GB"
        checkpoint_completion_target: "0.9"; max_connections: 500
  initdb:
    - encoding: UTF8
    - data-checksums
postgresql:
  listen: 0.0.0.0:5432
  connect_address: $NODE_IP:5432
  data_dir: /var/lib/postgresql/${pg_version}/main
  bin_dir: /usr/lib/postgresql/${pg_version}/bin
  authentication:
    replication:
      username: replicator
      password: "${replication_password}"
    superuser:
      username: postgres
      password: "${postgres_password}"
PATRONI

systemctl enable patroni && systemctl start patroni

cat > /usr/local/bin/pg_backup.sh << BKPEOF
#!/bin/bash
DATE=\$(date +%Y%m%d_%H%M%S)
pg_basebackup -h localhost -U replicator -D /tmp/pgbackup_\$DATE \
  --wal-method=stream --compress=9 --checkpoint=fast
tar -czf /tmp/pgbackup_\$DATE.tar.gz /tmp/pgbackup_\$DATE
aws s3 cp /tmp/pgbackup_\$DATE.tar.gz s3://${backup_bucket}/basebackup/\$DATE.tar.gz --region ${aws_region}
rm -rf /tmp/pgbackup_\$DATE /tmp/pgbackup_\$DATE.tar.gz
BKPEOF
chmod +x /usr/local/bin/pg_backup.sh
echo "0 1 * * * postgres /usr/local/bin/pg_backup.sh" >> /etc/crontab
