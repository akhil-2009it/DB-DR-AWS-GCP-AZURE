# ─────────────────────────────────────────────────────────────────────────────
# Azure MongoDB HA — Replica Set + Hot standby DR
# Primary: eastus  |  DR: westus2  |  Standard_E16s_v3
# ─────────────────────────────────────────────────────────────────────────────
locals {
  tags = merge(var.tags, { Cluster = var.cluster_name, Environment = var.environment })
}

resource "azurerm_resource_group" "mongo_primary" {
  name = "${var.cluster_name}-primary-rg"; location = var.primary_location; tags = local.tags
}
resource "azurerm_resource_group" "mongo_dr" {
  name = "${var.cluster_name}-dr-rg"; location = var.dr_location; tags = merge(local.tags, { Role = "dr" })
}
resource "azurerm_virtual_network" "mongo_primary" {
  name = "${var.cluster_name}-primary-vnet"; address_space = [var.primary_vnet_cidr]
  location = var.primary_location; resource_group_name = azurerm_resource_group.mongo_primary.name; tags = local.tags
}
resource "azurerm_virtual_network" "mongo_dr" {
  name = "${var.cluster_name}-dr-vnet"; address_space = [var.dr_vnet_cidr]
  location = var.dr_location; resource_group_name = azurerm_resource_group.mongo_dr.name
  tags = merge(local.tags, { Role = "dr" })
}
resource "azurerm_subnet" "mongo_primary" {
  name = "primary-subnet"; resource_group_name = azurerm_resource_group.mongo_primary.name
  virtual_network_name = azurerm_virtual_network.mongo_primary.name; address_prefixes = [var.primary_subnet_cidr]
}
resource "azurerm_subnet" "mongo_dr" {
  name = "dr-subnet"; resource_group_name = azurerm_resource_group.mongo_dr.name
  virtual_network_name = azurerm_virtual_network.mongo_dr.name; address_prefixes = [var.dr_subnet_cidr]
}
resource "azurerm_virtual_network_peering" "mongo_p2d" {
  name = "primary-to-dr"; resource_group_name = azurerm_resource_group.mongo_primary.name
  virtual_network_name = azurerm_virtual_network.mongo_primary.name
  remote_virtual_network_id = azurerm_virtual_network.mongo_dr.id; allow_forwarded_traffic = true
}
resource "azurerm_virtual_network_peering" "mongo_d2p" {
  name = "dr-to-primary"; resource_group_name = azurerm_resource_group.mongo_dr.name
  virtual_network_name = azurerm_virtual_network.mongo_dr.name
  remote_virtual_network_id = azurerm_virtual_network.mongo_primary.id; allow_forwarded_traffic = true
}
resource "azurerm_network_security_group" "mongo_primary" {
  name = "${var.cluster_name}-primary-nsg"; location = var.primary_location
  resource_group_name = azurerm_resource_group.mongo_primary.name; tags = local.tags
  security_rule {
    name = "allow-mongo"; priority = 100; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range = "*"; destination_port_range = "27017"
    source_address_prefixes = concat(var.allowed_ip_ranges, [var.dr_subnet_cidr])
    destination_address_prefix = "*"
  }
}
resource "azurerm_network_security_group" "mongo_dr" {
  name = "${var.cluster_name}-dr-nsg"; location = var.dr_location
  resource_group_name = azurerm_resource_group.mongo_dr.name; tags = merge(local.tags, { Role = "dr" })
  security_rule {
    name = "allow-mongo"; priority = 100; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range = "*"; destination_port_range = "27017"
    source_address_prefixes = concat(var.allowed_ip_ranges, [var.primary_subnet_cidr])
    destination_address_prefix = "*"
  }
}
resource "azurerm_subnet_network_security_group_association" "mongo_primary" {
  subnet_id = azurerm_subnet.mongo_primary.id; network_security_group_id = azurerm_network_security_group.mongo_primary.id
}
resource "azurerm_subnet_network_security_group_association" "mongo_dr" {
  subnet_id = azurerm_subnet.mongo_dr.id; network_security_group_id = azurerm_network_security_group.mongo_dr.id
}
resource "azurerm_storage_account" "mongo_backup" {
  name = var.backup_storage_account; resource_group_name = azurerm_resource_group.mongo_primary.name
  location = var.primary_location; account_tier = "Standard"; account_replication_type = "GRS"
  min_tls_version = "TLS1_2"; tags = local.tags
}
resource "azurerm_storage_container" "mongo_backup" {
  name = "mongodb-backups"; storage_account_name = azurerm_storage_account.mongo_backup.name
  container_access_type = "private"
}
resource "azurerm_availability_set" "mongo_primary" {
  name = "${var.cluster_name}-avset"; location = var.primary_location
  resource_group_name = azurerm_resource_group.mongo_primary.name
  platform_fault_domain_count = 3; managed = true; tags = local.tags
}
resource "azurerm_network_interface" "mongo_primary" {
  count = var.node_count; name = "${var.cluster_name}-primary-nic-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.mongo_primary.name; tags = local.tags
  ip_configuration { name = "internal"; subnet_id = azurerm_subnet.mongo_primary.id; private_ip_address_allocation = "Dynamic" }
}
resource "azurerm_managed_disk" "mongo_data_primary" {
  count = var.node_count; name = "${var.cluster_name}-data-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.mongo_primary.name
  storage_account_type = "Premium_LRS"; create_option = "Empty"; disk_size_gb = var.data_disk_size_gb; tags = local.tags
}
resource "azurerm_linux_virtual_machine" "mongo_primary" {
  count = var.node_count; name = "${var.cluster_name}-primary-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.mongo_primary.name
  size = var.vm_size; availability_set_id = azurerm_availability_set.mongo_primary.id
  admin_username = var.admin_username; disable_password_authentication = true
  network_interface_ids = [azurerm_network_interface.mongo_primary[count.index].id]
  tags = merge(local.tags, { Role = count.index == 0 ? "primary" : "secondary" })
  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }
  os_disk { caching = "ReadWrite"; storage_account_type = "Premium_LRS"; disk_size_gb = 128 }
  source_image_reference { publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"; sku = "22_04-lts-gen2"; version = "latest" }
  custom_data = base64encode(templatefile("${path.module}/scripts/mongodb_azure.sh.tpl", {
    cluster_name = var.cluster_name; node_index = count.index; mongodb_version = var.mongodb_version
    admin_password = var.admin_password; replication_key = var.replication_key
    storage_account = var.backup_storage_account; is_dr = false
  }))
}
resource "azurerm_virtual_machine_data_disk_attachment" "mongo_primary" {
  count = var.node_count; managed_disk_id = azurerm_managed_disk.mongo_data_primary[count.index].id
  virtual_machine_id = azurerm_linux_virtual_machine.mongo_primary[count.index].id; lun = 0; caching = "None"
}
resource "azurerm_network_interface" "mongo_dr" {
  count = var.node_count; name = "${var.cluster_name}-dr-nic-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.mongo_dr.name
  tags = merge(local.tags, { Role = "dr" })
  ip_configuration { name = "internal"; subnet_id = azurerm_subnet.mongo_dr.id; private_ip_address_allocation = "Dynamic" }
}
resource "azurerm_managed_disk" "mongo_data_dr" {
  count = var.node_count; name = "${var.cluster_name}-dr-data-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.mongo_dr.name
  storage_account_type = "Premium_LRS"; create_option = "Empty"; disk_size_gb = var.data_disk_size_gb
  tags = merge(local.tags, { Role = "dr" })
}
resource "azurerm_linux_virtual_machine" "mongo_dr" {
  count = var.node_count; name = "${var.cluster_name}-dr-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.mongo_dr.name
  size = var.vm_size; admin_username = var.admin_username; disable_password_authentication = true
  network_interface_ids = [azurerm_network_interface.mongo_dr[count.index].id]
  tags = merge(local.tags, { Role = "dr-hidden-secondary" })
  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }
  os_disk { caching = "ReadWrite"; storage_account_type = "Premium_LRS"; disk_size_gb = 128 }
  source_image_reference { publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"; sku = "22_04-lts-gen2"; version = "latest" }
  custom_data = base64encode(templatefile("${path.module}/scripts/mongodb_azure.sh.tpl", {
    cluster_name = var.cluster_name; node_index = count.index; mongodb_version = var.mongodb_version
    admin_password = var.admin_password; replication_key = var.replication_key
    storage_account = var.backup_storage_account; is_dr = true
  }))
}
resource "azurerm_virtual_machine_data_disk_attachment" "mongo_dr" {
  count = var.node_count; managed_disk_id = azurerm_managed_disk.mongo_data_dr[count.index].id
  virtual_machine_id = azurerm_linux_virtual_machine.mongo_dr[count.index].id; lun = 0; caching = "None"
}
