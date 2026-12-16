<#
  Collection for the monthly follow-up: which subscriptions are the customer's, alert rules, privileged role assignments
  (permanent, time-bound, eligible), PIM activations, changes from the activity log, backup and policy compliance.
  Everything is read-only and only requires Reader.

  The result is saved as CSV in followup\ and read by the Follow-up report page (lib\FollowUpPage.ps1) and the run package
  (lib\Package.ps1). New data, so the column names are English.

  What counts as a customer subscription, which accounts are emergency (break-glass) accounts and which identities are the
  pipeline's come from the configuration file (rapportkit.config.json, see Read-RapportkitConfig). Without it every
  subscription is collected and none is marked as a customer's.

  The file is dot-sourced by Run-Rapportkit.ps1 in step 9 and uses its functions (Invoke-ArmRest, Write-Ok, Write-Action)
  and Invoke-ResourceGraph from lib\Structure.ps1. Entry point: Save-FollowUpData. The functions that turn API responses
  into rows take plain objects, so they are tested without signing in.
#>

# Built-in roles that count as privileged. The IDs are the same in every tenant, so the role is recognised even if a
# response carries no display names.
$script:PrivilegedRoles = @{
    '8e3af657-a8ff-443c-a75c-2fe8c4bcb635' = 'Owner'
    'b24988ac-6180-42a0-ab88-20f7382dd24c' = 'Contributor'
    '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9' = 'User Access Administrator'
    'f58310d9-a9f6-439a-9e8d-f62e7b41a168' = 'Role Based Access Control Administrator'
}

# What Azure answers when the tenant has no PIM: not onboarded (requests) or no Entra ID P2 / ID Governance licence (schedule instances).
$script:NoPimPattern = 'TenantNotOnboarded|AadPremiumLicenseRequired'

# --- Configuration ---------------------------------------------------------------------------------------------------

# Reads the configuration file and returns it in a fixed shape, with the problems found in .Problems (unknown keys, wrong
# types). A file that is not valid JSON throws. Without a path (no file) the empty configuration is returned.
#   {
#     "customerSubscriptions": { "managementGroups": ["mg-customers"], "tag": { "name": "customer", "value": "*" }, "subscriptionIds": [] },
#     "breakGlassAccounts": ["<object ID or sign-in name>"],
#     "pipelineIdentities": ["<object ID, application ID or sign-in name>"],
#     "lookbackDays": 40
#   }
function Read-RapportkitConfig([string]$Path) {
    $cfg = [ordered]@{
        Source = ''; CustomerManagementGroups = @(); CustomerTagName = ''; CustomerTagValue = ''; CustomerSubscriptionIds = @()
        BreakGlassAccounts = @(); PipelineIdentities = @(); LookbackDays = $null; Problems = [System.Collections.Generic.List[string]]::new()
    }
    if (-not $Path) { return $cfg }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    try { $j = $raw | ConvertFrom-Json } catch { throw "The configuration file $Path is not valid JSON: $($_.Exception.Message)" }
    $cfg.Source = $Path
    $list = {
        param($value, $name)
        $items = @($value | Where-Object { $null -ne $_ })
        foreach ($i in $items) { if ($i -isnot [string]) { $cfg.Problems.Add("$name should be a list of texts."); return @() } }
        @($items | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    foreach ($p in $j.PSObject.Properties) {
        switch ($p.Name) {
            'customerSubscriptions' {
                foreach ($q in $p.Value.PSObject.Properties) {
                    switch ($q.Name) {
                        'managementGroups' { $cfg.CustomerManagementGroups = & $list $q.Value 'customerSubscriptions.managementGroups' }
                        'subscriptionIds' { $cfg.CustomerSubscriptionIds = @(& $list $q.Value 'customerSubscriptions.subscriptionIds' | ForEach-Object { $_.ToLowerInvariant() }) }
                        'tag' {
                            $cfg.CustomerTagName = [string]$q.Value.name
                            $cfg.CustomerTagValue = if ($null -ne $q.Value.value -and [string]$q.Value.value) { [string]$q.Value.value } else { '*' }
                            if (-not $cfg.CustomerTagName) { $cfg.Problems.Add('customerSubscriptions.tag needs a name.') }
                        }
                        default { $cfg.Problems.Add("Unknown key customerSubscriptions.$($q.Name).") }
                    }
                }
            }
            'breakGlassAccounts' { $cfg.BreakGlassAccounts = & $list $p.Value 'breakGlassAccounts' }
            'pipelineIdentities' { $cfg.PipelineIdentities = & $list $p.Value 'pipelineIdentities' }
            'lookbackDays' {
                if ($null -eq $p.Value) { continue }
                $n = 0
                if ([int]::TryParse([string]$p.Value, [ref]$n) -and $n -ge 1 -and $n -le 89) { $cfg.LookbackDays = $n }
                else { $cfg.Problems.Add('lookbackDays should be a whole number from 1 to 89 (the activity log keeps 90 days).') }
            }
            { $_ -like '_*' -or $_ -eq '$schema' } { }   # comments
            default { $cfg.Problems.Add("Unknown key $($p.Name).") }
        }
    }
    $cfg
}

# True if the configuration says how to recognise customer subscriptions.
function Test-CustomerRule($Config) { [bool](@($Config.CustomerManagementGroups).Count -or $Config.CustomerTagName -or @($Config.CustomerSubscriptionIds).Count) }

# The period for changes and PIM activations: from the first day of the previous month (so that last month is complete
# whatever day the run is made), at most 89 days back. lookbackDays in the configuration replaces it.
function Get-FollowUpWindow([datetime]$Now, $LookbackDays) {
    $to = $Now.ToUniversalTime()
    if ($LookbackDays) { $from = $to.AddDays(-[int]$LookbackDays) }
    else {
        $from = ([datetime]::new($to.Year, $to.Month, 1, 0, 0, 0, [DateTimeKind]::Utc)).AddMonths(-1)
        if (($to - $from).TotalDays -gt 89) { $from = $to.AddDays(-89) }
    }
    [pscustomobject]@{ From = $from; To = $to }
}

# True if any of $Values matches an entry in $List (object ID, application ID, sign-in name or display name; case ignored).
function Test-IdentityMatch($List, [string[]]$Values) {
    foreach ($v in @($Values | Where-Object { $_ })) { foreach ($l in @($List)) { if ($l -and [string]::Equals([string]$l, $v, [System.StringComparison]::OrdinalIgnoreCase)) { return $true } } }
    $false
}

# A date from a response as invariant text (PowerShell 7 turns ISO dates into DateTime).
function ConvertTo-FollowUpTime($Value) {
    if ($null -eq $Value -or '' -eq $Value) { return '' }
    $d = [datetime]::MinValue
    if ($Value -is [datetime]) { $d = $Value }
    elseif (-not [datetime]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$d)) { return [string]$Value }
    $d.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
}

# The kind of scope an Azure ID points at.
function Get-ScopeType([string]$Scope) {
    $s = $Scope.ToLowerInvariant().TrimEnd('/')
    if ($s -eq '' -or $s -eq '/') { return 'root' }
    if ($s -match '^/providers/microsoft\.management/managementgroups/[^/]+$') { return 'managementGroup' }
    if ($s -match '^/subscriptions/[^/]+$') { return 'subscription' }
    if ($s -match '^/subscriptions/[^/]+/resourcegroups/[^/]+$') { return 'resourceGroup' }
    'resource'
}

# --- Customer subscriptions ------------------------------------------------------------------------------------------

# Marks the subscriptions as customer subscriptions or not. $Containers are rows from Resource Graph (resourcecontainers):
# subscriptionId, name, tags, mgChain (the management groups above it: name and displayName).
function Get-CustomerSubscriptionRows($Containers, $Config) {
    foreach ($c in @($Containers | Where-Object { $_ })) {
        $id = ([string]$c.subscriptionId).ToLowerInvariant()
        $by = ''; $label = ''
        if ($Config.CustomerSubscriptionIds -contains $id) { $by = 'subscriptionId' }
        if (-not $by -and $Config.CustomerTagName -and $c.tags) {
            $tag = $c.tags.PSObject.Properties | Where-Object { [string]::Equals($_.Name, $Config.CustomerTagName, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
            if ($tag -and ($Config.CustomerTagValue -eq '*' -or [string]::Equals([string]$tag.Value, $Config.CustomerTagValue, [System.StringComparison]::OrdinalIgnoreCase))) { $by = 'tag'; $label = [string]$tag.Value }
        }
        if (-not $by -and @($Config.CustomerManagementGroups).Count) {
            foreach ($mg in @($c.mgChain)) {
                if (Test-IdentityMatch $Config.CustomerManagementGroups @([string]$mg.name, [string]$mg.displayName)) { $by = 'managementGroup'; $label = [string]$mg.displayName; break }
            }
        }
        [pscustomobject][ordered]@{ SubscriptionId = $id; Name = [string]$c.name; Customer = [bool]$by; MatchedBy = $by; Label = $label }
    }
}

# --- Alert rules (M7) ------------------------------------------------------------------------------------------------

# Rows from Resource Graph (type, name, subscriptionId, resourceGroup, enabled, scopes) -> one row per rule or action group.
# A rule is counted for the subscription it lives in and for every subscription it monitors (ScopeSubscriptions).
function ConvertTo-AlertRows($Rows) {
    $kinds = @{ 'microsoft.insights/metricalerts' = 'MetricAlert'; 'microsoft.insights/scheduledqueryrules' = 'LogAlert'; 'microsoft.insights/activitylogalerts' = 'ActivityLogAlert'
                'microsoft.insights/actiongroups' = 'ActionGroup'; 'microsoft.alertsmanagement/smartdetectoralertrules' = 'SmartDetector' }
    foreach ($r in @($Rows | Where-Object { $_ })) {
        $t = ([string]$r.type).ToLowerInvariant()
        $subs = @(@($r.scopes) | ForEach-Object { if ([string]$_ -match '(?i)/subscriptions/([0-9a-f-]{36})') { $Matches[1].ToLowerInvariant() } } | Select-Object -Unique)
        [pscustomobject][ordered]@{
            SubscriptionId = ([string]$r.subscriptionId).ToLowerInvariant(); Kind = $(if ($kinds.ContainsKey($t)) { $kinds[$t] } else { $t }); Name = [string]$r.name
            ResourceGroup = [string]$r.resourceGroup; Enabled = ([string]$r.enabled -in 'true', 'enabled'); ScopeSubscriptions = ($subs -join ';')
        }
    }
}

# --- Privileged role assignments (M8) --------------------------------------------------------------------------------

# Rows for the privileged roles in a response from roleAssignmentScheduleInstances ($Kind 'assignment') or
# roleEligibilityScheduleInstances ($Kind 'eligibility'). Assignment: Permanent (no end date), TimeBound (an end date),
# Activated (activated through PIM from an eligible assignment) or Eligible.
function ConvertTo-PrivilegedRoleRows($Instances, [string]$Kind, $Config, [string]$SubscriptionId) {
    foreach ($i in @($Instances | Where-Object { $_ })) {
        $p = $i.properties
        $roleGuid = (([string]$p.roleDefinitionId).TrimEnd('/') -split '/')[-1].ToLowerInvariant()
        if (-not $script:PrivilegedRoles.ContainsKey($roleGuid)) { continue }
        $pr = $p.expandedProperties.principal
        $type = if ($Kind -eq 'eligibility') { 'Eligible' } elseif ([string]$p.assignmentType -eq 'Activated') { 'Activated' } elseif ($p.endDateTime) { 'TimeBound' } else { 'Permanent' }
        $name = [string]$pr.displayName; $mail = [string]$pr.email
        $origin = if ($p.originRoleAssignmentId) { [string]$p.originRoleAssignmentId } elseif ($p.roleEligibilityScheduleId) { [string]$p.roleEligibilityScheduleId } else { [string]$i.id }
        [pscustomobject][ordered]@{
            SubscriptionId = $SubscriptionId.ToLowerInvariant(); Id = $origin.ToLowerInvariant(); Scope = ([string]$p.scope).ToLowerInvariant(); ScopeType = (Get-ScopeType ([string]$p.scope))
            Role = $script:PrivilegedRoles[$roleGuid]; PrincipalId = ([string]$p.principalId).ToLowerInvariant(); PrincipalName = $(if ($name) { $name } else { $mail })
            PrincipalType = $(if ($p.principalType) { [string]$p.principalType } else { [string]$pr.type }); Assignment = $type
            EndDateTime = (ConvertTo-FollowUpTime $p.endDateTime); MemberType = [string]$p.memberType
            BreakGlass = (Test-IdentityMatch $Config.BreakGlassAccounts @([string]$p.principalId, $name, $mail))
        }
    }
}

# The same rows from the ordinary roleAssignments list, when the PIM interfaces cannot be read: everything there counts as
# permanent (time-bound and eligible assignments are not visible), and there are no display names.
function ConvertFrom-RoleAssignmentList($Assignments, $Config, [string]$SubscriptionId) {
    foreach ($a in @($Assignments | Where-Object { $_ })) {
        $p = $a.properties
        $roleGuid = (([string]$p.roleDefinitionId).TrimEnd('/') -split '/')[-1].ToLowerInvariant()
        if (-not $script:PrivilegedRoles.ContainsKey($roleGuid)) { continue }
        [pscustomobject][ordered]@{
            SubscriptionId = $SubscriptionId.ToLowerInvariant(); Id = ([string]$a.id).ToLowerInvariant(); Scope = ([string]$p.scope).ToLowerInvariant(); ScopeType = (Get-ScopeType ([string]$p.scope))
            Role = $script:PrivilegedRoles[$roleGuid]; PrincipalId = ([string]$p.principalId).ToLowerInvariant(); PrincipalName = ''; PrincipalType = [string]$p.principalType
            Assignment = 'Permanent'; EndDateTime = ''; MemberType = ''; BreakGlass = (Test-IdentityMatch $Config.BreakGlassAccounts @([string]$p.principalId))
        }
    }
}

# --- PIM activations (M9) --------------------------------------------------------------------------------------------

# Self-activations of Azure roles since $Since, from roleAssignmentScheduleRequests (all roles, not only the privileged ones).
function ConvertTo-PimActivationRows($Requests, [datetime]$Since, [string]$SubscriptionId) {
    foreach ($q in @($Requests | Where-Object { $_ })) {
        $p = $q.properties
        if ([string]$p.requestType -ne 'SelfActivate') { continue }
        $created = ConvertTo-FollowUpTime $p.createdOn
        if (-not $created -or [datetime]::Parse($created, [System.Globalization.CultureInfo]::InvariantCulture).ToUniversalTime() -lt $Since.ToUniversalTime()) { continue }
        $roleGuid = (([string]$p.roleDefinitionId).TrimEnd('/') -split '/')[-1].ToLowerInvariant()
        $role = if ($p.expandedProperties.roleDefinition.displayName) { [string]$p.expandedProperties.roleDefinition.displayName } elseif ($script:PrivilegedRoles.ContainsKey($roleGuid)) { $script:PrivilegedRoles[$roleGuid] } else { $roleGuid }
        $pr = $p.expandedProperties.principal
        [pscustomobject][ordered]@{
            SubscriptionId = $SubscriptionId.ToLowerInvariant(); Id = ([string]$q.id).ToLowerInvariant(); Time = $created; Role = $role
            PrincipalId = ([string]$p.principalId).ToLowerInvariant(); PrincipalName = $(if ($pr.displayName) { [string]$pr.displayName } else { [string]$pr.email })
            Scope = ([string]$p.scope).ToLowerInvariant(); Justification = [string]$p.justification; Status = [string]$p.status; Duration = [string]$p.scheduleInfo.expiration.duration
        }
    }
}

# --- Changes from the activity log (M10) -----------------------------------------------------------------------------

# Successful write and delete operations from the activity log. Who made them: Pipeline (an identity in the configuration),
# Manual (a user) or Automated (another application, for example an Azure service or a policy).
function ConvertTo-ChangeRows($Events, $Config, [string]$SubscriptionId) {
    foreach ($e in @($Events | Where-Object { $_ })) {
        if ([string]$e.status.value -ne 'Succeeded') { continue }
        $op = [string]$e.operationName.value
        if ($op -notmatch '(?i)/(write|delete)$') { continue }
        $claims = $e.claims
        $claim = { param($n) if ($claims -and $claims.PSObject.Properties.Name -contains $n) { [string]$claims.$n } else { '' } }
        $appId = & $claim 'appid'
        $oid = & $claim 'http://schemas.microsoft.com/identity/claims/objectidentifier'
        $idtyp = & $claim 'idtyp'
        $caller = [string]$e.caller
        $isUser = ($caller -match '@') -or $idtyp -eq 'user'
        $class = if (Test-IdentityMatch $Config.PipelineIdentities @($caller, $appId, $oid)) { 'Pipeline' } elseif ($isUser) { 'Manual' } else { 'Automated' }
        [pscustomobject][ordered]@{
            SubscriptionId = $SubscriptionId.ToLowerInvariant(); Time = (ConvertTo-FollowUpTime $e.eventTimestamp); Caller = $caller; CallerType = $(if ($isUser) { 'User' } else { 'App' })
            Class = $class; Operation = $op; ResourceId = ([string]$e.resourceId).ToLowerInvariant(); ResourceGroup = [string]$e.resourceGroupName; CorrelationId = [string]$e.correlationId
        }
    }
}

# --- Backup (M11) ----------------------------------------------------------------------------------------------------

# Protected items (Recovery Services and Backup vaults) and the virtual machines that are not protected by either.
function ConvertTo-BackupItemRows($Items, $Vms) {
    $protected = @{}
    foreach ($i in @($Items | Where-Object { $_ })) {
        $src = ([string]$i.source).ToLowerInvariant()
        if ($src) { $protected[$src] = $true }
        [pscustomobject][ordered]@{
            SubscriptionId = ([string]$i.subscriptionId).ToLowerInvariant(); Kind = 'Protected'; Name = [string]$i.friendlyName; Workload = [string]$i.workloadType; Vault = [string]$i.vault
            LastBackupStatus = [string]$i.lastBackupStatus; LastBackupTime = (ConvertTo-FollowUpTime $i.lastBackupTime); ProtectionState = [string]$i.protectionState; ResourceId = $src
        }
    }
    foreach ($v in @($Vms | Where-Object { $_ })) {
        $id = ([string]$v.id).ToLowerInvariant()
        if ($protected.ContainsKey($id)) { continue }
        [pscustomobject][ordered]@{
            SubscriptionId = ([string]$v.subscriptionId).ToLowerInvariant(); Kind = 'UnprotectedVm'; Name = [string]$v.name; Workload = 'VM'; Vault = ''
            LastBackupStatus = ''; LastBackupTime = ''; ProtectionState = ''; ResourceId = $id
        }
    }
}

# Backup and restore jobs in the period, counted per subscription, operation and status.
function ConvertTo-BackupJobRows($Jobs) {
    $groups = @($Jobs | Where-Object { $_ }) | Group-Object { '{0}|{1}|{2}' -f ([string]$_.subscriptionId).ToLowerInvariant(), [string]$_.operation, [string]$_.status }
    foreach ($g in $groups) {
        $sub, $op, $st = $g.Name -split '\|', 3
        $last = @($g.Group | ForEach-Object { ConvertTo-FollowUpTime $_.startTime } | Where-Object { $_ } | Sort-Object -Descending | Select-Object -First 1)
        [pscustomobject][ordered]@{ SubscriptionId = $sub; Operation = $op; Status = $st; Count = $g.Count; Last = $(if ($last) { $last[0] } else { '' }) }
    }
}

# --- Policy compliance (M4) ------------------------------------------------------------------------------------------

# One row from Policy Insights' summarize response: compliant and non-compliant resources and the share that is compliant.
function ConvertTo-PolicyComplianceRow($Response, [string]$SubscriptionId) {
    $res = @($Response.value)[0].results
    if (-not $res) { return $null }
    $count = { param($state) [int](@($res.resourceDetails | Where-Object { [string]$_.complianceState -eq $state } | ForEach-Object { [int]$_.count }) | Measure-Object -Sum).Sum }
    $ok = & $count 'compliant'; $bad = & $count 'noncompliant'; $exempt = & $count 'exempt'
    $pct = if ($ok + $bad) { [math]::Round(100.0 * $ok / ($ok + $bad), 1) } else { $null }
    [pscustomobject][ordered]@{
        SubscriptionId = $SubscriptionId.ToLowerInvariant(); CompliantResources = $ok; NonCompliantResources = $bad; ExemptResources = $exempt
        NonCompliantPolicies = [int]$res.nonCompliantPolicies; CompliancePercent = $(if ($null -ne $pct) { $pct.ToString([System.Globalization.CultureInfo]::InvariantCulture) } else { '' })
    }
}

# --- Collection ------------------------------------------------------------------------------------------------------

# Reads every page of an ARM list (nextLink), at most $MaxPages. Returns @{ Items; Complete }.
function Get-ArmPages([string]$Url, [int]$MaxPages = 50) {
    $items = [System.Collections.Generic.List[object]]::new()
    $pages = 0; $seen = @{}
    while ($Url -and $pages -lt $MaxPages -and -not $seen.ContainsKey($Url)) {
        $seen[$Url] = $true; $pages++
        $r = Invoke-ArmRest 'GET' $Url
        foreach ($v in @($r.value)) { if ($v) { $items.Add($v) } }
        $Url = $r.nextLink
    }
    @{ Items = $items.ToArray(); Complete = -not $Url }
}

# Collects everything and saves it in $OutDir. $Subs: the subscriptions the account sees (id, name). Returns
# @{ Sources = state per source for run-summary.json; Summary = short text; Errors = list of texts }.
function Save-FollowUpData([string]$OutDir, $Subs, [string]$RootMg, $Config, [datetime]$Now = (Get-Date)) {
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    $files = 'followup.json', 'customer-subscriptions.csv', 'alerts.csv', 'privileged-roles.csv', 'pim-activations.csv', 'changes.csv', 'backup-items.csv', 'backup-jobs.csv', 'policy-compliance.csv'
    foreach ($old in $files) { Remove-Item -LiteralPath (Join-Path $OutDir $old) -Force -ErrorAction SilentlyContinue }
    $errors = [System.Collections.Generic.List[string]]::new()
    $sources = [ordered]@{}
    $counts = [ordered]@{}
    $subIds = @($Subs | ForEach-Object { ([string]$_.id).ToLowerInvariant() })
    $window = Get-FollowUpWindow $Now $Config.LookbackDays
    $fromText = $window.From.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
    $toText = $window.To.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
    $save = {
        param($name, $rows)
        $list = @($rows | Where-Object { $_ })
        if ($list.Count) { $list | Export-Csv -Path (Join-Path $OutDir $name) -Encoding utf8BOM; Write-Ok "$name`: $($list.Count) rows" }
        $list.Count
    }
    # State per source: failed for every subscription = Failed, for some = Partial.
    $state = {
        param($key, $failed, $total, $note)
        $st = if ($failed -eq 0) { 'OK' } elseif ($failed -ge $total) { 'Failed' } else { 'Partial' }
        $n = (@($(if ($failed) { "$failed of $total subscriptions failed." }), $note) | Where-Object { $_ }) -join ' '
        $sources[$key] = [ordered]@{ state = $st; note = $n }
    }

    # What was used: the configuration (without the source path) and the period, so the report and the package can say so.
    $meta = [ordered]@{
        generatedAt = $Now.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
        window = [ordered]@{ from = $fromText; to = $toText }
        config = [ordered]@{ present = [bool]$Config.Source; customerRule = (Test-CustomerRule $Config); customerManagementGroups = @($Config.CustomerManagementGroups)
                             customerTag = $(if ($Config.CustomerTagName) { [ordered]@{ name = $Config.CustomerTagName; value = $Config.CustomerTagValue } } else { $null })
                             customerSubscriptionIds = @($Config.CustomerSubscriptionIds); breakGlassAccounts = @($Config.BreakGlassAccounts).Count; pipelineIdentities = @($Config.PipelineIdentities).Count }
    }
    $writeMeta = { [System.IO.File]::WriteAllText((Join-Path $OutDir 'followup.json'), ($meta | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false))) }
    & $writeMeta

    # Customer subscriptions (Resource Graph: tags and the management groups above each subscription)
    try {
        $q = "resourcecontainers | where type =~ 'microsoft.resources/subscriptions' | project subscriptionId, name, tags, mgChain = properties.managementGroupAncestorsChain"
        $rows = @(Get-CustomerSubscriptionRows (Invoke-ResourceGraph $q $RootMg $subIds) $Config)
        $counts.subscriptions = & $save 'customer-subscriptions.csv' $rows
        $counts.customers = @($rows | Where-Object Customer).Count
        $note = if (-not (Test-CustomerRule $Config)) { 'No customer rule in the configuration: no subscription is marked as a customer subscription.' } elseif (-not $counts.customers) { 'The customer rule matched no subscription.' } else { '' }
        $sources.customerSubscriptions = [ordered]@{ state = $(if ((Test-CustomerRule $Config) -and -not $counts.customers) { 'Partial' } else { 'OK' }); note = $note }
    }
    catch { $errors.Add("Customer subscriptions: $($_.Exception.Message)"); $sources.customerSubscriptions = [ordered]@{ state = 'Failed'; note = $_.Exception.Message } }

    # Alert rules and action groups (Resource Graph)
    try {
        $q = "resources | where type in~ ('microsoft.insights/metricalerts','microsoft.insights/scheduledqueryrules','microsoft.insights/activitylogalerts','microsoft.insights/actiongroups','microsoft.alertsmanagement/smartdetectoralertrules') | project type, name, subscriptionId, resourceGroup, enabled = tostring(coalesce(properties.enabled, properties.state)), scopes = coalesce(properties.scopes, pack_array(properties.source.dataSourceId))"
        $counts.alerts = & $save 'alerts.csv' @(ConvertTo-AlertRows (Invoke-ResourceGraph $q $RootMg $subIds))
        $sources.alerts = [ordered]@{ state = 'OK'; note = '' }
    }
    catch { $errors.Add("Alert rules: $($_.Exception.Message)"); $sources.alerts = [ordered]@{ state = 'Failed'; note = $_.Exception.Message } }

    # Backup: protected items, virtual machines and jobs in the period (Resource Graph)
    try {
        $q = "recoveryservicesresources | where type =~ 'microsoft.recoveryservices/vaults/backupfabrics/protectioncontainers/protecteditems' | project subscriptionId, vault = tostring(split(id, '/')[8]), friendlyName = tostring(properties.friendlyName), workloadType = tostring(properties.workloadType), source = tolower(tostring(properties.sourceResourceId)), lastBackupStatus = tostring(properties.lastBackupStatus), lastBackupTime = tostring(properties.lastBackupTime), protectionState = tostring(properties.protectionState)"
        $items = @(Invoke-ResourceGraph $q $RootMg $subIds)
        $q = "resources | where type =~ 'microsoft.dataprotection/backupvaults/backupinstances' | project subscriptionId, vault = tostring(split(id, '/')[8]), friendlyName = tostring(properties.friendlyName), workloadType = tostring(properties.dataSourceInfo.datasourceType), source = tolower(tostring(properties.dataSourceInfo.resourceID)), lastBackupStatus = tostring(properties.protectionStatus.status), lastBackupTime = '', protectionState = tostring(properties.currentProtectionState)"
        try { $items += @(Invoke-ResourceGraph $q $RootMg $subIds) } catch { $errors.Add("Backup vaults (Data Protection): $($_.Exception.Message)") }
        $vms = @(Invoke-ResourceGraph "resources | where type =~ 'microsoft.compute/virtualmachines' | project id, name, subscriptionId" $RootMg $subIds)
        $counts.backupItems = & $save 'backup-items.csv' @(ConvertTo-BackupItemRows $items $vms)
        $q = "recoveryservicesresources | where type =~ 'microsoft.recoveryservices/vaults/backupjobs' | where todatetime(properties.startTime) >= datetime($fromText) | project subscriptionId, operation = tostring(properties.operation), status = tostring(properties.status), startTime = tostring(properties.startTime)"
        $jobNote = ''
        try { $counts.backupJobs = & $save 'backup-jobs.csv' @(ConvertTo-BackupJobRows (Invoke-ResourceGraph $q $RootMg $subIds)) } catch { $jobNote = "Backup jobs could not be read: $($_.Exception.Message)"; $errors.Add($jobNote) }
        $sources.backup = [ordered]@{ state = $(if ($jobNote) { 'Partial' } else { 'OK' }); note = $jobNote }
    }
    catch { $errors.Add("Backup: $($_.Exception.Message)"); $sources.backup = [ordered]@{ state = 'Failed'; note = $_.Exception.Message } }

    # Per subscription: role assignments, PIM activations, activity log and policy compliance (ARM)
    $roleRows = [System.Collections.Generic.List[object]]::new(); $pimRows = [System.Collections.Generic.List[object]]::new()
    $changeRows = [System.Collections.Generic.List[object]]::new(); $policyRows = [System.Collections.Generic.List[object]]::new()
    $fail = @{ roles = 0; pim = 0; changes = 0; policy = 0 }
    $rolesFallback = 0; $changesCapped = 0
    $noPim = $false     # the tenant has no PIM (see $NoPimPattern): no eligible assignments or activations exist, and that is not an error
    $seenRoles = @{}; $seenPim = @{}
    $n = 0
    foreach ($s in @($Subs)) {
        $sid = ([string]$s.id).ToLowerInvariant(); $n++
        Write-Action "Follow-up $n/$(@($Subs).Count): $($s.name)"
        $base = "https://management.azure.com/subscriptions/$sid/providers/Microsoft.Authorization"

        # Privileged roles. The lists also hold what is assigned above the subscription (management groups), which is the same
        # assignment in every subscription: each assignment is saved once per subscription it applies to.
        try {
            $rows = @()
            try {
                $rows += @(ConvertTo-PrivilegedRoleRows (Get-ArmPages "$base/roleAssignmentScheduleInstances?api-version=2020-10-01").Items 'assignment' $Config $sid)
                $rows += @(ConvertTo-PrivilegedRoleRows (Get-ArmPages "$base/roleEligibilityScheduleInstances?api-version=2020-10-01").Items 'eligibility' $Config $sid)
            }
            catch {
                # Without the PIM interfaces the ordinary list is used: everything counts as permanent. In a tenant that has not
                # onboarded to PIM that is simply true; otherwise (for example a permission) it is a limitation.
                if ($_.Exception.Message -match $script:NoPimPattern) { $noPim = $true } else { $rolesFallback++ }
                $rows = @(ConvertFrom-RoleAssignmentList (Get-ArmPages "$base/roleAssignments?api-version=2022-04-01").Items $Config $sid)
            }
            foreach ($r in $rows) { $k = "$sid|$($r.Id)|$($r.Assignment)"; if (-not $seenRoles.ContainsKey($k)) { $seenRoles[$k] = $true; $roleRows.Add($r) } }
        }
        catch { $fail.roles++; $errors.Add("Privileged roles ($($s.name)): $($_.Exception.Message)") }

        # PIM activations (self-activations in the period)
        try {
            $req = (Get-ArmPages "$base/roleAssignmentScheduleRequests?api-version=2020-10-01").Items
            foreach ($r in @(ConvertTo-PimActivationRows $req $window.From $sid)) { if (-not $seenPim.ContainsKey($r.Id)) { $seenPim[$r.Id] = $true; $pimRows.Add($r) } }
        }
        catch {
            if ($_.Exception.Message -match $script:NoPimPattern) { $noPim = $true }
            else { $fail.pim++; $errors.Add("PIM activations ($($s.name)): $($_.Exception.Message)") }
        }

        # Activity log: at most 100 pages per subscription; more than that is marked as incomplete.
        try {
            $sel = 'eventTimestamp,operationName,status,caller,claims,resourceId,resourceGroupName,correlationId'
            $url = "https://management.azure.com/subscriptions/$sid/providers/Microsoft.Insights/eventtypes/management/values?api-version=2015-04-01&`$filter=eventTimestamp ge '$fromText' and eventTimestamp le '$toText'&`$select=$sel"
            $log = Get-ArmPages $url 100
            if (-not $log.Complete) { $changesCapped++ }
            foreach ($r in @(ConvertTo-ChangeRows $log.Items $Config $sid)) { $changeRows.Add($r) }
        }
        catch { $fail.changes++; $errors.Add("Activity log ($($s.name)): $($_.Exception.Message)") }

        # Policy compliance (Policy Insights summary for the subscription)
        try {
            $r = Invoke-ArmRest 'POST' "https://management.azure.com/subscriptions/$sid/providers/Microsoft.PolicyInsights/policyStates/latest/summarize?api-version=2019-10-01"
            $row = ConvertTo-PolicyComplianceRow $r $sid
            if ($row) { $policyRows.Add($row) }
        }
        catch { $fail.policy++; $errors.Add("Policy compliance ($($s.name)): $($_.Exception.Message)") }
    }
    $total = [math]::Max(1, @($Subs).Count)
    $counts.privilegedRoles = & $save 'privileged-roles.csv' $roleRows
    $counts.pimActivations = & $save 'pim-activations.csv' $pimRows
    $counts.changes = & $save 'changes.csv' $changeRows
    $counts.policy = & $save 'policy-compliance.csv' $policyRows
    $pimNote = if ($noPim) { 'The tenant does not use PIM (not onboarded, or no Entra ID P2 licence): every assignment is permanent and there are no activations.' } else { '' }
    & $state 'privilegedRoles' $fail.roles $total $(if ($rolesFallback) { "The PIM interfaces could not be read for $rolesFallback subscription(s): time-bound and eligible assignments are not visible there, and every assignment counts as permanent." } else { $pimNote })
    if ($rolesFallback -and $sources.privilegedRoles.state -eq 'OK') { $sources.privilegedRoles.state = 'Partial' }
    & $state 'pimActivations' $fail.pim $total $pimNote
    & $state 'changes' $fail.changes $total $(if ($changesCapped) { "The activity log was cut at 100 pages for $changesCapped subscription(s)." } else { '' })
    if ($changesCapped -and $sources.changes.state -eq 'OK') { $sources.changes.state = 'Partial' }
    & $state 'policyCompliance' $fail.policy $total ''

    # The state per source goes into followup.json too: a source without rows writes no file, and the report must be able to
    # tell "nothing found" from "not measured".
    $meta.sources = $sources
    $meta.pimOnboarded = -not $noPim
    & $writeMeta

    $summary = '{0} subscriptions ({1} customer), {2} alert rules and action groups, {3} privileged assignments, {4} PIM activations, {5} changes' -f `
        [int]$counts.subscriptions, [int]$counts.customers, [int]$counts.alerts, [int]$counts.privilegedRoles, [int]$counts.pimActivations, [int]$counts.changes
    @{ Sources = $sources; Summary = $summary; Errors = $errors }
}
