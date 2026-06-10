#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
NODE_INDEX="${node_index}"
CLUSTER_NAME="${cluster_name}"
IS_DR="${is_dr}"
PRIMARY_HOST="${primary_host}"
BACKUP_BUCKET="${backup_bucket}"
AWS_REGION="${aws_region}"

# ── Format and mount data disk ────────────────────────────────────────────────
while [ ! -b /dev/xvdb ]; do sleep 2; done
mkfs.xfs /dev/xvdb
mkdir -p /var/lib/mysql
mount /dev/xvdb /var/lib/mysql
echo "/dev/xvdb /var/lib/mysql xfs defaults,noatime 0 2" >> /etc/fstab

# ── Install MySQL ─────────────────────────────────────────────────────────────
apt-get update -qq
apt-get install -y mysql-server percona-xtrabackup-80 awscli

SERVER_ID=$((NODE_INDEX + 1))
cat >> /etc/mysql/mysql.conf.d/mysqld.cnf << MYCNF
[mysqld]
server-id                             = $SERVER_ID
datadir                               = /var/lib/mysql
binlog_format                         = ROW
log_bin                               = /var/log/mysql/bin.log
relay_log                             = /var/log/mysql/relay.log
gtid_mode                             = ON
enforce_gtid_consistency              = ON
master_info_repository                = TABLE
relay_log_info_repository             = TABLE
plugin_load_add                       = group_replication.so
group_replication_group_name          = "aaaaaaaa-bbbb-cccc-dddd-${cluster_name}aa"
group_replication_single_primary_mode = ON
group_replication_start_on_boot       = OFF
group_replication_local_address       = "$(hostname -I | awk '{print $1}'):33061"
innodb_buffer_pool_size               = 96G
innodb_io_capacity                    = 4000
innodb_flush_log_at_trx_commit        = 1
sync_binlog                           = 1
MYCNF

systemctl enable mysql && systemctl restart mysql

if [ "$IS_DR" = "false" ] && [ "$NODE_INDEX" = "0" ]; then
  mysql -u root <<-SQL
    ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${root_password}';
    CREATE USER IF NOT EXISTS 'repl_user'@'%' IDENTIFIED BY '${replication_password}';
    GRANT REPLICATION SLAVE, REPLICATION CLIENT, BACKUP_ADMIN ON *.* TO 'repl_user'@'%';
    FLUSH PRIVILEGES;
SQL
fi

if [ "$IS_DR" = "true" ] && [ -n "$PRIMARY_HOST" ]; then
  mysql -u root -p"${root_password}" <<-SQL
    CHANGE MASTER TO
      MASTER_HOST='$PRIMARY_HOST',
      MASTER_USER='repl_user',
      MASTER_PASSWORD='${replication_password}',
      MASTER_AUTO_POSITION=1;
    START SLAVE;
SQL
fi

# ── Backup script with S3 upload ──────────────────────────────────────────────
cat > /usr/local/bin/mysql_backup.sh << BKPEOF
#!/bin/bash
DATE=\$(date +%Y%m%d_%H%M%S)
DIR=/var/backups/mysql/\$DATE
mkdir -p \$DIR
xtrabackup --backup --compress --user=repl_user \
  --password="${replication_password}" --target-dir=\$DIR 2>/var/log/mysql_backup.log
tar -czf /tmp/mysql_backup_\$DATE.tar.gz -C /var/backups/mysql \$DATE
aws s3 cp /tmp/mysql_backup_\$DATE.tar.gz s3://${backup_bucket}/mysql/\$DATE/ --region ${aws_region}
rm -f /tmp/mysql_backup_\$DATE.tar.gz
# Retain local 2 days
find /var/backups/mysql -mtime +2 -exec rm -rf {} + 2>/dev/null || true
BKPEOF
chmod +x /usr/local/bin/mysql_backup.sh
echo "0 2 * * * root /usr/local/bin/mysql_backup.sh >> /var/log/mysql_backup_cron.log 2>&1" >> /etc/crontab

echo "MySQL setup complete on node $NODE_INDEX"
