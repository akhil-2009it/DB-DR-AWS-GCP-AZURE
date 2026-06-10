output "primary_ips" { value = [for i in google_compute_instance.mongo_primary : i.network_interface[0].network_ip] }
output "dr_ips"      { value = [for i in google_compute_instance.mongo_dr : i.network_interface[0].network_ip] }
output "backup_bucket" { value = google_storage_bucket.mongo_backup.name }
