# =============================================================================
# NETWORK MODULE
# =============================================================================
# This module creates all networking components required for a secure
# financial application deployment, including:
# - Virtual Network with proper segmentation
# - Network Security Groups with financial industry best practices
# - Subnets with service endpoints for secure connectivity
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

# Create a Network Security Group with financial industry security rules
# NSGs act as a firewall to control inbound and outbound traffic
resource "azurerm_network_security_group" "financial_nsg" {
  name                = "financial-nsg-${var.environment}"
  location            = var.location
  resource_group_name = var.resource_group_name

  # Allow HTTPS traffic (port 443) - Required for secure web communication
  security_rule {
    name                       = "HTTPS"
    priority                   = 1000
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  # Deny all other inbound traffic by default - Defense in depth principle
  security_rule {
    name                       = "DenyAllInbound"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  tags = {
    Environment = var.environment
    Purpose     = "Security"
    ManagedBy   = "Terraform"
  }
}

# Create a Virtual Network with proper address space
# VNets provide network isolation for your Azure resources
resource "azurerm_virtual_network" "financial_vnet" {
  name                = "financial-vnet-${var.environment}"
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = ["10.0.0.0/16"]

  tags = {
    Environment = var.environment
    Purpose     = "Networking"
    ManagedBy   = "Terraform"
  }
}

# Create an application subnet with service endpoints
# Service endpoints provide secure direct connectivity to Azure services
resource "azurerm_subnet" "app_subnet" {
  name                 = "app-subnet"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.financial_vnet.name
  address_prefixes     = ["10.0.0.0/24"]
  
  # Enable service endpoints for secure connectivity to Azure services
  # This is a security best practice for financial applications
  service_endpoints = [
    "Microsoft.Sql",
    "Microsoft.KeyVault",
    "Microsoft.Web"
  ]

  # Enable subnet delegation for App Service integration
  delegation {
    name = "delegation"
    service_delegation {
      name    = "Microsoft.Web/serverFarms"
      actions = ["Microsoft.Network/virtualNetworks/subnets/action"]
    }
  }
}

# Associate the NSG with the subnet
# This applies the security rules to all resources in the subnet
resource "azurerm_subnet_network_security_group_association" "app_subnet_nsg" {
  subnet_id                 = azurerm_subnet.app_subnet.id
  network_security_group_id = azurerm_network_security_group.financial_nsg.id
}

# Output important values for use in other modules
output "vnet_id" {
  value = azurerm_virtual_network.financial_vnet.id
  description = "ID of the Virtual Network"
}

output "app_subnet_id" {
  value = azurerm_subnet.app_subnet.id
  description = "ID of the application subnet"
}
