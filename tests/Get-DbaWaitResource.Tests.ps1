#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaWaitResource",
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
                "WaitResource",
                "Row",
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

        $random = Get-Random
        $WaitResourceDB = "WaitResource$random"
        Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName $WaitResourceDB -ReplaceDbNameInFile -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak"
        $sql = "
                create table waittest (
                col1 int,
                col2 varchar(5)
                )
                go
                insert into waittest values (1,'hello')
                go
            "

        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB -Query $sql

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB | Remove-DbaDatabase

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Test getting a Page resource" {
        BeforeAll {
            $PageSql = "
                Create table #TmpIndex(
                    PageFiD int,
                    PagePid int,
                    IAMFID int,
                    IAMPid int,
                    ObjectID int,
                    IndexID int,
                    PartitionNumber bigint,
                    ParitionId bigint,
                    iam_chain_type varchar(50),
                    PageType int,
                    IndexLevel int,
                    NextPageFID int,
                    NextPagePID int,
                    prevPageFid int,
                    PrevPagePID int
                );

                insert #TmpIndex exec ('dbcc ind($WaitResourceDb,waittest,-1)')

                declare @pageid int
                select @pageid=PagePid from #TmpIndex where PageType=10
                select 'PAGE: '+convert(varchar(3),DB_ID())+':1:'+convert(varchar(15),@pageid)
            "
            $page = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB -Query $Pagesql).Column1
            $file = Get-DbaDbFile -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB | Where-Object TypeDescription -eq "ROWS"
            $results = Get-DbaWaitResource -SqlInstance $TestConfig.InstanceSingle -WaitResource $page
        }

        It "Should return databasename $WaitResourceDB" {
            $results.DatabaseName | Should -Be $WaitResourceDB
        }

        It "Should return physical filename" {
            $results.DataFilePath | Should -Be $file.PhysicalName
        }

        It "Should return the correct filename" {
            $results.DatafileName | Should -Be $file.LogicalName
        }

        It "Should return ObjectName waittest" {
            $results.ObjectName | Should -Be "waittest"
        }

        It "Should return the correct object type" {
            $results.ObjectType | Should -Be "USER_TABLE"
        }
    }

    Context "Deciphering a KEY WaitResource" {
        BeforeAll {
            $SqlKey = "
                create table keytest(
                    col1 int,
                    col2 varchar(5)
                )

                create clustered index idx_pester on keytest (col1)

                insert into keytest values (1,'bilbo')

                declare @hobt_id bigint
                select @hobt_id = hobt_id from sys.partitions where object_id=object_id('dbo.keytest')

                select 'KEY: '+convert(varchar(3),db_id())+':'+convert(varchar(30),@hobt_id)+' '+ %%lockres%% from keytest  where col1=1
            "
            $key = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB -Query $SqlKey).Column1
            $resultskey = Get-DbaWaitResource -SqlInstance $TestConfig.InstanceSingle -WaitResource $key -row
        }

        It "Should Return DatabaseName $WaitResourceDB" {
            $results
        }

        It "Should return databasename $WaitResourceDB" {
            $resultskey.DatabaseName | Should -Be $WaitResourceDB
        }

        It "Should return SchemaName dbo" {
            $resultskey.SchemaName | Should -Be "dbo"
        }

        It "Should return indexname is idx_pester" {
            $resultskey.IndexName | Should -Be "idx_pester"
        }

        It "Should return ObjectName keytest" {
            $resultskey.ObjectName | Should -Be "Keytest"
        }

        It "SHould return col1 is 1" {
            $resultskey.ObjectData.col1 | Should -Be 1
        }

        It "Should return col1 is bilbo" {
            $resultskey.ObjectData.col2 | Should -Be "bilbo"
        }
    }

    Context "When the instance cannot be reached" {
        BeforeAll {
            # Lower the connection timeout so the three failing connection attempts stay fast.
            $oldConnectionTimeout = Get-DbatoolsConfigValue -FullName sql.connection.timeout
            $null = Set-DbatoolsConfig -FullName sql.connection.timeout -Value 2
        }

        AfterAll {
            $null = Set-DbatoolsConfig -FullName sql.connection.timeout -Value $oldConnectionTimeout
        }

        It "Warns without eating an iteration of the caller's loop" {
            # The connection catch used to run Stop-Function -Continue in the process block, where no loop
            # encloses it - the continue escaped the command and consumed an iteration of this very loop, so
            # the counter stayed at zero (#10638).
            $loopCount = 0
            foreach ($i in 1..3) {
                $null = Get-DbaWaitResource -SqlInstance dbatoolsci-nohost -WaitResource "PAGE: 1:1:1" -WarningAction SilentlyContinue
                $loopCount++
            }
            $loopCount | Should -Be 3
            ($WarnVar -join " ") | Should -BeLike "*Failure*"
        }
    }

    Context "A KEY resource of a table with a special name" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB -Query "CREATE SCHEMA [odd's]]schema]"
            $oddKeyQuery = "
                CREATE TABLE [odd's]]schema].[odd's]]table] (col1 INT, col2 VARCHAR(5));
                CREATE CLUSTERED INDEX idx_odd ON [odd's]]schema].[odd's]]table] (col1);
                INSERT INTO [odd's]]schema].[odd's]]table] VALUES (1, 'frodo');
                DECLARE @hobt_id BIGINT;
                SELECT @hobt_id = hobt_id FROM sys.partitions WHERE object_id = OBJECT_ID(N'[odd''s]]schema].[odd''s]]table]');
                SELECT 'KEY: ' + CONVERT(VARCHAR(10), DB_ID()) + ':' + CONVERT(VARCHAR(30), @hobt_id) + ' ' + %%lockres%% AS waitresource FROM [odd's]]schema].[odd's]]table];"
            $oddKey = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB -Query $oddKeyQuery).waitresource

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should return the row" {
            $result = @(Get-DbaWaitResource -SqlInstance $TestConfig.InstanceSingle -WaitResource $oddKey -Row)
            $WarnVar | Should -BeNullOrEmpty
            $result | Should -HaveCount 1
            $result[0].ObjectName | Should -BeExactly "odd's]table"
            $result[0].ObjectData.col2 | Should -Be "frodo"
        }
    }

    Context "A PAGE resource that belongs to no object" {
        It "Should warn that the object is not found" {
            # Page 1 of a file holds the free space information, its object is not in sys.all_objects
            $freeSpacePage = "PAGE: $((Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $WaitResourceDB).ID):1:1"
            $result = Get-DbaWaitResource -SqlInstance $TestConfig.InstanceSingle -WaitResource $freeSpacePage -WarningAction SilentlyContinue
            "$WarnVar" | Should -BeLike "*Object could not be found*"
            $result.DatabaseName | Should -Be $WaitResourceDB
            $result.ObjectName | Should -BeNullOrEmpty
        }
    }
}
