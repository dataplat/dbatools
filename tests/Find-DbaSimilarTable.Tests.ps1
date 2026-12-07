#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Find-DbaSimilarTable",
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
                "SchemaName",
                "TableName",
                "ExcludeViews",
                "IncludeSystemDatabases",
                "MatchPercentThreshold",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Testing if similar tables are discovered" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database tempdb
            $db.Query("CREATE TABLE dbatoolsci_table1 (id int identity, fname varchar(20), lname char(5), lol bigint, whatever datetime)")
            $db.Query("CREATE TABLE dbatoolsci_table2 (id int identity, fname varchar(20), lname char(5), lol bigint, whatever datetime)")

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database tempdb
            $db.Query("DROP TABLE dbatoolsci_table1")
            $db.Query("DROP TABLE dbatoolsci_table2")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns at least two rows" {
            # not an exact count because who knows
            $results = Find-DbaSimilarTable -SqlInstance $TestConfig.InstanceSingle -Database tempdb | Where-Object Table -Match dbatoolsci

            $results.Status.Count -ge 2 | Should -Be $true
            $results.OriginalDatabaseId | Should -Be $db.ID, $db.ID
            $results.MatchingDatabaseId | Should -Be $db.ID, $db.ID
        }

        It "matches 100% for the test tables" {
            $results = Find-DbaSimilarTable -SqlInstance $TestConfig.InstanceSingle -Database tempdb | Where-Object Table -Match dbatoolsci

            foreach ($result in $results) {
                $result.MatchPercent -eq 100 | Should -Be $true
            }
        }
    }

    Context "Filters on names with characters outside the code page (#10912)" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # U+02BC (modifier letter apostrophe) becomes a plain apostrophe or a question mark in a varchar literal,
            # so objects whose names only differ by it are created as well, to show that they are not returned.
            $suffix = Get-Random
            $unicodeTableName = "dbatoolsci_similar_$suffix$([char]0x02BC)s"
            $asciiTableName = "dbatoolsci_similar_$suffix's"
            $unicodeSchemaName = "dbatoolsci_schema_$suffix$([char]0x02BC)s"
            $asciiSchemaName = "dbatoolsci_schema_$suffix's"
            $schemaTableName = "dbatoolsci_inschema_$suffix"

            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database tempdb
            $db.Query("CREATE TABLE [$unicodeTableName] (id int, fname varchar(20))")
            $db.Query("CREATE TABLE [$asciiTableName] (id int, fname varchar(20))")
            $db.Query("CREATE SCHEMA [$unicodeSchemaName]")
            $db.Query("CREATE SCHEMA [$asciiSchemaName]")
            $db.Query("CREATE TABLE [$unicodeSchemaName].[$schemaTableName] (id int, fname varchar(20))")
            $db.Query("CREATE TABLE [$asciiSchemaName].[$schemaTableName] (id int, fname varchar(20))")

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database tempdb
            $db.Query("DROP TABLE [$unicodeSchemaName].[$schemaTableName]")
            $db.Query("DROP TABLE [$asciiSchemaName].[$schemaTableName]")
            $db.Query("DROP SCHEMA [$unicodeSchemaName]")
            $db.Query("DROP SCHEMA [$asciiSchemaName]")
            $db.Query("DROP TABLE [$unicodeTableName]")
            $db.Query("DROP TABLE [$asciiTableName]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns the rows of the requested table only" {
            $results = Find-DbaSimilarTable -SqlInstance $TestConfig.InstanceSingle -Database tempdb -TableName $unicodeTableName

            $WarnVar | Should -BeNullOrEmpty
            $results | Should -Not -BeNullOrEmpty
            $results.OriginalTableName | Select-Object -Unique | Should -Be $unicodeTableName
        }

        It "returns the rows of the requested schema only" {
            $results = Find-DbaSimilarTable -SqlInstance $TestConfig.InstanceSingle -Database tempdb -SchemaName $unicodeSchemaName

            $WarnVar | Should -BeNullOrEmpty
            $results | Should -Not -BeNullOrEmpty
            $results.OriginalSchemaName | Select-Object -Unique | Should -Be $unicodeSchemaName
        }
    }
}