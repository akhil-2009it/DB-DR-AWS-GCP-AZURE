#!/bin/bash
set -euo pipefail
apt-get update -qq && apt-get install -y etcd
NODE_IP=$(hostname -I | awk '{print $1}')
NODE_NAME="${cluster_name}-etcd-${node_index}"
systemctl stop etcd || true
cat > /etc/default/etcd << ETCDCONF
ETCD_NAME=$NODE_NAME
ETCD_DATA_DIR=/var/lib/etcd
ETCD_LISTEN_CLIENT_URLS=http://0.0.0.0:2379
ETCD_ADVERTISE_CLIENT_URLS=http://$NODE_IP:2379
ETCD_LISTEN_PEER_URLS=http://0.0.0.0:2380
ETCD_INITIAL_ADVERTISE_PEER_URLS=http://$NODE_IP:2380
ETCD_INITIAL_CLUSTER_TOKEN=${cluster_name}-etcd-cluster
ETCD_INITIAL_CLUSTER_STATE=new
ETCDCONF
systemctl enable etcd && systemctl start etcd
