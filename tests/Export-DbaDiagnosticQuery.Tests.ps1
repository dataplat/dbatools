#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Export-DbaDiagnosticQuery",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "InputObject",
                "ConvertTo",
                "Path",
                "Suffix",
                "NoPlanExport",
                "NoQueryExport",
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

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Verifying output" {
        It "exports results to one file and creates directory if required" {
            $splatInvoke = @{
                SqlInstance = $TestConfig.InstanceSingle
                QueryName   = "Memory Clerk Usage"
            }
            $null = Invoke-DbaDiagnosticQuery @splatInvoke | Export-DbaDiagnosticQuery -Path $backupPath
            (Get-ChildItem $backupPath).Count | Should -BeExactly 1
        }
    }

    Context "Writing a CSV file" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $diagnosticResult = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -QueryName "Memory Clerk Usage"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "writes the CSV without a type line and without a warning" {
            # Windows PowerShell writes a type line into the CSV unless -NoTypeInformation is given, and PowerShell 7.7
            # warns about that obsolete switch for every exported query.
            $csvPath = "$backupPath\csv-$(Get-Random)"
            $splatExport = @{
                InputObject     = $diagnosticResult
                Path            = $csvPath
                WarningVariable = "exportWarnings"
            }
            $null = Export-DbaDiagnosticQuery @splatExport

            $exportWarnings | Should -BeNullOrEmpty
            $csvFile = @(Get-ChildItem -Path $csvPath -Filter "*.csv")
            $csvFile.Count | Should -Be 1
            Get-Content -Path $csvFile[0].FullName -TotalCount 1 | Should -Not -BeLike "#TYPE*"
        }
    }
}