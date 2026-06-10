# ─────────────────────────────────────────────────────────────────────────────
# AWS PostgreSQL HA — Patroni + etcd DCS + Hot standby DR
# Primary: us-east-1  |  DR: us-west-2
# Instance: r6i.4xlarge (16 vCPU / 128 GB RAM)
# etcd: 3-node cluster per region for DCS
# ─────────────────────────────────────────────────────────────────────────────

locals {
  common_tags = merge(var.tags, { Cluster = var.cluster_name, Environment = var.environment })
}

module "primary_vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"
  providers = { aws = aws.primary }
  name = "${var.cluster_name}-primary-vpc"; cidr = var.primary_vpc_cidr
  azs = var.primary_azs
  private_subnets = [for i, _ in var.primary_azs : cidrsubnet(var.primary_vpc_cidr, 8, i + 10)]
  public_subnets  = [for i, _ in var.primary_azs : cidrsubnet(var.primary_vpc_cidr, 8, i + 1)]
  enable_nat_gateway = true; enable_dns_hostnames = true; tags = local.common_tags
}

module "dr_vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"
  providers = { aws = aws.dr }
  name = "${var.cluster_name}-dr-vpc"; cidr = var.dr_vpc_cidr
  azs = var.dr_azs
  private_subnets = [for i, _ in var.dr_azs : cidrsubnet(var.dr_vpc_cidr, 8, i + 10)]
  public_subnets  = [for i, _ in var.dr_azs : cidrsubnet(var.dr_vpc_cidr, 8, i + 1)]
  enable_nat_gateway = true; enable_dns_hostnames = true
  tags = merge(local.common_tags, { Role = "dr" })
}

resource "aws_vpc_peering_connection" "pg_peering" {
  provider = aws.primary; vpc_id = module.primary_vpc.vpc_id
  peer_vpc_id = module.dr_vpc.vpc_id; peer_region = var.dr_region; auto_accept = false
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-peering" })
}
resource "aws_vpc_peering_connection_accepter" "pg_dr_accept" {
  provider = aws.dr; vpc_peering_connection_id = aws_vpc_peering_connection.pg_peering.id
  auto_accept = true; tags = local.common_tags
}

resource "aws_security_group" "pg_primary" {
  provider = aws.primary; name = "${var.cluster_name}-pg-sg"; vpc_id = module.primary_vpc.vpc_id
  ingress { from_port = 5432; to_port = 5432; protocol = "tcp"
    cidr_blocks = concat(var.allowed_cidr_blocks, [var.dr_vpc_cidr]) }
  ingress { from_port = 8008; to_port = 8008; protocol = "tcp"; self = true; description = "Patroni REST API" }
  ingress { from_port = 2379; to_port = 2380; protocol = "tcp"; self = true; description = "etcd" }
  egress { from_port = 0; to_port = 0; protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-pg-sg" })
}

resource "aws_security_group" "pg_dr" {
  provider = aws.dr; name = "${var.cluster_name}-pg-dr-sg"; vpc_id = module.dr_vpc.vpc_id
  ingress { from_port = 5432; to_port = 5432; protocol = "tcp"
    cidr_blocks = concat(var.allowed_cidr_blocks, [var.primary_vpc_cidr]) }
  ingress { from_port = 8008; to_port = 8008; protocol = "tcp"; self = true }
  ingress { from_port = 2379; to_port = 2380; protocol = "tcp"; self = true }
  egress { from_port = 0; to_port = 0; protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-pg-dr-sg" })
}

data "aws_ami" "ubuntu_primary" {
  provider = aws.primary; most_recent = true; owners = ["099720109477"]
  filter { name = "name"; values = ["ubuntu/images/hvm-ssd/ubuntu-22.04-*-amd64-server-*"] }
  filter { name = "virtualization-type"; values = ["hvm"] }
}
data "aws_ami" "ubuntu_dr" {
  provider = aws.dr; most_recent = true; owners = ["099720109477"]
  filter { name = "name"; values = ["ubuntu/images/hvm-ssd/ubuntu-22.04-*-amd64-server-*"] }
  filter { name = "virtualization-type"; values = ["hvm"] }
}

# etcd cluster (primary)
resource "aws_instance" "etcd_primary" {
  provider = aws.primary; count = var.etcd_node_count
  ami = data.aws_ami.ubuntu_primary.id; instance_type = "t3.medium"
  subnet_id = module.primary_vpc.private_subnets[count.index % length(module.primary_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.pg_primary.id]; key_name = var.key_name
  root_block_device { volume_size = 30; volume_type = "gp3"; encrypted = true }
  user_data = base64encode(templatefile("${path.module}/userdata/etcd_aws.sh.tpl", {
    cluster_name = var.cluster_name; node_index = count.index; node_count = var.etcd_node_count
  }))
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-etcd-${count.index}", Role = "etcd" })
}

resource "aws_ebs_volume" "pg_data_primary" {
  provider = aws.primary; count = var.node_count
  availability_zone = var.primary_azs[count.index]
  size = var.data_disk_size_gb; type = "gp3"; iops = 16000; throughput = 1000; encrypted = true
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-pg-data-${count.index}" })
}

resource "aws_instance" "pg_primary" {
  provider = aws.primary; count = var.node_count
  ami = data.aws_ami.ubuntu_primary.id; instance_type = var.instance_type
  subnet_id = module.primary_vpc.private_subnets[count.index % length(module.primary_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.pg_primary.id]; key_name = var.key_name
  root_block_device { volume_size = 100; volume_type = "gp3"; encrypted = true }
  user_data = base64encode(templatefile("${path.module}/userdata/pg_aws.sh.tpl", {
    cluster_name         = var.cluster_name; node_index = count.index
    pg_version           = var.pg_version
    postgres_password    = var.postgres_password
    replication_password = var.replication_password
    etcd_endpoints       = join(",", [for i in aws_instance.etcd_primary : "${i.private_ip}:2379"])
    backup_bucket        = var.backup_bucket_primary; aws_region = var.primary_region; is_dr = false
    primary_host         = ""
  }))
  depends_on = [aws_instance.etcd_primary]
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-pg-${count.index}", Role = "postgresql" })
}

resource "aws_volume_attachment" "pg_data_primary" {
  provider = aws.primary; count = var.node_count
  device_name = "/dev/xvdb"; volume_id = aws_ebs_volume.pg_data_primary[count.index].id
  instance_id = aws_instance.pg_primary[count.index].id
}

# etcd cluster (DR)
resource "aws_instance" "etcd_dr" {
  provider = aws.dr; count = var.etcd_node_count
  ami = data.aws_ami.ubuntu_dr.id; instance_type = "t3.medium"
  subnet_id = module.dr_vpc.private_subnets[count.index % length(module.dr_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.pg_dr.id]; key_name = var.key_name
  root_block_device { volume_size = 30; volume_type = "gp3"; encrypted = true }
  user_data = base64encode(templatefile("${path.module}/userdata/etcd_aws.sh.tpl", {
    cluster_name = "${var.cluster_name}-dr"; node_index = count.index; node_count = var.etcd_node_count
  }))
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-etcd-dr-${count.index}", Role = "etcd-dr" })
}

resource "aws_instance" "pg_dr" {
  provider = aws.dr; count = var.node_count
  ami = data.aws_ami.ubuntu_dr.id; instance_type = var.instance_type
  subnet_id = module.dr_vpc.private_subnets[count.index % length(module.dr_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.pg_dr.id]; key_name = var.key_name
  root_block_device { volume_size = 100; volume_type = "gp3"; encrypted = true }
  user_data = base64encode(templatefile("${path.module}/userdata/pg_aws.sh.tpl", {
    cluster_name         = "${var.cluster_name}-dr"; node_index = count.index
    pg_version           = var.pg_version
    postgres_password    = var.postgres_password
    replication_password = var.replication_password
    etcd_endpoints       = join(",", [for i in aws_instance.etcd_dr : "${i.private_ip}:2379"])
    backup_bucket        = var.backup_bucket_dr; aws_region = var.dr_region; is_dr = true
    primary_host         = aws_instance.pg_primary[0].private_ip
  }))
  depends_on = [aws_instance.etcd_dr, aws_instance.pg_primary]
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-pg-dr-${count.index}", Role = "dr" })
}

# Internal NLB for PostgreSQL (primary)
resource "aws_lb" "pg_primary" {
  provider = aws.primary; name = "${var.cluster_name}-nlb"; internal = true
  load_balancer_type = "network"; subnets = module.primary_vpc.private_subnets
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-nlb" })
}
resource "aws_lb_target_group" "pg_writer" {
  provider = aws.primary; name = "${var.cluster_name}-writer-tg"
  port = 5432; protocol = "TCP"; vpc_id = module.primary_vpc.vpc_id
  health_check { protocol = "HTTP"; port = "8008"; path = "/primary"; healthy_threshold = 2; unhealthy_threshold = 2 }
}
resource "aws_lb_listener" "pg_writer" {
  provider = aws.primary; load_balancer_arn = aws_lb.pg_primary.arn; port = 5432; protocol = "TCP"
  default_action { type = "forward"; target_group_arn = aws_lb_target_group.pg_writer.arn }
}
resource "aws_lb_target_group_attachment" "pg_primary" {
  provider = aws.primary; count = var.node_count
  target_group_arn = aws_lb_target_group.pg_writer.arn
  target_id = aws_instance.pg_primary[count.index].id; port = 5432
}

resource "aws_s3_bucket" "pg_backup" {
  provider = aws.primary; bucket = var.backup_bucket_primary; tags = local.common_tags
}
resource "aws_s3_bucket_versioning" "pg_backup" {
  provider = aws.primary; bucket = aws_s3_bucket.pg_backup.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_lifecycle_configuration" "pg_backup" {
  provider = aws.primary; bucket = aws_s3_bucket.pg_backup.id
  rule { id = "expire"; status = "Enabled"; filter { prefix = "backups/" }
    expiration { days = 30 }; transition { days = 7; storage_class = "STANDARD_IA" } }
}

resource "aws_sns_topic" "pg_alerts" {
  provider = aws.primary; name = "${var.cluster_name}-alerts"; tags = local.common_tags
}
resource "aws_sns_topic_subscription" "pg_email" {
  provider = aws.primary; topic_arn = aws_sns_topic.pg_alerts.arn
  protocol = "email"; endpoint = var.alert_email
}
