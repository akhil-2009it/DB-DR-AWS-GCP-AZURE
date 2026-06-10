# ─────────────────────────────────────────────────────────────────────────────
# Azure PostgreSQL HA — Patroni + etcd + Hot standby DR
# Primary: eastus  |  DR: westus2  |  Standard_E16s_v3
# ─────────────────────────────────────────────────────────────────────────────
locals {
  tags = merge(var.tags, { Cluster = var.cluster_name, Environment = var.environment })
}

resource "azurerm_resource_group" "pg_primary" {
  name = "${var.cluster_name}-primary-rg"; location = var.primary_location; tags = local.tags
}
resource "azurerm_resource_group" "pg_dr" {
  name = "${var.cluster_name}-dr-rg"; location = var.dr_location; tags = merge(local.tags, { Role = "dr" })
}
resource "azurerm_virtual_network" "pg_primary" {
  name = "${var.cluster_name}-primary-vnet"; address_space = [var.primary_vnet_cidr]
  location = var.primary_location; resource_group_name = azurerm_resource_group.pg_primary.name; tags = local.tags
}
resource "azurerm_virtual_network" "pg_dr" {
  name = "${var.cluster_name}-dr-vnet"; address_space = [var.dr_vnet_cidr]
  location = var.dr_location; resource_group_name = azurerm_resource_group.pg_dr.name
  tags = merge(local.tags, { Role = "dr" })
}
resource "azurerm_subnet" "pg_primary" {
  name = "primary-subnet"; resource_group_name = azurerm_resource_group.pg_primary.name
  virtual_network_name = azurerm_virtual_network.pg_primary.name; address_prefixes = [var.primary_subnet_cidr]
}
resource "azurerm_subnet" "pg_dr" {
  name = "dr-subnet"; resource_group_name = azurerm_resource_group.pg_dr.name
  virtual_network_name = azurerm_virtual_network.pg_dr.name; address_prefixes = [var.dr_subnet_cidr]
}
resource "azurerm_virtual_network_peering" "pg_p2d" {
  name = "primary-to-dr"; resource_group_name = azurerm_resource_group.pg_primary.name
  virtual_network_name = azurerm_virtual_network.pg_primary.name
  remote_virtual_network_id = azurerm_virtual_network.pg_dr.id; allow_forwarded_traffic = true
}
resource "azurerm_virtual_network_peering" "pg_d2p" {
  name = "dr-to-primary"; resource_group_name = azurerm_resource_group.pg_dr.name
  virtual_network_name = azurerm_virtual_network.pg_dr.name
  remote_virtual_network_id = azurerm_virtual_network.pg_primary.id; allow_forwarded_traffic = true
}
resource "azurerm_network_security_group" "pg_primary" {
  name = "${var.cluster_name}-pg-nsg"; location = var.primary_location
  resource_group_name = azurerm_resource_group.pg_primary.name; tags = local.tags
  security_rule { name = "allow-pg"; priority = 100; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range = "*"; destination_port_ranges = ["5432", "8008", "2379", "2380"]
    source_address_prefixes = concat(var.allowed_ip_ranges, [var.dr_subnet_cidr])
    destination_address_prefix = "*" }
}
resource "azurerm_network_security_group" "pg_dr" {
  name = "${var.cluster_name}-pg-dr-nsg"; location = var.dr_location
  resource_group_name = azurerm_resource_group.pg_dr.name; tags = merge(local.tags, { Role = "dr" })
  security_rule { name = "allow-pg"; priority = 100; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range = "*"; destination_port_ranges = ["5432", "8008", "2379", "2380"]
    source_address_prefixes = concat(var.allowed_ip_ranges, [var.primary_subnet_cidr])
    destination_address_prefix = "*" }
}
resource "azurerm_subnet_network_security_group_association" "pg_primary" {
  subnet_id = azurerm_subnet.pg_primary.id; network_security_group_id = azurerm_network_security_group.pg_primary.id
}
resource "azurerm_subnet_network_security_group_association" "pg_dr" {
  subnet_id = azurerm_subnet.pg_dr.id; network_security_group_id = azurerm_network_security_group.pg_dr.id
}
resource "azurerm_storage_account" "pg_backup" {
  name = var.backup_storage_account; resource_group_name = azurerm_resource_group.pg_primary.name
  location = var.primary_location; account_tier = "Standard"; account_replication_type = "GRS"
  min_tls_version = "TLS1_2"; tags = local.tags
}
resource "azurerm_storage_container" "pg_backup" {
  name = "pg-backups"; storage_account_name = azurerm_storage_account.pg_backup.name; container_access_type = "private"
}

# etcd nodes (primary)
resource "azurerm_network_interface" "etcd_primary" {
  count = var.etcd_node_count; name = "${var.cluster_name}-etcd-nic-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.pg_primary.name; tags = local.tags
  ip_configuration { name = "internal"; subnet_id = azurerm_subnet.pg_primary.id; private_ip_address_allocation = "Dynamic" }
}
resource "azurerm_linux_virtual_machine" "etcd_primary" {
  count = var.etcd_node_count; name = "${var.cluster_name}-etcd-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.pg_primary.name
  size = var.etcd_vm_size; admin_username = var.admin_username; disable_password_authentication = true
  network_interface_ids = [azurerm_network_interface.etcd_primary[count.index].id]; tags = local.tags
  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }
  os_disk { caching = "ReadWrite"; storage_account_type = "Standard_LRS"; disk_size_gb = 32 }
  source_image_reference { publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"; sku = "22_04-lts-gen2"; version = "latest" }
  custom_data = base64encode(templatefile("${path.module}/scripts/etcd_azure.sh.tpl", {
    cluster_name = var.cluster_name; node_index = count.index; node_count = var.etcd_node_count
  }))
}

resource "azurerm_availability_set" "pg_primary" {
  name = "${var.cluster_name}-avset"; location = var.primary_location
  resource_group_name = azurerm_resource_group.pg_primary.name
  platform_fault_domain_count = 3; managed = true; tags = local.tags
}
resource "azurerm_network_interface" "pg_primary" {
  count = var.node_count; name = "${var.cluster_name}-pg-nic-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.pg_primary.name; tags = local.tags
  ip_configuration { name = "internal"; subnet_id = azurerm_subnet.pg_primary.id; private_ip_address_allocation = "Dynamic" }
}
resource "azurerm_managed_disk" "pg_data_primary" {
  count = var.node_count; name = "${var.cluster_name}-pg-data-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.pg_primary.name
  storage_account_type = "Premium_LRS"; create_option = "Empty"; disk_size_gb = var.data_disk_size_gb; tags = local.tags
}
resource "azurerm_linux_virtual_machine" "pg_primary" {
  count = var.node_count; name = "${var.cluster_name}-pg-${count.index}"
  location = var.primary_location; resource_group_name = azurerm_resource_group.pg_primary.name
  size = var.vm_size; availability_set_id = azurerm_availability_set.pg_primary.id
  admin_username = var.admin_username; disable_password_authentication = true
  network_interface_ids = [azurerm_network_interface.pg_primary[count.index].id]; tags = local.tags
  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }
  os_disk { caching = "ReadWrite"; storage_account_type = "Premium_LRS"; disk_size_gb = 128 }
  source_image_reference { publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"; sku = "22_04-lts-gen2"; version = "latest" }
  custom_data = base64encode(templatefile("${path.module}/scripts/pg_azure.sh.tpl", {
    cluster_name = var.cluster_name; node_index = count.index; pg_version = var.pg_version
    postgres_password = var.postgres_password; replication_password = var.replication_password
    etcd_endpoints = join(",", [for i in azurerm_network_interface.etcd_primary : "${i.private_ip_address}:2379"])
    storage_account = var.backup_storage_account; is_dr = false; primary_host = ""
  }))
  depends_on = [azurerm_linux_virtual_machine.etcd_primary]
}
resource "azurerm_virtual_machine_data_disk_attachment" "pg_primary" {
  count = var.node_count; managed_disk_id = azurerm_managed_disk.pg_data_primary[count.index].id
  virtual_machine_id = azurerm_linux_virtual_machine.pg_primary[count.index].id; lun = 0; caching = "None"
}

# etcd DR
resource "azurerm_network_interface" "etcd_dr" {
  count = var.etcd_node_count; name = "${var.cluster_name}-etcd-dr-nic-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.pg_dr.name
  tags = merge(local.tags, { Role = "dr" })
  ip_configuration { name = "internal"; subnet_id = azurerm_subnet.pg_dr.id; private_ip_address_allocation = "Dynamic" }
}
resource "azurerm_linux_virtual_machine" "etcd_dr" {
  count = var.etcd_node_count; name = "${var.cluster_name}-etcd-dr-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.pg_dr.name
  size = var.etcd_vm_size; admin_username = var.admin_username; disable_password_authentication = true
  network_interface_ids = [azurerm_network_interface.etcd_dr[count.index].id]; tags = merge(local.tags, { Role = "dr" })
  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }
  os_disk { caching = "ReadWrite"; storage_account_type = "Standard_LRS"; disk_size_gb = 32 }
  source_image_reference { publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"; sku = "22_04-lts-gen2"; version = "latest" }
  custom_data = base64encode(templatefile("${path.module}/scripts/etcd_azure.sh.tpl", {
    cluster_name = "${var.cluster_name}-dr"; node_index = count.index; node_count = var.etcd_node_count
  }))
}
resource "azurerm_network_interface" "pg_dr" {
  count = var.node_count; name = "${var.cluster_name}-pg-dr-nic-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.pg_dr.name
  tags = merge(local.tags, { Role = "dr" })
  ip_configuration { name = "internal"; subnet_id = azurerm_subnet.pg_dr.id; private_ip_address_allocation = "Dynamic" }
}
resource "azurerm_managed_disk" "pg_data_dr" {
  count = var.node_count; name = "${var.cluster_name}-pg-dr-data-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.pg_dr.name
  storage_account_type = "Premium_LRS"; create_option = "Empty"; disk_size_gb = var.data_disk_size_gb
  tags = merge(local.tags, { Role = "dr" })
}
resource "azurerm_linux_virtual_machine" "pg_dr" {
  count = var.node_count; name = "${var.cluster_name}-pg-dr-${count.index}"
  location = var.dr_location; resource_group_name = azurerm_resource_group.pg_dr.name
  size = var.vm_size; admin_username = var.admin_username; disable_password_authentication = true
  network_interface_ids = [azurerm_network_interface.pg_dr[count.index].id]; tags = merge(local.tags, { Role = "dr" })
  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }
  os_disk { caching = "ReadWrite"; storage_account_type = "Premium_LRS"; disk_size_gb = 128 }
  source_image_reference { publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"; sku = "22_04-lts-gen2"; version = "latest" }
  custom_data = base64encode(templatefile("${path.module}/scripts/pg_azure.sh.tpl", {
    cluster_name = "${var.cluster_name}-dr"; node_index = count.index; pg_version = var.pg_version
    postgres_password = var.postgres_password; replication_password = var.replication_password
    etcd_endpoints = join(",", [for i in azurerm_network_interface.etcd_dr : "${i.private_ip_address}:2379"])
    storage_account = var.backup_storage_account; is_dr = true
    primary_host = azurerm_network_interface.pg_primary[0].private_ip_address
  }))
  depends_on = [azurerm_linux_virtual_machine.etcd_dr, azurerm_linux_virtual_machine.pg_primary]
}
resource "azurerm_virtual_machine_data_disk_attachment" "pg_dr" {
  count = var.node_count; managed_disk_id = azurerm_managed_disk.pg_data_dr[count.index].id
  virtual_machine_id = azurerm_linux_virtual_machine.pg_dr[count.index].id; lun = 0; caching = "None"
}

# Internal LB
resource "azurerm_lb" "pg_primary" {
  name = "${var.cluster_name}-ilb"; location = var.primary_location
  resource_group_name = azurerm_resource_group.pg_primary.name; sku = "Standard"; tags = local.tags
  frontend_ip_configuration { name = "frontend"; private_ip_address_allocation = "Dynamic"; subnet_id = azurerm_subnet.pg_primary.id }
}
resource "azurerm_lb_backend_address_pool" "pg_primary" {
  loadbalancer_id = azurerm_lb.pg_primary.id; name = "pg-backend"
}
resource "azurerm_lb_probe" "pg_patroni" {
  loadbalancer_id = azurerm_lb.pg_primary.id; name = "patroni-health"
  port = 8008; protocol = "Http"; request_path = "/primary"; interval_in_seconds = 10
}
resource "azurerm_lb_rule" "pg" {
  loadbalancer_id = azurerm_lb.pg_primary.id; name = "pg-rule"
  protocol = "Tcp"; frontend_port = 5432; backend_port = 5432
  frontend_ip_configuration_name = "frontend"
  backend_address_pool_ids = [azurerm_lb_backend_address_pool.pg_primary.id]
  probe_id = azurerm_lb_probe.pg_patroni.id
}
resource "azurerm_network_interface_backend_address_pool_association" "pg_primary" {
  count = var.node_count; network_interface_id = azurerm_network_interface.pg_primary[count.index].id
  ip_configuration_name = "internal"; backend_address_pool_id = azurerm_lb_backend_address_pool.pg_primary.id
}
