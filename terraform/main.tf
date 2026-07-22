data "azurerm_client_config" "current" {}

# ─────────────────────────────────────────────
# Resource Group
# ─────────────────────────────────────────────
resource "azurerm_resource_group" "main" {
  name     = var.resource_group_name
  location = var.location
  tags     = var.tags
}

# ─────────────────────────────────────────────
# Networking
# ─────────────────────────────────────────────
resource "azurerm_virtual_network" "main" {
  name                = "${var.cluster_name}-vnet"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  address_space       = ["10.0.0.0/16"]
  tags                = var.tags
}

resource "azurerm_subnet" "aks" {
  name                 = "aks-subnet"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.0.1.0/24"]
}

resource "azurerm_subnet" "services" {
  name                 = "services-subnet"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.0.2.0/24"]
}

# HARDENED: Replaced allow-all rules with least-privilege ruleset
resource "azurerm_network_security_group" "aks" {
  name                = "${var.cluster_name}-nsg"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = var.tags

  # Allow HTTPS inbound from VNet only (kubelet, API comms)
  security_rule {
    name                       = "AllowHTTPSInboundVNet"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "VirtualNetwork"
  }

  # Allow AKS control plane inbound (required by AKS)
  security_rule {
    name                       = "AllowAKSControlPlaneInbound"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "10250"
    source_address_prefix      = "AzureCloud"
    destination_address_prefix = "*"
  }

  # Allow Azure Load Balancer health probes
  security_rule {
    name                       = "AllowAzureLoadBalancer"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "AzureLoadBalancer"
    destination_address_prefix = "*"
  }

  # Deny all other inbound
  security_rule {
    name                       = "DenyAllInbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  # Allow outbound to Azure services (ACR, Key Vault, storage)
  security_rule {
    name                       = "AllowAzureServicesOutbound"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "*"
    destination_address_prefix = "AzureCloud"
  }

  # Allow DNS outbound
  security_rule {
    name                       = "AllowDNSOutbound"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Udp"
    source_port_range          = "*"
    destination_port_range     = "53"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  # Deny all other outbound
  security_rule {
    name                       = "DenyAllOutbound"
    priority                   = 4096
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "aks" {
  subnet_id                 = azurerm_subnet.aks.id
  network_security_group_id = azurerm_network_security_group.aks.id
}

# ─────────────────────────────────────────────
# Log Analytics
# HARDENED: Retention increased from 30 to 90 days
# ─────────────────────────────────────────────
resource "azurerm_log_analytics_workspace" "main" {
  name                = "${var.cluster_name}-law"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 90
  tags                = var.tags
}

# ─────────────────────────────────────────────
# Storage Account
# HARDENED: Public access disabled, HTTPS enforced,
#           TLS 1.2 minimum, shared key disabled,
#           container access set to private
# ─────────────────────────────────────────────
resource "azurerm_storage_account" "main" {
  name                     = replace("${var.cluster_name}store", "-", "")
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  tags                     = var.tags

  allow_nested_items_to_be_public = false    # was: true
  public_network_access_enabled   = false    # was: true
  https_traffic_only_enabled      = true     # was: false
  min_tls_version                 = "TLS1_2" # was: TLS1_0
  shared_access_key_enabled       = false    # was: true — use Entra ID auth instead

  blob_properties {
    delete_retention_policy {
      days = 30 # increased from 7
    }
  }
}

# HARDENED: Container access set to private (was: blob = anonymous read)
resource "azurerm_storage_container" "logs" {
  name                  = "cluster-logs"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"
}

# ─────────────────────────────────────────────
# Key Vault
# HARDENED: RBAC enabled, purge protection enabled,
#           soft delete extended, network rules added
# ─────────────────────────────────────────────
resource "azurerm_key_vault" "main" {
  name                = "${var.cluster_name}-kv"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"
  tags                = var.tags

  rbac_authorization_enabled = true # was: false — RBAC is preferred over access policies
  purge_protection_enabled   = true # was: false — prevents permanent key deletion
  soft_delete_retention_days = 90   # was: 7 — minimum recommended is 90

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = []
    virtual_network_subnet_ids = [
      azurerm_subnet.aks.id,
      azurerm_subnet.services.id,
    ]
  }
}

# NOTE: With RBAC enabled the access_policy block is removed.
# Grant Key Vault Secrets Officer to the deploying identity via role assignment instead.
resource "azurerm_role_assignment" "kv_secrets_officer" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# HARDENED: Admin password stored in Key Vault (value sourced from variable — no plaintext default)
resource "azurerm_key_vault_secret" "admin_password" {
  name         = "aks-admin-password"
  value        = var.admin_password
  key_vault_id = azurerm_key_vault.main.id

  depends_on = [azurerm_role_assignment.kv_secrets_officer]
}

# ─────────────────────────────────────────────
# Container Registry
# HARDENED: SKU upgraded to Standard for private endpoint support,
#           admin disabled, public access disabled
# ─────────────────────────────────────────────
resource "azurerm_container_registry" "main" {
  name                = replace("${var.cluster_name}acr", "-", "")
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Standard" # was: Basic — Basic does not support private endpoints
  admin_enabled       = false      # was: true — use managed identity pull instead
  tags                = var.tags

  public_network_access_enabled = false # was: true
}

# ─────────────────────────────────────────────
# SSH Key
# HARDENED: RSA key size increased to 4096
# ─────────────────────────────────────────────
resource "tls_private_key" "aks" {
  algorithm = "RSA"
  rsa_bits  = 4096 # was: 2048
}

# ─────────────────────────────────────────────
# AKS Cluster
# HARDENED: RBAC enabled, OIDC + workload identity enabled,
#           local accounts disabled, API server IP restrictions,
#           autoscaling enabled, secret rotation enabled,
#           Azure CNI considered (kubenet retained with comment),
#           AKS monitoring addon wired to Log Analytics
# ─────────────────────────────────────────────
resource "azurerm_kubernetes_cluster" "main" {
  name                = var.cluster_name
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  dns_prefix          = var.cluster_name
  kubernetes_version  = "1.28"
  tags                = var.tags

  default_node_pool {
    name           = "default"
    node_count     = var.node_count
    vm_size        = var.node_vm_size
    vnet_subnet_id = azurerm_subnet.aks.id

    auto_scaling_enabled = true # was: false
    min_count            = 2
    max_count            = 5

    type = "VirtualMachineScaleSets"
  }

  identity {
    type = "SystemAssigned"
  }

  oidc_issuer_enabled       = true # was: false — required for workload identity
  workload_identity_enabled = true # was: false — eliminates need for static credentials in pods
  local_account_disabled    = true # was: false — forces Entra ID auth for kubectl

  linux_profile {
    admin_username = var.admin_username
    ssh_key {
      key_data = tls_private_key.aks.public_key_openssh
    }
  }

  network_profile {
    network_plugin    = "kubenet"
    load_balancer_sku = "standard"
    service_cidr      = "10.1.0.0/16"
    dns_service_ip    = "10.1.0.10"
    pod_cidr          = "10.244.0.0/16"
    # NOTE: For production consider network_plugin = "azure" (CNI) for full VNet
    # integration and network policy enforcement at pod level
  }

  # HARDENED: API server restricted to specific IP ranges (was: empty = open to internet)
  api_server_access_profile {
    authorized_ip_ranges = var.authorized_ip_ranges
  }

  role_based_access_control_enabled = true # was: false — critical control

  key_vault_secrets_provider {
    secret_rotation_enabled = true # was: false — ensures secrets stay in sync
  }

  # Wire cluster diagnostics to Log Analytics
  oms_agent {
    log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id
  }
}

# ─────────────────────────────────────────────
# Role Assignments
# HARDENED: AKS → ACR role reduced from Contributor to AcrPull
# ─────────────────────────────────────────────
resource "azurerm_role_assignment" "aks_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull" # was: Contributor — massive over-permission
  principal_id         = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
}

# HARDENED: Storage role reduced to Storage Blob Data Contributor (least privilege)
resource "azurerm_role_assignment" "aks_storage" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Contributor" # was: Storage Account Key Operator
  principal_id         = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
}
