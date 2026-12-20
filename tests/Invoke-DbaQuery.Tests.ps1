#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Invoke-DbaQuery",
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
                "Query",
                "QueryTimeout",
                "File",
                "SqlObject",
                "As",
                "SqlParameter",
                "AppendServerInstance",
                "MessagesToOutput",
                "InputObject",
                "ReadOnly",
                "EnableException",
                "CommandType",
                "NoExec",
                "QuotedIdentifier",
                "AppendConnectionString"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
    Context "Validate alias" {
        It "Should contain the alias: ivq" {
            (Get-Alias ivq) | Should -Not -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb
        $null = $db.Query("CREATE PROCEDURE dbo.dbatoolsci_procedure_example @p1 [INT] = 0 AS BEGIN SET NOCOUNT OFF; SELECT TestColumn = @p1; END")

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        try {
            $null = $db.Query("DROP PROCEDURE dbo.dbatoolsci_procedure_example")
            $null = $db.Query("DROP PROCEDURE dbo.my_proc")
            $null = $db.Query("DROP PROCEDURE dbo.usp_Insertsomething")
            $null = $db.Query("DROP TYPE dbo.dbatools_tabletype")
        } catch {
            $null = 1
        }
        Remove-Item ".\hellorelative.sql" -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    It "supports pipable instances" {
        $results = $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 | Invoke-DbaQuery -Database tempdb -Query "Select 'hello' as TestColumn"
        foreach ($result in $results) {
            $result.TestColumn | Should -Be 'hello'
        }
    }
    It "supports parameters" {
        $sqlParams = @{ testvalue = 'hello' }
        $results = $TestConfig.InstanceMulti1 | Invoke-DbaQuery -Database tempdb -Query "Select @testvalue as TestColumn" -SqlParameters $sqlParams
        foreach ($result in $results) {
            $result.TestColumn | Should -Be 'hello'
        }
    }
    It "supports AppendServerInstance" {
        $conn1 = Connect-DbaInstance $TestConfig.InstanceMulti1
        $conn2 = Connect-DbaInstance $TestConfig.InstanceMulti2
        $serverInstances = $conn1.Name, $conn2.Name
        $results = $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 | Invoke-DbaQuery -Database tempdb -Query "Select 'hello' as TestColumn" -AppendServerInstance
        foreach ($result in $results) {
            $result.ServerInstance | Should -Not -Be Null
            $result.ServerInstance | Should -BeIn $serverInstances
        }
    }
    It "supports pipable databases" {
        $dbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Database tempdb
        $results = $dbs | Invoke-DbaQuery -Query "Select 'hello' as TestColumn, DB_NAME() as dbname"
        foreach ($result in $results) {
            $result.TestColumn | Should -Be 'hello'
        }
        'tempdb' | Should -BeIn $results.dbname
    }
    It "stops when piped databases and -Database" {
        $dbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2
        { $dbs | Invoke-DbaQuery -Query "Select 'hello' as TestColumn, DB_NAME() as dbname" -Database tempdb -EnableException } | Should -Throw "You can't*"
    }
    It "supports reading files" {
        $testPath = "TestDrive:\dbasqlquerytest.txt"
        Set-Content $testPath -Value "Select 'hello' as TestColumn, DB_NAME() as dbname"
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -File $testPath
        foreach ($result in $results) {
            $result.TestColumn | Should -Be 'hello'
        }
        'tempdb' | Should -BeIn $results.dbname
    }
    It "supports reading entire directories, just *.sql" {
        $testPath = "TestDrive:\"
        Set-Content "$testPath\dbasqlquerytest.sql" -Value "Select 'hello' as TestColumn, DB_NAME() as dbname"
        Set-Content "$testPath\dbasqlquerytest2.sql" -Value "Select 'hello2' as TestColumn, DB_NAME() as dbname"
        Set-Content "$testPath\dbasqlquerytest2.txt" -Value "Select 'hello3' as TestColumn, DB_NAME() as dbname"
        $pathinfo = Get-Item $testpath
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -File $pathinfo
        'hello' | Should -BeIn $results.TestColumn
        'hello2' | Should -BeIn $results.TestColumn
        'hello3' | Should -Not -BeIn $results.TestColumn
        'tempdb' | Should -BeIn $results.dbname

    }
    It "supports http files" {
        $cleanup = "IF EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[CommandLog]') AND type in (N'U')) DROP TABLE [dbo].[CommandLog]"
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $cleanup
        $CloudQuery = 'https://raw.githubusercontent.com/dataplat/appveyor-lab/master/sql2016-startup/ola/CommandLog.sql'
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -File $CloudQuery
        $check = "SELECT name FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[CommandLog]') AND type in (N'U')"
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $check
        $results.Name | Should -Be 'CommandLog'
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $cleanup
    }
    It "supports smo objects" {
        $cleanup = "IF EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[CommandLog]') AND type in (N'U')) DROP TABLE [dbo].[CommandLog]"
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Database tempdb -Query $cleanup
        $CloudQuery = 'https://raw.githubusercontent.com/dataplat/appveyor-lab/master/sql2016-startup/ola/CommandLog.sql'
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -File $CloudQuery
        $smoobj = Get-DbaDbTable -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb | Where-Object Name -EQ 'CommandLog'
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Database tempdb -SqlObject $smoobj
        $check = "SELECT name FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[CommandLog]') AND type in (N'U')"
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Database tempdb -Query $check
        $results.Name | Should -Be 'CommandLog'
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Database tempdb -Query $cleanup
    }
    <#
    It "supports loose objects (with SqlInstance and database props)" {
        $dbs = Get-DbaDbState -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2
        $results = $dbs | Invoke-DbaQuery -Query "Select 'hello' as TestColumn, DB_NAME() as dbname"
        foreach ($result in $results) {
            $result.TestColumn | Should -Be 'hello'
        }
    }    #>
    It "supports queries with GO statements" {
        $Query = @'
SELECT DB_NAME() as dbname
GO
SELECT @@servername as dbname
'@
        $results = $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 | Invoke-DbaQuery -Database tempdb -Query $Query
        $results.dbname -contains 'tempdb' | Should -Be $true
    }
    It "streams correctly 'messages' with Verbose" {
        $query = @'
        DECLARE @time char(19)
        PRINT 'stmt_1|PRINT start|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        SET @time= CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        RAISERROR ('stmt_2|RAISERROR before WITHOUT NOWAIT|%s', 0, 1, @time)
        WAITFOR DELAY '00:00:01'
        PRINT 'stmt_3|PRINT after the first delay|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        SET @time= CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        RAISERROR ('stmt_4|RAISERROR with NOWAIT|%s', 0, 1, @time) WITH NOWAIT
        WAITFOR DELAY '00:00:01'
        PRINT 'stmt_5|PRINT after the second delay|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        SELECT 'hello' AS TestColumn
        WAITFOR DELAY '00:00:01'
        PRINT 'stmt_6|PRINT end|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
'@
        $results = @()
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $query -Verbose 4>&1 | ForEach-Object {
            $results += [PSCustomObject]@{
                FiredAt = (Get-Date).ToUniversalTime()
                Out     = $PSItem
            }
        }
        $results.Length | Should -Be 7 # 6 'messages' plus the actual resultset
        ($results | ForEach-Object { Get-Date -Date $PSItem.FiredAt -Format s } | Get-Unique).Count | Should -Not -Be 1 # the first WITH NOWAIT (stmt_4) and after
        #($results[0..3]  | ForEach-Object { Get-Date -Date $PSItem.FiredAt -f s } | Get-Unique).Count | Should -Be 1 # everything before stmt_4 is fired at the same time
        #$parsedstmt_1 = Get-Date -Date $results[0].Out.Message.split('|')[2]
        #(Get-Date -Date (Get-Date -Date $parsedstmt_1).AddSeconds(3) -f s) | Should -Be (Get-Date -Date $results[0].FiredAt -f s) # stmt_1 is fired 3 seconds after the logged date
        #$parsedstmt_4 = Get-Date -Date $results[3].Out.Message.split('|')[2]
        #(Get-Date -Date (Get-Date -Date $parsedstmt_4) -f s) | Should -Be (Get-Date -Date $results[0].FiredAt -f s) # stmt_4 is fired at the same time the logged date is
    }
    It "streams correctly 'messages' with MessagesToOutput" {
        $query = @'
        DECLARE @time char(19)
        PRINT 'stmt_1|PRINT start|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        SET @time= CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        RAISERROR ('stmt_2|RAISERROR before WITHOUT NOWAIT|%s', 0, 1, @time)
        WAITFOR DELAY '00:00:01'
        PRINT 'stmt_3|PRINT after the first delay|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        SET @time= CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        RAISERROR ('stmt_4|RAISERROR with NOWAIT|%s', 0, 1, @time) WITH NOWAIT
        WAITFOR DELAY '00:00:01'
        PRINT 'stmt_5|PRINT after the second delay|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
        SELECT 'hello' AS TestColumn
        WAITFOR DELAY '00:00:01'
        PRINT 'stmt_6|PRINT end|' + CONVERT(VARCHAR(19), GETUTCDATE(), 126)
'@
        $results = @()
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $query -MessagesToOutput | ForEach-Object {
            $results += [PSCustomObject]@{
                FiredAt = (Get-Date).ToUniversalTime()
                Out     = $PSItem
            }
        }
        $results.Length | Should -Be 7 # 6 'messages' plus the actual resultset
        ($results | ForEach-Object { Get-Date -Date $PSItem.FiredAt -Format s } | Get-Unique).Count | Should -Not -Be 1 # the first WITH NOWAIT (stmt_4) and after
    }
    It "Executes stored procedures with parameters" {
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "dbatoolsci_procedure_example" -SqlParameters @{ p1 = 1 } -CommandType StoredProcedure
        $results.TestColumn | Should -Be 1
    }
    It "Executes script file with a relative path (see #6184)" {
        Set-Content -Path ".\hellorelative.sql" -Value "Select 'hello' as TestColumn, DB_NAME() as dbname"
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -File ".\hellorelative.sql"
        foreach ($result in $results) {
            $result.TestColumn | Should -Be 'hello'
        }
        'tempdb' | Should -BeIn $results.dbname
    }
    It "supports multiple datatables also as array of PSObjects (see #6921)" {
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "select 1 as a union all select 2 union all select 3; select 4 as b, 5 as c union all select 6, 7;" -As PSObjectArray
        $results.Count | Should -Be 2
        $results[0].Count | Should -Be 3
        $results[0][0].a | Should -Be 1
        $results[1].Count | Should -Be 2
        $results[1][0].b | Should -Be 4
        $results[1][1].c | Should -Be 7
    }
    It "supports multiple datatables also as PSObjects (see #6921)" {
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "select 1 as a union all select 2 union all select 3; select 4 as b, 5 as c union all select 6, 7;" -As PSObject
        $results.Count | Should -Be 5
        $results[0].a | Should -Be 1
        $results[3].b | Should -Be 4
        $results[4].c | Should -Be 7
    }

    It "supports using SqlParameters as Microsoft.Data.SqlClient.SqlParameter (#7434)" {
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "CREATE OR ALTER PROC [dbo].[my_proc]
                    @json_result nvarchar(max) output
                AS
                BEGIN
                set @json_result = (
                    select 'sample' as 'example'
                    for json path, without_array_wrapper
                );
                END"
        $output = New-DbaSqlParameter -ParameterName json_result -SqlDbType NVarChar -Size -1 -Direction Output
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -CommandType StoredProcedure -Query my_proc -SqlParameters $output
        $output.Value | Should -Be '{"example":"sample"}'
    }

    It "supports using multiple and mixed params, even with different names (#7434)" {
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "CREATE OR ALTER PROCEDURE usp_Insertsomething
    @somevalue varchar(10),
    @newid varchar(50) OUTPUT
        AS
        BEGIN
            SELECT 'fixedval' as somevalue, @somevalue as 'input param'
            SELECT @newid = '12345'
        END"
        $outparam = New-DbaSqlParameter -Direction Output -Size -1
        $sqlparams = @{
            'newid'     = $outparam
            'somevalue' = 'asd'
        }
        $result = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "EXEC usp_Insertsomething @somevalue, @newid output" -SqlParameters $sqlparams
        $outparam.Value | Should -Be '12345'
        $result.'input param' | Should -Be 'asd'
        $result.somevalue | Should -Be 'fixedval'
    }

    It "supports using the same parameters multiple times (#9217)" {
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "CREATE OR ALTER PROCEDURE usp_Insertsomething
    @somevalue varchar(10),
    @newid varchar(50) OUTPUT
        AS
        BEGIN
            SELECT 'fixedval' as somevalue, @somevalue as 'input param'
            SELECT @newid = '12345'
        END"
        $inparam = New-DbaSqlParameter -ParameterName 'somevalue' -SqlDbType VarChar -Value 'example'
        $outparam = New-DbaSqlParameter -Direction Output -Size -1
        $sqlparams = @{
            'newid'     = $outparam
            'somevalue' = $inparam
        }
        $result1 = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "EXEC usp_Insertsomething @somevalue, @newid output" -SqlParameters $sqlparams
        $outparam.Value | Should -Be '12345'
        $result1.'input param' | Should -Be 'example'
        $result1.somevalue | Should -Be 'fixedval'

        $result2 = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "EXEC usp_Insertsomething @somevalue, @newid output" -SqlParameters $sqlparams
        $outparam.Value | Should -Be '12345'
        $result2.'input param' | Should -Be 'example'
        $result2.somevalue | Should -Be 'fixedval'
    }

    It "supports complex types, such as datatables (#7434)" {
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "
IF NOT EXISTS (SELECT * FROM sys.types WHERE name = N'dbatools_tabletype')
CREATE TYPE dbatools_tabletype AS TABLE(
    somestring varchar(50),
    somedate datetime2(7)
)
GO
CREATE OR ALTER PROCEDURE usp_Insertsomething
    @sometable dbatools_tabletype READONLY,
    @newid varchar(50) OUTPUT
AS
BEGIN
    SELECT * FROM @sometable ORDER BY somestring
    SELECT @newid = '12345'
END"
        $outparam = New-DbaSqlParameter -Direction Output -Size -1
        $inparam = @()
        $inparam += [PSCustomObject]@{
            somestring = 'string1'
            somedate   = '2021-07-15T01:02:00'
        }
        $inparam += [PSCustomObject]@{
            somestring = 'string2'
            somedate   = '2021-07-15T02:03:00'
        }
        $sqlparams = @{
            'newid'     = $outparam
            'sometable' = New-DbaSqlParameter -SqlDbType structured -Value (ConvertTo-DbaDataTable -InputObject $inparam) -TypeName 'dbatools_tabletype'
        }
        $result = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "EXEC usp_Insertsomething @sometable, @newid output" -SqlParameters $sqlparams
        $outparam.Value | Should -Be '12345'
        $result.Count | Should -Be 2
        $result[0].somestring | Should -Be 'string1'
        (Get-Date -Date $result[1].somedate -f 'yyyy-MM-ddTHH:mm:ss') | Should -Be '2021-07-15T02:03:00'
    }

    It "support NOEXEC mode" {
        $result = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "SELECT 1" -NoExec
        $result | Should -BeNullOrEmpty
        #for multiple batches, too
        $q = @'
SELECT 1
GO
SELECT 2
'@
        $result = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $q -NoExec
        $result | Should -BeNullOrEmpty

        { Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "SELEC p FROM c" -NoExec -EnableException } | Should -Throw "Incorrect syntax near 'SELEC'."
    }

    It "supports QuotedIdentifier for filtered index compatibility" {
        # Create table with filtered index that requires QUOTED_IDENTIFIER ON
        $tableName = "dbatoolsci_TestFiltered_$(Get-Random)"
        $setupQuery = @"
IF OBJECT_ID('tempdb.dbo.$tableName') IS NOT NULL DROP TABLE dbo.$tableName;
CREATE TABLE dbo.$tableName (Id INT PRIMARY KEY, Name VARCHAR(100), IsDeleted BIT DEFAULT 0);
CREATE INDEX IX_Filtered ON dbo.$tableName(Name) WHERE IsDeleted = 0;
"@
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $setupQuery

        # Insert with QuotedIdentifier should succeed
        $splatInsert = @{
            SqlInstance      = $TestConfig.InstanceMulti1
            Database         = "tempdb"
            Query            = "INSERT INTO dbo.$tableName (Id, Name) VALUES (1, 'Test'); SELECT COUNT(*) as cnt FROM dbo.$tableName;"
            QuotedIdentifier = $true
        }
        $result = Invoke-DbaQuery @splatInsert
        $result.cnt | Should -Be 1

        # Cleanup
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query "DROP TABLE dbo.$tableName"
    }

    It "supports dropping temp objects (#8472)" {
        $sql = "CREATE PROC #DropStatistics
                AS
                SELECT 1
                GO
                drop procedure #DropStatistics
                go"
        { Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -Query $sql -EnableException } | Should -Not -Throw
    }

    It "supports geography types (#8541)" {
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query "select cast(null as geometry)"
        $results.Column1 | Should -Be "Null"
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query "select cast(null as geography)"
        $results.Column1 | Should -Be "Null"
        $results = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query "select cast(null as hierarchyid)"
        $results.Column1 | Should -Be "NULL"
    }

    Context "The connection is only reused when it is on the requested database (#10554)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $movedServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -NonPooledConnection
            $movedOwnSpid = $movedServer.ConnectionContext.ExecuteScalar("SELECT @@SPID")

            # As long as the connection is still on tempdb, it is reused.
            $reusedSpid = Invoke-DbaQuery -SqlInstance $movedServer -Database tempdb -Query "SELECT @@SPID AS spid" -As SingleValue

            # A USE moves the connection to another database. ConnectionContext.DatabaseName still says tempdb,
            # only ConnectionContext.CurrentDatabase knows that the connection is on master now.
            $null = $movedServer.ConnectionContext.ExecuteNonQuery("USE [master]")
            $movedDatabase = Invoke-DbaQuery -SqlInstance $movedServer -Database tempdb -Query "SELECT DB_NAME() AS dbname" -As SingleValue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $movedServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reuses the connection while it is on the requested database" {
            $reusedSpid | Should -Be $movedOwnSpid
        }

        It "runs in the requested database after the connection was moved away from it" {
            $movedDatabase | Should -Be "tempdb"
        }
    }

    Context "Connections that were passed in are not closed (#10554)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -NonPooledConnection
            $null = $callerServer.ConnectionContext.ExecuteNonQuery("CREATE TABLE #dbatoolsci_marker (id INT)")

            # Naming the database the connection is already on is enough to take the path where the connection of the caller used to be closed.
            $null = Invoke-DbaQuery -SqlInstance $callerServer -Database master -Query "SELECT 1"

            # Every call with a string opens and closes a connection of its own, so we count the sessions to see that they are still closed.
            $counterServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
            $splatCountSessions = @{
                SqlInstance  = $counterServer
                Query        = "SELECT COUNT(*) FROM sys.dm_exec_sessions WHERE program_name = @clientName"
                SqlParameter = @{ clientName = Get-DbatoolsConfigValue -FullName sql.connection.clientname }
                As           = "SingleValue"
            }
            $sessionsBefore = Invoke-DbaQuery @splatCountSessions
            foreach ($run in 1..5) {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query "SELECT 1"
            }
            $sessionsAfter = Invoke-DbaQuery @splatCountSessions

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer, $counterServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "leaves the connection of the caller open" {
            $callerServer.ConnectionContext.IsOpen | Should -BeTrue
        }

        It "leaves the session of the caller intact, so the temp table is still there" {
            { $callerServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM #dbatoolsci_marker") } | Should -Not -Throw
        }

        It "still closes the connections it opens itself (#6210)" {
            # We allow for a little noise, because the tab expansion of dbatools connects in the background as well.
            ($sessionsAfter - $sessionsBefore) | Should -BeLessThan 5
        }
    }

    Context "Connections it opens are closed when the query fails (#10659)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The command opens a non-pooled connection per instance and used to close it only after a
            # successful execution: a failing query left the session behind, both when the failure was
            # a warning and when it was thrown. Non-pooled connections are the ones nothing else cleans up.
            # Count the sessions through a server object opened once, because a per-call counting command
            # would open connections of its own, and only the sessions of this process, so a second test
            # run on the same instance cannot disturb the count.
            $countServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -NonPooledConnection
            # Only the sessions that logged in after the start of a round are counted. In a full run this process
            # holds pooled sessions of earlier tests, and the pool closes idle ones at any time, so a count of all
            # sessions of the process, or of the sleeping ones, also moves while the command does nothing wrong.
            # A session the command closed can take a moment to go away on the server, so the count is retried for
            # up to ten seconds; a session it left behind stays.
            $getNewSessionCount = {
                param($Since)
                $newSessionQuery = @"
SELECT COUNT(*)
FROM sys.dm_exec_sessions
WHERE host_process_id = $PID
  AND session_id <> @@spid
  AND login_time > CONVERT(datetime2, '$Since', 121)
"@
                $waitUntil = (Get-Date).AddSeconds(10)
                do {
                    $newSessionCount = $countServer.ConnectionContext.ExecuteScalar($newSessionQuery)
                    if ($newSessionCount -eq 0) {
                        break
                    }
                    Start-Sleep -Milliseconds 500
                } while ((Get-Date) -lt $waitUntil)
                $newSessionCount
            }
            $serverTimeQuery = "SELECT CONVERT(varchar(27), SYSDATETIME(), 121)"
            # A division by zero fails the batch with severity 16, so the execution throws.
            $failingQuery = "SELECT 1 / 0 AS DbatoolsciFails"

            # One warm-up call so the background connections of the tab expansion exist before the baseline.
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query "SELECT 1 AS Warmup"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # And one call of each failing form, so that a connection either form opens on first use is older than the rounds.
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query $failingQuery -WarningAction SilentlyContinue
            try {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query $failingQuery -EnableException
            } catch {
                $null = $PSItem
            }

            $roundStart = $countServer.ConnectionContext.ExecuteScalar($serverTimeQuery)
            foreach ($i in 1..3) {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query $failingQuery -WarningAction SilentlyContinue
            }
            $warningsAfterWarn = $WarnVar
            $newSessionsAfterWarn = & $getNewSessionCount $roundStart

            $roundStart = $countServer.ConnectionContext.ExecuteScalar($serverTimeQuery)
            foreach ($i in 1..3) {
                try {
                    $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti1 -Query $failingQuery -EnableException
                } catch {
                    $null = $PSItem
                }
            }
            $newSessionsAfterThrow = & $getNewSessionCount $roundStart
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $countServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "warns about the failed execution" {
            $warningsAfterWarn | Should -Not -BeNullOrEmpty
            @($warningsAfterWarn) -join " " | Should -BeLike "*Failed during execution*"
        }

        It "leaves no session behind when the failure is a warning" {
            $newSessionsAfterWarn | Should -Be 0
        }

        It "leaves no session behind when the failure is thrown" {
            $newSessionsAfterThrow | Should -Be 0
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Databases whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaDatabase, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "When the database is named in another case on an instance that is not case sensitive" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A non-pooled connection keeps its session, so the spid shows whether a query ran on it. The connection is
            # opened with the name in upper case and is on the same database as the name in lower case.
            $splatOtherCaseConnection = @{
                SqlInstance         = $TestConfig.InstanceMulti1
                Database            = "TEMPDB"
                NonPooledConnection = $true
            }
            $otherCaseServer = Connect-DbaInstance @splatOtherCaseConnection
            $otherCaseSpid = $otherCaseServer.ConnectionContext.ExecuteScalar("SELECT @@SPID")
            $splatOtherCaseQuery = @{
                SqlInstance = $otherCaseServer
                Database    = "tempdb"
                Query       = "SELECT @@SPID AS spid"
                As          = "SingleValue"
            }
            $otherCaseNamedSpid = Invoke-DbaQuery @splatOtherCaseQuery
            $otherCasePipedSpid = $otherCaseServer.Databases | Where-Object Name -eq "tempdb" | Invoke-DbaQuery -Query "SELECT @@SPID AS spid" -As SingleValue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $otherCaseServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reuses the connection for -Database" {
            $otherCaseNamedSpid | Should -Be $otherCaseSpid
        }

        It "reuses the connection for a piped database" {
            $otherCasePipedSpid | Should -Be $otherCaseSpid
        }
    }

    Context "When a piped database is not the database of the open connection of its server" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A server built from an open SqlConnection without pooling to master, and tempdb piped to the command, which then
            # makes connections of its own for tempdb. Without pooling, a connection that nothing closed keeps its session, so
            # the sessions of the program of that connection besides its own are counted after every query, the failing ones
            # included, with a lean query that gives the garbage collector no reason to run.
            $pipeProgram = "dbatoolsci_pipe_$(Get-Random)"
            $pipeTemplate = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -Database master
            $pipeBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder -ArgumentList $pipeTemplate.ConnectionContext.ConnectionString
            $pipeBuilder["Pooling"] = $false
            $pipeBuilder["Application Name"] = $pipeProgram
            $pipeConnection = New-Object Microsoft.Data.SqlClient.SqlConnection -ArgumentList $pipeBuilder.ConnectionString
            $pipeConnection.Open()
            $pipeServer = Connect-DbaInstance -SqlInstance $pipeConnection
            $pipeSpid = $pipeServer.ConnectionContext.ExecuteScalar("SELECT @@SPID")
            $pipeCounter = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
            $pipeLeftQuery = "SELECT COUNT(*) AS sessions FROM sys.dm_exec_sessions WHERE program_name = N'$pipeProgram' AND session_id <> $pipeSpid"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $pipeDatabases = @()
            $pipeCounts = @()
            $pipeFailWarnings = @()
            foreach ($pipeCycle in 1..3) {
                $pipeDatabases += $pipeServer.Databases["tempdb"] | Invoke-DbaQuery -Query "SELECT DB_NAME() AS dbname" -As SingleValue
                Start-Sleep -Milliseconds 300
                $pipeCounts += $pipeCounter.Query($pipeLeftQuery).sessions
                $null = $pipeServer.Databases["tempdb"] | Invoke-DbaQuery -Query "SELECT 1/0 AS fails" -WarningAction SilentlyContinue
                $pipeFailWarnings += @($WarnVar)
                Start-Sleep -Milliseconds 300
                $pipeCounts += $pipeCounter.Query($pipeLeftQuery).sessions
            }
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if ($pipeConnection) {
                $pipeConnection.Close()
                $pipeConnection.Dispose()
            }
            $null = $pipeTemplate, $pipeCounter | Where-Object { $null -ne $PSItem } | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs the queries in the piped database" {
            @($pipeDatabases).Count | Should -Be 3
            @($pipeDatabases | Where-Object { $PSItem -ne "tempdb" }).Count | Should -Be 0
            @($pipeFailWarnings).Count | Should -Be 3
        }

        It "leaves no more sessions behind with every query, the failing ones included" {
            # Every query has to leave the same number of sessions, not just the first and the last.
            ($pipeCounts | Select-Object -Unique).Count | Should -Be 1
            $pipeCounts[-1] | Should -BeLessOrEqual 1
        }

        It "leaves the connection of the caller open on its database" {
            $pipeConnection.State | Should -Be "Open"
            $pipeServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()") | Should -Be "master"
        }
    }

    Context "When databases differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperDb = "dbatoolsci_CaseQuery_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive")

            # The file names follow the database name, and the file system ignores case. So the second database gets a name
            # of its own first and is then renamed.
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csUpperDb
            $null = New-DbaDatabase -SqlInstance $csServer -Name "$($csLowerDb)_tmp"
            $null = $csServer.Query("ALTER DATABASE [$($csLowerDb)_tmp] MODIFY NAME = [$csLowerDb]")

            $csCaller = Connect-DbaInstance -SqlInstance $csInstance -Database $csLowerDb
            $splatCaseQuery = @{
                SqlInstance = $csCaller
                Database    = $csUpperDb
                Query       = "SELECT DB_NAME() AS dbname"
                As          = "SingleValue"
            }
            $csNamedDatabase = Invoke-DbaQuery @splatCaseQuery
            $csPipedDatabase = $csCaller.Databases | Where-Object { $PSItem.Name -ceq $csUpperDb } | Invoke-DbaQuery -Query "SELECT DB_NAME() AS dbname" -As SingleValue

            # A server built from an open SqlConnection of the caller to the other database. Copy() of an open connection is an
            # open connection of its own, so the query for a piped database must close the connections it makes. Without
            # pooling, a connection that nothing closed keeps its session until the garbage collector finalizes it, which a
            # pooled one hides; the pool may still keep one session for the database. So the sessions of the program of the
            # caller besides its own are counted after every query, with a lean query that gives the collector no reason to
            # run, and their number must not grow.
            $csPipeProgram = "dbatoolsci_casepipe_$csRandom"
            $csPipeTemplate = Connect-DbaInstance -SqlInstance $csInstance -Database $csLowerDb
            $csPipeBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder -ArgumentList $csPipeTemplate.ConnectionContext.ConnectionString
            $csPipeBuilder["Pooling"] = $false
            $csPipeBuilder["Application Name"] = $csPipeProgram
            $csPipeConnection = New-Object Microsoft.Data.SqlClient.SqlConnection -ArgumentList $csPipeBuilder.ConnectionString
            $csPipeConnection.Open()
            $csPipeServer = Connect-DbaInstance -SqlInstance $csPipeConnection
            $csPipeSpid = $csPipeServer.ConnectionContext.ExecuteScalar("SELECT @@SPID")
            $csPipeLeftQuery = "SELECT COUNT(*) AS sessions FROM sys.dm_exec_sessions WHERE program_name = N'$csPipeProgram' AND session_id <> $csPipeSpid"
            $csPipeDatabases = @()
            $csPipeCounts = @()
            foreach ($csPipeCycle in 1..5) {
                $csPipeDatabases += $csPipeServer.Databases | Where-Object { $PSItem.Name -ceq $csUpperDb } | Invoke-DbaQuery -Query "SELECT DB_NAME() AS dbname" -As SingleValue
                # The session of a closed connection vanishes from the server a moment after the close.
                Start-Sleep -Milliseconds 300
                $csPipeCounts += $csServer.Query($csPipeLeftQuery).sessions
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if ($csPipeConnection) {
                $csPipeConnection.Close()
                $csPipeConnection.Dispose()
            }
            $null = $csPipeTemplate | Where-Object { $null -ne $PSItem } | Disconnect-DbaInstance
            $null = $csCaller | Where-Object { $null -ne $PSItem } | Disconnect-DbaInstance
            # Remove-DbaDatabase ends the sessions that the connection pool still keeps in the databases.
            $null = Get-DbaDatabase -SqlInstance $csServer -Database $csUpperDb, $csLowerDb, "$($csLowerDb)_tmp" | Remove-DbaDatabase

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "runs the query for -Database in the database of the name given" {
            $csNamedDatabase | Should -BeExactly $csUpperDb
        }

        It "runs the query for a piped database in that database" {
            $csPipedDatabase | Should -BeExactly $csUpperDb
        }

        It "leaves the server object of the caller on its own database" {
            $csCaller.ConnectionContext.ExecuteScalar("SELECT DB_NAME()") | Should -BeExactly $csLowerDb
        }

        It "runs repeated queries for a piped database from an open SqlConnection without leaving sessions behind" {
            @($csPipeDatabases).Count | Should -Be 5
            @($csPipeDatabases | Where-Object { $PSItem -cne $csUpperDb }).Count | Should -Be 0
            # Every query has to leave the same number of sessions, not just the first and the last.
            ($csPipeCounts | Select-Object -Unique).Count | Should -Be 1
            $csPipeCounts[-1] | Should -BeLessOrEqual 1
            $csPipeConnection.State | Should -Be "Open"
            $csPipeServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()") | Should -BeExactly $csLowerDb
        }
    }
}