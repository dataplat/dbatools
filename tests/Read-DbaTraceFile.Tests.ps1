#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Read-DbaTraceFile",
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
                "Path",
                "Database",
                "Login",
                "Spid",
                "EventClass",
                "ObjectType",
                "ErrorId",
                "EventSequence",
                "TextData",
                "ApplicationName",
                "ObjectName",
                "Where",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Verifying command output" {
        It "returns results" {
            $results = Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id 1 | Read-DbaTraceFile
            $results.DatabaseName.Count | Should -BeGreaterThan 0
        }

        It "supports where for multiple servers" {
            $where = "DatabaseName is not NULL
                    and DatabaseName != 'tempdb'
                    and ApplicationName != 'SQLServerCEIP'
                    and ApplicationName != 'Report Server'
                    and ApplicationName not like 'dbatools%'
                    and ApplicationName not like 'SQLAgent%'
                    and ApplicationName not like 'Microsoft SQL Server Management Studio%'"

            # Collect the results into a variable so that the bulk import is super fast
            Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id 1 | Read-DbaTraceFile -Where $where -WarningAction SilentlyContinue -WarningVariable warn > $null
            $warn | Should -BeNullOrEmpty
        }
    }
    Context "Verify Parameter Use" {
        It "Should execute using parameters Database, Login, Spid" {
            $results = Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id 1 | Read-DbaTraceFile -Database Master -Login sa -Spid 7 -WarningAction SilentlyContinue -WarningVariable warn
            $warn | Should -BeNullOrEmpty
        }
        It "Should execute using parameters EventClass, ObjectType, ErrorId" {
            $results = Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id 1 | Read-DbaTraceFile -EventClass 4 -ObjectType 4 -ErrorId 4 -WarningAction SilentlyContinue -WarningVariable warn
            $warn | Should -BeNullOrEmpty
        }
        It "Should execute using parameters EventSequence, TextData, ApplicationName, ObjectName" {
            $results = Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id 1 | Read-DbaTraceFile -EventSequence 4 -TextData "Text" -ApplicationName "Application" -ObjectName "Name" -WarningAction SilentlyContinue -WarningVariable warn
            $warn | Should -BeNullOrEmpty
        }
    }

    Context "Values with an apostrophe" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $defaultTracePath = (Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id 1).Path
            $oddTracePath = "$(Split-Path -Path $defaultTracePath -Parent)\dbatoolsci_odd's_$(Get-Random)"
            $createTrace = @"
DECLARE @id INT, @size BIGINT = 5;
EXEC sp_trace_create @id OUTPUT, 0, N'$($oddTracePath.Replace("'", "''"))', @size;
EXEC sp_trace_setstatus @id, 1;
EXEC sp_trace_setstatus @id, 0;
SELECT @id AS id;
"@
            $oddTraceId = $server.Query($createTrace).id

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $server.Query("EXEC sp_trace_setstatus $oddTraceId, 2")
            if (([DbaInstanceParameter]($TestConfig.InstanceSingle)).IsLocalHost) {
                Remove-Item -Path "$oddTracePath.trc"
            } else {
                Invoke-Command2 -ComputerName $TestConfig.InstanceSingle -ScriptBlock { Remove-Item -Path $args[0] } -ArgumentList "$oddTracePath.trc"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reads a trace file with an apostrophe in its name" {
            $results = @(Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id $oddTraceId | Read-DbaTraceFile)
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -BeGreaterThan 0
        }

        It "takes an apostrophe in the filter parameters" {
            $splatFilter = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = "odd's", "master"
                Login           = "odd's", "sa"
                TextData        = "odd's"
                ApplicationName = "odd's"
                ObjectName      = "odd's"
            }
            $results = @(Read-DbaTraceFile @splatFilter)
            $WarnVar | Should -BeNullOrEmpty
            $results | Should -HaveCount 0
        }
    }

    Context "Filters that match a part of the text" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The default trace records a statement that needs ALTER TRACE (175) with its text, and a new object (46) with its name
            $filterRandom = Get-Random
            $filterDbName = "dbatoolsci_tracefilter_$filterRandom"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $filterDbName
            foreach ($letter in "a", "b", "c") {
                $letterServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -ClientName "dbatoolsci_app_$($letter)_$filterRandom" -NonPooledConnection
                $null = $letterServer.Query("RAISERROR(N'dbatoolsci_text_$($letter)_$filterRandom', 10, 1) WITH LOG")
                $null = $letterServer.Query("CREATE TABLE dbo.dbatoolsci_object_$($letter)_$filterRandom (id INT)", $filterDbName)
                $null = $letterServer | Disconnect-DbaInstance
            }

            # The events reach the file with a delay, the last object is the last event
            $filterTrace = (Get-DbaTrace -SqlInstance $TestConfig.InstanceSingle -Id 1).Path
            $splatWritten = @{
                SqlInstance = $TestConfig.InstanceSingle
                Path        = $filterTrace
                Where       = "ObjectName = N'dbatoolsci_object_c_$filterRandom'"
            }
            $waitUntil = (Get-Date).AddSeconds(60)
            while (-not (Read-DbaTraceFile @splatWritten) -and (Get-Date) -lt $waitUntil) {
                Start-Sleep -Seconds 1
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $filterDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "applies -TextData when it is the only filter" {
            $results = @(Read-DbaTraceFile -SqlInstance $TestConfig.InstanceSingle -Path $filterTrace -TextData "dbatoolsci_text_a_$filterRandom")
            $WarnVar | Should -BeNullOrEmpty
            $results.ApplicationName | Should -Contain "dbatoolsci_app_a_$filterRandom"
            $results | Where-Object TextData -notlike "*dbatoolsci_text_a_$filterRandom*" | Should -BeNullOrEmpty
        }

        It "returns the events that match any value of -<Parameter>" -ForEach @(
            @{ Parameter = "TextData"; Prefix = "dbatoolsci_text" }
            @{ Parameter = "ApplicationName"; Prefix = "dbatoolsci_app" }
            @{ Parameter = "ObjectName"; Prefix = "dbatoolsci_object" }
        ) {
            # With a second filter, which the values must not widen
            $splatValues = @{
                SqlInstance = $TestConfig.InstanceSingle
                Path        = $filterTrace
                EventClass  = if ($Parameter -eq "ObjectName") { 46 } else { 175 }
                $Parameter  = "$($Prefix)_a_$filterRandom", "$($Prefix)_b_$filterRandom"
            }
            $results = @(Read-DbaTraceFile @splatValues)
            $WarnVar | Should -BeNullOrEmpty
            $results.EventClass | Select-Object -Unique | Should -Be $splatValues.EventClass
            $results.ApplicationName | Should -Contain "dbatoolsci_app_a_$filterRandom"
            $results.ApplicationName | Should -Contain "dbatoolsci_app_b_$filterRandom"
            $results | Where-Object { $PSItem.$Parameter -notlike "*$($Prefix)_a_$filterRandom*" -and $PSItem.$Parameter -notlike "*$($Prefix)_b_$filterRandom*" } | Should -BeNullOrEmpty
        }
    }
}
