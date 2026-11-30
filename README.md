![DevTest Labs](DevTest-Labs.png)

# Lab Environments for Azure DevTest Labs

Collection of lab environments which can be used for Proof-of-Concept and training purposes.

The setups are a reusable Azure-based deployment framework for hands-on course labs, including PowerShell, PKI, and future technical courses. Each course can define its own virtual machines, network, identities, services, sample data, and configuration while using a consistent method to deploy complete, ready-to-use environments.

For training centers, this eliminates any responsibility for deployments. It's the trainer that handles setup and provides repeatable environments with simpler preparation, predictable course delivery, easier scaling, and less dependence on local hardware.

For learners, it provides an isolated and consistent environment in which they can practise realistic administrative tasks, make changes safely, and work with the same starting configuration as the instructor and other participants.

## Mastering-PKI

For the Mastering PKI course. This includes four Windows VMs and (optionally) one Linux VM.

## PowerShell

For the PowerShell course. This includes three Windows VMs.

## Deploying

`Deploy-Lab.ps1` deploys any lab through Azure DevTest Labs. Copy `Deploy-Lab.config.example.json` to `Deploy-Lab.config.json` (git-ignored) and set your subscription, resource group, lab, user ID and GitHub repo. Requires PowerShell 7 and the Az modules.

```powershell
.\Deploy-Lab.ps1                                  # pick a lab from the local folders
.\Deploy-Lab.ps1 -Source GitHub                   # pick a lab from the GitHub repo
.\Deploy-Lab.ps1 -Environment Mastering-PKI -Parameters @{ remoteAccessMethod = 'Bastion' }
```

A lab is any folder with an `azuredeploy.json`; its parameters are prompted for automatically, and its VM sizes, Gen 2/Trusted Launch support and quota are checked. Add `<lab>\Test-Preflight.ps1` for lab-specific checks. Publish the lab to the DevTest Labs artifact source first. Replaced per-lab `Deploy.ps1` scripts and other originals are kept in each lab's git-ignored `_backup` folder.
