output "pg_primary_ips"   { value = azurerm_network_interface.pg_primary[*].private_ip_address }
output "pg_dr_ips"        { value = azurerm_network_interface.pg_dr[*].private_ip_address }
output "etcd_primary_ips" { value = azurerm_network_interface.etcd_primary[*].private_ip_address }
output "ilb_ip"           { value = azurerm_lb.pg_primary.private_ip_address }
output "backup_storage"   { value = azurerm_storage_account.pg_backup.name }
