#!/bin/bash
set -euo pipefail

# ── Install MongoDB ${mongodb_version} ───────────────────────────────────────
wget -qO - https://www.mongodb.org/static/pgp/server-${mongodb_version}.asc | apt-key add -
echo "deb [ arch=amd64 ] https://repo.mongodb.org/apt/ubuntu focal/mongodb-org/${mongodb_version} multiverse" \
  > /etc/apt/sources.list.d/mongodb-org.list
apt-get update -qq && apt-get install -y mongodb-org

# ── Write keyfile ─────────────────────────────────────────────────────────────
echo "${replication_key}" > /etc/mongodb.keyfile
chmod 400 /etc/mongodb.keyfile
chown mongodb:mongodb /etc/mongodb.keyfile

# ── mongod.conf ──────────────────────────────────────────────────────────────
cat > /etc/mongod.conf << CONF
storage:
  dbPath: /var/lib/mongodb
  journal:
    enabled: true
  wiredTiger:
    engineConfig:
      cacheSizeGB: 48
systemLog:
  destination: file
  logAppend: true
  path: /var/log/mongodb/mongod.log
net:
  port: 27017
  bindIp: 0.0.0.0
replication:
  replSetName: "${cluster_name}"
  oplogSizeMB: ${oplog_size_mb}
security:
  authorization: enabled
  keyFile: /etc/mongodb.keyfile
operationProfiling:
  mode: slowOp
  slowOpThresholdMs: 100
CONF

systemctl enable mongod && systemctl restart mongod
sleep 5

%{ if !is_dr }
# ── Init replica set (primary region — run on node 0 only) ──────────────────
HOSTNAME=$(hostname)
mongosh --eval "rs.initiate({ _id: '${cluster_name}', members: [{ _id: 0, host: '$HOSTNAME:27017' }] })"
sleep 3
mongosh -u admin -p "${admin_password}" --authenticationDatabase admin --eval "
  db.getSiblingDB('admin').createUser({
    user: '${admin_user}',
    pwd: '${admin_password}',
    roles: [{ role: 'root', db: 'admin' }]
  });
"
%{ else }
# ── DR: join as hidden delayed secondary ─────────────────────────────────────
# Add this node to the replica set from the primary
# Primary hosts: ${primary_hosts}
# Run after primary RS is initialised:
#   rs.add({ host: "<this_host>:27017", hidden: true, priority: 0, votes: 0, secondaryDelaySecs: 3600 })
echo "DR node ready — add to RS from primary using rs.add()"
%{ endif }

%{ if backup_enabled }
# ── Nightly mongodump ────────────────────────────────────────────────────────
cat > /usr/local/bin/mongo_backup.sh << 'BKPEOF'
#!/bin/bash
DATE=$(date +%Y%m%d_%H%M%S)
OUT=/var/backups/mongodb/$DATE
mongodump --uri="mongodb://${admin_user}:${admin_password}@localhost:27017/?authSource=admin" \
  --gzip --out=$OUT
# Cloud upload handled by wrapper
BKPEOF
chmod +x /usr/local/bin/mongo_backup.sh
echo "0 3 * * * root /usr/local/bin/mongo_backup.sh" >> /etc/crontab
%{ endif }
