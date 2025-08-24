# =============================================================================
# AZURE AUTOMATION RUNBOOK: PATCH MANAGEMENT
# =============================================================================
# This runbook automates the patching process for Azure VMs.
# It identifies VMs that need updates, applies patches, and reports results.
# Designed for financial industry compliance requirements.
# =============================================================================

param(
    [Parameter(Mandatory = $false)]
    [string] $ResourceGroupName = "",
    
    [Parameter(Mandatory = $false)]
    [string] $Environment = "dev",
    
    [Parameter(Mandatory = $false)]
    [bool] $RebootIfRequired = $false,
    
    [Parameter(Mandatory = $false)]
    [string] $LogAnalyticsWorkspaceId = ""
)

# Import required modules
Import-Module Az.Accounts
Import-Module Az.Compute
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
        [string] $Category = "PatchManagement"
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
            "Log-Type" = "PatchManagementLogs"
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

# Get all VMs in the resource group or subscription
try {
    $VMs = @()
    if ([string]::IsNullOrEmpty($ResourceGroupName)) {
        Write-Output "Getting all VMs in the subscription..."
        $VMs = Get-AzVM
    }
    else {
        Write-Output "Getting VMs in resource group $ResourceGroupName..."
        $VMs = Get-AzVM -ResourceGroupName $ResourceGroupName
    }
    
    Write-Output "Found $($VMs.Count) VMs to process"
    Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "Found $($VMs.Count) VMs to process" -Category "PatchManagement"
}
catch {
    $errorMessage = "Failed to get VMs: $_"
    Write-Error $errorMessage
    Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message $errorMessage -Severity "Error" -Category "PatchManagement"
    exit 1
}

# Process each VM
$patchedVMs = 0
$failedVMs = 0
$skippedVMs = 0

foreach ($VM in $VMs) {
    Write-Output "Processing VM: $($VM.Name)"
    
    # Check if VM is running
    $vmStatus = Get-AzVM -ResourceGroupName $VM.ResourceGroupName -Name $VM.Name -Status
    if ($vmStatus.Statuses.DisplayStatus -contains "VM running") {
        try {
            # Check for available updates using Run Command
            Write-Output "Checking for updates on $($VM.Name)..."
            
            if ($VM.StorageProfile.OsDisk.OsType -eq "Windows") {
                # For Windows VMs
                $updateScript = @"
                    `$updateSession = New-Object -ComObject Microsoft.Update.Session
                    `$updateSearcher = `$updateSession.CreateUpdateSearcher()
                    `$searchResult = `$updateSearcher.Search("IsInstalled=0 and Type='Software'")
                    `$updates = `$searchResult.Updates
                    if (`$updates.Count -gt 0) {
                        "Found `$(`$updates.Count) updates to install"
                        `$updates | ForEach-Object { `$_.Title }
                        return `$updates.Count
                    } else {
                        "No updates required"
                        return 0
                    }
"@
                $checkResult = Invoke-AzVMRunCommand -ResourceGroupName $VM.ResourceGroupName -VMName $VM.Name -CommandId 'RunPowerShellScript' -ScriptString $updateScript
                $updatesCount = [int]($checkResult.Value[0].Message)
                
                if ($updatesCount -gt 0) {
                    # Install updates
                    Write-Output "Installing $updatesCount updates on $($VM.Name)..."
                    Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "Installing $updatesCount updates on $($VM.Name)" -Category "PatchManagement"
                    
                    $installScript = @"
                        `$updateSession = New-Object -ComObject Microsoft.Update.Session
                        `$updateSearcher = `$updateSession.CreateUpdateSearcher()
                        `$searchResult = `$updateSearcher.Search("IsInstalled=0 and Type='Software'")
                        `$updates = `$searchResult.Updates
                        
                        if (`$updates.Count -gt 0) {
                            `$updatesToDownload = New-Object -ComObject Microsoft.Update.UpdateColl
                            foreach (`$update in `$updates) {
                                `$updatesToDownload.Add(`$update) | Out-Null
                            }
                            
                            `$downloader = `$updateSession.CreateUpdateDownloader()
                            `$downloader.Updates = `$updatesToDownload
                            `$downloader.Download()
                            
                            `$updatesToInstall = New-Object -ComObject Microsoft.Update.UpdateColl
                            foreach (`$update in `$updates) {
                                if (`$update.IsDownloaded) {
                                    `$updatesToInstall.Add(`$update) | Out-Null
                                }
                            }
                            
                            `$installer = `$updateSession.CreateUpdateInstaller()
                            `$installer.Updates = `$updatesToInstall
                            `$installResult = `$installer.Install()
                            
                            "Installation Result: `$(`$installResult.ResultCode)"
                            "Reboot Required: `$(`$installResult.RebootRequired)"
                            return `$installResult.RebootRequired
                        }
"@
                    $installResult = Invoke-AzVMRunCommand -ResourceGroupName $VM.ResourceGroupName -VMName $VM.Name -CommandId 'RunPowerShellScript' -ScriptString $installScript
                    $rebootRequired = $installResult.Value[0].Message -like "*Reboot Required: True*"
                    
                    if ($rebootRequired -and $RebootIfRequired) {
                        Write-Output "Restarting VM $($VM.Name) as updates require a reboot..."
                        Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "Restarting VM $($VM.Name) after patch installation" -Category "PatchManagement"
                        Restart-AzVM -ResourceGroupName $VM.ResourceGroupName -Name $VM.Name
                    }
                    elseif ($rebootRequired) {
                        Write-Output "VM $($VM.Name) requires a reboot to complete updates. Reboot not performed as per configuration."
                        Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "VM $($VM.Name) requires reboot after patching, but reboot was not authorized" -Severity "Warning" -Category "PatchManagement"
                    }
                    
                    $patchedVMs++
                }
                else {
                    Write-Output "No updates required for $($VM.Name)"
                    Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "No updates required for $($VM.Name)" -Category "PatchManagement"
                    $skippedVMs++
                }
            }
            else {
                # For Linux VMs
                $updateScript = "apt-get update && apt-get -s upgrade | grep -P '^Inst' | wc -l || yum check-update --quiet | grep -v '^$' | wc -l"
                $checkResult = Invoke-AzVMRunCommand -ResourceGroupName $VM.ResourceGroupName -VMName $VM.Name -CommandId 'RunShellScript' -ScriptString $updateScript
                $updatesCount = [int]($checkResult.Value[0].Message)
                
                if ($updatesCount -gt 0) {
                    # Install updates
                    Write-Output "Installing $updatesCount updates on $($VM.Name)..."
                    Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "Installing $updatesCount updates on $($VM.Name)" -Category "PatchManagement"
                    
                    $installScript = @"
                        if [ -f /etc/debian_version ]; then
                            apt-get update && apt-get upgrade -y
                            REBOOT_REQUIRED=\$([ -f /var/run/reboot-required ] && echo "True" || echo "False")
                        elif [ -f /etc/redhat-release ]; then
                            yum update -y
                            REBOOT_REQUIRED=\$(needs-restarting -r > /dev/null 2>&1; [ \$? -eq 1 ] && echo "True" || echo "False")
                        fi
                        echo \$REBOOT_REQUIRED
"@
                    $installResult = Invoke-AzVMRunCommand -ResourceGroupName $VM.ResourceGroupName -VMName $VM.Name -CommandId 'RunShellScript' -ScriptString $installScript
                    $rebootRequired = $installResult.Value[0].Message -like "*True*"
                    
                    if ($rebootRequired -and $RebootIfRequired) {
                        Write-Output "Restarting VM $($VM.Name) as updates require a reboot..."
                        Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "Restarting VM $($VM.Name) after patch installation" -Category "PatchManagement"
                        Restart-AzVM -ResourceGroupName $VM.ResourceGroupName -Name $VM.Name
                    }
                    elseif ($rebootRequired) {
                        Write-Output "VM $($VM.Name) requires a reboot to complete updates. Reboot not performed as per configuration."
                        Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "VM $($VM.Name) requires reboot after patching, but reboot was not authorized" -Severity "Warning" -Category "PatchManagement"
                    }
                    
                    $patchedVMs++
                }
                else {
                    Write-Output "No updates required for $($VM.Name)"
                    Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "No updates required for $($VM.Name)" -Category "PatchManagement"
                    $skippedVMs++
                }
            }
        }
        catch {
            $errorMessage = "Failed to patch VM $($VM.Name): $_"
            Write-Error $errorMessage
            Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message $errorMessage -Severity "Error" -Category "PatchManagement"
            $failedVMs++
        }
    }
    else {
        Write-Output "VM $($VM.Name) is not running. Skipping..."
        Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message "VM $($VM.Name) is not running. Skipping patching." -Category "PatchManagement"
        $skippedVMs++
    }
}

# Output summary
$summary = @"
Patch Management Summary:
------------------------
Total VMs: $($VMs.Count)
Patched VMs: $patchedVMs
Failed VMs: $failedVMs
Skipped VMs: $skippedVMs
"@

Write-Output $summary
Send-LogAnalytics -WorkspaceId $LogAnalyticsWorkspaceId -Message $summary -Category "PatchManagement"
