#!/bin/bash
set -euo pipefail
while [ ! -b /dev/sdc ]; do sleep 2; done
mkfs.xfs /dev/sdc; mkdir -p /var/lib/mysql
mount /dev/sdc /var/lib/mysql
echo "/dev/sdc /var/lib/mysql xfs defaults,noatime 0 2" >> /etc/fstab

apt-get update -qq && apt-get install -y mysql-server percona-xtrabackup-80 azure-cli

SERVER_ID=$((${node_index} + 1))
cat >> /etc/mysql/mysql.conf.d/mysqld.cnf << MYCNF
[mysqld]
server-id = $SERVER_ID; datadir = /var/lib/mysql
binlog_format = ROW; log_bin = /var/log/mysql/bin.log
gtid_mode = ON; enforce_gtid_consistency = ON
plugin_load_add = group_replication.so
group_replication_group_name = "aaaaaaaa-cccc-dddd-eeee-${cluster_name}cc"
group_replication_single_primary_mode = ON
group_replication_start_on_boot = OFF
group_replication_local_address = "$(hostname -I|awk '{print $1}'):33061"
innodb_buffer_pool_size = 96G; innodb_io_capacity = 4000
MYCNF

systemctl enable mysql && systemctl restart mysql

%{ if !is_dr }
if [ "${node_index}" = "0" ]; then
  mysql -u root <<-SQL
    ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${root_password}';
    CREATE USER IF NOT EXISTS 'repl_user'@'%' IDENTIFIED BY '${replication_password}';
    GRANT REPLICATION SLAVE, REPLICATION CLIENT, BACKUP_ADMIN ON *.* TO 'repl_user'@'%';
    FLUSH PRIVILEGES;
SQL
fi
%{ else }
mysql -u root -p"${root_password}" <<-SQL
  CHANGE MASTER TO MASTER_HOST='${primary_host}',MASTER_USER='repl_user',
    MASTER_PASSWORD='${replication_password}',MASTER_AUTO_POSITION=1;
  START SLAVE;
SQL
%{ endif }

cat > /usr/local/bin/mysql_backup.sh << BKPEOF
#!/bin/bash
DATE=\$(date +%Y%m%d_%H%M%S)
xtrabackup --backup --compress --user=repl_user --password="${replication_password}" \
  --target-dir=/tmp/mysql_bkp_\$DATE
tar -czf /tmp/mysql_bkp_\$DATE.tar.gz /tmp/mysql_bkp_\$DATE
az storage blob upload --account-name ${storage_account} \
  --container-name ${container} --name "mysql/\$DATE.tar.gz" \
  --file /tmp/mysql_bkp_\$DATE.tar.gz --auth-mode login
rm -rf /tmp/mysql_bkp_\$DATE*
BKPEOF
chmod +x /usr/local/bin/mysql_backup.sh
echo "0 2 * * * root /usr/local/bin/mysql_backup.sh" >> /etc/crontab
