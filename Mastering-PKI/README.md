# Mastering PKI lab environment

[![Visualize](https://raw.githubusercontent.com/Azure/azure-quickstart-templates/master/1-CONTRIBUTION-GUIDE/images/visualizebutton.svg?sanitize=true)](https://armviz.io/#/?load=https%3A%2F%2Fraw.githubusercontent.com%2FPaulDash%2FLab-Environments%2Fmaster%2FMastering-PKI%2Fazuredeploy.json)

This ARM template deploys the Mastering PKI DevTest Labs environment: a domain controller, a standalone root CA, an Enterprise CA, and an IIS workstation, all on Windows Server 2025. The root CA is a Server Core VM configured manually using the course PowerShell guide. An Ubuntu 24.04 LTS Linux VM is optional and defaults to off.

## Deployment contract

| VM | Image | Default size | Role |
| --- | --- | --- | --- |
| `DC` | Windows Server 2025 Datacenter (Desktop), small-disk Gen 2 | `Standard_F2s_v2` | AD DS, DNS, sample users/groups (DSC) |
| `CA-Root` | Windows Server 2025 Datacenter Core, small-disk Gen 2 | `Standard_F2s_v2` | Standalone root CA, configured manually |
| `CA` | Windows Server 2025 Datacenter (Desktop), small-disk Gen 2 | `Standard_F4s_v2` | Enterprise CA, domain joined (DSC) |
| `IIS` | Windows Server 2025 Datacenter (Desktop), small-disk Gen 2 | `Standard_B2ms` | IIS workstation, domain joined (DSC) |
| `CA-Linux` (optional) | Ubuntu 24.04 LTS Gen 2 | `Standard_B1ms` | OpenSSL host |

- Every VM is Generation 2 with Trusted Launch (Secure Boot and vTPM); the VM sizes must support both. OS disks are `StandardSSD_LRS`.
- Domain `lab.graydaycafe.com`; the admin account is both the local administrator and the domain administrator.
- Network `10.<vNetSecondOctet>.0.0/16` with `10.<value>.1.0/24` (domain, `DC` at `.20`), `10.<value>.2.0/24` (VPN), and `10.<value>.3.0/26` (`AzureBastionSubnet`, Bastion mode only).
- `ApplyOnly` DSC configures `DC`, `CA`, and `IIS`; `CA` and `IIS` wait for the `DC` extension. Redeploy the environment to reset it.
- The deployment is not validated after ARM reports success. If it fails, delete and redeploy the environment.

## Remote access

`remoteAccessMethod` selects one of two mutually exclusive modes:

- `Bastion` (default): deploys Azure Bastion (`bastionSku` `Basic` or `Standard`) and no public IPs. RDP and SSH are allowed only from the Bastion subnet.
- `PublicIP`: every VM gets a public IP and a DNS label. RDP, SSH, HTTP, and HTTPS are allowed only from `rdpSourceAddressPrefix`, which defaults to the closed placeholder `0.0.0.0/32`.

The former `addPublicIPAddressToEachVM` parameter was replaced by `remoteAccessMethod`.

## Outputs

`remoteAccessMethod`, `bastionName` (empty unless Bastion), `domainFQDN`, `adminUserName`, `vNetPrefix`, `privateIPAddresses` (per VM), and `publicFQDNs` (per VM; empty unless PublicIP). The artifact location and SAS token are no longer output.

## Deployment

Set `vNetSecondOctet` to an integer from 0 through 255.

Deploy with `Deploy-Lab.ps1` in the repository root (choose `Mastering-PKI`). It prompts for the template parameters, checks that the VM sizes support Gen 2 and Trusted Launch, and checks compute quota before deploying. Run `Build-DscArchives.ps1` after changing `dsc\*.ps1`, and publish the ARM template and DSC archives to the DevTest Labs artifact source before deploying.

Original files, including the earlier `Deploy.ps1` scripts, are kept in `_backup` as `.bak` files.
