# ─────────────────────────────────────────────────────────────────────────────
# AWS MongoDB HA — Replica Set (PSS) + Hot standby DR
# Primary: us-east-1 (3 voting members)  |  DR: us-west-2 (3 hidden delayed)
# Instance: r6i.4xlarge (16 vCPU / 128 GB RAM)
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

resource "aws_vpc_peering_connection" "mongo_peering" {
  provider = aws.primary; vpc_id = module.primary_vpc.vpc_id
  peer_vpc_id = module.dr_vpc.vpc_id; peer_region = var.dr_region; auto_accept = false
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-peering" })
}
resource "aws_vpc_peering_connection_accepter" "mongo_dr_accept" {
  provider = aws.dr; vpc_peering_connection_id = aws_vpc_peering_connection.mongo_peering.id
  auto_accept = true; tags = local.common_tags
}

resource "aws_security_group" "mongodb_primary" {
  provider = aws.primary; name = "${var.cluster_name}-sg"; vpc_id = module.primary_vpc.vpc_id
  ingress { from_port = 27017; to_port = 27017; protocol = "tcp"
    cidr_blocks = concat(var.allowed_cidr_blocks, [var.dr_vpc_cidr]) }
  ingress { from_port = 27017; to_port = 27017; protocol = "tcp"; self = true }
  egress  { from_port = 0; to_port = 0; protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-sg" })
}

resource "aws_security_group" "mongodb_dr" {
  provider = aws.dr; name = "${var.cluster_name}-dr-sg"; vpc_id = module.dr_vpc.vpc_id
  ingress { from_port = 27017; to_port = 27017; protocol = "tcp"
    cidr_blocks = concat(var.allowed_cidr_blocks, [var.primary_vpc_cidr]) }
  ingress { from_port = 27017; to_port = 27017; protocol = "tcp"; self = true }
  egress  { from_port = 0; to_port = 0; protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-dr-sg" })
}

resource "aws_ebs_volume" "mongo_data" {
  provider          = aws.primary
  count             = var.node_count
  availability_zone = var.primary_azs[count.index]
  size              = var.data_disk_size_gb; type = "gp3"; iops = 16000; throughput = 1000; encrypted = true
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-data-${count.index}" })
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

resource "aws_instance" "mongodb_primary" {
  provider = aws.primary; count = var.node_count
  ami = data.aws_ami.ubuntu_primary.id; instance_type = var.instance_type
  subnet_id = module.primary_vpc.private_subnets[count.index % length(module.primary_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.mongodb_primary.id]; key_name = var.key_name
  root_block_device { volume_size = 100; volume_type = "gp3"; encrypted = true }
  user_data = base64encode(templatefile("${path.module}/userdata/mongodb_aws.sh.tpl", {
    cluster_name    = var.cluster_name; node_index   = count.index
    mongodb_version = var.mongodb_version
    admin_password  = var.admin_password; replication_key = var.replication_key
    backup_bucket   = var.backup_bucket_primary; aws_region = var.primary_region; is_dr = false
  }))
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-primary-${count.index}", Role = count.index == 0 ? "primary" : "secondary" })
}

resource "aws_volume_attachment" "mongo_data" {
  provider = aws.primary; count = var.node_count
  device_name = "/dev/xvdb"; volume_id = aws_ebs_volume.mongo_data[count.index].id
  instance_id = aws_instance.mongodb_primary[count.index].id
}

resource "aws_instance" "mongodb_dr" {
  provider = aws.dr; count = var.node_count
  ami = data.aws_ami.ubuntu_dr.id; instance_type = var.instance_type
  subnet_id = module.dr_vpc.private_subnets[count.index % length(module.dr_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.mongodb_dr.id]; key_name = var.key_name
  root_block_device { volume_size = 100; volume_type = "gp3"; encrypted = true }
  user_data = base64encode(templatefile("${path.module}/userdata/mongodb_aws.sh.tpl", {
    cluster_name    = var.cluster_name; node_index   = count.index
    mongodb_version = var.mongodb_version
    admin_password  = var.admin_password; replication_key = var.replication_key
    backup_bucket   = var.backup_bucket_dr; aws_region = var.dr_region; is_dr = true
  }))
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-dr-${count.index}", Role = "dr-hidden-secondary" })
}

resource "aws_s3_bucket" "mongodb_backup" {
  provider = aws.primary; bucket = var.backup_bucket_primary
  tags = merge(local.common_tags, { Name = "mongodb-backup" })
}
resource "aws_s3_bucket_versioning" "mongodb_backup" {
  provider = aws.primary; bucket = aws_s3_bucket.mongodb_backup.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_lifecycle_configuration" "mongodb_backup" {
  provider = aws.primary; bucket = aws_s3_bucket.mongodb_backup.id
  rule { id = "expire"; status = "Enabled"; filter { prefix = "backups/" }
    expiration { days = 30 }; transition { days = 7; storage_class = "STANDARD_IA" } }
}

resource "aws_sns_topic" "mongodb_alerts" {
  provider = aws.primary; name = "${var.cluster_name}-alerts"; tags = local.common_tags
}
resource "aws_sns_topic_subscription" "mongo_email" {
  provider = aws.primary; topic_arn = aws_sns_topic.mongodb_alerts.arn
  protocol = "email"; endpoint = var.alert_email
}
