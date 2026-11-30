#Requires -Version 7.0
#Requires -Modules Az.Accounts, Az.Compute
<#
.SYNOPSIS
Deploys a lab environment through Azure DevTest Labs.

.DESCRIPTION
Any folder that contains an azuredeploy.json is a lab. Folders starting with '_' or '.' are ignored.
Labs are enumerated locally (default) or from the GitHub repo in Deploy-Lab.config.json.
Flow: pick lab, read its azuredeploy.json, prompt for its parameters, run preflight checks, deploy.

The lab must already be published to the DevTest Labs artifact source; the template is deployed
by its folder name. Deployment settings (subscription, lab, user) live in Deploy-Lab.config.json.

Conventions a new lab gets for free:
- Every template parameter is prompted for, except those matching -SkipParameter.
- VM sizes, quota, Generation 2 and Trusted Launch are checked from the template's VM resources.
- An optional <lab>\Test-Preflight.ps1 adds lab-specific checks (throw to fail).

.PARAMETER Environment
Lab (folder) name. Prompts with a list when omitted.

.PARAMETER Source
Where to enumerate labs and read templates from: Local (default) or GitHub.

.PARAMETER Parameters
Template parameter values to use without prompting, e.g. @{ vNetSecondOctet = 30 }.

.PARAMETER EnvironmentName
Name of the DevTest Labs environment to create. Prompts when omitted.

.PARAMETER ArtifactSource
DevTest Labs artifact source holding the lab templates. Prompts when omitted.

.PARAMETER SkipParameter
Wildcard patterns of template parameters that keep their defaults instead of being prompted.

.PARAMETER SkipPreflight
Skips the VM size, quota and per-lab checks.

.EXAMPLE
.\Deploy-Lab.ps1

.EXAMPLE
.\Deploy-Lab.ps1 -Environment Mastering-PKI -Source GitHub -Parameters @{ remoteAccessMethod = 'Bastion' }
#>
[CmdletBinding()]
param(
    [string] $Environment,
    [ValidateSet('Local', 'GitHub')] [string] $Source = 'Local',
    [hashtable] $Parameters = @{},
    [string] $EnvironmentName,
    [string] $ArtifactSource,
    [string[]] $SkipParameter = @('_*', '*Size'),
    [switch] $SkipPreflight,
    [string] $ConfigPath = (Join-Path $PSScriptRoot 'Deploy-Lab.config.json')
)

$ErrorActionPreference = 'Stop'
$DtlApiVersion = '2018-09-15'

# Parameters that only apply for certain answers. Add entries here for new conventions.
$ConditionalParameter = @{
    rdpSourceAddressPrefix = { param($v) $v['remoteAccessMethod'] -eq 'PublicIP' }
    bastionSku             = { param($v) $v['remoteAccessMethod'] -eq 'Bastion' }
}

#region Configuration and DevTest Labs access

function Import-LabConfig {
    param([Parameter(Mandatory)] [string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Config file '$Path' not found. Copy Deploy-Lab.config.example.json to Deploy-Lab.config.json and fill in your values."
    }
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}

function Assert-AzureSubscription {
    param([Parameter(Mandatory)] [string] $SubscriptionId)
    $context = Get-AzContext
    if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
        $active = if ($context) { $context.Subscription.Id } else { '<none>' }
        throw "The active Azure subscription is '$active', but this deployment targets '$SubscriptionId'. Run Set-AzContext -SubscriptionId '$SubscriptionId' and try again."
    }
}

# Wraps the REST call because Invoke-AzRestMethod does not throw on HTTP errors.
function Invoke-Dtl {
    param(
        [string] $Method = 'GET',
        [Parameter(Mandatory)] [string] $Path,
        [string] $Body
    )
    $request = @{ Method = $Method; Path = $Path }
    if ($Body) { $request.Payload = $Body }
    $response = Invoke-AzRestMethod @request
    if ($response.StatusCode -ge 400) {
        throw "DevTest Labs request $Method $($Path -replace '\?.*') failed ($($response.StatusCode)): $($response.Content)"
    }
    if ($response.Content) { $response.Content | ConvertFrom-Json -Depth 100 }
}

function Get-DtlArmTemplate {
    param(
        [Parameter(Mandatory)] [string] $LabUri,
        [Parameter(Mandatory)] [string] $Name,
        [string] $ArtifactSource
    )
    if (-not $ArtifactSource) {
        (Invoke-Dtl -Path "$LabUri/artifactSources?api-version=$DtlApiVersion").value |
            Where-Object { $_.properties.status -ne 'Disabled' } |
            Select-Object Name, @{N = 'DisplayName'; E = { $_.properties.displayName } },
                @{N = 'ARMFolder'; E = { $_.properties.armTemplateFolderPath } } |
            Format-Table -AutoSize | Out-Host
        $ArtifactSource = Read-Host 'Enter artifact source name'
    }
    $template = (Invoke-Dtl -Path "$LabUri/artifactSources/$ArtifactSource/armTemplates?api-version=$DtlApiVersion").value |
        Where-Object Name -eq $Name | Select-Object -First 1
    if (-not $template) {
        throw "Template '$Name' not found in artifact source '$ArtifactSource'. Publish it to the source first."
    }
    $template
}

#endregion

#region Lab discovery

function Get-LabEnvironment {
    param(
        [Parameter(Mandatory)] [ValidateSet('Local', 'GitHub')] [string] $Source,
        [Parameter(Mandatory)] [psobject] $Config
    )
    if ($Source -eq 'Local') {
        Get-ChildItem -LiteralPath $PSScriptRoot -Directory |
            Where-Object { $_.Name -notmatch '^[_.]' -and (Test-Path (Join-Path $_.FullName 'azuredeploy.json')) } |
            Select-Object -ExpandProperty Name
    }
    else {
        $uri = "https://api.github.com/repos/$($Config.gitHubRepo)/git/trees/$($Config.gitHubBranch)?recursive=1"
        $tree = Invoke-RestMethod -Uri $uri -Headers @{ 'User-Agent' = 'Deploy-Lab' }
        foreach ($item in $tree.tree) {
            if ($item.path -match '^([^/]+)/azuredeploy\.json$' -and $Matches[1] -notmatch '^[_.]') { $Matches[1] }
        }
    }
}

function Select-LabEnvironment {
    param([string[]] $Available, [string] $Requested)
    if (-not $Available) { throw 'No lab environments found.' }
    if ($Requested) {
        if ($Requested -notin $Available) { throw "Lab '$Requested' not found. Available: $($Available -join ', ')" }
        return $Available | Where-Object { $_ -eq $Requested } | Select-Object -First 1
    }
    for ($i = 0; $i -lt $Available.Count; $i++) { Write-Host ("[{0}] {1}" -f ($i + 1), $Available[$i]) }
    do {
        $answer = Read-Host 'Select the lab to deploy (number or name)'
        $choice = if ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le $Available.Count) { $Available[[int]$answer - 1] }
                  else { $Available | Where-Object { $_ -eq $answer } | Select-Object -First 1 }
    } until ($choice)
    $choice
}

function Get-LabTemplate {
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Source,
        [Parameter(Mandatory)] [psobject] $Config
    )
    if ($Source -eq 'Local') {
        Get-Content -LiteralPath (Join-Path $PSScriptRoot "$Name\azuredeploy.json") -Raw | ConvertFrom-Json -Depth 100
    }
    else {
        $uri = "https://raw.githubusercontent.com/$($Config.gitHubRepo)/$($Config.gitHubBranch)/$([uri]::EscapeDataString($Name))/azuredeploy.json"
        (Invoke-WebRequest -Uri $uri -Headers @{ 'User-Agent' = 'Deploy-Lab' }).Content | ConvertFrom-Json -Depth 100
    }
}

#endregion

#region Parameter prompting

# Returns an error message, or $null and the normalized value in $Normalized.
function Test-LabParameterValue {
    param([psobject] $Definition, [string] $Answer, [ref] $Normalized)
    if ($Definition.allowedValues) {
        $match = $Definition.allowedValues | Where-Object { "$_" -ieq $Answer } | Select-Object -First 1
        if ($null -eq $match) { return "Use one of: $($Definition.allowedValues -join ', ')" }
        $Normalized.Value = $match
    }
    elseif ($Definition.type -eq 'int') {
        if ($Answer -notmatch '^-?\d+$') { return 'Enter an integer.' }
        $number = [int]$Answer
        if ($null -ne $Definition.minValue -and $number -lt $Definition.minValue) { return "Minimum is $($Definition.minValue)." }
        if ($null -ne $Definition.maxValue -and $number -gt $Definition.maxValue) { return "Maximum is $($Definition.maxValue)." }
        $Normalized.Value = $number
    }
    else { $Normalized.Value = $Answer }
}

function Read-LabParameter {
    param(
        [Parameter(Mandatory)] [psobject] $Template,
        [hashtable] $Preset = @{}
    )
    $values = [ordered]@{}
    foreach ($property in $Template.parameters.PSObject.Properties) {
        $name = $property.Name
        $definition = $property.Value

        if ($Preset.ContainsKey($name)) { $values[$name] = $Preset[$name]; continue }
        if ($SkipParameter | Where-Object { $name -like $_ }) { continue }
        if ($ConditionalParameter.ContainsKey($name) -and -not (& $ConditionalParameter[$name] $values)) { continue }

        if ($definition.type -eq 'securestring') {
            do { $secret = Read-Host "$name" -AsSecureString } until ($secret.Length -gt 0)
            $values[$name] = $secret
            continue
        }

        $hasDefault = $definition.PSObject.Properties.Name -contains 'defaultValue'
        $hint = if ($definition.allowedValues) { " ($($definition.allowedValues -join '/'))" }
        $default = if ($hasDefault) { " [$($definition.defaultValue)]" }
        do {
            $answer = Read-Host "$name$hint$default"
            # Convention: a blank source for rdpSourceAddressPrefix means this machine's public IP.
            if (-not $answer -and $name -eq 'rdpSourceAddressPrefix') {
                $answer = '{0}/32' -f (Invoke-RestMethod -Uri 'https://api.ipify.org')
            }
            elseif (-not $answer -and $hasDefault) { $answer = [string]$definition.defaultValue }
            $normalized = $null
            $problem = if ($answer) { Test-LabParameterValue $definition $answer ([ref]$normalized) } else { 'A value is required.' }
            if ($problem) { Write-Host $problem -ForegroundColor Yellow }
        } while ($problem)
        $values[$name] = $normalized
    }
    $values
}

#endregion

#region Preflight: VM sizes and quota

# Resolves simple ARM expressions: parameters('x'), variables('x')[.prop], equals(<expr>, 'text').
# Returns $null for anything else, which callers treat as "unknown".
function Resolve-TemplateValue {
    param($Value, [psobject] $Template, [System.Collections.IDictionary] $Values)
    if ($Value -isnot [string] -or $Value -notmatch '^\[(.*)\]$') { return $Value }
    $expression = $Matches[1]

    if ($expression -match "^parameters\('(\w+)'\)$") {
        $name = $Matches[1]
        if ($Values.Contains($name)) { return $Values[$name] }
        return $Template.parameters.$name.defaultValue
    }
    if ($expression -match "^variables\('(\w+)'\)(?:\.(\w+))?$") {
        $variable = $Template.variables.($Matches[1])
        if ($Matches[2]) { $variable = $variable.($Matches[2]) }
        return Resolve-TemplateValue $variable $Template $Values
    }
    if ($expression -match "^equals\((.+),\s*'([^']*)'\)$") {
        $expected = $Matches[2]
        $actual = Resolve-TemplateValue "[$($Matches[1])]" $Template $Values
        return "$actual" -eq $expected
    }
    $null
}

function Get-TemplateVmSize {
    param([psobject] $Template, [System.Collections.IDictionary] $Values)
    foreach ($resource in $Template.resources | Where-Object type -eq 'Microsoft.Compute/virtualMachines') {
        if ($resource.condition -and (Resolve-TemplateValue $resource.condition $Template $Values) -eq $false) { continue }
        $size = Resolve-TemplateValue $resource.properties.hardwareProfile.vmSize $Template $Values
        if (-not $size) {
            Write-Warning "Could not resolve the VM size of '$($resource.name)'; it is not checked."
            continue
        }
        [pscustomobject]@{
            Size          = $size
            TrustedLaunch = $resource.properties.securityProfile.securityType -eq 'TrustedLaunch'
        }
    }
}

function Test-VmSizeAndQuota {
    param(
        [Parameter(Mandatory)] [string] $Location,
        [Parameter(Mandatory)] [object[]] $Vm
    )
    $skus = Get-AzComputeResourceSku -Location $Location | Where-Object ResourceType -eq 'virtualMachines'
    $usage = Get-AzVMUsage -Location $Location
    $requiredByFamily = @{}

    foreach ($group in $Vm | Group-Object Size) {
        $size = $group.Name
        $sku = $skus | Where-Object Name -eq $size | Select-Object -First 1
        if (-not $sku) { throw "VM size '$size' is not available in '$Location'." }

        # Zone-level restrictions do not block regional deployment.
        $restrictions = @($sku.Restrictions | Where-Object Type -eq 'Location')
        if ($restrictions) {
            throw "VM size '$size' is restricted in '$Location': $(($restrictions | ForEach-Object ReasonCode) -join ', ')"
        }

        $capability = @{}
        foreach ($c in $sku.Capabilities) { $capability[$c.Name] = $c.Value }
        if ($group.Group.TrustedLaunch -contains $true -and
            ($capability.HyperVGenerations -notmatch 'V2' -or $capability.TrustedLaunchDisabled -eq 'True')) {
            throw "VM size '$size' does not support Generation 2 with Trusted Launch."
        }
        if (-not $capability.vCPUs) { throw "Could not determine the vCPU count for '$size'." }

        if (-not $requiredByFamily.ContainsKey($sku.Family)) { $requiredByFamily[$sku.Family] = 0 }
        $requiredByFamily[$sku.Family] += [int]$capability.vCPUs * $group.Count
    }

    $rows = foreach ($family in $requiredByFamily.Keys) {
        $item = $usage | Where-Object { $_.Name.Value -eq $family } | Select-Object -First 1
        if (-not $item) { throw "Could not find the '$family' vCPU quota in '$Location'." }
        [pscustomobject]@{ Quota = $item.Name.LocalizedValue; Required = $requiredByFamily[$family]; Current = $item.CurrentValue; Limit = $item.Limit }
    }
    $regional = $usage | Where-Object { $_.Name.Value -eq 'cores' } | Select-Object -First 1
    $rows = @($rows) + [pscustomobject]@{
        Quota    = $regional.Name.LocalizedValue
        Required = ($requiredByFamily.Values | Measure-Object -Sum).Sum
        Current  = $regional.CurrentValue
        Limit    = $regional.Limit
    }
    $rows = $rows | Select-Object *, @{ N = 'Available'; E = { $_.Limit - $_.Current } },
        @{ N = 'Sufficient'; E = { ($_.Limit - $_.Current) -ge $_.Required } }
    $rows | Format-Table Quota, Required, Current, Limit, Available, Sufficient -AutoSize | Out-Host

    $short = @($rows | Where-Object { -not $_.Sufficient })
    if ($short) {
        throw "Insufficient compute quota in '$Location': $(($short | ForEach-Object { "$($_.Quota) needs $($_.Required), $($_.Available) available" }) -join '; ')."
    }
}

# Runs <lab>\Test-Preflight.ps1 when the lab exists locally. Hooks are never fetched from GitHub.
function Invoke-LabPreflightHook {
    param([string] $Name, [string] $SubscriptionId, [string] $Location, [psobject] $Template, $Values)
    $hook = Join-Path $PSScriptRoot "$Name\Test-Preflight.ps1"
    if (Test-Path -LiteralPath $hook) {
        Write-Host "Running $Name preflight checks..."
        & $hook -SubscriptionId $SubscriptionId -Location $Location -TemplateDefinition $Template -Values $Values
    }
}

#endregion

#region Deployment

function Start-LabDeployment {
    param(
        [Parameter(Mandatory)] [string] $LabUri,
        [Parameter(Mandatory)] [string] $UserId,
        [Parameter(Mandatory)] [string] $EnvironmentName,
        [Parameter(Mandatory)] [string] $Location,
        [Parameter(Mandatory)] [string] $ArmTemplateId,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Values
    )
    $parameterList = foreach ($name in $Values.Keys) {
        $value = $Values[$name]
        if ($value -is [securestring]) { $value = [System.Net.NetworkCredential]::new('', $value).Password }
        @{ name = $name; value = $value }
    }
    $body = @{
        location   = $Location
        properties = @{ deploymentProperties = @{ armTemplateId = $ArmTemplateId; parameters = @($parameterList) } }
    } | ConvertTo-Json -Depth 10

    try {
        Invoke-Dtl -Method PUT -Path "$LabUri/users/$UserId/environments/${EnvironmentName}?api-version=$DtlApiVersion" -Body $body | Out-Null
        Write-Host "Deployment of '$EnvironmentName' submitted. Follow its progress in the DevTest Labs portal." -ForegroundColor Green
    }
    finally { $body = $null }
}

#endregion

# Skipped when dot-sourced, so the functions can be tested.
if ($MyInvocation.InvocationName -eq '.') { return }

$config = Import-LabConfig -Path $ConfigPath
Assert-AzureSubscription -SubscriptionId $config.subscriptionId
$labUri = "/subscriptions/$($config.subscriptionId)/resourceGroups/$($config.resourceGroup)/providers/Microsoft.DevTestLab/labs/$($config.labName)"

$Environment = Select-LabEnvironment -Available @(Get-LabEnvironment -Source $Source -Config $config) -Requested $Environment
Write-Host "Selected lab: $Environment`n"
$template = Get-LabTemplate -Name $Environment -Source $Source -Config $config

if (-not $EnvironmentName) { $EnvironmentName = Read-Host 'Enter environment name' }
$location = (Invoke-Dtl -Path "${labUri}?api-version=$DtlApiVersion").location
Write-Host "Location: $location`n"

$values = Read-LabParameter -Template $template -Preset $Parameters

if (-not $SkipPreflight) {
    Write-Host "`nChecking VM sizes and compute quota..."
    Test-VmSizeAndQuota -Location $location -Vm @(Get-TemplateVmSize -Template $template -Values $values)
    Invoke-LabPreflightHook -Name $Environment -SubscriptionId $config.subscriptionId -Location $location -Template $template -Values $values
}

$armTemplate = Get-DtlArmTemplate -LabUri $labUri -Name $Environment -ArtifactSource $ArtifactSource
Start-LabDeployment -LabUri $labUri -UserId $config.userId -EnvironmentName $EnvironmentName `
    -Location $location -ArmTemplateId $armTemplate.id -Values $values
