# Maester 3: what changes for the kit (plan)

Status: released in 1.6.0 (2026-12-07). Written 2026-12-04 from Maester's own "Upgrading from 2.x" guide, the result schema and
the 3.0.0 release (2026-11-30), and checked against two real Maester 3.0.0 results: a run without any connection (915 tests,
585 skipped, 330 not run) and a full kit run against a test tenant signed in to Microsoft Graph (921 tests: 39 passed,
69 failed, 446 skipped, 37 errors, 330 not run).

## What Maester 3 is

A new test engine. The built-in tests ship inside the module and run from there; they are no longer Pester files copied into a
folder. Maester exports 67 commands instead of about 730. The result JSON keeps the 2.x shape with additions (`SchemaVersion`
`2.1`).

## Impact on the kit, part by part

| Part of the kit | Today (2.3) | With 3.x | Work |
|---|---|---|---|
| PowerShell | Runs in PowerShell 7 (the kit restarts itself in 7). | Needs **7.4 or later**; does not load in 5.1. | Check the PowerShell 7 version in the dependency step and update it (winget) when it is older than 7.4. |
| Pester | Installs Pester 5.5–5.x for Maester. | Pester not needed (only for Pester-format custom tests, which the kit has none of). | Drop the Pester install when Maester is 3.x. |
| `Install-MaesterTests` | Copies the tests into `maester\maester-tests`, then `Invoke-Maester -Path` that folder. | Writes only a README and a config template. The built-in tests always run; `-Path` is where custom tests and config live. | Drop the step. Call `Invoke-Maester` without `-Path`, or with `-Config` for a hermetic run. Old 2.x copies left in a result folder are skipped with a warning, so nothing breaks, but clean them up. |
| Side-by-side 2.x and 3.x | Not relevant. | Maester warns that the two conflict; if 2.x loads during a 3.x run its rows become `Error` (`ForeignModuleLoaded`). | Load exactly one major version in the kit's own module folder; never call a 2.x-only command. |
| Configuration | None (the defaults). | `-Config <path|object>` or `MAESTER_CONFIG`; files next to the tests are then not read. | Pass a small config of our own, so a customer's own `maester-config.json` cannot change a kit run. |
| Telemetry | Sends the tenant ID to PostHog unless `-DisableTelemetry` (fixed in 1.5.4). | Sends two events to `api.maester.dev` (a hashed tenant ID) plus, for now, the old PostHog event with the raw tenant ID. Off with `-DisableTelemetry` or `MAESTER_DISABLE_TELEMETRY=1`. | Already done: 1.5.4 passes both. Keep the test that checks it. |
| Report: tiles | Passed, Failed, Skipped and (since 1.5) Errors. | Adds `Investigate` (a test that needs a person to look). An exception in a test is now `Error`, not `Failed`, so `FailedCount` can drop and `ErrorCount` rise. | Add an Investigate tile. Explain in the report that errors are not findings. |
| Report: skip reasons | Grouped by `ResultDetail.TestSkipped` (`NotLicensedEntraIDP1` and so on). | `ResultDetail` keeps the 2.x fields, but the reason now lives in `ReasonCode`/`ReasonDetail` (`ServiceNotConnected`, `NotApplicable`, `NoResult`, licence codes). | Group by `ReasonCode` when present, else the 2.x field. Map the new codes to plain text in the language packs. Needs a real run to see the actual values. |
| Report: blocks and tags | Not used. | `Block` is the product name (`Entra ID`), `Tag` no longer has suite or product. | Nothing today. Use `Product`, `Area`, `Severity` instead if the report groups tests later. |
| `run-summary.json` | Records the Maester version that ran. | Same, plus `CatalogVersion` in the result. | Record `CatalogVersion`. |

## What 3.x gives 2.0 (the data contract)

- **Comparability.** `CatalogVersion` says which test catalogue a result came from: "results are comparable when this matches".
  The engine can mark a Maester delta across catalogue versions as "test set changed" instead of reporting phantom changes.
- **Typed fields** per row: `Product`, `Feature`, `Area`, `Severity` (from the test, no longer from a shipped config),
  `HelpUrl` always filled, `UserImpact`, `ImplementationCost`, `Mitre`, `Control`. These map straight onto `rules.jsonl`
  and make better grouping in the report possible without parsing tags.
- **Reasons as codes.** `ReasonCode` replaces free-text skip reasons: comparison rule 3 ("skipped ↔ anything is coverage
  changed") can use the code instead of guessing.
- **`Previous`.** Maester itself can include the last run on the same tenant in the result. Not needed (the engine compares
  packages), but a cross-check during development.
- **Families.** A family that did not run is one row on the family ID with `ParentId`. The finding key stays
  `maester:<Id>`; family instance ids keep their own id.

## Done in 1.6.0

1. PowerShell 7.4 or later: started from Windows PowerShell, the script installs PowerShell 7 or updates one older than 7.4
   (`winget upgrade`). Started in an older PowerShell 7 it stops and says how to proceed (it cannot update the PowerShell it runs in).
2. Maester pinned to 3.0.0; installed versions are accepted from 3.0.0 up to (not including) 4.0.0. 2.x is not used, and the
   script loads a 3.x version explicitly before `Connect-Maester`, also when 2.x is installed next to it.
3. No Pester and no `Install-MaesterTests`. `Invoke-Maester` runs without `-Path`, with `-Config` (hermetic, with the kit version
   as metadata), `-DisableTelemetry`, `-SkipVersionCheck` and `MAESTER_DISABLE_TELEMETRY=1`.
4. Report: an Investigate tile and list, a list of errors with Maester's message, failed tests sorted by severity, skip reasons
   from `ReasonCode` and the `NotConnected*` codes in plain words, and a line about the tests not run by design.
5. Run package: `reasonCode`, the product as category, `learnUrl`/`product`/`feature`/`area`/`suite` in rules, and
   `tools.maesterCatalog` in the manifest.
6. Offline bundle: no Pester; the modules Maester requires (Microsoft.Graph.Authentication) are copied from the bundle too.
7. Tests against a fixture built from the real 3.0.0 results (`tests/fixtures/maester-3.0.0-result.json`).

## What the run against a real tenant showed (2026-12-04)

- Installation and loading worked: Maester 3.0.0 from PSGallery, no Pester, 3.x loaded before `Connect-Maester`, telemetry off.
- **Errors are not throttling.** 12 Fabric tests fail on an Azure token for Fabric (`SharedTokenCacheCredential authentication
  failed`), 24 Defender for Endpoint tests get `BadRequest` from Graph (no Intune in the tenant), one test could not import a CSV.
  The report now groups errors by message and gives the likely cause, instead of saying Graph limited the requests.
- **Free-text skips** (`TestSkipped = Custom`) end in a link that differs per test, so each Dataverse test became a row of its own.
  The text is now cleaned before grouping, Dataverse counts as a service the kit does not sign in to, and "deprecated by CISA" has
  a text of its own.
- **The failed list was cut at 40** (69 failed) without saying so; all failed tests are now shown.
- Not Maester: Defender's nextLink carries `%24expand`, which `az rest` encoded again; Azure refused page 3 and the whole list was
  marked Failed although all 154 recommendations had been read. Parameter names are now decoded, and a later page that fails keeps
  the pages already read (Partial).
- `Connect-Maester` 3.0 prints a connection table of its own (Write-Host). Left as it is: harmless, and it shows the sign-in worked.

## Left before release

- No Investigate row in either real run; the fixture's Investigate row is still edited by hand.
- **Updating PowerShell from 7.2/7.3 in practice**: the winget upgrade path is written but has only been tested through unit tests.
- Maester 3.1 is already in preview (3.1.0-preview05 on 2026-12-02). Stay on an exact 3.x release.
