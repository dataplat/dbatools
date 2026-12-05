#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Export-DbaExecutionPlan",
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
                "Path",
                "SinceCreation",
                "SinceLastExecution",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}
<#
    Integration test should appear below and are custom to the command you are writing.
    Read https://github.com/dataplat/dbatools/blob/development/contributing.md#tests
    for more guidence.
#>

Describe $CommandName -Tag IntegrationTests {
    Context "When Path is not a directory" {
        BeforeAll {
            $notADirectory = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_notadirectory_$(Get-Random).txt"
            Set-Content -Path $notADirectory -Value "dbatoolsci"
        }

        AfterAll {
            Remove-Item -Path $notADirectory -Force -ErrorAction SilentlyContinue
        }

        It "Warns and exports nothing" {
            # The check used to read Test-Bound -ParamterName, a misspelled parameter that Test-Bound quietly ignored,
            # so a file passed as -Path was never rejected and the plans were exported into a path under that file
            # instead (#10655).
            $splatExport = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Path          = $notADirectory
                WarningAction = "SilentlyContinue"
            }
            $results = Export-DbaExecutionPlan @splatExport
            $results | Should -BeNullOrEmpty
            ($WarnVar -join " ") | Should -BeLike "*must be a directory*"
        }
    }

    Context "When Path is omitted and the configured export directory does not exist" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $exportPathBefore = Get-DbatoolsConfigValue -FullName "Path.DbatoolsExport"
            $missingExportPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_export_$(Get-Random)"
            Set-DbatoolsConfig -FullName "Path.DbatoolsExport" -Value $missingExportPath
            # A cached plan in tempdb to export: the plan of an ad hoc statement carries the database it was compiled
            # in, and the second run makes sure a full plan is cached even with optimize for ad hoc workloads on. The
            # statement reads a table, because SQL Server does not cache the plan of an ad hoc statement that costs nothing.
            $splatPlanProbe = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "SELECT COUNT(*) AS dbatoolsci_plan_probe FROM sys.objects"
            }
            foreach ($i in 1..2) {
                $null = Invoke-DbaQuery @splatPlanProbe
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            Set-DbatoolsConfig -FullName "Path.DbatoolsExport" -Value $exportPathBefore
            Remove-Item -Path $missingExportPath -Recurse -Force -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Creates the directory and exports into it" {
            # Test-Bound does not see a default, so the bootstrap never ran for an omitted -Path and the plans were
            # saved into a directory that did not exist.
            $results = Export-DbaExecutionPlan -SqlInstance $TestConfig.InstanceSingle -Database tempdb
            $WarnVar | Should -BeNullOrEmpty
            Test-Path -Path $missingExportPath -PathType Container | Should -BeTrue
            ($results | Measure-Object).Count | Should -BeGreaterThan 0
            $results.OutputFile | Should -BeLike "$missingExportPath\*"
            Get-ChildItem -Path $missingExportPath -Filter "*.sqlplan" | Should -Not -BeNullOrEmpty
        }
    }

    Context "When the plan query is refused" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A login without VIEW SERVER STATE connects, and the query on sys.dm_exec_query_stats fails on the server.
            $loginName = "dbatoolsci_execplan_$(Get-Random)"
            $splatPassword = @{
                String      = "dbatools.IO$(Get-Random)!"
                AsPlainText = $true
                Force       = $true
            }
            $securePassword = ConvertTo-SecureString @splatPassword
            $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $loginName -SecurePassword $securePassword
            $lowCredential = New-Object System.Management.Automation.PSCredential ($loginName, $securePassword)
            $refusedExportPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_execplan_$(Get-Random)"
            $null = New-Item -ItemType Directory -Path $refusedExportPath

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $loginName -Force -ErrorAction SilentlyContinue
            Remove-Item -Path $refusedExportPath -Recurse -Force -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns instead of failing on its own error handling" {
            # The catch passed -ErroRecord, a parameter Stop-Function does not have, so the call failed with a
            # parameter binding error instead of warning.
            $results = Export-DbaExecutionPlan -SqlInstance $TestConfig.InstanceSingle -SqlCredential $lowCredential -Path $refusedExportPath -WarningAction SilentlyContinue
            $results | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*Issue collecting execution plans*"
        }
    }

    Context "When several plans are passed to -InputObject" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $inputExportPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_execplan_$(Get-Random)"
            $null = New-Item -ItemType Directory -Path $inputExportPath
            $splatPlanProbeOne = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "SELECT COUNT(*) AS dbatoolsci_plan_probe_one FROM sys.objects"
            }
            $splatPlanProbeTwo = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "SELECT COUNT(*) AS dbatoolsci_plan_probe_two FROM sys.objects"
            }
            foreach ($i in 1..2) {
                $null = Invoke-DbaQuery @splatPlanProbeOne
                $null = Invoke-DbaQuery @splatPlanProbeTwo
            }
            $plans = @(Get-DbaExecutionPlan -SqlInstance $TestConfig.InstanceSingle -Database tempdb | Where-Object { $PSItem.StatementSimple.StatementText -like "*dbatoolsci_plan_probe_*" })

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            Remove-Item -Path $inputExportPath -Recurse -Force -ErrorAction SilentlyContinue
        }

        It "Exports every plan, not only the first" {
            # The return sat inside the loop over -InputObject, so only the first plan was exported.
            $plans | Should -HaveCount 2
            $results = Export-DbaExecutionPlan -InputObject $plans -Path $inputExportPath
            $results | Should -HaveCount 2
            @($results.OutputFile | Where-Object { -not (Test-Path -Path $PSItem) }) | Should -BeNullOrEmpty
        }
    }

    Context "When the plan cache has no plan for a batch" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $noBatchPlanExportPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_execplan_$(Get-Random)"
            $null = New-Item -ItemType Directory -Path "$noBatchPlanExportPath\InputObject", "$noBatchPlanExportPath\SqlInstance"

            # SQL Server compiles a statement on a temp table of the batch only when the statement runs. The UPDATE in the
            # branch that never runs stays uncompiled, so sys.dm_exec_query_plan has no plan for the whole batch, while the
            # statements that ran have their plans. The batch of SMO that reads the server information has the same shape,
            # so the plan cache of every instance holds such batches.
            $noBatchPlanMarker = "dbatoolsci_nobatchplan_$(Get-Random)"
            $splatNoBatchPlan = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "CREATE TABLE #$noBatchPlanMarker (Id INT); INSERT INTO #$noBatchPlanMarker (Id) VALUES (1); IF 1 = 0 BEGIN UPDATE #$noBatchPlanMarker SET Id = 2; END; SELECT Id AS $noBatchPlanMarker FROM #$noBatchPlanMarker;"
            }
            foreach ($i in 1..2) {
                $null = Invoke-DbaQuery @splatNoBatchPlan
            }
            $splatCountMissing = @{
                SqlInstance  = $TestConfig.InstanceSingle
                Query        = "SELECT COUNT(*) FROM sys.dm_exec_query_stats AS qs CROSS APPLY sys.dm_exec_sql_text(qs.plan_handle) AS st CROSS APPLY sys.dm_exec_query_plan(qs.plan_handle) AS qp WHERE qp.query_plan IS NULL AND CHARINDEX(@marker, st.text) > 0"
                SqlParameter = @{ marker = $noBatchPlanMarker }
                As           = "SingleValue"
            }
            $missingBatchPlanCount = Invoke-DbaQuery @splatCountMissing
            $noBatchPlans = @(Get-DbaExecutionPlan -SqlInstance $TestConfig.InstanceSingle -Database tempdb | Where-Object { $PSItem.StatementSimple.StatementText -like "*$noBatchPlanMarker*" })

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            Remove-Item -Path $noBatchPlanExportPath -Recurse -Force -ErrorAction SilentlyContinue
        }

        It "Has the plans of the statements but not of the batch" {
            # Without a batch that has no plan, the other tests of this context would prove nothing.
            $noBatchPlans.Count | Should -BeGreaterThan 0
            $missingBatchPlanCount | Should -Be $noBatchPlans.Count
        }

        It "Exports the plans of the statements without a warning" {
            # The missing batch plan became an empty XML document, its Save() failed, and the command warned that it
            # skipped the plan "because it is null", once for every statement of the batch.
            $results = Export-DbaExecutionPlan -InputObject $noBatchPlans -Path "$noBatchPlanExportPath\InputObject"
            $WarnVar | Should -BeNullOrEmpty
            @($results).Count | Should -Be $noBatchPlans.Count
            @(Get-ChildItem -Path "$noBatchPlanExportPath\InputObject" -Filter "*.sqlplan").Count | Should -Be $noBatchPlans.Count
            Get-ChildItem -Path "$noBatchPlanExportPath\InputObject" -Filter "*-batch.sqlplan" | Should -BeNullOrEmpty
            @($results.OutputFile | Where-Object { -not (Test-Path -Path $PSItem) }) | Should -BeNullOrEmpty
        }

        It "Exports an instance with -EnableException" {
            # With -EnableException the failed Save() threw, so the first batch without a plan ended the whole export.
            $splatExportInstance = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = "tempdb"
                Path            = "$noBatchPlanExportPath\SqlInstance"
                EnableException = $true
            }
            { $null = Export-DbaExecutionPlan @splatExportInstance } | Should -Not -Throw
            Get-ChildItem -Path "$noBatchPlanExportPath\SqlInstance" -Filter "*.sqlplan" | Should -Not -BeNullOrEmpty
        }
    }

    Context "When a plan has no plan for the statement" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $noStatementExportPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_execplan_$(Get-Random)"
            $null = New-Item -ItemType Directory -Path "$noStatementExportPath\BatchOnly", "$noStatementExportPath\NoPlan"
            $splatPlanProbe = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "SELECT COUNT(*) AS dbatoolsci_plan_probe_nostatement FROM sys.objects"
            }
            foreach ($i in 1..2) {
                $null = Invoke-DbaQuery @splatPlanProbe
            }
            $probePlan = @(Get-DbaExecutionPlan -SqlInstance $TestConfig.InstanceSingle -Database tempdb | Where-Object { $PSItem.StatementSimple.StatementText -like "*dbatoolsci_plan_probe_nostatement*" })[0]

            # A plan that the plan cache gave without the plan of the statement, as the [xml] cast of a missing plan has it:
            # a document without a root element. And one without either plan, as after the plan left the cache.
            $batchOnlyPlan = $probePlan | Select-Object *
            $batchOnlyPlan.SingleStatementPlanRaw = New-Object System.Xml.XmlDocument
            $noPlan = $probePlan | Select-Object *
            $noPlan.SingleStatementPlanRaw = New-Object System.Xml.XmlDocument
            $noPlan.BatchQueryPlanRaw = New-Object System.Xml.XmlDocument

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            Remove-Item -Path $noStatementExportPath -Recurse -Force -ErrorAction SilentlyContinue
        }

        It "Has a cached plan with the plan of its batch" {
            $probePlan | Should -Not -BeNullOrEmpty
            $probePlan.BatchQueryPlanRaw.DocumentElement | Should -Not -BeNullOrEmpty
        }

        It "Reports the file of the batch plan when that is the only file it writes" {
            # OutputFile named the file of the statement plan, which was not written.
            $results = Export-DbaExecutionPlan -InputObject $batchOnlyPlan -Path "$noStatementExportPath\BatchOnly"
            $WarnVar | Should -BeNullOrEmpty
            @($results) | Should -HaveCount 1
            $results.OutputFile | Should -BeLike "*-batch.sqlplan"
            $results.OutputFile | Should -Exist
        }

        It "Reports no export when it writes no file, also with -EnableException" {
            # The command reported an export with a path where no file was.
            $splatNoPlan = @{
                InputObject     = $noPlan
                Path            = "$noStatementExportPath\NoPlan"
                EnableException = $true
            }
            $results = Export-DbaExecutionPlan @splatNoPlan
            $results | Should -BeNullOrEmpty
            Get-ChildItem -Path "$noStatementExportPath\NoPlan" | Should -BeNullOrEmpty
        }
    }
}
