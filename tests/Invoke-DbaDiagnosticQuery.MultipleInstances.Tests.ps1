#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Invoke-DbaDiagnosticQuery",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

# These tests need two instances of different versions. They are in a file of their own, because a test file that
# names the instances of two scenarios runs in no CI lane.
Describe $CommandName -Tag IntegrationTests {
    Context "Several instances of different versions" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $server1 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
            $server2 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # -WhatIf returns the queries that would run, without running them
            $splatQueryList = @{
                InstanceOnly = $true
                WhatIf       = $true
            }
            $alone1 = @(Invoke-DbaDiagnosticQuery -SqlInstance $server1 @splatQueryList).Name
            $alone2 = @(Invoke-DbaDiagnosticQuery -SqlInstance $server2 @splatQueryList).Name

            # Some versions, like 2022 and 2025, have the same queries on instance level. They cannot show a mix-up.
            $sameQueries = -not (Compare-Object -ReferenceObject $alone1 -DifferenceObject $alone2)
        }

        # Only the instance that comes second can miss queries, and which one has more depends on the versions
        It "selects the queries of every instance with -SqlInstance, in both orders" {
            if ($sameQueries) {
                Set-ItResult -Skipped -Because "both instances have the same queries"
            }
            $forward = @(Invoke-DbaDiagnosticQuery -SqlInstance $server1, $server2 @splatQueryList)
            $WarnVar | Should -BeNullOrEmpty
            $backward = @(Invoke-DbaDiagnosticQuery -SqlInstance $server2, $server1 @splatQueryList)
            $WarnVar | Should -BeNullOrEmpty

            foreach ($results in $forward, $backward) {
                ($results | Where-Object SqlInstance -eq $server1.DomainInstanceName).Name | Should -Be $alone1
                ($results | Where-Object SqlInstance -eq $server2.DomainInstanceName).Name | Should -Be $alone2
            }
        }

        It "selects the queries of every instance with -ExcludeQuery, in both orders" {
            if ($sameQueries) {
                Set-ItResult -Skipped -Because "both instances have the same queries"
            }
            $forward = @(Invoke-DbaDiagnosticQuery -SqlInstance $server1, $server2 -ExcludeQuery "Version Info" @splatQueryList)
            $backward = @(Invoke-DbaDiagnosticQuery -SqlInstance $server2, $server1 -ExcludeQuery "Version Info" @splatQueryList)

            foreach ($results in $forward, $backward) {
                ($results | Where-Object SqlInstance -eq $server1.DomainInstanceName).Name | Should -Be ($alone1 | Where-Object { $PSItem -ne "Version Info" })
                ($results | Where-Object SqlInstance -eq $server2.DomainInstanceName).Name | Should -Be ($alone2 | Where-Object { $PSItem -ne "Version Info" })
            }
        }

        It "runs only the queries of -QueryName on every instance" {
            $results = @(Invoke-DbaDiagnosticQuery -SqlInstance $server1, $server2 -QueryName "Version Info")
            $WarnVar | Should -BeNullOrEmpty
            $results | Should -HaveCount 2
            $results.Name | Select-Object -Unique | Should -Be "Version Info"
            $results.SqlInstance | Should -Be $server1.DomainInstanceName, $server2.DomainInstanceName
        }

        It "runs no query when -ExcludeQuery names all queries of -QueryName" {
            $results = @(Invoke-DbaDiagnosticQuery -SqlInstance $server1 -QueryName "Version Info" -ExcludeQuery "Version Info" @splatQueryList)
            $WarnVar | Should -BeNullOrEmpty
            $results | Should -HaveCount 0
        }

        # The mocked grid is called for every query that is piped to it, so one of the queries is counted
        It "runs no query on any piped instance when the selection of -UseSelectionHelper is cancelled" {
            Mock Out-GridView -ModuleName dbatools -MockWith { }
            $results = @($server1, $server2 | Invoke-DbaDiagnosticQuery -UseSelectionHelper @splatQueryList)
            $WarnVar | Should -BeNullOrEmpty
            $results | Should -HaveCount 0
            Should -Invoke Out-GridView -ModuleName dbatools -Times 1 -Exactly -ParameterFilter { $InputObject.QueryName -eq "Version Info" }
        }

        It "asks once with -UseSelectionHelper and runs the selected queries on every piped instance" {
            Mock Out-GridView -ModuleName dbatools -MockWith { $InputObject | Where-Object QueryName -eq "Version Info" }
            $results = @($server1, $server2 | Invoke-DbaDiagnosticQuery -UseSelectionHelper @splatQueryList)
            $WarnVar | Should -BeNullOrEmpty
            $results.Name | Should -Be "Version Info", "Version Info"
            $results.SqlInstance | Should -Be $server1.DomainInstanceName, $server2.DomainInstanceName
            Should -Invoke Out-GridView -ModuleName dbatools -Times 1 -Exactly -ParameterFilter { $InputObject.QueryName -eq "Version Info" }
        }

        It "asks with -UseSelectionHelper when the session has a variable named first" {
            Mock Out-GridView -ModuleName dbatools -MockWith { $InputObject | Where-Object QueryName -eq "Version Info" }
            $previousFirst = Get-Variable -Name first -Scope Global -ErrorAction SilentlyContinue
            try {
                $global:first = $false
                $results = @(Invoke-DbaDiagnosticQuery -SqlInstance $server1 -UseSelectionHelper @splatQueryList)
            } finally {
                if ($previousFirst) {
                    $global:first = $previousFirst.Value
                } else {
                    Remove-Variable -Name first -Scope Global
                }
            }
            $results.Name | Should -Be "Version Info"
            Should -Invoke Out-GridView -ModuleName dbatools -Times 1 -Exactly -ParameterFilter { $InputObject.QueryName -eq "Version Info" }
        }
    }
}
