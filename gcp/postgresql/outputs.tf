output "pg_primary_ips"  { value = [for i in google_compute_instance.pg_primary : i.network_interface[0].network_ip] }
output "pg_dr_ips"       { value = [for i in google_compute_instance.pg_dr : i.network_interface[0].network_ip] }
output "etcd_ips"        { value = [for i in google_compute_instance.etcd_primary : i.network_interface[0].network_ip] }
output "ilb_ip"          { value = google_compute_forwarding_rule.pg_ilb.ip_address }
output "backup_bucket"   { value = google_storage_bucket.pg_backup.name }
