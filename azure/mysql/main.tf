# ─────────────────────────────────────────────────────────────────────────────
# Azure MySQL HA — Multi-region active-passive + Hot standby DR
# Primary: eastus  |  DR: westus2
# VM: Standard_E16s_v3 (16 vCPU / 128 GB RAM)
# ─────────────────────────────────────────────────────────────────────────────

locals {
  common_tags = merge(var.tags, { Cluster = var.cluster_name, Environment = var.environment })
}

# ── Resource Groups ───────────────────────────────────────────────────────────
resource "azurerm_resource_group" "mysql_primary" {
  name     = "${var.cluster_name}-primary-rg"
  location = var.primary_location
  tags     = local.common_tags
}

resource "azurerm_resource_group" "mysql_dr" {
  name     = "${var.cluster_name}-dr-rg"
  location = var.dr_location
  tags     = merge(local.common_tags, { Role = "dr" })
}

# ── Virtual Networks ──────────────────────────────────────────────────────────
resource "azurerm_virtual_network" "mysql_primary" {
  name                = "${var.cluster_name}-primary-vnet"
  address_space       = [var.primary_vnet_cidr]
  location            = var.primary_location
  resource_group_name = azurerm_resource_group.mysql_primary.name
  tags                = local.common_tags
}

resource "azurerm_virtual_network" "mysql_dr" {
  name                = "${var.cluster_name}-dr-vnet"
  address_space       = [var.dr_vnet_cidr]
  location            = var.dr_location
  resource_group_name = azurerm_resource_group.mysql_dr.name
  tags                = merge(local.common_tags, { Role = "dr" })
}

resource "azurerm_subnet" "mysql_primary" {
  name                 = "${var.cluster_name}-primary-subnet"
  resource_group_name  = azurerm_resource_group.mysql_primary.name
  virtual_network_name = azurerm_virtual_network.mysql_primary.name
  address_prefixes     = [var.primary_subnet_cidr]
}

resource "azurerm_subnet" "mysql_dr" {
  name                 = "${var.cluster_name}-dr-subnet"
  resource_group_name  = azurerm_resource_group.mysql_dr.name
  virtual_network_name = azurerm_virtual_network.mysql_dr.name
  address_prefixes     = [var.dr_subnet_cidr]
}

# ── VNet Peering (Primary ↔ DR) ────────────────────────────────────────────
resource "azurerm_virtual_network_peering" "primary_to_dr" {
  name                      = "primary-to-dr"
  resource_group_name       = azurerm_resource_group.mysql_primary.name
  virtual_network_name      = azurerm_virtual_network.mysql_primary.name
  remote_virtual_network_id = azurerm_virtual_network.mysql_dr.id
  allow_forwarded_traffic   = true
}

resource "azurerm_virtual_network_peering" "dr_to_primary" {
  name                      = "dr-to-primary"
  resource_group_name       = azurerm_resource_group.mysql_dr.name
  virtual_network_name      = azurerm_virtual_network.mysql_dr.name
  remote_virtual_network_id = azurerm_virtual_network.mysql_primary.id
  allow_forwarded_traffic   = true
}

# ── Network Security Groups ────────────────────────────────────────────────
resource "azurerm_network_security_group" "mysql_primary" {
  name                = "${var.cluster_name}-primary-nsg"
  location            = var.primary_location
  resource_group_name = azurerm_resource_group.mysql_primary.name
  tags                = local.common_tags

  security_rule {
    name                       = "allow-mysql"
    priority                   = 100; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range          = "*"; destination_port_range = "3306"
    source_address_prefixes    = concat(var.allowed_ip_ranges, [var.dr_subnet_cidr])
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-group-repl"
    priority                   = 110; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range          = "*"; destination_port_range = "33061"
    source_address_prefix      = var.primary_subnet_cidr; destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-ssh"
    priority                   = 120; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range          = "*"; destination_port_range = "22"
    source_address_prefixes    = var.allowed_ip_ranges; destination_address_prefix = "*"
  }
}

resource "azurerm_network_security_group" "mysql_dr" {
  name                = "${var.cluster_name}-dr-nsg"
  location            = var.dr_location
  resource_group_name = azurerm_resource_group.mysql_dr.name
  tags                = merge(local.common_tags, { Role = "dr" })
  security_rule {
    name                       = "allow-mysql"
    priority                   = 100; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range          = "*"; destination_port_range = "3306"
    source_address_prefixes    = concat(var.allowed_ip_ranges, [var.primary_subnet_cidr])
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-ssh"
    priority                   = 110; direction = "Inbound"; access = "Allow"; protocol = "Tcp"
    source_port_range          = "*"; destination_port_range = "22"
    source_address_prefixes    = var.allowed_ip_ranges; destination_address_prefix = "*"
  }
}

# ── Subnet NSG Associations ───────────────────────────────────────────────────
resource "azurerm_subnet_network_security_group_association" "primary" {
  subnet_id = azurerm_subnet.mysql_primary.id; network_security_group_id = azurerm_network_security_group.mysql_primary.id
}
resource "azurerm_subnet_network_security_group_association" "dr" {
  subnet_id = azurerm_subnet.mysql_dr.id; network_security_group_id = azurerm_network_security_group.mysql_dr.id
}

# ── Managed Identity for Backup ───────────────────────────────────────────────
resource "azurerm_user_assigned_identity" "mysql_identity" {
  name                = "${var.cluster_name}-identity"
  resource_group_name = azurerm_resource_group.mysql_primary.name
  location            = var.primary_location
  tags                = local.common_tags
}

# ── Storage Account for backups ────────────────────────────────────────────────
resource "azurerm_storage_account" "mysql_backup" {
  name                     = var.backup_storage_account
  resource_group_name      = azurerm_resource_group.mysql_primary.name
  location                 = var.primary_location
  account_tier             = "Standard"
  account_replication_type = "GRS"
  min_tls_version          = "TLS1_2"
  tags                     = local.common_tags
}
resource "azurerm_storage_container" "mysql_backup" {
  name                  = var.backup_container
  storage_account_name  = azurerm_storage_account.mysql_backup.name
  container_access_type = "private"
}

# ── Availability Set (primary) ────────────────────────────────────────────────
resource "azurerm_availability_set" "mysql_primary" {
  name                         = "${var.cluster_name}-avset"
  location                     = var.primary_location
  resource_group_name          = azurerm_resource_group.mysql_primary.name
  platform_fault_domain_count  = 3
  platform_update_domain_count = 5
  managed                      = true
  tags                         = local.common_tags
}

# ── NICs + VMs (Primary) ──────────────────────────────────────────────────────
resource "azurerm_network_interface" "mysql_primary" {
  count               = var.node_count
  name                = "${var.cluster_name}-primary-nic-${count.index}"
  location            = var.primary_location
  resource_group_name = azurerm_resource_group.mysql_primary.name
  tags                = local.common_tags
  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.mysql_primary.id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_managed_disk" "mysql_data_primary" {
  count                = var.node_count
  name                 = "${var.cluster_name}-data-${count.index}"
  location             = var.primary_location
  resource_group_name  = azurerm_resource_group.mysql_primary.name
  storage_account_type = "Premium_LRS"
  create_option        = "Empty"
  disk_size_gb         = var.data_disk_size_gb
  tags                 = local.common_tags
}

resource "azurerm_linux_virtual_machine" "mysql_primary" {
  count                           = var.node_count
  name                            = "${var.cluster_name}-primary-${count.index}"
  location                        = var.primary_location
  resource_group_name             = azurerm_resource_group.mysql_primary.name
  size                            = var.vm_size
  availability_set_id             = azurerm_availability_set.mysql_primary.id
  admin_username                  = var.admin_username
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.mysql_primary[count.index].id]
  tags                            = merge(local.common_tags, { Role = count.index == 0 ? "writer" : "replica" })

  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
    disk_size_gb         = 128
  }
  source_image_reference {
    publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"
    sku = "22_04-lts-gen2"; version = "latest"
  }
  identity { type = "UserAssigned"; identity_ids = [azurerm_user_assigned_identity.mysql_identity.id] }

  custom_data = base64encode(templatefile("${path.module}/scripts/mysql_azure.sh.tpl", {
    cluster_name         = var.cluster_name; node_index = count.index
    mysql_version        = var.mysql_version; root_password = var.root_password
    replication_password = var.replication_password
    storage_account      = var.backup_storage_account; container = var.backup_container
    is_dr = false; primary_host = ""
  }))
}

resource "azurerm_virtual_machine_data_disk_attachment" "mysql_primary" {
  count              = var.node_count
  managed_disk_id    = azurerm_managed_disk.mysql_data_primary[count.index].id
  virtual_machine_id = azurerm_linux_virtual_machine.mysql_primary[count.index].id
  lun                = 0; caching = "None"
}

# ── DR VMs ─────────────────────────────────────────────────────────────────────
resource "azurerm_network_interface" "mysql_dr" {
  count               = var.node_count
  name                = "${var.cluster_name}-dr-nic-${count.index}"
  location            = var.dr_location
  resource_group_name = azurerm_resource_group.mysql_dr.name
  tags                = merge(local.common_tags, { Role = "dr" })
  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.mysql_dr.id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_managed_disk" "mysql_data_dr" {
  count                = var.node_count
  name                 = "${var.cluster_name}-dr-data-${count.index}"
  location             = var.dr_location
  resource_group_name  = azurerm_resource_group.mysql_dr.name
  storage_account_type = "Premium_LRS"
  create_option        = "Empty"; disk_size_gb = var.data_disk_size_gb
  tags                 = merge(local.common_tags, { Role = "dr" })
}

resource "azurerm_linux_virtual_machine" "mysql_dr" {
  count                           = var.node_count
  name                            = "${var.cluster_name}-dr-${count.index}"
  location                        = var.dr_location
  resource_group_name             = azurerm_resource_group.mysql_dr.name
  size                            = var.vm_size
  admin_username                  = var.admin_username
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.mysql_dr[count.index].id]
  tags                            = merge(local.common_tags, { Role = "dr-standby" })

  admin_ssh_key { username = var.admin_username; public_key = var.admin_ssh_key }
  os_disk { caching = "ReadWrite"; storage_account_type = "Premium_LRS"; disk_size_gb = 128 }
  source_image_reference {
    publisher = "Canonical"; offer = "0001-com-ubuntu-server-jammy"; sku = "22_04-lts-gen2"; version = "latest"
  }
  custom_data = base64encode(templatefile("${path.module}/scripts/mysql_azure.sh.tpl", {
    cluster_name         = var.cluster_name; node_index = count.index
    mysql_version        = var.mysql_version; root_password = var.root_password
    replication_password = var.replication_password
    storage_account      = var.backup_storage_account; container = var.backup_container
    is_dr = true; primary_host = azurerm_network_interface.mysql_primary[0].private_ip_address
  }))
}

resource "azurerm_virtual_machine_data_disk_attachment" "mysql_dr" {
  count              = var.node_count
  managed_disk_id    = azurerm_managed_disk.mysql_data_dr[count.index].id
  virtual_machine_id = azurerm_linux_virtual_machine.mysql_dr[count.index].id
  lun = 0; caching = "None"
}

# ── Internal Load Balancer (primary) ──────────────────────────────────────────
resource "azurerm_lb" "mysql_primary" {
  name                = "${var.cluster_name}-ilb"
  location            = var.primary_location
  resource_group_name = azurerm_resource_group.mysql_primary.name
  sku                 = "Standard"; tags = local.common_tags
  frontend_ip_configuration {
    name      = "frontend"; private_ip_address_allocation = "Dynamic"
    subnet_id = azurerm_subnet.mysql_primary.id
  }
}
resource "azurerm_lb_backend_address_pool" "mysql_primary" {
  loadbalancer_id = azurerm_lb.mysql_primary.id; name = "mysql-backend"
}
resource "azurerm_lb_probe" "mysql_tcp" {
  loadbalancer_id = azurerm_lb.mysql_primary.id; name = "mysql-tcp-probe"
  port = 3306; protocol = "Tcp"; interval_in_seconds = 10; number_of_probes = 2
}
resource "azurerm_lb_rule" "mysql" {
  loadbalancer_id                = azurerm_lb.mysql_primary.id; name = "mysql-rule"
  protocol = "Tcp"; frontend_port = 3306; backend_port = 3306
  frontend_ip_configuration_name = "frontend"
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.mysql_primary.id]
  probe_id                       = azurerm_lb_probe.mysql_tcp.id; enable_floating_ip = false
}
resource "azurerm_network_interface_backend_address_pool_association" "mysql_primary" {
  count                   = var.node_count
  network_interface_id    = azurerm_network_interface.mysql_primary[count.index].id
  ip_configuration_name   = "internal"
  backend_address_pool_id = azurerm_lb_backend_address_pool.mysql_primary.id
}

# ── Azure Monitor Alert ────────────────────────────────────────────────────────
resource "azurerm_monitor_action_group" "mysql_dba" {
  name                = "${var.cluster_name}-dba-ag"
  resource_group_name = azurerm_resource_group.mysql_primary.name
  short_name          = "mysqlDBA"
  email_receiver { name = "dba"; email_address = var.alert_email }
}
resource "azurerm_monitor_metric_alert" "mysql_cpu" {
  count               = var.node_count
  name                = "${var.cluster_name}-cpu-alert-${count.index}"
  resource_group_name = azurerm_resource_group.mysql_primary.name
  scopes              = [azurerm_linux_virtual_machine.mysql_primary[count.index].id]
  criteria { metric_namespace = "Microsoft.Compute/virtualMachines"; metric_name = "Percentage CPU"
    aggregation = "Average"; operator = "GreaterThan"; threshold = 80 }
  action { action_group_id = azurerm_monitor_action_group.mysql_dba.id }
}
