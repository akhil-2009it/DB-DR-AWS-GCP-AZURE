output "pg_primary_ips"   { value = aws_instance.pg_primary[*].private_ip }
output "pg_dr_ips"        { value = aws_instance.pg_dr[*].private_ip }
output "etcd_primary_ips" { value = aws_instance.etcd_primary[*].private_ip }
output "nlb_dns"          { value = aws_lb.pg_primary.dns_name }
output "backup_bucket"    { value = aws_s3_bucket.pg_backup.id }
