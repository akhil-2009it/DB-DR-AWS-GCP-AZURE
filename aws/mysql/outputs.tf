output "primary_instance_ips"  { value = aws_instance.mysql_primary[*].private_ip }
output "dr_instance_ips"       { value = aws_instance.mysql_dr[*].private_ip }
output "primary_nlb_dns"       { value = aws_lb.mysql_primary.dns_name }
output "primary_vpc_id"        { value = module.primary_vpc.vpc_id }
output "dr_vpc_id"             { value = module.dr_vpc.vpc_id }
output "backup_bucket_primary" { value = aws_s3_bucket.mysql_backup_primary.id }
output "sns_alerts_arn"        { value = aws_sns_topic.mysql_alerts.arn }
