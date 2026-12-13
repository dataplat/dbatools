#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaLocalDbInstance",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Name",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }

        It "rejects empty filters before listing any instances" {
            { Get-DbaLocalDbInstance -Name $null } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
            { Get-DbaLocalDbInstance -Name "" } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
            { Get-DbaLocalDbInstance -Name @() } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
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
        $testName = "dbatoolsci_$(Get-Random)"
        $created = $false
        $null = & $localDb create $testName
        if ($LASTEXITCODE -ne 0) {
            throw "Could not create LocalDB instance $testName."
        }
        $created = $true
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        try {
            if ($created) {
                $null = & $localDb stop $testName -k
                $null = & $localDb delete $testName
                if ($LASTEXITCODE -ne 0) {
                    throw "Could not delete LocalDB instance $testName."
                }
            }
        } finally {
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }
    }

    It "lists the owned instance without starting it" {
        $instances = @(Get-DbaLocalDbInstance)
        @($instances | Where-Object { $null -eq $PSItem }).Count | Should -Be 0
        $owned = @($instances | Where-Object Name -eq $testName)
        $owned.Count | Should -Be 1
        $owned[0].SqlInstance | Should -Be "(localdb)\$testName"
        $owned[0].Version | Should -BeOfType System.Version
        $owned[0].Owner | Should -Be ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)
        $owned[0].State | Should -Be "Stopped"
        $owned[0].NamedPipe | Should -BeNullOrEmpty
        $owned[0].AutoCreated | Should -BeFalse
        (Get-DbaLocalDbInstance -Name $testName).State | Should -Be "Stopped"
    }

    It "filters by exact name and returns nothing for a missing instance" {
        $result = @(Get-DbaLocalDbInstance -Name $testName, "$testName-missing")
        $result.Count | Should -Be 1
        $result[0].Name | Should -Be $testName
        @(Get-DbaLocalDbInstance -Name "$testName-missing").Count | Should -Be 0
    }

    It "tells apart names that differ only in a composed and a decomposed character" {
        # LocalDB keeps both as separate instances. A culture comparison would equate them and
        # hand New, Start and Stop the report of the other instance as well.
        $unicodeSuffix = Get-Random
        $composedName = "dbatoolsci_caf$([char]0xE9)_$unicodeSuffix"
        $decomposedName = "dbatoolsci_cafe$([char]0x301)_$unicodeSuffix"
        try {
            $composed = @(New-DbaLocalDbInstance -Name $composedName)
            $composed.Count | Should -Be 1
            $decomposed = @(New-DbaLocalDbInstance -Name $decomposedName)
            $decomposed.Count | Should -Be 1
            [string]::Equals($decomposed[0].Name, $decomposedName, [System.StringComparison]::Ordinal) | Should -BeTrue

            $listed = @(Get-DbaLocalDbInstance -Name $composedName)
            $listed.Count | Should -Be 1
            [string]::Equals($listed[0].Name, $composedName, [System.StringComparison]::Ordinal) | Should -BeTrue
        } finally {
            foreach ($unicodeName in $composedName, $decomposedName) {
                $null = & $localDb delete $unicodeName
            }
        }
    }

    Context "Instance deleted while listing" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $vanishingNames = @(
                "dbatoolsci_vanish1_$(Get-Random)",
                "dbatoolsci_vanish2_$(Get-Random)"
            )
            foreach ($vanishingName in $vanishingNames) {
                $null = & $localDb create $vanishingName
                if ($LASTEXITCODE -ne 0) {
                    throw "Could not create LocalDB instance $vanishingName."
                }
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                foreach ($vanishingName in $vanishingNames) {
                    $null = & $localDb delete $vanishingName
                }
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "skips an instance that was deleted after the list was read" {
            # The command lists the names first and reads every instance as it emits the reports.
            # The first report deletes the other instance before the command reads it.
            $deletedNames = @()
            $result = @(Get-DbaLocalDbInstance -Name $vanishingNames | ForEach-Object {
                    $reportedName = $PSItem.Name
                    if (-not $deletedNames) {
                        $otherName = $vanishingNames | Where-Object { $PSItem -ne $reportedName }
                        $null = & $localDb delete $otherName
                        $deletedNames += $otherName
                    }
                    $PSItem
                })
            $WarnVar | Should -BeNullOrEmpty
            @($deletedNames).Count | Should -Be 1
            $result.Count | Should -Be 1
            $result[0].Name | Should -Not -Be $deletedNames[0]
        }
    }

    # Sharing requires elevation. Only publish an alias on the disposable hosted Windows runner.
    Context "Shared instance" -Skip:($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $shareName = "dbatoolsci_shared_$(Get-Random)"
            $shared = $false
            $null = & $localDb share $testName $shareName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not share LocalDB instance $testName."
            }
            $shared = $true
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                if ($shared) {
                    # Unshare takes the private name of the instance.
                    $null = & $localDb unshare $testName
                    if ($LASTEXITCODE -ne 0) {
                        throw "Could not unshare LocalDB instance $shareName."
                    }
                }
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "reports the alias on the owner's instance" {
            (Get-DbaLocalDbInstance -Name $testName).SharedName | Should -Be $shareName
        }

        It "preserves the shared namespace when selecting an alias directly" {
            $aliasReport = @(Get-DbaLocalDbInstance -Name ".\$shareName")
            $aliasReport.Count | Should -Be 1
            $aliasReport[0].SqlInstance | Should -Be "(localdb)\.\$shareName"
        }
    }

    Context "Running instance" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = & $localDb start $testName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not start LocalDB instance $testName."
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reports the running instance and pipes it to Connect-DbaInstance" {
            $instance = Get-DbaLocalDbInstance -Name $testName -EnableException
            $instance.State | Should -Be "Running"
            $instance.NamedPipe | Should -Match "LOCALDB#"
            $instance.LastStartTime | Should -BeOfType System.DateTime
            $server = $instance | Connect-DbaInstance -NonPooledConnection
            try {
                $server.Query("SELECT SERVERPROPERTY('IsLocalDB') AS IsLocalDB").IsLocalDB | Should -Be 1
            } finally {
                if ($server) {
                    $server.ConnectionContext.Disconnect()
                }
            }
        }
    }
}
