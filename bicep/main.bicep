@description('Environment name (dev, test, prod)')
param environment string = 'dev'

@description('Location for all resources')
param location string = resourceGroup().location

@description('App Service Plan SKU')
param appServicePlanSku object = {
  name: environment == 'prod' ? 'P1v2' : 'B1'
  tier: environment == 'prod' ? 'PremiumV2' : 'Basic'
  capacity: environment == 'prod' ? 2 : 1
}

// Variables
var appServicePlanName = 'financial-app-plan-${environment}'
var webAppName = 'financial-app-${environment}'
var appInsightsName = 'financial-app-insights-${environment}'
var keyVaultName = 'financial-kv-${environment}-${uniqueString(resourceGroup().id)}'
var sqlServerName = 'financial-sql-${environment}-${uniqueString(resourceGroup().id)}'
var sqlDatabaseName = 'financialdb'
var networkSecurityGroupName = 'financial-nsg-${environment}'
var virtualNetworkName = 'financial-vnet-${environment}'
var subnetName = 'app-subnet'

// Network module
module networkModule 'modules/network.bicep' = {
  name: 'networkDeploy'
  params: {
    location: location
    virtualNetworkName: virtualNetworkName
    subnetName: subnetName
    networkSecurityGroupName: networkSecurityGroupName
    environment: environment
  }
}

// Compute module
module computeModule 'modules/compute.bicep' = {
  name: 'computeDeploy'
  params: {
    location: location
    appServicePlanName: appServicePlanName
    webAppName: webAppName
    appServicePlanSku: appServicePlanSku
    appInsightsName: appInsightsName
    subnetId: networkModule.outputs.subnetId
    environment: environment
  }
}

// Security module
module securityModule 'modules/security.bicep' = {
  name: 'securityDeploy'
  params: {
    location: location
    keyVaultName: keyVaultName
    sqlServerName: sqlServerName
    sqlDatabaseName: sqlDatabaseName
    webAppName: webAppName
    environment: environment
  }
}

// Outputs
output webAppUrl string = computeModule.outputs.webAppUrl
output keyVaultUri string = securityModule.outputs.keyVaultUri
