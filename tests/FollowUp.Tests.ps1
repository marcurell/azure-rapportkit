#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
  Tests for lib\FollowUp.ps1: the configuration file, the functions that turn API responses into rows, and the whole
  collection with Azure replaced by stubs. No sign-ins.

  Run:  Invoke-Pester .\tests
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\lib\FollowUp.ps1')
    function Write-Ok($m) { }
    function Write-Action($m) { }
    $script:Owner = '/providers/Microsoft.Authorization/roleDefinitions/8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
    $script:Reader = '/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7'
    $script:Sub1 = '11111111-1111-1111-1111-111111111111'
    $script:Sub2 = '22222222-2222-2222-2222-222222222222'
    function New-Config([hashtable]$Values) {
        $c = Read-RapportkitConfig ''
        foreach ($k in $Values.Keys) { $c[$k] = $Values[$k] }
        $c
    }
    function ConvertTo-Obj($Json) { $Json | ConvertFrom-Json }
}

Describe 'Read-RapportkitConfig' {
    It 'reads the example file in the repository without problems' {
        $c = Read-RapportkitConfig (Join-Path $PSScriptRoot '..\rapportkit.config.example.json')
        $c.Problems.Count | Should -Be 0
        $c.CustomerManagementGroups | Should -Be @('mg-customers')
        $c.CustomerTagName | Should -Be 'customer'
        $c.CustomerTagValue | Should -Be '*'
        $c.BreakGlassAccounts | Should -Be @('breakglass1@contoso.onmicrosoft.com')
        $c.LookbackDays | Should -BeNullOrEmpty
        Test-CustomerRule $c | Should -BeTrue
    }
    It 'gives the empty configuration without a file' {
        $c = Read-RapportkitConfig ''
        $c.Source | Should -Be ''
        Test-CustomerRule $c | Should -BeFalse
    }
    It 'lists unknown keys and wrong values as problems' {
        $f = Join-Path $TestDrive 'c.json'
        '{ "customerSubscription": {}, "lookbackDays": 120, "breakGlassAccounts": [1], "customerSubscriptions": { "subscriptionIds": ["ABC"] } }' | Set-Content $f -Encoding utf8
        $c = Read-RapportkitConfig $f
        ($c.Problems -join ' ') | Should -Match 'customerSubscription\.'
        ($c.Problems -join ' ') | Should -Match 'lookbackDays'
        ($c.Problems -join ' ') | Should -Match 'breakGlassAccounts'
        $c.CustomerSubscriptionIds | Should -Be @('abc')
    }
    It 'throws on a file that is not JSON' {
        $f = Join-Path $TestDrive 'bad.json'
        '{ not json' | Set-Content $f -Encoding utf8
        { Read-RapportkitConfig $f } | Should -Throw '*not valid JSON*'
    }
}

Describe 'Get-FollowUpWindow' {
    It 'starts on the first day of the previous month' {
        $w = Get-FollowUpWindow ([datetime]::new(2027, 1, 8, 10, 0, 0, [DateTimeKind]::Utc)) $null
        $w.From | Should -Be ([datetime]::new(2026, 12, 1, 0, 0, 0, [DateTimeKind]::Utc))
        $w.To | Should -Be ([datetime]::new(2027, 1, 8, 10, 0, 0, [DateTimeKind]::Utc))
    }
    It 'uses lookbackDays when it is given' {
        $now = [datetime]::new(2027, 1, 8, 10, 0, 0, [DateTimeKind]::Utc)
        (Get-FollowUpWindow $now 10).From | Should -Be $now.AddDays(-10)
    }
}

Describe 'Get-CustomerSubscriptionRows' {
    BeforeAll {
        $script:Containers = @(
            [pscustomobject]@{ subscriptionId = 'AAAA'; name = 'cust-a-prod'; tags = [pscustomobject]@{ Customer = 'Acme' }; mgChain = @() },
            [pscustomobject]@{ subscriptionId = 'bbbb'; name = 'cust-b'; tags = $null; mgChain = @([pscustomobject]@{ name = 'mg-cust'; displayName = 'Customers' }, [pscustomobject]@{ name = 'root'; displayName = 'Tenant Root Group' }) },
            [pscustomobject]@{ subscriptionId = 'cccc'; name = 'platform-mgmt'; tags = [pscustomobject]@{ env = 'prod' }; mgChain = @([pscustomobject]@{ name = 'mg-plat'; displayName = 'Platform' }) },
            [pscustomobject]@{ subscriptionId = 'dddd'; name = 'explicit'; tags = $null; mgChain = @() })
    }
    It 'recognises a tag (any value, name case ignored), a management group by display name and a subscription ID' {
        $cfg = New-Config @{ CustomerTagName = 'customer'; CustomerTagValue = '*'; CustomerManagementGroups = @('Customers'); CustomerSubscriptionIds = @('dddd') }
        $r = @(Get-CustomerSubscriptionRows $script:Containers $cfg)
        ($r | Where-Object SubscriptionId -eq 'aaaa').MatchedBy | Should -Be 'tag'
        ($r | Where-Object SubscriptionId -eq 'aaaa').Label | Should -Be 'Acme'
        ($r | Where-Object SubscriptionId -eq 'bbbb').MatchedBy | Should -Be 'managementGroup'
        ($r | Where-Object SubscriptionId -eq 'bbbb').Label | Should -Be 'Customers'
        ($r | Where-Object SubscriptionId -eq 'cccc').Customer | Should -BeFalse
        ($r | Where-Object SubscriptionId -eq 'dddd').MatchedBy | Should -Be 'subscriptionId'
    }
    It 'needs the tag value to match when one is given' {
        $cfg = New-Config @{ CustomerTagName = 'customer'; CustomerTagValue = 'Other' }
        @(Get-CustomerSubscriptionRows $script:Containers $cfg | Where-Object Customer).Count | Should -Be 0
    }
    It 'marks nothing without a rule' {
        @(Get-CustomerSubscriptionRows $script:Containers (New-Config @{}) | Where-Object Customer).Count | Should -Be 0
    }
}

Describe 'ConvertTo-AlertRows' {
    It 'normalises the kind and the enabled state and finds the monitored subscriptions' {
        $rows = @(ConvertTo-AlertRows @(
                [pscustomobject]@{ type = 'microsoft.insights/metricalerts'; name = 'cpu'; subscriptionId = $script:Sub1; resourceGroup = 'rg'; enabled = 'true'; scopes = @("/subscriptions/$($script:Sub2.ToUpper())/resourceGroups/x/providers/y/z") },
                [pscustomobject]@{ type = 'Microsoft.AlertsManagement/smartDetectorAlertRules'; name = 'sd'; subscriptionId = $script:Sub1; resourceGroup = 'rg'; enabled = 'Enabled'; scopes = $null },
                [pscustomobject]@{ type = 'microsoft.insights/activitylogalerts'; name = 'off'; subscriptionId = $script:Sub1; resourceGroup = 'rg'; enabled = 'false'; scopes = @("/subscriptions/$($script:Sub1)") }))
        $rows[0].Kind | Should -Be 'MetricAlert'
        $rows[0].Enabled | Should -BeTrue
        $rows[0].ScopeSubscriptions | Should -Be $script:Sub2
        $rows[1].Kind | Should -Be 'SmartDetector'
        $rows[1].Enabled | Should -BeTrue
        $rows[2].Enabled | Should -BeFalse
    }
}

Describe 'ConvertTo-PrivilegedRoleRows' {
    BeforeAll {
        $script:Cfg = New-Config @{ BreakGlassAccounts = @('bg@contoso.com') }
        $script:Inst = @(
            (ConvertTo-Obj "{ 'id': 'i1', 'properties': { 'roleDefinitionId': '/subscriptions/$($script:Sub1)$($script:Owner)', 'principalId': 'P1', 'principalType': 'User', 'scope': '/subscriptions/$($script:Sub1)', 'assignmentType': 'Assigned', 'memberType': 'Direct', 'originRoleAssignmentId': '/x/ra1', 'expandedProperties': { 'principal': { 'displayName': 'Anna', 'email': 'anna@contoso.com', 'type': 'User' } } } }"),
            (ConvertTo-Obj "{ 'id': 'i2', 'properties': { 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P2', 'scope': '/subscriptions/$($script:Sub1)/resourceGroups/rg', 'assignmentType': 'Assigned', 'endDateTime': '2027-03-01T00:00:00Z', 'originRoleAssignmentId': '/x/ra2', 'expandedProperties': { 'principal': { 'displayName': 'Bo', 'type': 'User' } } } }"),
            (ConvertTo-Obj "{ 'id': 'i3', 'properties': { 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P3', 'scope': '/providers/Microsoft.Management/managementGroups/mg', 'assignmentType': 'Activated', 'endDateTime': '2026-12-10T10:00:00Z', 'originRoleAssignmentId': '/x/ra3', 'expandedProperties': { 'principal': { 'displayName': 'Cia' } } } }"),
            (ConvertTo-Obj "{ 'id': 'i4', 'properties': { 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P4', 'scope': '/', 'assignmentType': 'Assigned', 'originRoleAssignmentId': '/x/ra4', 'expandedProperties': { 'principal': { 'displayName': 'Break glass', 'email': 'BG@contoso.com' } } } }"),
            (ConvertTo-Obj "{ 'id': 'i5', 'properties': { 'roleDefinitionId': '$($script:Reader)', 'principalId': 'P5', 'scope': '/subscriptions/$($script:Sub1)', 'assignmentType': 'Assigned' } }"))
    }
    It 'classifies permanent, time-bound and activated assignments and skips roles that are not privileged' {
        $r = @(ConvertTo-PrivilegedRoleRows $script:Inst 'assignment' $script:Cfg $script:Sub1)
        $r.Count | Should -Be 4
        ($r | Where-Object PrincipalId -eq 'p1').Assignment | Should -Be 'Permanent'
        ($r | Where-Object PrincipalId -eq 'p1').Role | Should -Be 'Owner'
        ($r | Where-Object PrincipalId -eq 'p1').PrincipalName | Should -Be 'Anna'
        ($r | Where-Object PrincipalId -eq 'p2').Assignment | Should -Be 'TimeBound'
        ($r | Where-Object PrincipalId -eq 'p2').ScopeType | Should -Be 'resourceGroup'
        ($r | Where-Object PrincipalId -eq 'p3').Assignment | Should -Be 'Activated'
        ($r | Where-Object PrincipalId -eq 'p3').ScopeType | Should -Be 'managementGroup'
        ($r | Where-Object PrincipalId -eq 'p4').BreakGlass | Should -BeTrue
        ($r | Where-Object PrincipalId -eq 'p4').ScopeType | Should -Be 'root'
        ($r | Where-Object PrincipalId -eq 'p1').BreakGlass | Should -BeFalse
    }
    It 'marks eligibility instances as Eligible' {
        (@(ConvertTo-PrivilegedRoleRows @($script:Inst[0]) 'eligibility' $script:Cfg $script:Sub1))[0].Assignment | Should -Be 'Eligible'
    }
    It 'falls back on the ordinary list, where everything is permanent' {
        $a = ConvertTo-Obj "{ 'id': '/x/ra9', 'properties': { 'roleDefinitionId': '/subscriptions/x/providers/Microsoft.Authorization/roleDefinitions/18d7d88d-d35e-4fb5-a5c3-7773c20a72d9', 'principalId': 'P9', 'principalType': 'ServicePrincipal', 'scope': '/subscriptions/$($script:Sub1)' } }"
        $r = @(ConvertFrom-RoleAssignmentList @($a) $script:Cfg $script:Sub1)
        $r[0].Role | Should -Be 'User Access Administrator'
        $r[0].Assignment | Should -Be 'Permanent'
    }
}

Describe 'ConvertTo-PimActivationRows' {
    It 'keeps self-activations in the period only' {
        $req = @(
            (ConvertTo-Obj "{ 'id': 'q1', 'properties': { 'requestType': 'SelfActivate', 'createdOn': '2026-12-05T08:00:00Z', 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P1', 'scope': '/subscriptions/$($script:Sub1)', 'justification': 'INC-42', 'status': 'Provisioned', 'scheduleInfo': { 'expiration': { 'duration': 'PT2H' } }, 'expandedProperties': { 'principal': { 'displayName': 'Anna' }, 'roleDefinition': { 'displayName': 'Owner' } } } }"),
            (ConvertTo-Obj "{ 'id': 'q2', 'properties': { 'requestType': 'SelfActivate', 'createdOn': '2026-10-05T08:00:00Z', 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P1' } }"),
            (ConvertTo-Obj "{ 'id': 'q3', 'properties': { 'requestType': 'AdminAssign', 'createdOn': '2026-12-06T08:00:00Z', 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P2' } }"))
        $r = @(ConvertTo-PimActivationRows $req ([datetime]::new(2026, 11, 1, 0, 0, 0, [DateTimeKind]::Utc)) $script:Sub1)
        $r.Count | Should -Be 1
        $r[0].Time | Should -Be '2026-12-05T08:00:00Z'
        $r[0].Role | Should -Be 'Owner'
        $r[0].Justification | Should -Be 'INC-42'
        $r[0].Duration | Should -Be 'PT2H'
    }
}

Describe 'ConvertTo-ChangeRows' {
    It 'keeps successful writes and deletes, and tells manual, pipeline and automated apart' {
        $cfg = New-Config @{ PipelineIdentities = @('app-pipe') }
        $ev = @(
            (ConvertTo-Obj "{ 'eventTimestamp': '2026-12-02T10:00:00Z', 'operationName': { 'value': 'Microsoft.Compute/virtualMachines/write' }, 'status': { 'value': 'Succeeded' }, 'caller': 'anna@contoso.com', 'resourceId': '/subscriptions/x/RG/vm1', 'claims': { 'idtyp': 'user' } }"),
            (ConvertTo-Obj "{ 'eventTimestamp': '2026-12-02T10:00:00Z', 'operationName': { 'value': 'Microsoft.Compute/virtualMachines/write' }, 'status': { 'value': 'Started' }, 'caller': 'anna@contoso.com' }"),
            (ConvertTo-Obj "{ 'eventTimestamp': '2026-12-02T10:00:00Z', 'operationName': { 'value': 'Microsoft.Storage/storageAccounts/listKeys/action' }, 'status': { 'value': 'Succeeded' }, 'caller': 'anna@contoso.com' }"),
            (ConvertTo-Obj "{ 'eventTimestamp': '2026-12-03T10:00:00Z', 'operationName': { 'value': 'Microsoft.Network/virtualNetworks/delete' }, 'status': { 'value': 'Succeeded' }, 'caller': '9a8b7c6d-0000-0000-0000-000000000000', 'claims': { 'appid': 'app-pipe', 'idtyp': 'app' } }"),
            (ConvertTo-Obj "{ 'eventTimestamp': '2026-12-04T10:00:00Z', 'operationName': { 'value': 'Microsoft.Resources/tags/write' }, 'status': { 'value': 'Succeeded' }, 'caller': '1a2b3c4d-0000-0000-0000-000000000000', 'claims': { 'appid': 'policy', 'idtyp': 'app' } }"))
        $r = @(ConvertTo-ChangeRows $ev $cfg $script:Sub1)
        $r.Count | Should -Be 3
        $r[0].Class | Should -Be 'Manual'
        $r[0].CallerType | Should -Be 'User'
        $r[0].ResourceId | Should -Be '/subscriptions/x/rg/vm1'
        $r[1].Class | Should -Be 'Pipeline'
        $r[2].Class | Should -Be 'Automated'
    }
}

Describe 'Backup rows' {
    It 'finds virtual machines without backup (IDs compared without case)' {
        $items = @([pscustomobject]@{ subscriptionId = $script:Sub1; vault = 'rsv'; friendlyName = 'vm1'; workloadType = 'VM'; source = '/subscriptions/x/resourcegroups/rg/providers/microsoft.compute/virtualmachines/vm1'; lastBackupStatus = 'Failed'; lastBackupTime = '2026-12-01T01:00:00Z'; protectionState = 'Protected' })
        $vms = @([pscustomobject]@{ id = '/subscriptions/x/resourceGroups/RG/providers/Microsoft.Compute/virtualMachines/VM1'; name = 'VM1'; subscriptionId = $script:Sub1 },
                 [pscustomobject]@{ id = '/subscriptions/x/resourceGroups/RG/providers/Microsoft.Compute/virtualMachines/vm2'; name = 'vm2'; subscriptionId = $script:Sub1 })
        $r = @(ConvertTo-BackupItemRows $items $vms)
        $r.Count | Should -Be 2
        ($r | Where-Object Kind -eq 'UnprotectedVm').Name | Should -Be 'vm2'
        ($r | Where-Object Kind -eq 'Protected').LastBackupStatus | Should -Be 'Failed'
    }
    It 'counts jobs per subscription, operation and status' {
        $jobs = @([pscustomobject]@{ subscriptionId = $script:Sub1; operation = 'Backup'; status = 'Completed'; startTime = '2026-12-01T01:00:00Z' },
                  [pscustomobject]@{ subscriptionId = $script:Sub1; operation = 'Backup'; status = 'Completed'; startTime = '2026-12-02T01:00:00Z' },
                  [pscustomobject]@{ subscriptionId = $script:Sub1; operation = 'Restore'; status = 'Completed'; startTime = '2026-12-03T01:00:00Z' })
        $r = @(ConvertTo-BackupJobRows $jobs)
        ($r | Where-Object Operation -eq 'Backup').Count | Should -Be 2
        ($r | Where-Object Operation -eq 'Backup').Last | Should -Be '2026-12-02T01:00:00Z'
        ($r | Where-Object Operation -eq 'Restore').Count | Should -Be 1
    }
}

Describe 'ConvertTo-PolicyComplianceRow' {
    It 'computes the share of compliant resources' {
        $resp = ConvertTo-Obj "{ 'value': [ { 'results': { 'nonCompliantPolicies': 3, 'resourceDetails': [ { 'complianceState': 'compliant', 'count': 75 }, { 'complianceState': 'noncompliant', 'count': 25 }, { 'complianceState': 'exempt', 'count': 2 } ] } } ] }"
        $r = ConvertTo-PolicyComplianceRow $resp $script:Sub1
        $r.CompliancePercent | Should -Be '75'
        $r.NonCompliantResources | Should -Be 25
        $r.ExemptResources | Should -Be 2
        $r.NonCompliantPolicies | Should -Be 3
    }
    It 'leaves the share empty when nothing is evaluated' {
        (ConvertTo-PolicyComplianceRow (ConvertTo-Obj "{ 'value': [ { 'results': { 'resourceDetails': [] } } ] }") $script:Sub1).CompliancePercent | Should -Be ''
    }
}

Describe 'Save-FollowUpData (Azure replaced by stubs)' -Skip:($PSVersionTable.PSEdition -ne 'Core') {   # the collection runs in PowerShell 7 only
    BeforeAll {
        $script:Out = Join-Path $TestDrive 'followup'
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:FailPim = $false
        function Invoke-ResourceGraph([string]$Query, [string]$RootMg, [string[]]$SubscriptionIds) {
            if ($Query -like 'resourcecontainers*') { return @([pscustomobject]@{ subscriptionId = $script:Sub1; name = 'cust-prod'; tags = [pscustomobject]@{ customer = 'Acme' }; mgChain = @() }, [pscustomobject]@{ subscriptionId = $script:Sub2; name = 'platform'; tags = $null; mgChain = @() }) }
            if ($Query -like "*microsoft.insights/metricalerts*") { return @([pscustomobject]@{ type = 'microsoft.insights/metricalerts'; name = 'cpu'; subscriptionId = $script:Sub1; resourceGroup = 'rg'; enabled = 'true'; scopes = @("/subscriptions/$($script:Sub1)") }) }
            if ($Query -like '*backupjobs*') { throw 'not allowed' }
            @()
        }
        $script:NoPim = $false
        function Invoke-ArmRest([string]$Method, [string]$Url, $Body) {
            $script:Calls.Add("$Method $Url")
            # What a tenant without Entra ID P2 answers (seen in a real run on 2026-12-16)
            if ($script:NoPim -and $Url -match 'ScheduleInstances') { throw 'ERROR: Bad Request({"error":{"code":"AadPremiumLicenseRequired","message":"The tenant needs to have ... Microsoft Entra ID P2 ... license."}})' }
            if ($script:NoPim -and $Url -match 'roleAssignmentScheduleRequests') { throw 'ERROR: Bad Request({"error":{"code":"TenantNotOnboarded","message":"The tenant has not onboarded to PIM."}})' }
            if ($Url -like '*roleAssignmentScheduleInstances*') {
                if ($script:FailPim -and $Url -like "*$($script:Sub2)*") { throw 'PIM not available' }
                return (ConvertTo-Obj "{ 'value': [ { 'id': 'i1', 'properties': { 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P1', 'scope': '/providers/Microsoft.Management/managementGroups/mg', 'assignmentType': 'Assigned', 'originRoleAssignmentId': '/x/ra1', 'expandedProperties': { 'principal': { 'displayName': 'Anna' } } } } ] }")
            }
            if ($Url -like '*roleAssignments?*') { return (ConvertTo-Obj "{ 'value': [ { 'id': '/x/ra1', 'properties': { 'roleDefinitionId': '$($script:Owner)', 'principalId': 'P1', 'scope': '/providers/Microsoft.Management/managementGroups/mg' } } ] }") }
            if ($Url -like '*eventtypes/management/values*') {
                if ($Url -like '*skiptoken*') { return (ConvertTo-Obj "{ 'value': [ { 'eventTimestamp': '2026-12-03T10:00:00Z', 'operationName': { 'value': 'Microsoft.Web/sites/delete' }, 'status': { 'value': 'Succeeded' }, 'caller': 'bo@contoso.com' } ] }") }
                return (ConvertTo-Obj "{ 'value': [ { 'eventTimestamp': '2026-12-02T10:00:00Z', 'operationName': { 'value': 'Microsoft.Web/sites/write' }, 'status': { 'value': 'Succeeded' }, 'caller': 'anna@contoso.com' } ], 'nextLink': 'https://management.azure.com/subscriptions/x/providers/Microsoft.Insights/eventtypes/management/values?`$skiptoken=1' }")
            }
            if ($Url -like '*summarize*') { return (ConvertTo-Obj "{ 'value': [ { 'results': { 'nonCompliantPolicies': 1, 'resourceDetails': [ { 'complianceState': 'compliant', 'count': 9 }, { 'complianceState': 'noncompliant', 'count': 1 } ] } } ] }") }
            [pscustomobject]@{ value = @() }
        }
        $script:Subs = @([pscustomobject]@{ id = $script:Sub1; name = 'cust-prod' }, [pscustomobject]@{ id = $script:Sub2; name = 'platform' })
        $script:Res = Save-FollowUpData $script:Out $script:Subs 'root' (New-Config @{ CustomerTagName = 'customer'; CustomerTagValue = '*' }) ([datetime]::new(2027, 1, 8, 10, 0, 0, [DateTimeKind]::Utc))
    }
    It 'writes the files and the state per source' {
        foreach ($f in 'followup.json', 'customer-subscriptions.csv', 'alerts.csv', 'privileged-roles.csv', 'changes.csv', 'policy-compliance.csv') { Test-Path (Join-Path $script:Out $f) | Should -BeTrue -Because $f }
        Test-Path (Join-Path $script:Out 'pim-activations.csv') | Should -BeFalse      # no rows, no file
        $script:Res.Sources.alerts.state | Should -Be 'OK'
        $script:Res.Sources.pimActivations.state | Should -Be 'OK'
        $script:Res.Sources.backup.state | Should -Be 'Partial'                       # the jobs could not be read
        $meta = Get-Content (Join-Path $script:Out 'followup.json') -Raw | ConvertFrom-Json
        $meta.sources.backup.state | Should -Be 'Partial'
        $meta.config.customerRule | Should -BeTrue
        $meta.window.from | Should -Not -BeNullOrEmpty
    }
    It 'marks the customer subscription, follows nextLink in the activity log and saves a role inherited from a management group once per subscription' {
        $subs = @(Import-Csv (Join-Path $script:Out 'customer-subscriptions.csv'))
        ($subs | Where-Object SubscriptionId -eq $script:Sub1).Customer | Should -Be 'True'
        ($subs | Where-Object SubscriptionId -eq $script:Sub1).Label | Should -Be 'Acme'
        @(Import-Csv (Join-Path $script:Out 'changes.csv')).Count | Should -Be 4
        @(Import-Csv (Join-Path $script:Out 'privileged-roles.csv')).Count | Should -Be 2
        (@(Import-Csv (Join-Path $script:Out 'policy-compliance.csv')))[0].CompliancePercent | Should -Be '90'
    }
    It 'asks the activity log for the period from the first day of the previous month' {
        @($script:Calls | Where-Object { $_ -like "*eventTimestamp ge '2026-12-01T00:00:00Z'*" }).Count | Should -BeGreaterThan 0
    }
    It 'treats a tenant without PIM as having no activations and only permanent assignments, which is not an error' {
        $script:NoPim = $true
        $r = Save-FollowUpData (Join-Path $TestDrive 'fu3') $script:Subs 'root' (New-Config @{}) ([datetime]::new(2027, 1, 8, 10, 0, 0, [DateTimeKind]::Utc))
        $script:NoPim = $false
        $r.Sources.privilegedRoles.state | Should -Be 'OK'
        $r.Sources.pimActivations.state | Should -Be 'OK'
        $r.Sources.pimActivations.note | Should -Match 'does not use PIM'
        @($r.Errors | Where-Object { $_ -match 'PIM' }).Count | Should -Be 0
        @(Import-Csv (Join-Path $TestDrive 'fu3\privileged-roles.csv')).Count | Should -Be 2
        (Get-Content (Join-Path $TestDrive 'fu3\followup.json') -Raw | ConvertFrom-Json).pimOnboarded | Should -BeFalse
    }
    It 'falls back on the ordinary role list when the PIM interfaces cannot be read, and says so' {
        $script:FailPim = $true
        $r = Save-FollowUpData (Join-Path $TestDrive 'fu2') $script:Subs 'root' (New-Config @{}) ([datetime]::new(2027, 1, 8, 10, 0, 0, [DateTimeKind]::Utc))
        $script:FailPim = $false
        $r.Sources.privilegedRoles.state | Should -Be 'Partial'
        $r.Sources.privilegedRoles.note | Should -Match 'PIM'
        $r.Sources.customerSubscriptions.note | Should -Match 'No customer rule'
    }
}
