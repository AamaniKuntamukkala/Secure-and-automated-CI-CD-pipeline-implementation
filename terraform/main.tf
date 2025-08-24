# =============================================================================
# MAIN TERRAFORM CONFIGURATION FILE
# =============================================================================
# This file is the entry point for our Terraform configuration.
# It defines the Azure provider and calls the necessary modules to create
# a complete infrastructure for our financial application.
# =============================================================================

# Configure the Azure provider
# This block tells Terraform to use the Azure provider and specifies the version
provider "azurerm" {
  features {
    key_vault {
      # This enables purge protection for Key Vault, which is a security best practice
      # for financial applications to prevent accidental deletion of secrets
      purge_soft_delete_on_destroy = false
      recover_soft_deleted_key_vaults = true
    }
  }
}

# Define variables for environment-specific configurations
variable "environment" {
  description = "Environment name (dev, test, prod)"
  type        = string
  default     = "dev"
}

variable "location" {
  description = "Azure region to deploy resources"
  type        = string
  default     = "eastus"
}

# Create a resource group to contain all our resources
# Resource groups are logical containers for Azure resources
resource "azurerm_resource_group" "financial_app" {
  name     = "financial-app-rg-${var.environment}"
  location = var.location
  
  # Add tags for better resource management and tracking
  tags = {
    Environment = var.environment
    Application = "FinancialApp"
    ManagedBy   = "Terraform"
  }
}

# Network module - Creates the virtual network, subnets, and security groups
# This module isolates all networking resources for better security and management
module "network" {
  source              = "./modules/network"
  resource_group_name = azurerm_resource_group.financial_app.name
  location            = var.location
  environment         = var.environment
}

# Compute module - Creates the App Service and related resources
# This module handles all compute resources needed to run the application
module "compute" {
  source              = "./modules/compute"
  resource_group_name = azurerm_resource_group.financial_app.name
  location            = var.location
  environment         = var.environment
  subnet_id           = module.network.app_subnet_id
  depends_on          = [module.network]
}

# Security module - Creates Key Vault, SQL Server with security features
# This module implements security best practices for financial applications
module "security" {
  source              = "./modules/security"
  resource_group_name = azurerm_resource_group.financial_app.name
  location            = var.location
  environment         = var.environment
  web_app_principal_id = module.compute.web_app_principal_id
  depends_on          = [module.compute]
}

# Output important information for use in other systems (like CI/CD pipelines)
output "web_app_url" {
  value = module.compute.web_app_url
  description = "URL of the deployed web application"
}

output "key_vault_uri" {
  value = module.security.key_vault_uri
  description = "URI of the Key Vault for storing secrets"
}

output "sql_server_fqdn" {
  value = module.security.sql_server_fqdn
  description = "Fully qualified domain name of the SQL Server"
}
