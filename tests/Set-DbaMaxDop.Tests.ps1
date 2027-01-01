#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaMaxDop",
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
                "MaxDop",
                "InputObject",
                "AllDatabases",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Input validation" {
        It "Should Call Stop-Function. -Database, -AllDatabases and -ExcludeDatabase are mutually exclusive." {
            Mock Stop-Function { } -ModuleName dbatools
            $singledb = "dbatoolsci_singledb"
            Set-DbaMaxDop -SqlInstance $TestConfig.InstanceMulti1 -MaxDop 12 -Database $singledb -AllDatabases -ExcludeDatabase "master" | Should -Be $null
            Should -Invoke Stop-Function -Times 1 -Exactly -ModuleName dbatools
        }
    }

    Context "Database parameters on an instance without database scoped configurations" {
        BeforeDiscovery {
            $databaseParameterCases = @(
                @{
                    ParameterName  = "Database"
                    ParameterValue = "dbatoolsci_db"
                },
                @{
                    ParameterName  = "ExcludeDatabase"
                    ParameterValue = "dbatoolsci_db"
                },
                @{
                    ParameterName  = "AllDatabases"
                    ParameterValue = $true
                }
            )
        }

        BeforeAll {
            # An instance before SQL Server 2016, which Test-DbaMaxDop returns as one row without databases
            Mock Test-SqlSa { $true } -ModuleName dbatools
            Mock Connect-DbaInstance { [PSCustomObject]@{ VersionMajor = 12 } } -ModuleName dbatools
            Mock Test-DbaMaxDop {
                [PSCustomObject]@{
                    SqlInstance           = "sql2014"
                    Database              = "N/A"
                    DatabaseMaxDop        = "N/A"
                    CurrentInstanceMaxDop = 0
                    RecommendedMaxDop     = 4
                    Server                = $null
                }
            } -ModuleName dbatools
        }

        It "warns and leaves the instance alone with -<ParameterName>" -ForEach $databaseParameterCases {
            $splatOldVersion = @{
                SqlInstance    = "sql2014"
                MaxDop         = 3
                WarningAction  = "SilentlyContinue"
                $ParameterName = $ParameterValue
            }
            $oldVersionResults = Set-DbaMaxDop @splatOldVersion
            $oldVersionResults | Should -BeNullOrEmpty
            $WarnVar | Should -HaveCount 1
            $WarnVar | Should -BeLike "*does not support Max DOP configuration at the database level*"
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        Get-DbaProcess -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Program "dbatools PowerShell module - dbatools.io" | Stop-DbaProcess -WarningAction SilentlyContinue
        $singledb = "dbatoolsci_singledb"
        $dbs = "dbatoolsci_lildb", "dbatoolsci_testMaxDop", $singledb
        $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $dbs | Remove-DbaDatabase
        foreach ($db in $dbs) {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query "CREATE DATABASE $db"
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query "CREATE DATABASE $db"
        }

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti1 -Database $dbs | Remove-DbaDatabase
        Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $dbs | Remove-DbaDatabase

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Apply to multiple instances" {
        It "Returns MaxDop 2 for each instance" {
            $results = Set-DbaMaxDop -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -MaxDop 2
            foreach ($result in $results) {
                $result.CurrentInstanceMaxDop | Should -Be 2
            }
        }
    }

    Context "Connects to 2016+ instance and apply configuration to single database" {
        It "Returns 4 for each database" {
            $results = Set-DbaMaxDop -SqlInstance $TestConfig.InstanceMulti2 -MaxDop 4 -Database $singledb
            foreach ($result in $results) {
                $result.DatabaseMaxDop | Should -Be 4
            }
        }
    }

    Context "Connects to 2016+ instance and apply configuration to multiple databases" {
        It "Returns 8 for each database" {
            $results = Set-DbaMaxDop -SqlInstance $TestConfig.InstanceMulti2 -MaxDop 8 -Database $dbs
            foreach ($result in $results) {
                $result.DatabaseMaxDop | Should -Be 8
            }
        }
    }

    Context "Piping from Test-DbaMaxDop works" {
        BeforeAll {
            $results = Test-DbaMaxDop -SqlInstance $TestConfig.InstanceMulti2 | Set-DbaMaxDop -MaxDop 4
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2
        }

        It "Command returns output" {
            $results.CurrentInstanceMaxDop | Should -Not -BeNullOrEmpty
            $results.CurrentInstanceMaxDop | Should -Be 4
        }

        It "Maxdop should match expected" {
            $server.Configuration.MaxDegreeOfParallelism.ConfigValue | Should -Be 4
        }
    }

    Context "Reuses a connection passed as SqlInstance" {
        BeforeAll {
            $connectedServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
            $currentMaxDop = $connectedServer.Configuration.MaxDegreeOfParallelism.ConfigValue
            $targetMaxDop = if ($currentMaxDop -eq 6) { 5 } else { 6 }
            $results = Set-DbaMaxDop -SqlInstance $connectedServer -MaxDop $targetMaxDop
        }

        It "Command returns output" {
            $results.CurrentInstanceMaxDop | Should -Be $targetMaxDop
        }

        It "Alters the passed connection instead of building a new one" {
            # If a second connection had been opened, the passed object would still hold the old cached value.
            $connectedServer.Configuration.MaxDegreeOfParallelism.ConfigValue | Should -Be $targetMaxDop
        }
    }

    Context "Selects the databases and leaves the instance alone" {
        BeforeAll {
            $maxDopServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2
            $splatNewMaxDop = @{
                SqlInstance = $TestConfig.InstanceMulti2
                MaxDop      = 3
            }
            $splatStartDatabases = @{
                SqlInstance = $TestConfig.InstanceMulti2
                MaxDop      = 1
                Database    = $dbs
            }

            function Get-StoredMaxDop {
                # What the server holds: one entry per test database and one for the instance
                $storedMaxDop = @{ }
                $storedMaxDop["Instance"] = $maxDopServer.Query("SELECT CAST(value AS INT) AS MaxDop FROM sys.configurations WHERE name = 'max degree of parallelism'").MaxDop
                foreach ($storedDb in $dbs) {
                    $storedMaxDop[$storedDb] = $maxDopServer.Query("SELECT CAST(value AS INT) AS MaxDop FROM sys.database_scoped_configurations WHERE name = 'MAXDOP'", $storedDb).MaxDop
                }
                $storedMaxDop
            }
        }

        BeforeEach {
            $null = Set-DbaMaxDop -SqlInstance $TestConfig.InstanceMulti2 -MaxDop 2
            $null = Set-DbaMaxDop @splatStartDatabases
        }

        It "Sets every database with -AllDatabases" {
            $results = Set-DbaMaxDop @splatNewMaxDop -AllDatabases
            $WarnVar | Should -BeNullOrEmpty
            $results.Database | Should -Not -Contain "N/A"
            $stored = Get-StoredMaxDop
            $stored["Instance"] | Should -Be 2
            foreach ($db in $dbs) {
                $results.Database | Should -Contain $db
                $stored[$db] | Should -Be 3
            }
        }

        It "Sets every database with -AllDatabases when Test-DbaMaxDop is piped in" {
            $results = Test-DbaMaxDop -SqlInstance $TestConfig.InstanceMulti2 | Set-DbaMaxDop -MaxDop 3 -AllDatabases
            $WarnVar | Should -BeNullOrEmpty
            $stored = Get-StoredMaxDop
            $stored["Instance"] | Should -Be 2
            foreach ($db in $dbs) {
                $results.Database | Should -Contain $db
                $stored[$db] | Should -Be 3
            }
        }

        It "Sets the databases of every instance with -AllDatabases" {
            $splatTwoInstances = @{
                SqlInstance  = $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2
                MaxDop       = 3
                AllDatabases = $true
            }
            $results = Set-DbaMaxDop @splatTwoInstances
            $WarnVar | Should -BeNullOrEmpty
            $results.Database | Should -Not -Contain "N/A"
            foreach ($db in $dbs) {
                @($results | Where-Object Database -eq $db) | Should -HaveCount 2
            }
        }

        It "Changes nothing with -AllDatabases and -WhatIf" {
            $null = Set-DbaMaxDop @splatNewMaxDop -AllDatabases -WhatIf
            $WarnVar | Should -BeNullOrEmpty
            $stored = Get-StoredMaxDop
            $stored["Instance"] | Should -Be 2
            foreach ($db in $dbs) {
                $stored[$db] | Should -Be 1
            }
        }

        It "Leaves the database objects of the caller alone with -WhatIf" {
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2
            $callerDatabase = $callerServer.Databases[$singledb]
            $callerDatabase.MaxDop | Should -Be 1

            $results = Set-DbaMaxDop -SqlInstance $callerServer -MaxDop 3 -AllDatabases -WhatIf
            $WarnVar | Should -BeNullOrEmpty
            ($results | Where-Object Database -eq $singledb).DatabaseMaxDop | Should -Be 3
            $callerDatabase.MaxDop | Should -Be 1

            # Changing something else on the same object must not bring the previewed value to the server
            $callerDatabase.AutoClose = $false
            $callerDatabase.Alter()
            (Get-StoredMaxDop)[$singledb] | Should -Be 1
        }

        It "Leaves the piped rows and the database objects alone with -WhatIf and the recommended value" {
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2
            $callerDatabase = $callerServer.Databases[$singledb]
            $callerRow = Test-DbaMaxDop -SqlInstance $callerServer | Where-Object Database -eq $singledb
            # Not the real recommendation, which depends on the processors and could be the current value
            $callerRow.RecommendedMaxDop = 5

            $results = $callerRow | Set-DbaMaxDop -AllDatabases -WhatIf
            $WarnVar | Should -BeNullOrEmpty
            $results.DatabaseMaxDop | Should -Be 5
            $callerRow.DatabaseMaxDop | Should -Be 1
            $callerDatabase.MaxDop | Should -Be 1
        }

        It "Leaves the configuration object of the caller alone with -WhatIf" {
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2
            $callerServer.Configuration.MaxDegreeOfParallelism.ConfigValue | Should -Be 2

            $results = Set-DbaMaxDop -SqlInstance $callerServer -MaxDop 3 -WhatIf
            $WarnVar | Should -BeNullOrEmpty
            $results.CurrentInstanceMaxDop | Should -Be 3
            $callerServer.Configuration.MaxDegreeOfParallelism.ConfigValue | Should -Be 2

            $callerServer.Configuration.Alter()
            (Get-StoredMaxDop)["Instance"] | Should -Be 2
        }

        It "Sets the instance and no database with -AllDatabases:`$false" {
            $null = Set-DbaMaxDop @splatNewMaxDop -AllDatabases:$false
            $WarnVar | Should -BeNullOrEmpty
            $stored = Get-StoredMaxDop
            $stored["Instance"] | Should -Be 3
            foreach ($db in $dbs) {
                $stored[$db] | Should -Be 1
            }
        }

        It "Takes -Database together with -AllDatabases:`$false" {
            $results = Set-DbaMaxDop @splatNewMaxDop -Database $singledb -AllDatabases:$false
            $WarnVar | Should -BeNullOrEmpty
            $results.Database | Should -Be $singledb
            $stored = Get-StoredMaxDop
            $stored["Instance"] | Should -Be 2
            foreach ($db in $dbs) {
                $stored[$db] | Should -Be $(if ($db -eq $singledb) { 3 } else { 1 })
            }
        }

        It "Sets every other database with -ExcludeDatabase, without a warning" {
            $results = Set-DbaMaxDop @splatNewMaxDop -ExcludeDatabase $singledb
            $WarnVar | Should -BeNullOrEmpty
            $results.Database | Should -Not -Contain "N/A"
            $stored = Get-StoredMaxDop
            $stored["Instance"] | Should -Be 2
            foreach ($db in $dbs) {
                $stored[$db] | Should -Be $(if ($db -eq $singledb) { 1 } else { 3 })
            }
        }
    }

    Context "Piping SqlInstance name works" {
        BeforeAll {
            $results = $TestConfig.InstanceMulti2 | Set-DbaMaxDop -MaxDop 2
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2
        }

        It "Command returns output" {
            $results.CurrentInstanceMaxDop | Should -Not -BeNullOrEmpty
            $results.CurrentInstanceMaxDop | Should -Be 2
        }

        It "Maxdop should match expected" {
            $server.Configuration.MaxDegreeOfParallelism.ConfigValue | Should -Be 2
        }
    }
}