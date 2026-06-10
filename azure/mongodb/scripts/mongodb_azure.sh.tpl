#!/bin/bash
set -euo pipefail
while [ ! -b /dev/sdc ]; do sleep 2; done
mkfs.xfs /dev/sdc; mkdir -p /var/lib/mongodb; mount /dev/sdc /var/lib/mongodb
echo "/dev/sdc /var/lib/mongodb xfs defaults,noatime 0 2" >> /etc/fstab

wget -qO - https://www.mongodb.org/static/pgp/server-${mongodb_version}.asc | apt-key add -
echo "deb [ arch=amd64 ] https://repo.mongodb.org/apt/ubuntu focal/mongodb-org/${mongodb_version} multiverse" \
  > /etc/apt/sources.list.d/mongodb.list
apt-get update -qq && apt-get install -y mongodb-org
chown -R mongodb:mongodb /var/lib/mongodb

echo "${replication_key}" > /etc/mongodb.keyfile
chmod 400 /etc/mongodb.keyfile && chown mongodb:mongodb /etc/mongodb.keyfile

cat > /etc/mongod.conf << CONF
storage:
  dbPath: /var/lib/mongodb
  wiredTiger:
    engineConfig:
      cacheSizeGB: 96
net:
  port: 27017; bindIp: 0.0.0.0
replication:
  replSetName: "${cluster_name}"; oplogSizeMB: 51200
security:
  authorization: enabled; keyFile: /etc/mongodb.keyfile
CONF

systemctl enable mongod && systemctl start mongod

%{ if !is_dr }
if [ "${node_index}" = "0" ]; then
  sleep 10
  mongosh --eval "rs.initiate({ _id: '${cluster_name}', members: [{ _id: 0, host: '$(hostname -I|awk '{print $1}'):27017' }] })"
  sleep 5
  mongosh --eval "db.getSiblingDB('admin').createUser({ user: 'mongoadmin', pwd: '${admin_password}', roles: [{ role: 'root', db: 'admin' }] })"
fi
%{ endif }

cat > /usr/local/bin/mongo_backup.sh << BKPEOF
#!/bin/bash
DATE=\$(date +%Y%m%d_%H%M%S)
mongodump --uri="mongodb://mongoadmin:${admin_password}@localhost:27017/?authSource=admin" \
  --gzip --archive=/tmp/mongo_\$DATE.gz
az storage blob upload --account-name ${storage_account} \
  --container-name mongodb-backups --name "\$DATE.gz" --file /tmp/mongo_\$DATE.gz --auth-mode login
rm -f /tmp/mongo_\$DATE.gz
BKPEOF
chmod +x /usr/local/bin/mongo_backup.sh
echo "0 3 * * * root /usr/local/bin/mongo_backup.sh" >> /etc/crontab
