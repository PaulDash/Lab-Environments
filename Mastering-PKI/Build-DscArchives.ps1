# Builds the DSC archives (with bundled modules) that azuredeploy.json references.
param(
    [string]$DscFolder = (Join-Path $PSScriptRoot 'dsc')
)

$ErrorActionPreference = 'Stop'

$modules = (Get-Content -LiteralPath (Join-Path $DscFolder 'dscmetadata.json') -Raw | ConvertFrom-Json).Modules
foreach ($module in $modules) {
    if (-not (Get-Module -ListAvailable -Name $module)) {
        Install-Module -Name $module -Scope CurrentUser -Force -AllowClobber
    }
}

foreach ($name in 'ConfigureDCVM', 'ConfigureCAEntVM', 'ConfigureIISVM') {
    Publish-AzVMDscConfiguration `
        -ConfigurationPath (Join-Path $DscFolder "$name.ps1") `
        -OutputArchivePath (Join-Path $DscFolder "$name.zip") `
        -Force
}
