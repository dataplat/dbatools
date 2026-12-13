#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "New-DbaLocalDbInstance",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Name",
                "Version",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }

        It "rejects empty names before loading LocalDB" {
            { New-DbaLocalDbInstance -Name "" } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
            { New-DbaLocalDbInstance -Name @() } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        $localDb = (Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue).Source
        if (-not $localDb) {
            $localDb = Get-ChildItem "$env:ProgramFiles\Microsoft SQL Server\*\Tools\Binn\SqlLocalDB.exe" |
                Sort-Object -Property FullName -Descending |
                Select-Object -First 1 -ExpandProperty FullName
        }
        if (-not $localDb) {
            throw "LocalDB integration tests require SqlLocalDB.exe."
        }
        $versionsKey = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server Local DB\Installed Versions"
        $newestVersion = Get-ChildItem -LiteralPath $versionsKey |
            Where-Object PSChildName -Match "^\d+\.\d+$" |
            Sort-Object { [version]$PSItem.PSChildName } -Descending |
            Select-Object -First 1 -ExpandProperty PSChildName
        $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        $testName = "dbatoolsci_new_$(Get-Random)"
        $whatIfName = "dbatoolsci_newwhatif_$(Get-Random)"
        $versionName = "dbatoolsci_newversion_$(Get-Random)"
        $instancesToRemove = @($testName, $whatIfName, $versionName)
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        try {
            foreach ($instanceName in $instancesToRemove) {
                $null = & $localDb stop $instanceName -k 2>&1
                $null = & $localDb delete $instanceName 2>&1
            }
        } finally {
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }
    }

    It "creates a stopped instance of the current user and leaves it unchanged on a repeated call" {
        $result = @(New-DbaLocalDbInstance -Name $testName)
        $WarnVar | Should -BeNullOrEmpty
        $result.Count | Should -Be 1
        $result[0].Name | Should -Be $testName
        $result[0].SqlInstance | Should -Be "(localdb)\$testName"
        $result[0].State | Should -Be "Stopped"
        $result[0].Owner | Should -Be $currentUser
        "$($result[0].Version.Major).$($result[0].Version.Minor)" | Should -Be $newestVersion
        @(Get-DbaLocalDbInstance -Name $testName).Count | Should -Be 1

        $repeated = @(New-DbaLocalDbInstance -Name $testName)
        $repeated.Count | Should -Be 0
        $WarnVar | Should -Match "already exists"
        (Get-DbaLocalDbInstance -Name $testName).State | Should -Be "Stopped"
    }

    It "creates the instance with the requested installed version" {
        $result = New-DbaLocalDbInstance -Name $versionName -Version $newestVersion
        $WarnVar | Should -BeNullOrEmpty
        "$($result.Version.Major).$($result.Version.Minor)" | Should -Be $newestVersion
    }

    It "refuses a version that is not installed" {
        $missingName = "dbatoolsci_newmissing_$(Get-Random)"
        $result = @(New-DbaLocalDbInstance -Name $missingName -Version "99.0")
        $result.Count | Should -Be 0
        $WarnVar | Should -Match "LocalDB 99.x is not installed"
        @(Get-DbaLocalDbInstance -Name $missingName).Count | Should -Be 0
    }

    It "refuses a name in the shared namespace" {
        $result = @(New-DbaLocalDbInstance -Name ".\dbatoolsci_shared_$(Get-Random)")
        $result.Count | Should -Be 0
        $WarnVar | Should -Match "is a shared name"
    }

    It "creates nothing with WhatIf" {
        $result = @(New-DbaLocalDbInstance -Name $whatIfName -WhatIf)
        $result.Count | Should -Be 0
        @(Get-DbaLocalDbInstance -Name $whatIfName).Count | Should -Be 0
    }
}
