output "primary_ips"    { value = azurerm_network_interface.mongo_primary[*].private_ip_address }
output "dr_ips"         { value = azurerm_network_interface.mongo_dr[*].private_ip_address }
output "backup_storage" { value = azurerm_storage_account.mongo_backup.name }
