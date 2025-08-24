# =============================================================================
# COMPUTE MODULE
# =============================================================================
# This module creates all compute resources needed to run the financial application:
# - App Service Plan with appropriate sizing
# - Web App with security configurations
# - Application Insights for monitoring
# - Log Analytics Workspace for centralized logging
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

variable "subnet_id" {
  description = "ID of the subnet for VNet integration"
  type        = string
}

# Local variables for environment-specific configurations
locals {
  # Define SKU based on environment - higher tier for production
  app_service_sku = {
    name     = var.environment == "prod" ? "P1v2" : "B1"
    tier     = var.environment == "prod" ? "PremiumV2" : "Basic"
    capacity = var.environment == "prod" ? 2 : 1
  }
  
  # Define retention periods based on environment
  retention_days = var.environment == "prod" ? 90 : 30
}

# Create a Log Analytics Workspace for centralized logging
# This is essential for security monitoring and compliance in financial applications
resource "azurerm_log_analytics_workspace" "financial_logs" {
  name                = "financial-logs-${var.environment}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "PerGB2018"
  retention_in_days   = local.retention_days

  tags = {
    Environment = var.environment
    Purpose     = "Logging"
    ManagedBy   = "Terraform"
  }
}

# Create Application Insights for monitoring application performance and usage
# This helps detect anomalies and potential security issues
resource "azurerm_application_insights" "financial_insights" {
  name                = "financial-app-insights-${var.environment}"
  location            = var.location
  resource_group_name = var.resource_group_name
  application_type    = "web"
  workspace_id        = azurerm_log_analytics_workspace.financial_logs.id
  retention_in_days   = local.retention_days

  tags = {
    Environment = var.environment
    Purpose     = "Monitoring"
    ManagedBy   = "Terraform"
  }
}

# Create an App Service Plan to host the web application
# This defines the compute resources available to the app
resource "azurerm_service_plan" "financial_plan" {
  name                = "financial-app-plan-${var.environment}"
  location            = var.location
  resource_group_name = var.resource_group_name
  os_type             = "Linux"
  sku_name            = local.app_service_sku.name

  tags = {
    Environment = var.environment
    Purpose     = "Compute"
    ManagedBy   = "Terraform"
  }
}

# Create a Web App with security configurations
# This hosts the financial application with appropriate security settings
resource "azurerm_linux_web_app" "financial_app" {
  name                = "financial-app-${var.environment}"
  location            = var.location
  resource_group_name = var.resource_group_name
  service_plan_id     = azurerm_service_plan.financial_plan.id
  
  # Enable managed identity for secure access to other Azure services
  # This eliminates the need for storing credentials in application code
  identity {
    type = "SystemAssigned"
  }

  # Configure site settings with security best practices
  site_config {
    minimum_tls_version = "1.2"  # Enforce TLS 1.2 or higher
    ftps_state          = "Disabled"  # Disable FTPS for security
    http2_enabled       = true  # Enable HTTP/2 for better performance
    
    # Use .NET 6 runtime
    application_stack {
      dotnet_version = "6.0"
    }
  }

  # Configure app settings including Application Insights
  app_settings = {
    "APPINSIGHTS_INSTRUMENTATIONKEY"        = azurerm_application_insights.financial_insights.instrumentation_key
    "APPLICATIONINSIGHTS_CONNECTION_STRING" = azurerm_application_insights.financial_insights.connection_string
    "ASPNETCORE_ENVIRONMENT"                = var.environment
    "SCM_DO_BUILD_DURING_DEPLOYMENT"        = "true"
  }

  # Enable HTTPS only for secure communication
  https_only = true

  # Configure virtual network integration for network isolation
  virtual_network_subnet_id = var.subnet_id

  tags = {
    Environment = var.environment
    Purpose     = "WebApp"
    ManagedBy   = "Terraform"
  }
}

# Configure diagnostic settings for the Web App
# This ensures all logs are collected for security monitoring
resource "azurerm_monitor_diagnostic_setting" "web_app_diagnostics" {
  name                       = "webAppDiagnostics"
  target_resource_id         = azurerm_linux_web_app.financial_app.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.financial_logs.id

  # Enable all relevant log categories
  enabled_log {
    category = "AppServiceHTTPLogs"
    retention_policy {
      enabled = true
      days    = local.retention_days
    }
  }

  enabled_log {
    category = "AppServiceAuditLogs"
    retention_policy {
      enabled = true
      days    = local.retention_days
    }
  }

  enabled_log {
    category = "AppServiceConsoleLogs"
    retention_policy {
      enabled = true
      days    = local.retention_days
    }
  }

  # Enable all metrics
  metric {
    category = "AllMetrics"
    retention_policy {
      enabled = true
      days    = local.retention_days
    }
  }
}

# Output important values for use in other modules
output "web_app_url" {
  value = "https://${azurerm_linux_web_app.financial_app.default_hostname}"
  description = "URL of the deployed web application"
}

output "web_app_principal_id" {
  value = azurerm_linux_web_app.financial_app.identity[0].principal_id
  description = "Principal ID of the Web App's managed identity"
}
