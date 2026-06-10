# DR & BCP Runbook — Database HA Clusters

**Classification**: Production  
**Owner**: DBA On-Call  
**Last Updated**: 2026-06-10

---

## RTO / RPO Targets

| Engine      | RPO          | RTO (Hot Standby) |
|-------------|--------------|-------------------|
| MySQL       | < 30 seconds | < 5 minutes       |
| MongoDB     | < 1 minute   | < 5 minutes       |
| PostgreSQL  | < 30 seconds | < 3 minutes       |

---

## Severity Classification

| Severity | Scenario                                    | Action              |
|----------|---------------------------------------------|---------------------|
| P0       | Entire primary region unavailable           | Full DR failover     |
| P1       | Primary DB cluster down, DR region healthy  | DR failover          |
| P2       | Single node failure in primary cluster      | Auto-heal (in-cluster HA) |
| P3       | Backup job failure                          | Manual backup + alert |

---

## DR Failover Procedures

### MySQL — AWS / GCP / Azure

**Pre-checks (5 min before failover decision)**
```bash
# 1. Confirm primary is unreachable
mysql -h <primary_nlb_ip> -u root -p -e "SELECT 1" 2>&1 || echo "PRIMARY DOWN"

# 2. Check DR replication lag
mysql -h <dr_node_0_ip> -u root -p -e "SHOW SLAVE STATUS\G" | grep "Seconds_Behind_Master"

# 3. Confirm DR cluster health
mysql -h <dr_node_0_ip> -u root -p -e "SELECT * FROM performance_schema.replication_group_members;"
```

**Failover Steps**
```bash
# Step 1: Stop replication on DR primary node (if still connected)
mysql -h <dr_node_0_ip> -u root -p -e "STOP SLAVE; RESET SLAVE ALL;"

# Step 2: Verify DR node is caught up
mysql -h <dr_node_0_ip> -u root -p -e "SHOW MASTER STATUS;"

# Step 3: Promote DR node as new primary (Group Replication)
mysql -h <dr_node_0_ip> -u root -p <<SQL
SET GLOBAL group_replication_bootstrap_group=ON;
START GROUP_REPLICATION;
SET GLOBAL group_replication_bootstrap_group=OFF;
SQL

# Step 4: Add remaining DR nodes to the group
# (run on each dr_node_1 and dr_node_2)
mysql -h <dr_node_1_ip> -u root -p -e "START GROUP_REPLICATION;"

# Step 5: Update DNS / Load Balancer endpoint
# AWS: Update Route53 record or NLB target group to point to DR NLB
# GCP: Update Cloud DNS / forwarding rule to DR forwarding rule IP
# Azure: Update Azure DNS / update LB backend pool

# Step 6: Notify stakeholders
echo "MySQL DR failover complete. New write endpoint: <dr_nlb_ip>"
```

**Post-Failover Validation**
```bash
mysql -h <dr_nlb_ip> -u root -p -e "SELECT @@hostname, @@read_only;"
mysql -h <dr_nlb_ip> -u root -p -e "INSERT INTO healthcheck.test VALUES (NOW());"
```

---

### MongoDB — AWS / GCP / Azure

**Pre-checks**
```bash
mongosh "mongodb://mongoadmin:<password>@<primary_node_0>:27017/?authSource=admin" \
  --eval "rs.status()" | grep -E '"stateStr"|"health"'
```

**Failover Steps**
```bash
# Step 1: Connect to DR cluster and check members
mongosh "mongodb://mongoadmin:<password>@<dr_node_0>:27017/?authSource=admin" \
  --eval "rs.status()"

# Step 2: Remove hidden/delayed flags from DR members and set priority
mongosh "mongodb://mongoadmin:<password>@<dr_node_0>:27017/?authSource=admin" <<JS
var cfg = rs.conf();
cfg.members.forEach(function(m) {
  m.hidden = false;
  m.priority = 1;
  m.votes = 1;
  m.secondaryDelaySecs = 0;
});
rs.reconfig(cfg, { force: true });
JS

# Step 3: Wait for primary election (< 30 seconds)
sleep 30
mongosh "mongodb://mongoadmin:<password>@<dr_node_0>:27017/?authSource=admin" \
  --eval "rs.isMaster()" | grep '"ismaster"'

# Step 4: Update connection strings in applications / update DNS

# Step 5: Validate writes
mongosh "mongodb://mongoadmin:<password>@<dr_node_0>:27017/?authSource=admin" \
  --eval "db.getSiblingDB('healthcheck').test.insertOne({ ts: new Date() })"
```

---

### PostgreSQL — AWS / GCP / Azure

**Pre-checks**
```bash
# Check Patroni cluster status
patronictl -c /etc/patroni/config.yml list

# Check DR standby lag
psql -h <dr_node_0> -U postgres -c "SELECT now() - pg_last_xact_replay_timestamp() AS lag;"
```

**Failover Steps**
```bash
# Step 1: On DR node-0 — detach from primary region standby cluster
# Edit /etc/patroni/config.yml — remove the standby_cluster section
sed -i '/^standby_cluster:/,/^[^ ]/d' /etc/patroni/config.yml

# Step 2: Reload Patroni on all DR nodes
for host in <dr_node_0> <dr_node_1> <dr_node_2>; do
  ssh $host "patronictl -c /etc/patroni/config.yml reload <cluster_name>"
done

# Step 3: Trigger leader election
patronictl -c /etc/patroni/config.yml failover <cluster_name> --master <old_primary> \
  --candidate <dr_node_0> --force

# Step 4: Verify new leader
patronictl -c /etc/patroni/config.yml list

# Step 5: Update NLB/ILB or DNS to point to DR ILB endpoint

# Step 6: Validate
psql -h <dr_ilb_ip> -U postgres -c "SELECT pg_is_in_recovery(), inet_server_addr();"
```

---

## Backup & Restore (BCP)

### Backup Schedule
| Engine     | Schedule  | Destination            | Retention |
|------------|-----------|------------------------|-----------|
| MySQL      | Daily 02:00 | S3 / GCS / Blob       | 30 days   |
| MongoDB    | Daily 03:00 | S3 / GCS / Blob       | 30 days   |
| PostgreSQL | Daily 01:00 + continuous WAL | S3 / GCS / Blob | 30 days |

### MySQL Point-in-Time Restore (AWS example)
```bash
# 1. Download backup from S3
aws s3 cp s3://<backup_bucket>/mysql/<DATE>.tar.gz /tmp/

# 2. Extract and prepare
tar -xzf /tmp/<DATE>.tar.gz -C /tmp/restore/
xtrabackup --prepare --target-dir=/tmp/restore/<DATE>

# 3. Stop MySQL, copy files
systemctl stop mysql
rm -rf /var/lib/mysql/*
xtrabackup --copy-back --target-dir=/tmp/restore/<DATE>
chown -R mysql:mysql /var/lib/mysql

# 4. Start and verify
systemctl start mysql
mysql -u root -p -e "SHOW DATABASES;"
```

### MongoDB Restore
```bash
# Download
aws s3 cp s3://<bucket>/mongodb/<DATE>.gz /tmp/

# Restore
mongorestore --uri="mongodb://mongoadmin:<pwd>@localhost:27017/?authSource=admin" \
  --gzip --archive=/tmp/<DATE>.gz --drop
```

### PostgreSQL PITR
```bash
# Download base backup
aws s3 cp s3://<bucket>/basebackup/<DATE>.tar.gz /tmp/
tar -xzf /tmp/<DATE>.tar.gz -C /var/lib/postgresql/16/main --strip-components=1

# Configure recovery target
cat > /var/lib/postgresql/16/main/recovery.conf << CONF
restore_command = 'aws s3 cp s3://<bucket>/wal/%f %p'
recovery_target_time = '2026-06-10 14:30:00'
recovery_target_action = 'promote'
CONF

systemctl start patroni
```

---

## BCP Checklist

### Weekly DR Test (every Sunday 02:00 UTC)
- [ ] Verify replication lag < 60 seconds on all DR clusters
- [ ] Run `patronictl list` on PostgreSQL DR clusters
- [ ] Verify MongoDB DR replica set membership via `rs.status()`
- [ ] Check backup job logs — no failures in last 7 days
- [ ] Test restore of a random backup to a test instance (first Sunday of month)
- [ ] Confirm DNS failover TTL values are set to 60 seconds or less

### Monthly DR Drill
- [ ] Simulate full primary region outage in non-production environment
- [ ] Execute full failover procedure and measure actual RTO
- [ ] Document actual RPO (replication lag at time of failover)
- [ ] Update this runbook with any findings

### Escalation Path
1. DBA On-Call: `dba-oncall@company.com`
2. Infrastructure Lead
3. Engineering VP
4. CTO

---

## Rollback (Failback to Primary)

Once primary region is restored:

1. Verify primary cluster health
2. Re-establish replication: DR → Primary (reverse)
3. Confirm data is consistent
4. Schedule maintenance window for failback
5. Update DNS/LB endpoints back to primary
6. Reset DR cluster to standby role
