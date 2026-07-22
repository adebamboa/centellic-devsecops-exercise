# HARDENED: Sensitive values are no longer exposed as plaintext outputs.
# kubeconfig, passwords, keys, and access tokens must be retrieved
# from Key Vault or via `az aks get-credentials` with RBAC at runtime.

output "resource_group_name" {
  description = "Name of the resource group."
  value       = azurerm_resource_group.main.name
}

output "aks_cluster_name" {
  description = "Name of the AKS cluster."
  value       = azurerm_kubernetes_cluster.main.name
}

output "acr_login_server" {
  description = "Login server for the container registry."
  value       = azurerm_container_registry.main.login_server
}

output "storage_account_name" {
  description = "Name of the storage account."
  value       = azurerm_storage_account.main.name
}

output "key_vault_uri" {
  description = "URI of the Key Vault."
  value       = azurerm_key_vault.main.vault_uri
}

output "log_analytics_workspace_id" {
  description = "Resource ID of the Log Analytics workspace."
  value       = azurerm_log_analytics_workspace.main.id
}

# ── REMOVED OUTPUTS (were exposing secrets in plaintext) ──────────────────────
# aks_kube_config          — use: az aks get-credentials --name ... --resource-group ...
# aks_admin_password       — retrieve from Key Vault secret: aks-admin-password
# acr_admin_username       — ACR admin account disabled; use managed identity pull
# acr_admin_password       — ACR admin account disabled; use managed identity pull
# storage_primary_access_key — shared key auth disabled; use Entra ID / managed identity
# aks_ssh_private_key      — store securely at generation time; never output
