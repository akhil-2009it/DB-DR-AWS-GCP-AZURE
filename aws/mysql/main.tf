# ─────────────────────────────────────────────────────────────────────────────
# AWS MySQL HA — Multi-region active-passive + Hot standby DR
# Primary : us-east-1  |  DR : us-west-2
# Instance: r6i.4xlarge (16 vCPU / 128 GB RAM)
# Replication: MySQL Group Replication (primary region) + async cross-region
# ─────────────────────────────────────────────────────────────────────────────

locals {
  common_tags = merge(var.tags, {
    Cluster     = var.cluster_name
    Environment = var.environment
  })
}

# ── Primary VPC ───────────────────────────────────────────────────────────────
module "primary_vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"
  providers = { aws = aws.primary }

  name            = "${var.cluster_name}-primary-vpc"
  cidr            = var.primary_vpc_cidr
  azs             = var.primary_azs
  private_subnets = [for i, az in var.primary_azs : cidrsubnet(var.primary_vpc_cidr, 8, i + 10)]
  public_subnets  = [for i, az in var.primary_azs : cidrsubnet(var.primary_vpc_cidr, 8, i + 1)]
  enable_nat_gateway   = true
  single_nat_gateway   = false
  enable_dns_hostnames = true
  tags = local.common_tags
}

# ── DR VPC ────────────────────────────────────────────────────────────────────
module "dr_vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"
  providers = { aws = aws.dr }

  name            = "${var.cluster_name}-dr-vpc"
  cidr            = var.dr_vpc_cidr
  azs             = var.dr_azs
  private_subnets = [for i, az in var.dr_azs : cidrsubnet(var.dr_vpc_cidr, 8, i + 10)]
  public_subnets  = [for i, az in var.dr_azs : cidrsubnet(var.dr_vpc_cidr, 8, i + 1)]
  enable_nat_gateway   = true
  single_nat_gateway   = false
  enable_dns_hostnames = true
  tags = merge(local.common_tags, { Role = "dr" })
}

# ── VPC Peering (Primary ↔ DR) ────────────────────────────────────────────────
resource "aws_vpc_peering_connection" "primary_to_dr" {
  provider    = aws.primary
  vpc_id      = module.primary_vpc.vpc_id
  peer_vpc_id = module.dr_vpc.vpc_id
  peer_region = var.dr_region
  auto_accept = false
  tags        = merge(local.common_tags, { Name = "${var.cluster_name}-peering" })
}

resource "aws_vpc_peering_connection_accepter" "dr_accepter" {
  provider                  = aws.dr
  vpc_peering_connection_id = aws_vpc_peering_connection.primary_to_dr.id
  auto_accept               = true
  tags                      = merge(local.common_tags, { Name = "${var.cluster_name}-peering-accepter" })
}

# ── Security Groups ───────────────────────────────────────────────────────────
resource "aws_security_group" "mysql_primary" {
  provider    = aws.primary
  name        = "${var.cluster_name}-mysql-sg"
  description = "MySQL cluster - primary region"
  vpc_id      = module.primary_vpc.vpc_id

  ingress {
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    cidr_blocks = concat(var.allowed_cidr_blocks, [var.dr_vpc_cidr])
    description = "MySQL"
  }
  ingress {
    from_port   = 33061
    to_port     = 33061
    protocol    = "tcp"
    self        = true
    description = "Group Replication"
  }
  egress { from_port = 0; to_port = 0; protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-mysql-primary-sg" })
}

resource "aws_security_group" "mysql_dr" {
  provider    = aws.dr
  name        = "${var.cluster_name}-mysql-dr-sg"
  description = "MySQL cluster - DR region"
  vpc_id      = module.dr_vpc.vpc_id

  ingress {
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    cidr_blocks = concat(var.allowed_cidr_blocks, [var.primary_vpc_cidr])
    description = "MySQL"
  }
  ingress {
    from_port   = 33061
    to_port     = 33061
    protocol    = "tcp"
    self        = true
    description = "Group Replication"
  }
  egress { from_port = 0; to_port = 0; protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-mysql-dr-sg", Role = "dr" })
}

# ── IAM Role for backup to S3 ─────────────────────────────────────────────────
resource "aws_iam_role" "mysql_backup_role" {
  provider = aws.primary
  name     = "${var.cluster_name}-mysql-backup-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
  tags = local.common_tags
}

resource "aws_iam_role_policy" "mysql_s3_backup" {
  provider = aws.primary
  name     = "${var.cluster_name}-s3-backup-policy"
  role     = aws_iam_role.mysql_backup_role.id
  policy   = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject", "s3:ListBucket", "s3:DeleteObject"]
        Resource = [
          "arn:aws:s3:::${var.backup_bucket_primary}",
          "arn:aws:s3:::${var.backup_bucket_primary}/*",
          "arn:aws:s3:::${var.backup_bucket_dr}",
          "arn:aws:s3:::${var.backup_bucket_dr}/*"
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["cloudwatch:PutMetricData", "cloudwatch:PutMetricAlarm"]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "mysql_profile" {
  provider = aws.primary
  name     = "${var.cluster_name}-mysql-profile"
  role     = aws_iam_role.mysql_backup_role.name
}

# ── Data disk EBS volumes ─────────────────────────────────────────────────────
resource "aws_ebs_volume" "mysql_data_primary" {
  provider          = aws.primary
  count             = var.node_count
  availability_zone = var.primary_azs[count.index % length(var.primary_azs)]
  size              = var.data_disk_size_gb
  type              = "gp3"
  iops              = 16000
  throughput        = 1000
  encrypted         = true
  tags = merge(local.common_tags, { Name = "${var.cluster_name}-data-${count.index}" })
}

# ── Primary EC2 Instances ─────────────────────────────────────────────────────
data "aws_ami" "ubuntu_primary" {
  provider    = aws.primary
  most_recent = true
  owners      = ["099720109477"] # Canonical
  filter { name = "name";                values = ["ubuntu/images/hvm-ssd/ubuntu-22.04-*-amd64-server-*"] }
  filter { name = "virtualization-type"; values = ["hvm"] }
}

resource "aws_instance" "mysql_primary" {
  provider               = aws.primary
  count                  = var.node_count
  ami                    = data.aws_ami.ubuntu_primary.id
  instance_type          = var.instance_type
  subnet_id              = module.primary_vpc.private_subnets[count.index % length(module.primary_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.mysql_primary.id]
  iam_instance_profile   = aws_iam_instance_profile.mysql_profile.name
  key_name               = var.key_name

  root_block_device {
    volume_size = 100
    volume_type = "gp3"
    encrypted   = true
  }

  user_data = base64encode(templatefile("${path.module}/userdata/mysql_aws.sh.tpl", {
    cluster_name         = var.cluster_name
    node_index           = count.index
    mysql_version        = var.mysql_version
    root_password        = var.root_password
    replication_password = var.replication_password
    backup_bucket        = var.backup_bucket_primary
    aws_region           = var.primary_region
    is_dr                = false
    primary_host         = ""
  }))

  tags = merge(local.common_tags, {
    Name = "${var.cluster_name}-primary-${count.index}"
    Role = count.index == 0 ? "primary-writer" : "primary-replica"
  })
}

resource "aws_volume_attachment" "mysql_data_primary" {
  provider    = aws.primary
  count       = var.node_count
  device_name = "/dev/xvdb"
  volume_id   = aws_ebs_volume.mysql_data_primary[count.index].id
  instance_id = aws_instance.mysql_primary[count.index].id
}

# ── Internal Network Load Balancer (primary) ─────────────────────────────────
resource "aws_lb" "mysql_primary" {
  provider           = aws.primary
  name               = "${var.cluster_name}-nlb"
  internal           = true
  load_balancer_type = "network"
  subnets            = module.primary_vpc.private_subnets
  tags               = merge(local.common_tags, { Name = "${var.cluster_name}-nlb" })
}

resource "aws_lb_target_group" "mysql_writer" {
  provider    = aws.primary
  name        = "${var.cluster_name}-writer-tg"
  port        = 3306
  protocol    = "TCP"
  vpc_id      = module.primary_vpc.vpc_id
  health_check { protocol = "TCP"; port = "3306"; healthy_threshold = 2; unhealthy_threshold = 2 }
}

resource "aws_lb_listener" "mysql_writer" {
  provider          = aws.primary
  load_balancer_arn = aws_lb.mysql_primary.arn
  port              = 3306
  protocol          = "TCP"
  default_action { type = "forward"; target_group_arn = aws_lb_target_group.mysql_writer.arn }
}

resource "aws_lb_target_group_attachment" "mysql_primary" {
  provider         = aws.primary
  count            = var.node_count
  target_group_arn = aws_lb_target_group.mysql_writer.arn
  target_id        = aws_instance.mysql_primary[count.index].id
  port             = 3306
}

# ── DR EC2 Instances ──────────────────────────────────────────────────────────
data "aws_ami" "ubuntu_dr" {
  provider    = aws.dr
  most_recent = true
  owners      = ["099720109477"]
  filter { name = "name";                values = ["ubuntu/images/hvm-ssd/ubuntu-22.04-*-amd64-server-*"] }
  filter { name = "virtualization-type"; values = ["hvm"] }
}

resource "aws_instance" "mysql_dr" {
  provider               = aws.dr
  count                  = var.node_count
  ami                    = data.aws_ami.ubuntu_dr.id
  instance_type          = var.instance_type
  subnet_id              = module.dr_vpc.private_subnets[count.index % length(module.dr_vpc.private_subnets)]
  vpc_security_group_ids = [aws_security_group.mysql_dr.id]
  key_name               = var.key_name

  root_block_device {
    volume_size = 100
    volume_type = "gp3"
    encrypted   = true
  }

  user_data = base64encode(templatefile("${path.module}/userdata/mysql_aws.sh.tpl", {
    cluster_name         = var.cluster_name
    node_index           = count.index
    mysql_version        = var.mysql_version
    root_password        = var.root_password
    replication_password = var.replication_password
    backup_bucket        = var.backup_bucket_dr
    aws_region           = var.dr_region
    is_dr                = true
    primary_host         = aws_instance.mysql_primary[0].private_ip
  }))

  tags = merge(local.common_tags, {
    Name = "${var.cluster_name}-dr-${count.index}"
    Role = "dr-standby"
  })
}

# ── Route 53 Health Check + Failover ─────────────────────────────────────────
resource "aws_route53_health_check" "mysql_primary" {
  provider          = aws.primary
  ip_address        = aws_lb.mysql_primary.dns_name
  port              = 3306
  type              = "TCP"
  failure_threshold = 3
  request_interval  = 10
  tags              = merge(local.common_tags, { Name = "${var.cluster_name}-health-check" })
}

# ── CloudWatch Alarms ─────────────────────────────────────────────────────────
resource "aws_sns_topic" "mysql_alerts" {
  provider = aws.primary
  name     = "${var.cluster_name}-alerts"
  tags     = local.common_tags
}

resource "aws_sns_topic_subscription" "email_alert" {
  provider  = aws.primary
  topic_arn = aws_sns_topic.mysql_alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "cpu_high_primary" {
  provider            = aws.primary
  count               = var.node_count
  alarm_name          = "${var.cluster_name}-primary-${count.index}-cpu-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Average"
  threshold           = 80
  alarm_description   = "MySQL primary node high CPU"
  alarm_actions       = [aws_sns_topic.mysql_alerts.arn]
  dimensions          = { InstanceId = aws_instance.mysql_primary[count.index].id }
}

# ── S3 Backup Buckets ─────────────────────────────────────────────────────────
resource "aws_s3_bucket" "mysql_backup_primary" {
  provider = aws.primary
  bucket   = var.backup_bucket_primary
  tags     = merge(local.common_tags, { Name = "mysql-backup-primary" })
}

resource "aws_s3_bucket_versioning" "mysql_backup_primary" {
  provider = aws.primary
  bucket   = aws_s3_bucket.mysql_backup_primary.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "mysql_backup_primary" {
  provider = aws.primary
  bucket   = aws_s3_bucket.mysql_backup_primary.id
  rule {
    id     = "expire-old-backups"
    status = "Enabled"
    filter { prefix = "backups/" }
    expiration { days = 30 }
    transition { days = 7; storage_class = "STANDARD_IA" }
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "mysql_backup_primary" {
  provider = aws.primary
  bucket   = aws_s3_bucket.mysql_backup_primary.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "aws:kms" }
  }
}
