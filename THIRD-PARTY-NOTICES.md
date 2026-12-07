# Third-party components

Azure Rapportkit (MIT, see `LICENSE`) fetches and runs the following tools. They are not part of the repo, but are fetched
when the script runs (or put in the offline bundle that `Build-Bundle.ps1` builds). Every component has its own licence. The
offline bundle contains the original archives and their licence files unchanged.

| Component | Version (tested) | Licence | Source |
|---|---|---|---|
| Azure Governance Visualizer (AzGovViz) | 6.7.2 | MIT | https://github.com/Azure/Azure-Governance-Visualizer |
| Azure Quick Review (azqr) | 4.3.0 | MIT | https://github.com/Azure/azqr |
| Maester | 3.0.0 | MIT | https://github.com/maester365/maester |
| Az.Accounts (Azure PowerShell) | 5.5.3 | Microsoft's licence for Azure PowerShell, see https://aka.ms/azps-license | https://github.com/Azure/azure-powershell |
| AzAPICall | 1.4.1 | MIT | https://github.com/JulianHayward/AzAPICall |
| Microsoft Graph PowerShell (Microsoft.Graph.Authentication) | fetched as a dependency of Maester | See https://aka.ms/devservicesagreement | https://github.com/microsoftgraph/msgraph-sdk-powershell |
| PowerShell 7 | installed with winget | MIT | https://github.com/PowerShell/PowerShell |
| Azure CLI | installed with winget | MIT | https://github.com/Azure/azure-cli |

## Changes to Azure Governance Visualizer

The script makes three small changes in a **local copy** of Governance Visualizer (the original on GitHub is not touched).
Every change is marked in the file with `RAPPORTKIT-`:

1. it does not ask about installing modules when the modules already exist in the script's own module folder,
2. it removes the advisory pauses that wait for a key press,
3. it skips the call to the retired classic administrators API, which otherwise stops the run.

The changes are tied to version 6.7.2. The script also runs Governance Visualizer with `-StatsOptOut`, so that it sends no
usage statistics to Microsoft Application Insights. Maester is run with `-DisableTelemetry` (and `MAESTER_DISABLE_TELEMETRY=1`),
so that it sends no usage statistics: without it, Maester sends the tenant ID on every run (Maester 3: hashed to
api.maester.dev, and for now also in plain text to PostHog).

Maester 3 has its own test engine and ships its tests in the module, so no test suite is downloaded separately and Pester is
not installed (Pester is used only by the kit's own unit tests). PowerShell modules that already exist on the computer in an
accepted version are used as they are, also when they are newer than the tested version. For Maester that means 3.x only:
2.x is another test engine, and the script loads a 3.x version explicitly even when 2.x is installed next to it. Maester 3
needs PowerShell 7.4 or later, which the script installs or updates.

## Note

The versions above are the ones the script is tested with (see `$Pins` in `Run-Rapportkit.ps1`). The licences of
Governance Visualizer, azqr, Maester, AzAPICall, PowerShell and Azure CLI (MIT) are checked against
each project's licence file or GitHub metadata. For Azure PowerShell and Microsoft Graph PowerShell, see Microsoft's own
licence pages above. Check the original source if it matters. With `-LatestTools` newer versions are fetched, which can
have other terms.
