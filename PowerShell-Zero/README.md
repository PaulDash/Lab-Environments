# PowerShell Zero-to-Hero

[![Visualize](https://raw.githubusercontent.com/Azure/azure-quickstart-templates/master/1-CONTRIBUTION-GUIDE/images/visualizebutton.svg?sanitize=true)](https://armviz.io/#/?load=https%3A%2F%2Fraw.githubusercontent.com%2FPaulDash%2FLab-Environments%2Fmaster%2FPowerShell-Zero%2Fazuredeploy.json
)

Azure DevTest Labs environment for the PowerShell Zero-to-Hero course. Domain: `lab.graydaycafe.com`.

| VM | OS | Role |
| ---- | ---- | ----- |
| DC | Windows Server 2025 Core | Trusted Launch AD DS, DNS, sample OUs/users/groups |
| CLI | Windows Server 2025 custom image + tools (Gen 2) | Trusted Launch student workstation, domain joined; RSAT depends on the image |
| WEB (optional) | Windows Server 2025 Desktop | Trusted Launch IIS/file server with seeded services and event log |

Accounts: `labadmin` (domain admin) and many sample accounts (standard user) with the same password.

## Key parameters

`deployWebServer`, `remoteAccessMethod` (`PublicIP` or `Bastion`), `bastionSku`, `rdpSourceAddressPrefix` (defaults to the blocking placeholder `0.0.0.0/32`; set it once student addresses are known).

## Deployment

Rebuild the DSC archives with `Build-DscArchives.ps1` after changing `dsc\*.ps1`, publish the lab to the DevTest Labs artifact source, then run `Deploy-Lab.ps1` from the repository root and choose `PowerShell-Zero`. `Test-Preflight.ps1` adds the CLI gallery image checks. The earlier `Deploy.ps1` is kept in `_backup`.
