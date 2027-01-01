#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Test-DbaDbCompression",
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
                "Table",
                "ExcludeTable",
                "ResultSize",
                "Rank",
                "FilterBy",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "Table name normalization" {
            BeforeAll {
                $script:lastQuery = $null
                $script:mockDatabase = [PSCustomObject]@{
                    Name               = "db1"
                    IsAccessible       = $true
                    IsSystemObject     = 0
                    CompatibilityLevel = "Version160"
                    Status             = "Normal"
                }
                $script:mockServer = [DbaInstanceParameter]"sql1"
                $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name ComputerName -Value "sql1"
                $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name ServiceName -Value "MSSQLSERVER"
                $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name DomainInstanceName -Value "sql1"
                $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name ConnectionContext -Value ([PSCustomObject]@{
                        StatementTimeout = 30
                    })
                $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name EngineEdition -Value "EnterpriseOrDeveloper"
                $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name VersionString -Value "16.0.1000.0"
                $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name Databases -Value @($script:mockDatabase)
                $script:mockServer | Add-Member -Force -MemberType ScriptMethod -Name Query -Value {
                    param($Sql, $DatabaseName)
                    $script:lastQuery = $Sql
                    @()
                }

                Mock Connect-DbaInstance { $script:mockServer }
                Mock Get-DbaBuild {
                    [PSCustomObject]@{
                        Build = [PSCustomObject]@{
                            Major = 16
                        }
                    }
                }
            }

            It "honors schema-qualified -Table input" {
                $script:lastQuery = $null

                $null = Test-DbaDbCompression -SqlInstance "sql1" -Database "db1" -Table "db1.sales.Customer"
                $normalizedQuery = $script:lastQuery -replace "\s+", " "

                $normalizedQuery | Should -Match "t\.name = N'Customer'\s+AND\s+s\.name = N'sales'\s+AND\s+DB_NAME\(\) = N'db1'"
                $normalizedQuery | Should -Not -Match "t\.name IN"
            }

            It "translates schema-qualified ExcludeTable wildcards into a SQL exclusion predicate" {
                $script:lastQuery = $null

                $null = Test-DbaDbCompression -SqlInstance "sql1" -Database "db1" -ExcludeTable "db1.sales.Staging?"
                $normalizedQuery = $script:lastQuery -replace "\s+", " "

                $normalizedQuery | Should -Match "AND NOT \(t\.name LIKE N'Staging_' AND s\.name LIKE N'sales' AND DB_NAME\(\) LIKE N'db1'\)"
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program 'dbatools PowerShell module - dbatools.io' | Stop-DbaProcess -WarningAction SilentlyContinue
        $dbname = "dbatoolsci_test_$(Get-Random)"
        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = $server.Query("Create Database [$dbname]")
        $null = $server.Query("Create Schema test", $dbname)
        $null = $server.Query(" select * into syscols from sys.all_columns;
                                select 1 as col into testtable where 1=0;
                                select * into test.sysallparams from sys.all_parameters;
                                create clustered index CL_sysallparams on test.sysallparams (object_id);
                                create nonclustered index NC_syscols on syscols (precision) include (collation_name);
                                update test.sysallparams set is_xml_document = 1 where name = '@dbname';
                                ", $dbname)
    }
    AfterAll {
        Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Database $dbname | Stop-DbaProcess -WarningAction SilentlyContinue
        Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname
    }
    Context "Command gets suggestions" {
        It "Should get results for $dbname" {
            $results = Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname
            $results | Should -Not -Be $null
            $results.foreach{
                $PSItem.CompressionTypeRecommendation | Should -BeIn ("ROW", "PAGE", "NO_GAIN", "?")
                $PSItem.PercentUpdate | Should -Not -BeNullOrEmpty
                $PSItem.PercentScan | Should -Not -BeNullOrEmpty
            }
        }
    }
    Context "Command makes right suggestions" {
        BeforeAll {
            $results = Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname
        }
        It "Should suggest PAGE compression for a table with no updates or scans" {
            $($results | Where-Object { $_.TableName -eq "syscols" -and $_.IndexType -eq "HEAP" }).CompressionTypeRecommendation | Should -Be "PAGE"
        }
        It "Should suggest ROW compression for table with more updates" {
            $($results | Where-Object { $_.TableName -eq "sysallparams" }).CompressionTypeRecommendation | Should -Be "ROW"
        }
    }
    Context "Command excludes results for specified database" {
        It "Shouldn't get any results for $dbname" {
            $(Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname -ExcludeDatabase $dbname).Database | Should -Not -Match $dbname
        }
    }
    Context "Command gets Schema suggestions" {
        It "Should get results for Schema:$schema" {
            $schema = 'dbo'
            $results = Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Schema $schema
            $results | Should -Not -Be $null
        }
    }
    Context "Command gets Table suggestions" {
        It "Should get results for table:$table" {
            $table = 'syscols'
            $results = Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Table $table
            $results | Should -Not -Be $null
        }
    }
    Context "Command gets limited output" {
        It "Should get only $resultCount results" {
            $resultCount = 2
            $results = Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname -ResultSize $resultCount -Rank TotalPages -FilterBy Partition
            $results.Count | Should -Be $resultCount
        }
    }
    Context "Returns result for empty table (see #9469)" {
        It "Should get results for table:$table" {
            $table = 'testtable'
            $results = Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Table $table
            $results | Should -Not -Be $null
            $results[0].CompressionTypeRecommendation | Should -Be '?'
        }
    }
    Context "Names with an apostrophe or a closing bracket" {
        BeforeAll {
            $oddSchema = "dbatoolsci_odd's]schema"
            $oddTable = "dbatoolsci_odd's]table"
            $quotedSchema = "[$($oddSchema.Replace("]", "]]"))]"
            $quotedTable = "$quotedSchema.[$($oddTable.Replace("]", "]]"))]"
            $null = $server.Query("CREATE SCHEMA $quotedSchema", $dbname)
            $null = $server.Query("SELECT * INTO $quotedTable FROM sys.all_columns", $dbname)
        }
        AfterAll {
            $null = $server.Query("DROP TABLE $quotedTable; DROP SCHEMA $quotedSchema", $dbname)
        }
        It "Should return an estimate for the table and for the other tables" {
            $results = @(Test-DbaDbCompression -SqlInstance $TestConfig.InstanceSingle -Database $dbname)
            $WarnVar | Should -BeNullOrEmpty
            $results.TableName | Should -Contain "syscols"
            $oddResult = @($results | Where-Object TableName -eq $oddTable)
            $oddResult | Should -HaveCount 1
            $oddResult[0].Schema | Should -Be $oddSchema
            $oddResult[0].RowEstimatePercentOriginal | Should -BeGreaterThan 0
            $oddResult[0].PageEstimatePercentOriginal | Should -BeGreaterThan 0
        }
    }
}
