output "primary_ips"   { value = azurerm_network_interface.mysql_primary[*].private_ip_address }
output "dr_ips"        { value = azurerm_network_interface.mysql_dr[*].private_ip_address }
output "ilb_ip"        { value = azurerm_lb.mysql_primary.private_ip_address }
output "backup_storage" { value = azurerm_storage_account.mysql_backup.name }
