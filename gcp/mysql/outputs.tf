output "primary_instance_ips" { value = [for i in google_compute_instance.mysql_primary : i.network_interface[0].network_ip] }
output "dr_instance_ips"      { value = [for i in google_compute_instance.mysql_dr : i.network_interface[0].network_ip] }
output "ilb_ip"               { value = google_compute_forwarding_rule.mysql_ilb.ip_address }
output "backup_bucket"        { value = google_storage_bucket.mysql_backup.name }
