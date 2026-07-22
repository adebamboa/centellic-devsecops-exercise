# Local backend for this plan-only exercise.
# In production replace with an Azure Storage remote backend:
#
# terraform {
#   backend "azurerm" {
#     resource_group_name  = "rg-tfstate"
#     storage_account_name = "stcenltfstate"
#     container_name       = "tfstate"
#     key                  = "centellic-aks.tfstate"
#     use_oidc             = true   # Workload Identity Federation — no static keys
#   }
# }

terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
}
