# =============================================================================
# AZURE AUTOMATION RUNBOOK: COMPLIANCE CHECK
# =============================================================================
# This runbook performs compliance checks for financial applications in Azure.
# It verifies security configurations, policy compliance, and generates reports.
# Designed to meet financial industry regulatory requirements.
# =============================================================================

param(
    [Parameter(Mandatory = $false)]
    [string] $ResourceGroupName = "",
    
    [Parameter(Mandatory = $false)]
    [string] $Environment = "dev",
    
    [Parameter(Mandatory = $false)]
    [string] $LogAnalyticsWorkspaceId = "",
    
    [Parameter(Mandatory = $false)]
    [string] $ReportStorageAccount = "",
    
    [Parameter(Mandatory = $false)]
    [string] $ReportContainer = "compliance-reports"
)

# Import required modules
Import-Module Az.Accounts
Import-Module Az.Compute
Import-Module Az.Storage
Import-Module Az.Security
Import-Module Az.PolicyInsights
Import-Module Az.OperationalInsights

# Connect to Azure using Managed Identity
try {
    Write-Output "Connecting to Azure..."
    Connect-AzAccount -Identity
    Write-Output "Successfully connected to Azure using Managed Identity"
}
catch {
    Write-Error "Failed to connect to Azure: $_"
    exit 1
}

# Function to send logs to Log Analytics
function Send-LogAnalytics {
    param (
        [string] $WorkspaceId,
        [string] $Message,
        [string] $Severity = "Information",
        [string] $Category = "ComplianceCheck"
    )
    
    if ([string]::IsNullOrEmpty($WorkspaceId)) {
        Write-Output $Message
        return
    }
    
    $LogEntry = @{
        "TimeGenerated" = (Get-Date).ToUniversalTime().ToString("o")
        "Message" = $Message
        "Severity" = $Severity
        "Category" = $Category
        "Environment" = $Environment
    }
    
    $LogJson = $LogEntry | ConvertTo-Json
    
    try {
        $SharedKey = Get-AutomationVariable -Name "LogAnalyticsSharedKey"
        $Headers = @{
            "Authorization" = "SharedKey $WorkspaceId`:$SharedKey"
            "Log-Type" = "ComplianceCheckLogs"
            "x-ms-date" = [DateTime]::UtcNow.ToString("r")
            "time-generated-field" = "TimeGenerated"
        }
        
        Invoke-WebRequest -Uri "https://$WorkspaceId.ods.opinsights.azure.com/api/logs?api-version=2016-04-01" `
            -Method POST -ContentType "application/json" -Headers $Headers -Body $LogJson
    }
    catch {
        Write-Output "Failed to send log to Log Analytics: $_"
    }
}

# Initialize compliance report
$complianceReport = @{
    "GeneratedAt" = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    "Environment" = $Environment
    "ResourceGroup" = $ResourceGroupName
    "ComplianceChecks" = @()
    "Summary" = @{
        "TotalChecks" = 0
        "PassedChecks" = 0
        "FailedChecks" = 0
        "WarningChecks" = 0
        "ComplianceScore" = 0
    }
}

# Function to add a compliance check result
function Add-ComplianceCheck {
    param (
        [string] $CheckName,
        [string] $Category,
        [string] $Status,  # Pass, Fail, Warning
        [string] $Details,
        [string] $Recommendation
    )
    
    $complianceReport.ComplianceChecks += @{
        "CheckName" = $CheckName
        "Category" = $Category
        "Status" = $Status
        "Details" = $Details
        "Recommendation" = $Recommendation
    }
    
    $complianceReport.Summary.TotalChecks++
    
    switch ($Status) {
        "Pass" { $complianceReport.Summary.PassedChecks++ }
        "Fail" { $complianceReport.Summary.FailedChecks++ }
        "Warning" { $complianceReport.Summary.WarningChecks++ }
    }
    
    # Log to console and Log Analytics
    $logMessage = "[$Status] $Category - $CheckName: $Details"
    $severity = switch ($Status) {
        "Pass" { "Information" }
        "Fail" { "Error" }
        "Warning" { "Warning" }
        default { "Information" }
    }
    
    Write-Output $logMessage
    Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message $logMessage -Severity $severity -Category "ComplianceCheck"
}

# Get target scope
$scope = "/subscriptions/$($(Get-AzContext).Subscription.Id)"
if (-not [string]::IsNullOrEmpty($ResourceGroupName)) {
    $scope = "$scope/resourceGroups/$ResourceGroupName"
    Write-Output "Running compliance checks for resource group: $ResourceGroupName"
}
else {
    Write-Output "Running compliance checks for the entire subscription"
}

# Check 1: Azure Policy Compliance
Write-Output "Checking Azure Policy compliance..."
try {
    $policyStates = Get-AzPolicyState -Scope $scope
    $nonCompliantPolicies = $policyStates | Where-Object { $_.ComplianceState -eq "NonCompliant" }
    
    if ($nonCompliantPolicies.Count -gt 0) {
        Add-ComplianceCheck -CheckName "Azure Policy Compliance" -Category "Governance" -Status "Fail" `
            -Details "$($nonCompliantPolicies.Count) non-compliant policy assignments found" `
            -Recommendation "Review and remediate non-compliant policies"
        
        foreach ($policy in $nonCompliantPolicies) {
            Write-Output "  Non-compliant policy: $($policy.PolicyDefinitionName) on $($policy.ResourceId)"
        }
    }
    else {
        Add-ComplianceCheck -CheckName "Azure Policy Compliance" -Category "Governance" -Status "Pass" `
            -Details "All resources are compliant with assigned policies" `
            -Recommendation "Continue monitoring for policy compliance"
    }
}
catch {
    Add-ComplianceCheck -CheckName "Azure Policy Compliance" -Category "Governance" -Status "Warning" `
        -Details "Failed to check policy compliance: $_" `
        -Recommendation "Verify permissions and retry"
}

# Check 2: Microsoft Defender for Cloud Security Score
Write-Output "Checking Microsoft Defender for Cloud security score..."
try {
    $secureScore = Get-AzSecuritySecureScore | Select-Object -First 1
    
    if ($null -ne $secureScore) {
        $score = [math]::Round($secureScore.Score.Max * 100)
        
        if ($score -ge 70) {
            $status = "Pass"
            $recommendation = "Continue monitoring and improving security posture"
        }
        elseif ($score -ge 50) {
            $status = "Warning"
            $recommendation = "Address security recommendations to improve score"
        }
        else {
            $status = "Fail"
            $recommendation = "Urgently address critical security recommendations"
        }
        
        Add-ComplianceCheck -CheckName "Security Score" -Category "Security" -Status $status `
            -Details "Current security score: $score%" `
            -Recommendation $recommendation
    }
    else {
        Add-ComplianceCheck -CheckName "Security Score" -Category "Security" -Status "Warning" `
            -Details "Unable to retrieve security score" `
            -Recommendation "Verify Microsoft Defender for Cloud is properly configured"
    }
}
catch {
    Add-ComplianceCheck -CheckName "Security Score" -Category "Security" -Status "Warning" `
        -Details "Failed to check security score: $_" `
        -Recommendation "Verify Microsoft Defender for Cloud is enabled and permissions are correct"
}

# Check 3: Network Security Groups
Write-Output "Checking Network Security Group configurations..."
try {
    $nsgs = Get-AzNetworkSecurityGroup -ResourceGroupName $ResourceGroupName -ErrorAction SilentlyContinue
    
    if ($null -ne $nsgs -and $nsgs.Count -gt 0) {
        $openPorts = @()
        $securityIssues = 0
        
        foreach ($nsg in $nsgs) {
            # Check for overly permissive rules (any-any allow rules)
            $permissiveRules = $nsg.SecurityRules | Where-Object { 
                $_.Direction -eq "Inbound" -and 
                $_.Access -eq "Allow" -and 
                ($_.SourceAddressPrefix -eq "*" -or $_.SourceAddressPrefix -eq "Internet" -or $_.SourceAddressPrefix -eq "Any") -and
                ($_.DestinationAddressPrefix -eq "*" -or $_.DestinationAddressPrefix -eq "Any")
            }
            
            foreach ($rule in $permissiveRules) {
                $securityIssues++
                $ports = if ($rule.DestinationPortRange -eq "*") { "All" } else { $rule.DestinationPortRange }
                $openPorts += "NSG: $($nsg.Name), Rule: $($rule.Name), Ports: $ports"
            }
        }
        
        if ($securityIssues -gt 0) {
            Add-ComplianceCheck -CheckName "Network Security Groups" -Category "Network" -Status "Fail" `
                -Details "Found $securityIssues overly permissive NSG rules" `
                -Recommendation "Restrict NSG rules to specific IP ranges and required ports only"
            
            foreach ($issue in $openPorts) {
                Write-Output "  $issue"
            }
        }
        else {
            Add-ComplianceCheck -CheckName "Network Security Groups" -Category "Network" -Status "Pass" `
                -Details "No overly permissive NSG rules found" `
                -Recommendation "Continue monitoring NSG configurations"
        }
    }
    else {
        Add-ComplianceCheck -CheckName "Network Security Groups" -Category "Network" -Status "Warning" `
            -Details "No Network Security Groups found in the resource group" `
            -Recommendation "Implement NSGs to protect network resources"
    }
}
catch {
    Add-ComplianceCheck -CheckName "Network Security Groups" -Category "Network" -Status "Warning" `
        -Details "Failed to check NSG configurations: $_" `
        -Recommendation "Verify permissions and retry"
}

# Check 4: Storage Account Encryption
Write-Output "Checking Storage Account encryption..."
try {
    $storageAccounts = Get-AzStorageAccount -ResourceGroupName $ResourceGroupName -ErrorAction SilentlyContinue
    
    if ($null -ne $storageAccounts -and $storageAccounts.Count -gt 0) {
        $nonCompliantAccounts = @()
        
        foreach ($sa in $storageAccounts) {
            if (-not $sa.EnableHttpsTrafficOnly) {
                $nonCompliantAccounts += "$($sa.StorageAccountName) (HTTPS not enforced)"
            }
            
            if ($sa.NetworkRuleSet.DefaultAction -eq "Allow") {
                $nonCompliantAccounts += "$($sa.StorageAccountName) (Public network access enabled)"
            }
            
            if (-not $sa.Encryption.Services.Blob.Enabled -or 
                -not $sa.Encryption.Services.File.Enabled -or 
                -not $sa.Encryption.Services.Table.Enabled -or 
                -not $sa.Encryption.Services.Queue.Enabled) {
                $nonCompliantAccounts += "$($sa.StorageAccountName) (Incomplete encryption)"
            }
        }
        
        if ($nonCompliantAccounts.Count -gt 0) {
            Add-ComplianceCheck -CheckName "Storage Account Security" -Category "Data" -Status "Fail" `
                -Details "Found $($nonCompliantAccounts.Count) non-compliant storage accounts" `
                -Recommendation "Enable encryption, HTTPS-only, and restrict network access"
            
            foreach ($account in $nonCompliantAccounts) {
                Write-Output "  Non-compliant storage account: $account"
            }
        }
        else {
            Add-ComplianceCheck -CheckName "Storage Account Security" -Category "Data" -Status "Pass" `
                -Details "All storage accounts are properly secured" `
                -Recommendation "Continue monitoring storage account security"
        }
    }
    else {
        Add-ComplianceCheck -CheckName "Storage Account Security" -Category "Data" -Status "Warning" `
            -Details "No storage accounts found in the resource group" `
            -Recommendation "If storage is used, ensure it's properly secured"
    }
}
catch {
    Add-ComplianceCheck -CheckName "Storage Account Security" -Category "Data" -Status "Warning" `
        -Details "Failed to check storage account security: $_" `
        -Recommendation "Verify permissions and retry"
}

# Check 5: Key Vault Configuration
Write-Output "Checking Key Vault security..."
try {
    $keyVaults = Get-AzKeyVault -ResourceGroupName $ResourceGroupName -ErrorAction SilentlyContinue
    
    if ($null -ne $keyVaults -and $keyVaults.Count -gt 0) {
        $nonCompliantVaults = @()
        
        foreach ($kv in $keyVaults) {
            $kvDetail = Get-AzKeyVault -VaultName $kv.VaultName
            
            $issues = @()
            
            if (-not $kvDetail.EnableSoftDelete) {
                $issues += "Soft delete not enabled"
            }
            
            if (-not $kvDetail.EnablePurgeProtection) {
                $issues += "Purge protection not enabled"
            }
            
            if ($kvDetail.NetworkAcls.DefaultAction -eq "Allow") {
                $issues += "Public network access enabled"
            }
            
            if ($issues.Count -gt 0) {
                $nonCompliantVaults += "$($kv.VaultName) ($(($issues -join ", ")))"
            }
        }
        
        if ($nonCompliantVaults.Count -gt 0) {
            Add-ComplianceCheck -CheckName "Key Vault Security" -Category "Security" -Status "Fail" `
                -Details "Found $($nonCompliantVaults.Count) non-compliant Key Vaults" `
                -Recommendation "Enable soft delete, purge protection, and restrict network access"
            
            foreach ($vault in $nonCompliantVaults) {
                Write-Output "  Non-compliant Key Vault: $vault"
            }
        }
        else {
            Add-ComplianceCheck -CheckName "Key Vault Security" -Category "Security" -Status "Pass" `
                -Details "All Key Vaults are properly secured" `
                -Recommendation "Continue monitoring Key Vault security"
        }
    }
    else {
        Add-ComplianceCheck -CheckName "Key Vault Security" -Category "Security" -Status "Warning" `
            -Details "No Key Vaults found in the resource group" `
            -Recommendation "If secrets are used, ensure they're stored in a properly secured Key Vault"
    }
}
catch {
    Add-ComplianceCheck -CheckName "Key Vault Security" -Category "Security" -Status "Warning" `
        -Details "Failed to check Key Vault security: $_" `
        -Recommendation "Verify permissions and retry"
}

# Check 6: SQL Server Security
Write-Output "Checking SQL Server security..."
try {
    $sqlServers = Get-AzSqlServer -ResourceGroupName $ResourceGroupName -ErrorAction SilentlyContinue
    
    if ($null -ne $sqlServers -and $sqlServers.Count -gt 0) {
        $nonCompliantServers = @()
        
        foreach ($server in $sqlServers) {
            $issues = @()
            
            # Check for Azure AD admin
            $aadAdmin = Get-AzSqlServerActiveDirectoryAdministrator -ResourceGroupName $ResourceGroupName -ServerName $server.ServerName -ErrorAction SilentlyContinue
            if ($null -eq $aadAdmin) {
                $issues += "No Azure AD admin configured"
            }
            
            # Check for firewall rules
            $firewallRules = Get-AzSqlServerFirewallRule -ResourceGroupName $ResourceGroupName -ServerName $server.ServerName
            $hasOpenFirewall = $firewallRules | Where-Object { $_.StartIpAddress -eq "0.0.0.0" -and $_.EndIpAddress -eq "255.255.255.255" }
            if ($null -ne $hasOpenFirewall) {
                $issues += "Open firewall rules"
            }
            
            # Check for auditing
            $auditingPolicy = Get-AzSqlServerAudit -ResourceGroupName $ResourceGroupName -ServerName $server.ServerName -ErrorAction SilentlyContinue
            if ($null -eq $auditingPolicy -or -not $auditingPolicy.BlobStorageTargetState -eq "Enabled") {
                $issues += "Auditing not enabled"
            }
            
            # Check for TLS version
            if ($server.MinimalTlsVersion -ne "1.2") {
                $issues += "TLS version < 1.2"
            }
            
            if ($issues.Count -gt 0) {
                $nonCompliantServers += "$($server.ServerName) ($(($issues -join ", ")))"
            }
            
            # Check databases
            $databases = Get-AzSqlDatabase -ResourceGroupName $ResourceGroupName -ServerName $server.ServerName | Where-Object { $_.DatabaseName -ne "master" }
            foreach ($db in $databases) {
                $dbIssues = @()
                
                # Check for transparent data encryption
                $tde = Get-AzSqlDatabaseTransparentDataEncryption -ResourceGroupName $ResourceGroupName -ServerName $server.ServerName -DatabaseName $db.DatabaseName
                if ($tde.State -ne "Enabled") {
                    $dbIssues += "TDE not enabled"
                }
                
                if ($dbIssues.Count -gt 0) {
                    $nonCompliantServers += "$($server.ServerName)/$($db.DatabaseName) ($(($dbIssues -join ", ")))"
                }
            }
        }
        
        if ($nonCompliantServers.Count -gt 0) {
            Add-ComplianceCheck -CheckName "SQL Server Security" -Category "Data" -Status "Fail" `
                -Details "Found $($nonCompliantServers.Count) SQL security issues" `
                -Recommendation "Enable auditing, TDE, Azure AD authentication, and restrict firewall"
            
            foreach ($server in $nonCompliantServers) {
                Write-Output "  SQL security issue: $server"
            }
        }
        else {
            Add-ComplianceCheck -CheckName "SQL Server Security" -Category "Data" -Status "Pass" `
                -Details "All SQL Servers are properly secured" `
                -Recommendation "Continue monitoring SQL Server security"
        }
    }
    else {
        Add-ComplianceCheck -CheckName "SQL Server Security" -Category "Data" -Status "Warning" `
            -Details "No SQL Servers found in the resource group" `
            -Recommendation "If SQL is used, ensure it's properly secured"
    }
}
catch {
    Add-ComplianceCheck -CheckName "SQL Server Security" -Category "Data" -Status "Warning" `
        -Details "Failed to check SQL Server security: $_" `
        -Recommendation "Verify permissions and retry"
}

# Check 7: Web App Security
Write-Output "Checking Web App security..."
try {
    $webApps = Get-AzWebApp -ResourceGroupName $ResourceGroupName -ErrorAction SilentlyContinue
    
    if ($null -ne $webApps -and $webApps.Count -gt 0) {
        $nonCompliantApps = @()
        
        foreach ($app in $webApps) {
            $issues = @()
            
            # Check for HTTPS-only
            if (-not $app.HttpsOnly) {
                $issues += "HTTPS not enforced"
            }
            
            # Check for managed identity
            if (-not $app.Identity -or $app.Identity.Type -eq "None") {
                $issues += "No managed identity"
            }
            
            # Check for minimum TLS version
            $config = Get-AzWebAppSiteConfig -ResourceGroupName $ResourceGroupName -Name $app.Name
            if ($config.MinTlsVersion -ne "1.2") {
                $issues += "TLS version < 1.2"
            }
            
            if ($issues.Count -gt 0) {
                $nonCompliantApps += "$($app.Name) ($(($issues -join ", ")))"
            }
        }
        
        if ($nonCompliantApps.Count -gt 0) {
            Add-ComplianceCheck -CheckName "Web App Security" -Category "Application" -Status "Fail" `
                -Details "Found $($nonCompliantApps.Count) non-compliant Web Apps" `
                -Recommendation "Enable HTTPS-only, managed identity, and minimum TLS 1.2"
            
            foreach ($app in $nonCompliantApps) {
                Write-Output "  Non-compliant Web App: $app"
            }
        }
        else {
            Add-ComplianceCheck -CheckName "Web App Security" -Category "Application" -Status "Pass" `
                -Details "All Web Apps are properly secured" `
                -Recommendation "Continue monitoring Web App security"
        }
    }
    else {
        Add-ComplianceCheck -CheckName "Web App Security" -Category "Application" -Status "Warning" `
            -Details "No Web Apps found in the resource group" `
            -Recommendation "If Web Apps are used, ensure they're properly secured"
    }
}
catch {
    Add-ComplianceCheck -CheckName "Web App Security" -Category "Application" -Status "Warning" `
        -Details "Failed to check Web App security: $_" `
        -Recommendation "Verify permissions and retry"
}

# Calculate compliance score
if ($complianceReport.Summary.TotalChecks -gt 0) {
    $complianceReport.Summary.ComplianceScore = [math]::Round(($complianceReport.Summary.PassedChecks / $complianceReport.Summary.TotalChecks) * 100)
}

# Output summary
$summary = @"
Compliance Check Summary:
------------------------
Total Checks: $($complianceReport.Summary.TotalChecks)
Passed: $($complianceReport.Summary.PassedChecks)
Failed: $($complianceReport.Summary.FailedChecks)
Warnings: $($complianceReport.Summary.WarningChecks)
Compliance Score: $($complianceReport.Summary.ComplianceScore)%
"@

Write-Output $summary
Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message $summary -Category "ComplianceCheck"

# Save report to storage if specified
if (-not [string]::IsNullOrEmpty($ReportStorageAccount)) {
    try {
        Write-Output "Saving compliance report to storage..."
        
        # Convert report to JSON
        $reportJson = $complianceReport | ConvertTo-Json -Depth 10
        
        # Generate report name
        $reportName = "compliance-report-$Environment-$(Get-Date -Format 'yyyyMMdd-HHmmss').json"
        $reportPath = [System.IO.Path]::GetTempFileName()
        
        # Save report to temp file
        $reportJson | Out-File -FilePath $reportPath -Force
        
        # Upload to storage
        $storageContext = (Get-AzStorageAccount -ResourceGroupName $ResourceGroupName -Name $ReportStorageAccount).Context
        
        # Create container if it doesn't exist
        $container = Get-AzStorageContainer -Name $ReportContainer -Context $storageContext -ErrorAction SilentlyContinue
        if ($null -eq $container) {
            New-AzStorageContainer -Name $ReportContainer -Context $storageContext -Permission Off
        }
        
        # Upload report
        Set-AzStorageBlobContent -File $reportPath -Container $ReportContainer -Blob $reportName -Context $storageContext -Force
        
        Write-Output "Compliance report saved to $ReportStorageAccount/$ReportContainer/$reportName"
        Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "Compliance report saved to storage: $reportName" -Category "ComplianceCheck"
        
        # Clean up temp file
        Remove-Item -Path $reportPath -Force
    }
    catch {
        Write-Error "Failed to save compliance report to storage: $_"
        Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "Failed to save compliance report to storage: $_" -Severity "Error" -Category "ComplianceCheck"
    }
}
