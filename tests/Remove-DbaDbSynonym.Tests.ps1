#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaDbSynonym",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "SqlCredential",
                "Database",
                "ExcludeDatabase",
                "Schema",
                "ExcludeSchema",
                "Synonym",
                "ExcludeSynonym",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $dbname = "dbatoolsscidb_$(Get-Random)"
        $dbname2 = "dbatoolsscidb_$(Get-Random)"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbname
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbname2

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname, $dbname2
        $null = Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Functionality" {
        It "Removes Synonyms" {
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn1" -BaseObject "obj1"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn2" -BaseObject "obj2"
            $result1 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle
            $removeResults = Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn1"
            $result2 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

            # Counts the output itself, $removeResults.Status would skip a $null written by the command
            @($removeResults).Count | Should -Be 1
            $removeResults.Status | Should -Be "Removed"
            $result1.Count | Should -BeGreaterThan $result2.Count
            $result2.Name | Should -Not -Contain "syn1"
            $result2.Name | Should -Contain "syn2"
        }

        It "Accepts a list of synonyms" {
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn3" -BaseObject "obj3"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn4" -BaseObject "obj4"
            $result3 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Synonym "syn3", "syn4"
            Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn3", "syn4"
            $result4 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname

            $result3.Count | Should -BeGreaterThan $result4.Count
            $result4.Name | Should -Not -Contain "syn3"
            $result4.Name | Should -Not -Contain "syn4"
        }

        It "Excludes Synonyms" {
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn5" -BaseObject "obj5"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn6" -BaseObject "obj6"
            $result5 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle
            Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -ExcludeSynonym "syn5"
            $result6 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

            $result5.Count | Should -BeGreaterThan $result6.Count
            $result6.Name | Should -Not -Contain "syn6"
            $result6.Name | Should -Contain "syn5"
        }

        It "Accepts input from Get-DbaDbSynonym" {
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn7" -BaseObject "obj7"
            $result7 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Synonym "syn5", "syn7"
            $result7 | Remove-DbaDbSynonym
            $result8 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

            $result7.Name | Should -Contain "syn5"
            $result7.Name | Should -Contain "syn7"
            $result8.Name | Should -Not -Contain "syn5"
            $result8.Name | Should -Not -Contain "syn7"
        }

        It "Excludes Synonyms in a specified database" {
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn10" -BaseObject "obj10"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Synonym "syn11" -BaseObject "obj11"
            $result11 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle
            Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -ExcludeDatabase $dbname2
            $result12 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

            $result11.Count | Should -BeGreaterThan $result12.Count
            $result12.Database | Should -Not -Contain $dbname
            $result12.Database | Should -Contain $dbname2
        }

        It "Excludes Synonyms in a specified schema" {
            $null = New-DbaDbSchema -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Schema "sch2"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn12" -BaseObject "obj12"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Synonym "syn13" -BaseObject "obj13" -Schema "sch2"
            $result13 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle
            Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -ExcludeSchema "sch2"
            $result14 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

            $result13.Count | Should -BeGreaterThan $result14.Count
            $result13.Schema | Should -Contain "dbo"
            $result14.Schema | Should -Not -Contain "dbo"
            $result14.Schema | Should -Contain "sch2"
        }

        It "Accepts a list of schemas" {
            $null = New-DbaDbSchema -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Schema "sch3"
            $null = New-DbaDbSchema -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Schema "sch4"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn14" -BaseObject "obj14" -Schema "sch3"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Synonym "syn15" -BaseObject "obj15" -Schema "sch4"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Synonym "syn16" -BaseObject "obj15" -Schema "dbo"
            $result15 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle
            Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Schema "sch3", "dbo"
            $result16 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

            $result15.Count | Should -BeGreaterThan $result16.Count
            $result16.Schema | Should -Not -Contain "sch3"
            $result16.Schema | Should -Not -Contain "dbo"
            $result16.Schema | Should -Contain "sch4"
        }

        It "Accepts a list of databases" {
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Synonym "syn17" -BaseObject "obj17"
            $null = New-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Synonym "syn18" -BaseObject "obj18"
            $result17 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle
            Remove-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname, $dbname2
            $result18 = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle

            $result17.Count | Should -BeGreaterThan $result18.Count
            $result18.Database | Should -Not -Contain $dbname
            $result18.Database | Should -Not -Contain $dbname2
        }

        It "Input is provided" {
            $result20 = Remove-DbaDbSynonym -WarningAction SilentlyContinue -WarningVariable warn > $null

            $warn | Should -Match "You must pipe in a synonym, database, or server or specify a SqlInstance"
        }
    }

    Context "Filters on piped databases and synonyms" {
        BeforeDiscovery {
            # Each of the two databases has dbo.syn20, dbo.syn21 and sch5.syn22. Kept lists what has to be left in each of them.
            $filterCases = foreach ($inputKind in "database", "synonym") {
                @{ InputKind = $inputKind; FilterName = "Synonym"; FilterValue = "syn20"; Kept = @("dbo.syn21", "sch5.syn22") }
                @{ InputKind = $inputKind; FilterName = "ExcludeSynonym"; FilterValue = "syn20"; Kept = @("dbo.syn20") }
                @{ InputKind = $inputKind; FilterName = "Schema"; FilterValue = "sch5"; Kept = @("dbo.syn20", "dbo.syn21") }
                @{ InputKind = $inputKind; FilterName = "ExcludeSchema"; FilterValue = "dbo"; Kept = @("dbo.syn20", "dbo.syn21") }
            }
            $inputCases = @(
                @{ InputKind = "database" }
                @{ InputKind = "synonym" }
            )
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($pipedDbName in $dbname, $dbname2) {
                $null = New-DbaDbSchema -SqlInstance $TestConfig.InstanceSingle -Database $pipedDbName -Schema "sch5"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        BeforeEach {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Creates what the previous test removed.
            $createQuery = @"
IF OBJECT_ID('dbo.syn20', 'SN') IS NULL CREATE SYNONYM dbo.syn20 FOR dbo.obj20;
IF OBJECT_ID('dbo.syn21', 'SN') IS NULL CREATE SYNONYM dbo.syn21 FOR dbo.obj21;
IF OBJECT_ID('sch5.syn22', 'SN') IS NULL CREATE SYNONYM sch5.syn22 FOR dbo.obj22;
"@
            foreach ($pipedDbName in $dbname, $dbname2) {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pipedDbName -Query $createQuery
            }

            if ($InputKind -eq "database") {
                $pipedInput = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname, $dbname2
            } else {
                $pipedInput = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname, $dbname2
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Respects -<FilterName> for a piped <InputKind>" -ForEach $filterCases {
            $splatFilter = @{ $FilterName = $FilterValue }
            $removed = $pipedInput | Remove-DbaDbSynonym @splatFilter

            $WarnVar | Should -BeNullOrEmpty
            @($removed).Count | Should -Be (2 * (3 - $Kept.Count))
            foreach ($pipedDbName in $dbname, $dbname2) {
                $left = Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $pipedDbName
                $left | ForEach-Object { "$($PSItem.Schema).$($PSItem.Name)" } | Sort-Object | Should -Be $Kept
            }
        }

        It "Respects -Database for a piped <InputKind>" -ForEach $inputCases {
            $removed = $pipedInput | Remove-DbaDbSynonym -Database $dbname

            $WarnVar | Should -BeNullOrEmpty
            @($removed).Count | Should -Be 3
            $removed.Database | Should -Not -Contain $dbname2
            @(Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname2).Count | Should -Be 3
        }

        It "Respects -ExcludeDatabase for a piped <InputKind>" -ForEach $inputCases {
            $removed = $pipedInput | Remove-DbaDbSynonym -ExcludeDatabase $dbname

            $WarnVar | Should -BeNullOrEmpty
            @($removed).Count | Should -Be 3
            $removed.Database | Should -Not -Contain $dbname
            @(Get-DbaDbSynonym -SqlInstance $TestConfig.InstanceSingle -Database $dbname).Count | Should -Be 3
        }

        It "Removes every synonym of a piped <InputKind> without a filter" -ForEach $inputCases {
            $removed = $pipedInput | Remove-DbaDbSynonym

            $WarnVar | Should -BeNullOrEmpty
            @($removed).Count | Should -Be 6
        }
    }
}