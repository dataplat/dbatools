#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Copy-DbaSystemDbUserObject",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Source",
                "SourceSqlCredential",
                "Destination",
                "DestinationSqlCredential",
                "Force",
                "Classic",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        #Function Scripts roughly From https://docs.microsoft.com/en-us/sql/t-sql/statements/create-function-transact-sql
        #Rule Scripts roughly from https://docs.microsoft.com/en-us/sql/t-sql/statements/create-rule-transact-sql
        $Function = @"
CREATE FUNCTION dbo.dbatoolscs_ISOweek (@DATE datetime)
RETURNS int
WITH EXECUTE AS CALLER
AS
BEGIN
     DECLARE @ISOweek int;
     SET @ISOweek= DATEPART(wk,@DATE)+1
          -DATEPART(wk,CAST(DATEPART(yy,@DATE) as CHAR(4))+'0104');
--Special cases: Jan 1-3 may belong to the previous year
     IF (@ISOweek=0)
          SET @ISOweek=dbo.dbatoolscs_ISOweek(CAST(DATEPART(yy,@DATE)-1
               AS CHAR(4))+'12'+ CAST(24+DATEPART(DAY,@DATE) AS CHAR(2)))+1;
--Special case: Dec 29-31 may belong to the next year
     IF ((DATEPART(mm,@DATE)=12) AND
          ((DATEPART(dd,@DATE)-DATEPART(dw,@DATE))>= 28))
          SET @ISOweek=1;
     RETURN(@ISOweek);
END;
GO
SET DATEFIRST 1;
SELECT dbo.dbatoolscs_ISOweek(CONVERT(DATETIME,'12/26/2004',101)) AS 'ISO Week';
"@
        $TableFunction = @"
CREATE FUNCTION dbo.dbatoolsci_TableFunction (@pid int)
RETURNS TABLE
AS
RETURN
(
    select spid,kpid,blocked,waittype,waittime,lastwaittype,waitresource,dbid,uid,cpu,physical_io
    from sys.sysprocesses where spid = @pid
);
GO
"@
        $Rule = @"
CREATE RULE dbo.dbatoolsci_range_rule
AS
@range>= 1000 AND @range <20000;
"@
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query $Function
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query $TableFunction
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query $Rule
    }

    AfterAll {
        $cleanupQuery = @"
IF OBJECT_ID('dbo.dbatoolscs_ISOweek') IS NOT NULL DROP FUNCTION dbo.dbatoolscs_ISOweek;
IF OBJECT_ID('dbo.dbatoolsci_TableFunction') IS NOT NULL DROP FUNCTION dbo.dbatoolsci_TableFunction;
IF OBJECT_ID('dbo.dbatoolsci_range_rule') IS NOT NULL DROP RULE dbo.dbatoolsci_range_rule;
"@
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Query $cleanupQuery
    }

    Context "When copying objects to another instance" {
        It "Should execute successfully with default parameters" {
            $results = Copy-DbaSystemDbUserObject -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2
            $results | Should -Not -BeNullOrEmpty
        }

        It "Should execute successfully with -Classic parameter" {
            $results = Copy-DbaSystemDbUserObject -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Classic
            # The Classic mode returns no output, the $null of every executed statement used to end up here
            @($results).Count | Should -Be 0
        }

        It "Should execute successfully with -Force parameter" {
            $results = Copy-DbaSystemDbUserObject -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Force
            $results | Should -Not -BeNullOrEmpty
        }
    }

    Context "When a function has a special name or the name of a function in another schema" {
        BeforeAll {
            $dropFunctions = @"
IF OBJECT_ID('dbo.[dbatoolsci_it''s]]odd]') IS NOT NULL DROP FUNCTION dbo.[dbatoolsci_it's]]odd];
IF OBJECT_ID('guest.dbatoolsci_same') IS NOT NULL DROP FUNCTION guest.dbatoolsci_same;
IF OBJECT_ID('dbo.dbatoolsci_same') IS NOT NULL DROP FUNCTION dbo.dbatoolsci_same;
"@
        }

        BeforeEach {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Database msdb -Query $dropFunctions

            # The source has the function in the schema guest, the destination has one of its own in the schema dbo
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database msdb -Query "CREATE FUNCTION dbo.[dbatoolsci_it's]]odd] () RETURNS int AS BEGIN RETURN 1 END"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database msdb -Query "CREATE FUNCTION guest.dbatoolsci_same () RETURNS int AS BEGIN RETURN 2 END"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query "CREATE FUNCTION dbo.dbatoolsci_same () RETURNS int AS BEGIN RETURN 99 END"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Database msdb -Query $dropFunctions -EnableException
        }

        It "Copies the function although the destination has one with the same name in another schema" {
            $results = Copy-DbaSystemDbUserObject -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2
            ($results | Where-Object Name -eq "[guest].[dbatoolsci_same]").Status | Should -Be "Successful"
            $values = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query "SELECT guest.dbatoolsci_same() AS GuestValue, dbo.dbatoolsci_same() AS DboValue"
            $values.GuestValue | Should -Be 2
            $values.DboValue | Should -Be 99
        }

        It "Replaces only the function of the same schema with -Force" {
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query "CREATE FUNCTION guest.dbatoolsci_same () RETURNS int AS BEGIN RETURN 98 END"
            $results = Copy-DbaSystemDbUserObject -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Force
            ($results | Where-Object Name -eq "[guest].[dbatoolsci_same]").Status | Should -Be "Successful"
            $values = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query "SELECT guest.dbatoolsci_same() AS GuestValue, dbo.dbatoolsci_same() AS DboValue"
            $values.GuestValue | Should -Be 2
            $values.DboValue | Should -Be 99
        }

        It "Replaces a function with a special name with -Force" {
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query "CREATE FUNCTION dbo.[dbatoolsci_it's]]odd] () RETURNS int AS BEGIN RETURN 98 END"
            $results = Copy-DbaSystemDbUserObject -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Force
            ($results | Where-Object Name -eq "[dbo].[dbatoolsci_it's]]odd]").Status | Should -Be "Successful"
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query "SELECT dbo.[dbatoolsci_it's]]odd]()" -As SingleValue | Should -Be 1
        }
    }
}