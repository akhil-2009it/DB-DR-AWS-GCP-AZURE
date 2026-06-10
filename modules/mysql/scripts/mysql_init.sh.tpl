#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# ── Install MySQL ${mysql_version} ──────────────────────────────────────────
apt-get update -qq
apt-get install -y mysql-server-${mysql_version} percona-xtrabackup-80 awscli

# ── Configure Group Replication ─────────────────────────────────────────────
SERVER_ID=$(hostname | md5sum | head -c 8 | tr 'a-f' '0-9' | cut -c1-7)
cat >> /etc/mysql/mysql.conf.d/mysqld.cnf << SQL
[mysqld]
server-id                        = $${SERVER_ID}
binlog_format                    = ROW
log_bin                          = /var/log/mysql/mysql-bin.log
relay_log                        = /var/log/mysql/relay-bin
gtid_mode                        = ON
enforce_gtid_consistency         = ON
master_info_repository           = TABLE
relay_log_info_repository        = TABLE
plugin_load_add                  = group_replication.so
group_replication_group_name     = "aaaaaaaa-aaaa-aaaa-aaaa-${cluster_name}"
group_replication_single_primary_mode = ON
group_replication_start_on_boot  = OFF
innodb_buffer_pool_size          = 48G
innodb_io_capacity               = 2000
innodb_flush_log_at_trx_commit   = 1
sync_binlog                      = 1
SQL

systemctl restart mysql

mysql -u root -p"${root_password}" <<-SQLEOF
  ALTER USER 'root'@'localhost' IDENTIFIED BY '${root_password}';
  CREATE USER IF NOT EXISTS '${replication_user}'@'%' IDENTIFIED BY '${replication_password}';
  GRANT REPLICATION SLAVE, REPLICATION CLIENT, BACKUP_ADMIN ON *.* TO '${replication_user}'@'%';
  FLUSH PRIVILEGES;
SQLEOF

%{ if is_dr }
# ── DR: configure as async replica of primary region ───────────────────────
mysql -u root -p"${root_password}" <<-SQLEOF
  CHANGE MASTER TO
    MASTER_HOST='${primary_host}',
    MASTER_USER='${replication_user}',
    MASTER_PASSWORD='${replication_password}',
    MASTER_AUTO_POSITION=1;
  START SLAVE;
SQLEOF
%{ endif }

%{ if backup_enabled }
# ── Daily backup cron ────────────────────────────────────────────────────────
cat > /usr/local/bin/mysql_backup.sh << 'BKPEOF'
#!/bin/bash
DATE=$(date +%Y%m%d_%H%M%S)
BACKUP_DIR=/var/backups/mysql/$DATE
mkdir -p $BACKUP_DIR
xtrabackup --backup --compress --user=${replication_user} --password="${replication_password}" \
  --target-dir=$BACKUP_DIR
# Upload handled by cloud-specific wrapper (S3/GCS/Blob)
BKPEOF
chmod +x /usr/local/bin/mysql_backup.sh
echo "0 2 * * * root /usr/local/bin/mysql_backup.sh" >> /etc/crontab
%{ endif }
