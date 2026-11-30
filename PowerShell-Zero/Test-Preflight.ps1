# Lab-specific preflight called by Deploy-Lab.ps1; throws when the CLI gallery image or size is unusable.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SubscriptionId,
    [Parameter(Mandatory)] [string] $Location,
    [Parameter(Mandatory)] [psobject] $TemplateDefinition,
    $Values
)

$ErrorActionPreference = 'Stop'

$cli = $TemplateDefinition.variables.vmCli
$size = Get-AzComputeResourceSku -Location $Location |
    Where-Object { $_.ResourceType -eq 'virtualMachines' -and $_.Name -eq $cli.vmSize } |
    Select-Object -First 1
if (-not $size) {
    throw "CLI VM size '$($cli.vmSize)' is not available in '$Location'."
}

$capabilities = @{}
foreach ($capability in $size.Capabilities) {
    $capabilities[$capability.Name] = $capability.Value
}

# Older SCSI-based SKUs do not publish DiskControllerTypes. SCSI is the
# platform default when that capability or image feature is absent.
$sizeControllers = if ($capabilities.DiskControllerTypes) {
    @($capabilities.DiskControllerTypes -split ',' | ForEach-Object { $_.Trim() })
}
else { @('SCSI') }

$imageVersionId = ([string]$cli.vmImageVersionId).TrimEnd('/')
$galleryVersionPattern = '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Compute/galleries/([^/]+)/images/([^/]+)/versions/([^/]+)$'
if ($imageVersionId -notmatch $galleryVersionPattern) {
    throw "CLI image '$imageVersionId' is not a valid Azure Compute Gallery image version resource ID."
}
if ($Matches[1] -ne $SubscriptionId) {
    throw "CLI image subscription '$($Matches[1])' does not match the deployment subscription '$SubscriptionId'."
}

$imageVersion = (Invoke-AzRestMethod -Method GET -Path "${imageVersionId}?api-version=2024-03-03").Content |
    ConvertFrom-Json -Depth 100
$imageDefinitionId = $imageVersionId -replace '/versions/[^/]+$', ''
$image = (Invoke-AzRestMethod -Method GET -Path "${imageDefinitionId}?api-version=2024-03-03").Content |
    ConvertFrom-Json -Depth 100
$imageFeatures = @{}
foreach ($feature in $image.properties.features) {
    $imageFeatures[$feature.name] = $feature.value
}
$imageControllers = if ($imageFeatures.DiskControllerTypes) {
    @($imageFeatures.DiskControllerTypes -split ',' | ForEach-Object { $_.Trim() })
}
else { @('SCSI') }

$cliVmResource = $TemplateDefinition.resources | Where-Object {
    $_.type -eq 'Microsoft.Compute/virtualMachines' -and
    $_.name -eq "[variables('vmCli').vmResourceName]"
} | Select-Object -First 1
$cliNicResource = $TemplateDefinition.resources | Where-Object {
    $_.type -eq 'Microsoft.Network/networkInterfaces' -and
    $_.name -eq "[variables('vmCli').vmNicName]"
} | Select-Object -First 1

$configuredController = $cliVmResource.properties.storageProfile.diskControllerType
$acceleratedNetworkingRequested = [bool]$cliNicResource.properties.enableAcceleratedNetworking
$normalizedLocation = ($Location -replace '\s', '').ToLowerInvariant()
$replicaLocations = @($imageVersion.properties.publishingProfile.targetRegions.name | ForEach-Object {
    ($_ -replace '\s', '').ToLowerInvariant()
})
$endOfLifeDate = $imageVersion.properties.publishingProfile.endOfLifeDate
$recommendedVcpus = $image.properties.recommended.vCPUs
$recommendedMemory = $image.properties.recommended.memory
$checks = @(
    [pscustomobject]@{ Requirement = 'Image provisioning'; Actual = $imageVersion.properties.provisioningState; Passed = $imageVersion.properties.provisioningState -eq 'Succeeded' }
    [pscustomobject]@{ Requirement = 'Generalized Windows image'; Actual = "$($image.properties.osType) / $($image.properties.osState)"; Passed = $image.properties.osType -eq 'Windows' -and $image.properties.osState -eq 'Generalized' }
    [pscustomobject]@{ Requirement = 'Regional replica'; Actual = ($imageVersion.properties.publishingProfile.targetRegions.name -join ','); Passed = $normalizedLocation -in $replicaLocations }
    [pscustomobject]@{ Requirement = 'Image not expired'; Actual = $(if ($endOfLifeDate) { $endOfLifeDate } else { 'No end-of-life date' }); Passed = -not $endOfLifeDate -or [datetimeoffset]$endOfLifeDate -gt [datetimeoffset]::UtcNow }
    [pscustomobject]@{ Requirement = 'x64 architecture'; Actual = "$($image.properties.architecture) image / $($capabilities.CpuArchitectureType) size"; Passed = $image.properties.architecture -eq $capabilities.CpuArchitectureType }
    [pscustomobject]@{ Requirement = 'Generation 2'; Actual = "$($image.properties.hyperVGeneration) image / $($capabilities.HyperVGenerations) size"; Passed = $image.properties.hyperVGeneration -eq 'V2' -and $capabilities.HyperVGenerations -match 'V2' }
    [pscustomobject]@{ Requirement = 'Trusted Launch'; Actual = "$($imageFeatures.SecurityType) image / disabled=$($capabilities.TrustedLaunchDisabled)"; Passed = $cliVmResource.properties.securityProfile.securityType -eq 'TrustedLaunch' -and $imageFeatures.SecurityType -match 'TrustedLaunch' -and $capabilities.TrustedLaunchDisabled -ne 'True' }
    [pscustomobject]@{ Requirement = 'At least 8 GiB memory'; Actual = "$($capabilities.MemoryGB) GiB"; Passed = [double]$capabilities.MemoryGB -ge 8 }
    [pscustomobject]@{ Requirement = 'Recommended vCPU range'; Actual = "$($capabilities.vCPUs) vCPU / recommended $($recommendedVcpus.min)-$($recommendedVcpus.max)"; Passed = [int]$capabilities.vCPUs -ge [int]$recommendedVcpus.min -and [int]$capabilities.vCPUs -le [int]$recommendedVcpus.max }
    [pscustomobject]@{ Requirement = 'Recommended memory range'; Actual = "$($capabilities.MemoryGB) GiB / recommended $($recommendedMemory.min)-$($recommendedMemory.max)"; Passed = [double]$capabilities.MemoryGB -ge [double]$recommendedMemory.min -and [double]$capabilities.MemoryGB -le [double]$recommendedMemory.max }
    [pscustomobject]@{ Requirement = 'OS disk controller'; Actual = "$configuredController configured / image $($imageControllers -join ',') / size $($sizeControllers -join ',')"; Passed = $configuredController -in $imageControllers -and $configuredController -in $sizeControllers }
    [pscustomobject]@{ Requirement = 'Accelerated Networking'; Actual = $(if ($acceleratedNetworkingRequested) { "enabled / image=$($imageFeatures.IsAcceleratedNetworkSupported) / size=$($capabilities.AcceleratedNetworkingEnabled)" } else { 'disabled' }); Passed = -not $acceleratedNetworkingRequested -or ($imageFeatures.IsAcceleratedNetworkSupported -eq 'True' -and $capabilities.AcceleratedNetworkingEnabled -eq 'True') }
)

$checks | Format-Table Requirement, Actual, Passed -AutoSize -Wrap
$failed = @($checks | Where-Object { -not $_.Passed })
if ($failed) {
    throw "CLI VM requirement check failed for image '$imageVersionId' and size '$($cli.vmSize)': $($failed.Requirement -join ', ')."
}
