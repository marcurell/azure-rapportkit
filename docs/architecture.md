# Azure Rapportkit: high-level design

Status: describes version 1.7.0 (2026-12). Update it when a change moves a boundary in this document: a new step, a new
data source, a new output file, a new trust decision. Details belong in the code comments and in `docs/design/`.

## 1. Purpose and scope

Azure Rapportkit gives a picture of an Azure tenant's governance, security, resources and cost in one run, without
anything being installed in the tenant. One PowerShell script fetches three open analysis tools, runs them read-only
against the tenant, reads Defender for Cloud, cost and network structure directly from Azure Resource Manager, collects
data for a monthly follow-up (alert rules, privileged roles, PIM, changes, backup, policy compliance), and writes a
multi-page HTML report in one common style plus a run package. The follow-up data is not part of the report: it goes into
the run package, for a separate follow-up report that is not part of the kit. The result can be packed in an encrypted
file and handed over.

Out of scope: changing anything in Azure or Entra ID, continuous monitoring, hosting. The kit is a point-in-time scan
that runs on one Windows computer.

## 2. Context

```mermaid
flowchart LR
    op([Operator<br/>runs the kit]) --> kit
    subgraph pc[Windows computer]
        kit[Run-Rapportkit.ps1]
        out[(Result folder<br/>OutputRoot\Period)]
        kit --> out
    end
    kit -- read-only REST via az --> arm[Azure Resource Manager]
    kit -- sign-in --> entra[Entra ID]
    kit -- Maester tests --> msgraph[Microsoft Graph]
    kit -- downloads, pinned + SHA256 --> dl[GitHub, PowerShell Gallery, winget]
    out -- .zip.rkenc + .sha256 --> rcpt([Recipient])
    rcpt --> unp[Unprotect-Rapportkit.ps1]
```

| Actor or system | Role |
|---|---|
| Operator | Runs the script with an account that has Reader, Security Reader and Cost Management Reader on Azure, and Global Reader in Entra ID for Maester. Usually the tenant owner or someone they let in. |
| Azure Resource Manager | Source for Governance Visualizer, azqr, Defender, cost and structure. Only reads: GET calls, plus POST to the query APIs of Cost Management and Resource Graph. |
| Microsoft Graph | Source for Maester's Entra ID tests. Needs admin consent for *Microsoft Graph Command Line Tools* the first time: the only change the kit causes in the tenant. |
| GitHub, PowerShell Gallery, winget | Where the tools come from. Every version is pinned, and zip files are checked against SHA256. `-Offline` uses a prepared `tools\` folder instead (see `Build-Bundle.ps1`). |
| Recipient | Gets the encrypted package and the password through different channels, and unpacks with `Unprotect-Rapportkit.ps1`. |

## 3. Building blocks

```mermaid
flowchart TB
    subgraph entry[Entry scripts]
        run[Run-Rapportkit.ps1<br/>collector + orchestration]
        unp[Unprotect-Rapportkit.ps1]
        bun[Build-Bundle.ps1]
        exp[Export-RunPackage.ps1]
    end
    subgraph lib[lib]
        rep[Report.ps1<br/>report site]
        sp[StructurePage.ps1]
        st[Structure.ps1]
        fu[FollowUp.ps1]
        an[Anonymize.ps1]
        la[Lang.ps1]
        cr[Crypto.ps1]
        pk[Package.ps1]
        pg[Packaging.ps1]
    end
    subgraph data[Configuration]
        lang[lang\*.psd1]
        brand[branding\theme.json + logo]
        cfg[rapportkit.config.json]
    end
    run --> st & fu & rep & cr & pk
    fu --> st
    rep --> sp & an & la
    la --> lang
    rep --> brand
    unp --> cr
    exp --> pk
    bun --> pg
    bun -. reads pins from .-> run
    fu --> cfg
```

| Part | Responsibility |
|---|---|
| `Run-Rapportkit.ps1` | Everything that runs at the customer: bootstrap to PowerShell 7.4, pre-flight, sign-in, role check, installing the tools, running them, collecting Defender, cost and structure, building the report, zipping and encrypting, signing out. Holds the pinned versions and checksums (`$Pins`), which the other scripts read. |
| `lib/Report.ps1` | Builds the report site from the files in the result folder. Entry point `Write-ReportSite`. One builder function per page; a page that fails is replaced by a notice, and the other pages are still written. |
| `lib/StructurePage.ps1` | The Structure page: management group tree, VNets and peerings as a diagram and tables, automatic observations (isolated networks, broken peerings, overlapping address spaces). |
| `lib/Structure.ps1` | Collects the structure (management groups, VNets, peerings, network nodes, resources per subscription) to CSV in step 9. Also holds `Invoke-ResourceGraph`. |
| `lib/FollowUp.ps1` | Data for a monthly follow-up report (not part of this report) in step 9: reads the configuration file (`Read-RapportkitConfig`, in step 1), marks customer subscriptions, and collects alert rules, privileged role assignments (PIM schedule instances), PIM activations, changes from the activity log, backup and policy compliance to CSV in `followup\`. The functions that turn API responses into rows take plain objects and are tested without Azure. |
| `lib/Anonymize.ps1` | Replaces names, e-mail addresses, GUIDs and IP addresses with aliases in the finished page text, for `-Anonymize`. |
| `lib/Lang.ps1` + `lang/` | Report text per language (`en` is the base, `sv` on top). `T 'key' args` returns a text. The console is always in English. |
| `lib/Crypto.ps1` | The `.rkenc` format: PBKDF2-HMAC-SHA256, AES-256-CBC, HMAC-SHA256 (encrypt-then-MAC), streamed in 1 MB blocks. |
| `lib/Package.ps1` | Turns a result folder into a *run package* (`manifest.json` + `data/*.jsonl`): the data contract for 2.0 (section 10). Called at the end of every run that is not anonymized, and by `Export-RunPackage.ps1` for older runs. |
| `lib/Packaging.ps1` | Small helpers for whoever packs the kit (report language in `theme.json`). |
| `Unprotect-Rapportkit.ps1` | Checks the `.sha256`, decrypts and unpacks. Uses `tar.exe` in Windows PowerShell 5.1 when the paths are longer than 260 characters. |
| `Build-Bundle.ps1` | Downloads all tools in the pinned versions to `tools\` and zips the kit for a computer without internet access. |
| `branding/` | Look of the report: colours, fonts, logo, footer. Validated when loaded (CSS values, image size). Profiles for a specific delivery are kept outside this repository and dropped in here when the kit is packed. |

## 4. Run flow

```mermaid
flowchart TB
    start([Start in Windows PowerShell 5.1 or PowerShell 7]) --> boot{PowerShell 7.4<br/>or later?}
    boot -- no --> inst[Install or update PowerShell 7 with winget,<br/>restart with the same parameters]
    inst --> s1
    boot -- yes --> s1
    s1[1 Preparation<br/>tenant, result folder, configuration file, log, zip password] --> s2[2 Pre-flight<br/>tools, network, disk, language mode]
    s2 --> s3[3 Azure CLI, sign-in, role check]
    s3 --> s4[4 Dependencies<br/>azqr, Governance Visualizer, modules]
    s4 --> s5[5 Az PowerShell and Graph sign-in,<br/>management group check]
    s5 --> s6[6 Governance Visualizer]
    s6 --> s7[7 azqr]
    s7 --> s8[8 Maester 3]
    s8 --> s9[9 Defender, cost, structure,<br/>follow-up]
    s9 --> s10[10 Report site]
    s10 --> fin[Finish: run-summary.json, run package, zip, encrypt + verify,<br/>.sha256, sign-out, cleanup, summary box]
```

- **`-ReportOnly`** jumps from step 1 to step 10 and rebuilds the report from an earlier run. It keeps the earlier run's
  `run-summary.json` and adds the rebuild under `reportRebuilds`.
- **Tools run one after another**, not in parallel. They compete for the same throttling limits in ARM and Graph, and
  the console output stays readable.
- **Each tool step catches its own errors.** A failed tool sets its state and the run continues (section 7).
- **The report opens before the zip is made.** In a large environment zipping takes minutes, and the report is
  already done.

## 5. Data and the result folder

Everything a run produces ends up in `<OutputRoot>\<Period>\` (default period: the current month):

```text
<OutputRoot>\
  _modules\                     PowerShell modules the kit installed (Az.Accounts, AzAPICall, Maester)
  <Period>\
    rapport*.html               the report: 7 pages + rapport-komplett.html (all pages, for print/PDF)
    azgovviz\                   Governance Visualizer's own output (HTML, CSV, JSON per policy and role)
    azqr\                       azqr's JSON, CSV and Excel
    maester\                    Maester's result JSON and its own report
    portal\                     Defender plans, Secure Score (+ per control), recommendations, cost: CSV
    struktur\                   management groups, VNets, peerings, network nodes: CSV
    followup\                   customer subscriptions, alerts, privileged roles, PIM activations, changes,
                                backup, policy compliance: CSV, plus followup.json (period, config, state per source)
    package\                    the run package: manifest.json + data\*.jsonl (not in an anonymized run)
    rapportkit.log              clean log (timestamp, level, text)
    rapportkit-console.log      the whole console output, including the tools' text (not zipped)
    run-summary.json            versions, steps, state per source, warnings, exit code
  rapportkit_<tenant8>_<Period>.zip.rkenc   (+ .sha256)
```

- **The report reads only files.** `Get-ReportData` reads the result folder; it never calls Azure. That is what makes
  `-ReportOnly`, the anonymized version and the run package possible.
- **CSV files keep Swedish column and file names** (`Namn`, `Typ`, `struktur\`, `kostnad.csv`). They are a data format
  shared with runs from older versions, not report text. New fields get English names.
- **A source that gives no rows writes no file.** Old files of the same source are removed first, so an empty or failed
  source can never show an earlier run's data as new.
- **Only the newest run of each tool goes into the zip** (`Get-ZipFiles`); earlier runs in the same folder stay on disk.

## 6. The report

```mermaid
flowchart LR
    files[(Result folder)] --> grd[Get-ReportData<br/>reads and checks each file]
    grd --> b1[Overview] & b2[Structure] & b3[Governance] & b4[Resources] & b5[Entra ID] & b6[Defender & cost] & b7[About the run]
    theme[branding\theme.json] --> shell
    lng[lang\*.psd1] --> b1 & b2 & b3 & b4 & b5 & b6 & b7
    b1 & b2 & b3 & b4 & b5 & b6 & b7 --> shell[New-ReportPageHtml<br/>page frame, CSS, logo, navigation]
    shell --> html[rapport*.html]
    shell -->|with -Anonymize| anon[ConvertTo-AnonymousHtml] --> ahtml[anonymized pages only]
```

- **Every page is self-contained.** CSS and the logo are embedded, and the pages make no calls to the internet. The
  tools' own reports are linked as further reading. Governance Visualizer's own report does fetch scripts and styles
  from the internet; the README and the customer documents say so.
- **Files are checked before they are read** (`Import-CsvChecked`: required columns, delimiter). A deviation becomes a
  warning on the page *About the run* instead of a wrong number.
- **About the run is built last**, so that warnings raised while the other pages were built are included.
- **Text and data are kept apart.** Texts come from the language pack; anything from data is HTML-encoded (`Esc`)
  before it goes into a page. Keys ending in `.html` are the only texts that may contain markup.
- **Anonymization works on the finished page text**, not on the data: collected names are replaced first, then every
  remaining GUID, e-mail address and `*.onmicrosoft.com` address. With `-Anonymize` the plain report is never written,
  and the working folder with the real data is deleted when the run is done.

## 7. States, errors and exit codes

| Level | Mechanism |
|---|---|
| Source | `Set-Status` per tool: `OK`, `Partial`, `Failed`, `Skipped`. Step 9 also reports each portal source on its own (`plans`, `secureScore`, `secureScoreControls`, `recommendations`, `cost`) and each follow-up source (`customerSubscriptions`, `alerts`, `privilegedRoles`, `pimActivations`, `changes`, `backup`, `policyCompliance`). For example, recommendations are `Partial` when a later page could not be read, or when the Secure Score controls report more unhealthy resources than the list holds. |
| Run | Exit code `0` (everything ran or was skipped on purpose), `2` (a tool failed, but a report exists), `1` (aborted). |
| Report | Status table at the top of the overview; warnings on *About the run*; "no data" boxes that say why. The follow-up step is left out: its data is not part of the report. |
| Machine-readable | `run-summary.json`: `sources`, `results`, `steps`, `warnings`, `exitCode`, tool versions. Read by `lib/Package.ps1`. |
| Console | Every action writes one line on screen and one in `rapportkit.log`. A run that cannot continue writes what went wrong, what to do, and the exact command to run again (without the password). |

## 8. Security and privacy

| Concern | Design |
|---|---|
| Changes in the tenant | None, apart from Maester's admin consent (asked for, and skippable with `-SkipMaester`). All Azure calls are reads. |
| Sign-in sessions | Sessions the script created itself (Azure CLI, Az PowerShell, Graph) are signed out at the end. Sessions that existed before are left alone. `-KeepLogin` keeps them. |
| Supply chain | Every tool and module is pinned to a tested version. Zip files from GitHub are checked against SHA256, and a mismatch stops the run (`-AllowUnverified` to override after your own check). winget checks its own manifests. CI checks every week that the pinned checksums still match upstream. Maester is capped below 4.0, and 2.x is refused. |
| Telemetry | Governance Visualizer runs with `-StatsOptOut`, Maester with `-DisableTelemetry`. The report pages make no external calls. |
| Data at rest | The result is confidential. The zip is encrypted by default (`.rkenc`, password of at least 12 characters, entered at the start). It is decrypted again right after encryption to prove it can be opened. The password is never written to the command line, the log or the "run again" command. |
| Data in transit to the recipient | The package and the password go through different channels. The `.sha256` lets the recipient check the file arrived unchanged. |
| Configuration | `rapportkit.config.json` names emergency accounts and pipeline identities of a real environment, so it is in `.gitignore`; the repository holds only `rapportkit.config.example.json`. `followup.json` records the rules used and only the number of accounts. |
| Sharing | `-Anonymize` gives a report without names, addresses or IDs, safe for demos. No run package is written in an anonymized run. `-HidePersonalData` hides user data in Governance Visualizer's own report. |
| Corporate environments | The proxy gets the Windows credentials (HTTP 407). Constrained Language Mode is detected in pre-flight. Administrator rights are not needed except for the Azure CLI MSI fallback. |

The `.rkenc` format is the kit's own and has not been reviewed by a third party. It only uses standard .NET primitives;
see the header of `lib/Crypto.ps1`.

## 9. Distribution

```mermaid
flowchart LR
    repo[Public repository<br/>tagged release] -->|zip download| online[Online computer:<br/>Run-Rapportkit.ps1 fetches the tools]
    repo -->|Build-Bundle.ps1| bundle[Offline bundle:<br/>kit + tools folder] -->|-Offline| offline[Computer without internet access]
    repo -->|kit + branding profile| profile[Delivery kit with its own<br/>branding and customer documents]
```

- The **public repository** is for whoever runs the kit themselves. A release is a tag; the README points to the tag's
  zip.
- The **offline bundle** holds the tools in exactly the pinned versions (and optionally the PowerShell 7 and Azure CLI
  installers).
- **Delivery kits** with their own branding and customer documents are packed from a separate, private repository. It
  adds `branding\` and documents to the release zip and changes no code.

## 10. Toward 2.0: the run package

Every run (from 1.7.0) writes a run package into `package\`, and `Export-RunPackage.ps1` does the same for any older
1.x result folder: `manifest.json` plus JSON Lines files (`findings`, `rules`, `scopes` with the customer marking,
`assignments`, `networks`, `peerings`, `resources`, `defender-plans`, `metrics` with the follow-up per subscription)
with English field names and invariant numbers. The goal is to split the kit into a
**collector** and a **report engine** that only meet in that package, so that runs can be compared over time (deltas,
trends). The contract is described in `docs/design/2.0-data-contract.md`. The report engine is meant to run in the
customer's own tenant: the plan for a first beta on Azure App Service Builder is `docs/design/2.0-builder-beta.md`.

## 11. Constraints and conventions

- **PowerShell versions.** The scan needs PowerShell 7.4 or later (Maester 3 does not load in older versions). The
  bootstrap, `lib/Crypto.ps1`, `lib/Package.ps1`, `lib/Report.ps1` and `Unprotect-Rapportkit.ps1` must also work in
  Windows PowerShell 5.1, so that the recipient and the bootstrap need nothing installed.
- **PowerShell files** (`.ps1`, `.psd1`) are UTF-8 with BOM (Windows PowerShell 5.1 reads files without a BOM as ANSI).
- **Language.** Code, comments, console and documentation are in English; the report has language packs.
- **No external dependencies in the report.** The pages must open from a file share or a USB stick.
- **Tools are treated as black boxes** with a file-based interface. Each tool's files are checked before they are
  read, and a tool upgrade is a deliberate change of `$Pins` with a test run against a real tenant
  (see `docs/design/maester-3.md` for how the Maester 3 upgrade was done).

## 12. Quality assurance

- **Unit tests** (`tests/`, Pester 5): the helper functions are read out of `Run-Rapportkit.ps1` with the parser and run
  without signing in or downloading. The report is built from fixtures (among them an anonymized real Maester 3 result)
  and checked page by page in both languages. The encryption is tested both ways, including block boundaries, wrong
  passwords, modified files and long paths.
- **CI** (`.github/workflows/ci.yml`): syntax check in Windows PowerShell 5.1 and PowerShell 7, PSScriptAnalyzer
  (errors stop the build), the tests, and a weekly check that the pinned checksums still match upstream.
- **Before a release** with a new tool version: a run against a real tenant, and the findings go into the design note.

## 13. Key decisions

| Decision | Why |
|---|---|
| One script that installs its own tools | The operator is often not a developer, and the computer is often a customer's. One file to start, and everything else is fetched and checked. |
| Existing open tools instead of our own checks | Governance Visualizer, azqr and Maester are maintained by others and widely known. The kit adds collection, one style and one report. |
| Pinned versions + SHA256 | The same run gives the same result, and a changed download is detected. `-LatestTools` exists for trying new versions. |
| The report reads files only | Makes rebuilds, anonymization, offline review and the 2.0 split possible. |
| Own encryption format instead of 7-Zip or AES zip | Nothing to install on either side; Windows PowerShell's zip cannot encrypt. |
| Errors per tool, not per run | A partial report is worth more than none, as long as it says what is missing. |
| Static HTML, no server | Can be handed over as files and opened anywhere, with no hosting and no customer data on shared servers. |
