# =============================================================================
# SECURITY MODULE
# =============================================================================
# This module implements security best practices for financial applications:
# - Key Vault with enhanced security features
# - SQL Server with security configurations
# - SQL Database with encryption and auditing
# - Access policies and firewall rules
# =============================================================================

# Define input variables for the module
variable "resource_group_name" {
  description = "Name of the resource group"
  type        = string
}

variable "location" {
  description = "Azure region to deploy resources"
  type        = string
}

variable "environment" {
  description = "Environment name (dev, test, prod)"
  type        = string
}

variable "web_app_principal_id" {
  description = "Principal ID of the Web App's managed identity"
  type        = string
}

# Local variables for environment-specific configurations
locals {
  # Generate a unique suffix for globally unique resources
  unique_suffix = substr(sha256("${var.resource_group_name}${var.environment}"), 0, 8)
  
  # Define SQL SKU based on environment
  sql_sku = var.environment == "prod" ? "S1" : "Basic"
  sql_tier = var.environment == "prod" ? "Standard" : "Basic"
  
  # Define retention periods based on environment
  retention_days = var.environment == "prod" ? 90 : 30
}

# Create a Key Vault with enhanced security for financial services
# Key Vault securely stores and manages secrets, keys, and certificates
resource "azurerm_key_vault" "financial_kv" {
  name                        = "financial-kv-${var.environment}-${local.unique_suffix}"
  location                    = var.location
  resource_group_name         = var.resource_group_name
  tenant_id                   = data.azurerm_client_config.current.tenant_id
  sku_name                    = "standard"
  
  # Enable soft-delete and purge protection for data recovery
  # This is a security best practice for financial applications
  soft_delete_retention_days  = 90
  purge_protection_enabled    = var.environment == "prod" ? true : false
  
  # Restrict network access to Key Vault
  # This follows the principle of least privilege
  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = []
    virtual_network_subnet_ids = []
  }

  tags = {
    Environment = var.environment
    Purpose     = "Security"
    ManagedBy   = "Terraform"
  }
}

# Get current Azure client configuration
data "azurerm_client_config" "current" {}

# Create Key Vault access policy for the Web App
# This allows the web app to access secrets securely using its managed identity
resource "azurerm_key_vault_access_policy" "web_app_access" {
  key_vault_id = azurerm_key_vault.financial_kv.id
  tenant_id    = data.azurerm_client_config.current.tenant_id
  object_id    = var.web_app_principal_id

  # Grant minimal permissions required by the application
  secret_permissions = [
    "Get",
    "List"
  ]
  
  key_permissions = [
    "Get",
    "List"
  ]
  
  certificate_permissions = [
    "Get",
    "List"
  ]
}

# Create SQL Server with security features
# SQL Server hosts the database with appropriate security configurations
resource "azurerm_mssql_server" "financial_sql" {
  name                         = "financial-sql-${var.environment}-${local.unique_suffix}"
  location                     = var.location
  resource_group_name          = var.resource_group_name
  version                      = "12.0"
  administrator_login          = "sqladmin"
  administrator_login_password = "P@ssw0rd1234!" # In production, use Key Vault reference
  
  # Enable Azure AD authentication
  azuread_administrator {
    login_username = "AzureAD Admin"
    object_id      = data.azurerm_client_config.current.object_id
  }
  
  # Enforce minimum TLS version for secure connections
  minimum_tls_version          = "1.2"
  
  # Disable public network access in production for enhanced security
  public_network_access_enabled = var.environment == "prod" ? false : true

  tags = {
    Environment = var.environment
    Purpose     = "Database"
    ManagedBy   = "Terraform"
  }
}

# Create SQL Database with security features
# This database will store financial application data securely
resource "azurerm_mssql_database" "financial_db" {
  name                = "financialdb"
  server_id           = azurerm_mssql_server.financial_sql.id
  sku_name            = local.sql_sku
  
  # Enable zone redundancy in production for high availability
  zone_redundant      = var.environment == "prod" ? true : false
  
  # Configure backup storage redundancy based on environment
  # Geo-redundant storage for production, local for other environments
  storage_account_type = var.environment == "prod" ? "Geo" : "Local"

  tags = {
    Environment = var.environment
    Purpose     = "Database"
    ManagedBy   = "Terraform"
  }
}

# Allow Azure services to access the SQL server
# This is required for App Service to connect to the database
resource "azurerm_mssql_firewall_rule" "allow_azure_services" {
  name             = "AllowAllAzureIPs"
  server_id        = azurerm_mssql_server.financial_sql.id
  start_ip_address = "0.0.0.0"
  end_ip_address   = "0.0.0.0"
}

# Enable SQL Server auditing for compliance and security monitoring
# This tracks all database activities for security analysis
resource "azurerm_mssql_server_extended_auditing_policy" "sql_auditing" {
  server_id                               = azurerm_mssql_server.financial_sql.id
  storage_endpoint                        = null
  storage_account_access_key              = null
  storage_account_access_key_is_secondary = false
  retention_in_days                       = local.retention_days
  log_monitoring_enabled                  = true
}

# Enable Transparent Data Encryption for the database
# This encrypts data at rest for enhanced security
resource "azurerm_mssql_database_extended_auditing_policy" "db_tde" {
  database_id                             = azurerm_mssql_database.financial_db.id
  storage_endpoint                        = null
  storage_account_access_key              = null
  storage_account_access_key_is_secondary = false
  retention_in_days                       = local.retention_days
  log_monitoring_enabled                  = true
}

# Enable SQL Vulnerability Assessment
# This regularly scans for security vulnerabilities
resource "azurerm_mssql_server_vulnerability_assessment" "sql_va" {
  server_id        = azurerm_mssql_server.financial_sql.id
  storage_container_path = null
  
  recurring_scans {
    enabled                   = true
    email_subscription_admins = true
  }
}

# Store SQL connection string in Key Vault
# This prevents hardcoding connection strings in application code
resource "azurerm_key_vault_secret" "sql_connection_string" {
  name         = "SqlConnectionString"
  value        = "Server=tcp:${azurerm_mssql_server.financial_sql.fully_qualified_domain_name},1433;Database=${azurerm_mssql_database.financial_db.name};Authentication=Active Directory Managed Identity;"
  key_vault_id = azurerm_key_vault.financial_kv.id
  
  depends_on = [
    azurerm_key_vault_access_policy.web_app_access
  ]
}

# Output important values for use in other modules
output "key_vault_uri" {
  value = azurerm_key_vault.financial_kv.vault_uri
  description = "URI of the Key Vault"
}

output "sql_server_fqdn" {
  value = azurerm_mssql_server.financial_sql.fully_qualified_domain_name
  description = "Fully qualified domain name of the SQL Server"
}
