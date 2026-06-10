output "primary_ips"    { value = aws_instance.mongodb_primary[*].private_ip }
output "dr_ips"         { value = aws_instance.mongodb_dr[*].private_ip }
output "backup_bucket"  { value = aws_s3_bucket.mongodb_backup.id }
output "alerts_arn"     { value = aws_sns_topic.mongodb_alerts.arn }
