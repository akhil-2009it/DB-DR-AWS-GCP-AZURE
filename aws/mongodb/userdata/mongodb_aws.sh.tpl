#!/bin/bash
set -euo pipefail
IS_DR="${is_dr}"
NODE_INDEX="${node_index}"

while [ ! -b /dev/xvdb ]; do sleep 2; done
mkfs.xfs /dev/xvdb; mkdir -p /var/lib/mongodb
mount /dev/xvdb /var/lib/mongodb
chown mongodb:mongodb /var/lib/mongodb 2>/dev/null || true
echo "/dev/xvdb /var/lib/mongodb xfs defaults,noatime 0 2" >> /etc/fstab

wget -qO - https://www.mongodb.org/static/pgp/server-${mongodb_version}.asc | apt-key add -
echo "deb [ arch=amd64 ] https://repo.mongodb.org/apt/ubuntu focal/mongodb-org/${mongodb_version} multiverse" \
  > /etc/apt/sources.list.d/mongodb.list
apt-get update -qq && apt-get install -y mongodb-org awscli

echo "${replication_key}" > /etc/mongodb.keyfile
chmod 400 /etc/mongodb.keyfile && chown mongodb:mongodb /etc/mongodb.keyfile

cat > /etc/mongod.conf << CONF
storage:
  dbPath: /var/lib/mongodb
  journal:
    enabled: true
  wiredTiger:
    engineConfig:
      cacheSizeGB: 96
systemLog:
  destination: file; logAppend: true; path: /var/log/mongodb/mongod.log
net:
  port: 27017; bindIp: 0.0.0.0
replication:
  replSetName: "${cluster_name}"
  oplogSizeMB: 51200
security:
  authorization: enabled; keyFile: /etc/mongodb.keyfile
CONF

systemctl enable mongod && systemctl start mongod

if [ "$IS_DR" = "false" ] && [ "$NODE_INDEX" = "0" ]; then
  sleep 10
  mongosh --eval "rs.initiate({ _id: '${cluster_name}', members: [{ _id: 0, host: '$(hostname -I|awk '{print $1}'):27017' }] })"
  sleep 5
  mongosh --eval "db.getSiblingDB('admin').createUser({ user: 'mongoadmin', pwd: '${admin_password}', roles: [{ role: 'root', db: 'admin' }] })"
fi

cat > /usr/local/bin/mongo_backup.sh << BKPEOF
#!/bin/bash
DATE=\$(date +%Y%m%d_%H%M%S)
mongodump --uri="mongodb://mongoadmin:${admin_password}@localhost:27017/?authSource=admin" \
  --gzip --archive=/tmp/mongo_\$DATE.gz
aws s3 cp /tmp/mongo_\$DATE.gz s3://${backup_bucket}/mongodb/\$DATE.gz --region ${aws_region}
rm -f /tmp/mongo_\$DATE.gz
BKPEOF
chmod +x /usr/local/bin/mongo_backup.sh
echo "0 3 * * * root /usr/local/bin/mongo_backup.sh" >> /etc/crontab
