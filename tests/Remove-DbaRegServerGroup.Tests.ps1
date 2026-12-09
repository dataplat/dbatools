#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaRegServerGroup",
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
                "Name",
                "InputObject",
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

        # Set variables. They are available in all the It blocks.
        $groupName1 = "dbatoolsci-group1"
        $groupName2 = "dbatoolsci-group1a"

        # Create the objects.
        $newGroup = Add-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Name $groupName1
        $newGroup2 = Add-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Name $groupName2

        $hellagroup = Get-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Id 1 | Add-DbaRegServerGroup -Name dbatoolsci-first | Add-DbaRegServerGroup -Name dbatoolsci-second | Add-DbaRegServerGroup -Name dbatoolsci-third | Add-DbaRegServer -ServerName dbatoolsci-test -Description ridiculous

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        Get-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle | Where-Object Name -match dbatoolsci | Remove-DbaRegServerGroup

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When removing registered server groups" {
        It "supports dropping via the pipeline" {
            $results = $newGroup | Remove-DbaRegServerGroup
            $results.Name | Should -Be $groupName1
            $results.Status | Should -Be "Dropped"
        }

        It "supports dropping manually" {
            $results = Remove-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Name $groupName2
            $results.Name | Should -Be $groupName2
            $results.Status | Should -Be "Dropped"
        }

        It "supports hella long group name" {
            $results = Get-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Group $hellagroup.Group
            $results.Name | Should -Be "dbatoolsci-third"
        }
    }

    Context "The connection of the caller is left alone (#10572)" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $callerGroupName = "dbatoolsci-caller-group"
            $null = Add-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Name $callerGroupName

            # Only a non-pooled connection can show this. SMO silently reopens a pooled connection, so the test
            # would pass even with the disconnect this is about.
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection

            # The marker is created after the lookup on purpose, because Get-DbaRegServerGroup closes the
            # connection too. This test has to measure the command under test, not its input.
            $callerInputObject = Get-DbaRegServerGroup -SqlInstance $callerServer -Group $callerGroupName
            $null = $callerServer.ConnectionContext.ExecuteNonQuery("CREATE TABLE #dbatoolsci_marker (id INT)")

            $callerResult = Remove-DbaRegServerGroup -InputObject $callerInputObject

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "still drops the group" {
            $callerResult.Status | Should -Be "Dropped"
        }

        It "leaves the connection open, so the session survives" {
            { $callerServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM #dbatoolsci_marker") } | Should -Not -Throw
        }
    }

    Context "When a group is gone before the command reaches it" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A group takes its subgroups with it, so a subgroup that comes after its parent is gone when its turn comes.
            $pipedParentName = "dbatoolsci-nested-piped-$(Get-Random)"
            $namedParentName = "dbatoolsci-nested-named-$(Get-Random)"
            foreach ($nestedParentName in $pipedParentName, $namedParentName) {
                $null = Add-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Name $nestedParentName
                $splatSubgroup = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Name        = "dbatoolsci-subgroup"
                    Group       = $nestedParentName
                }
                $null = Add-DbaRegServerGroup @splatSubgroup
            }
            $pipedGroups = Get-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Group $pipedParentName, "$pipedParentName\dbatoolsci-subgroup"

            # A group that was removed after it was read cannot be dropped any more.
            $goneGroupName = "dbatoolsci-gone-$(Get-Random)"
            $null = Add-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Name $goneGroupName
            $goneGroup = Get-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Group $goneGroupName
            $null = Remove-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle -Name $goneGroupName

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle | Where-Object Name -in $pipedParentName, $namedParentName | Remove-DbaRegServerGroup

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Drops a group and its subgroup piped in that order" {
            # The drop of the subgroup failed with a raw MethodInvocationException, and the subgroup was reported as dropped all the same.
            $pipedResults = $pipedGroups | Remove-DbaRegServerGroup -ErrorVariable pipedErrors
            $pipedErrors | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
            $pipedResults.Name | Should -Be @($pipedParentName, "dbatoolsci-subgroup")
            $pipedResults.Status | Should -Be @("Dropped", "Dropped")
            Get-DbaRegServerGroup -SqlInstance $TestConfig.InstanceSingle | Where-Object Name -eq $pipedParentName | Should -BeNullOrEmpty
        }

        It "Drops a group and its subgroup by name with -EnableException" {
            $splatNamed = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Name            = $namedParentName, "$namedParentName\dbatoolsci-subgroup"
                EnableException = $true
            }
            $namedResults = Remove-DbaRegServerGroup @splatNamed
            $namedResults.Name | Should -Be @($namedParentName, "dbatoolsci-subgroup")
            $namedResults.Status | Should -Be @("Dropped", "Dropped")
        }

        It "Warns instead of a raw error when a group cannot be dropped" {
            # The raw MethodInvocationException did not say why, and the group was reported as dropped.
            $goneResults = $goneGroup | Remove-DbaRegServerGroup -WarningAction SilentlyContinue
            $goneResults | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*Failed to drop group $goneGroupName*"
        }

        It "Throws for such a group with -EnableException" {
            { Remove-DbaRegServerGroup -InputObject $goneGroup -EnableException } | Should -Throw
        }
    }

    Context "Groups that only their store or the case of their name tell apart" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Local registration files. A group in one file has the same URN as the group of the same name in another file,
            # and one file keeps groups whose names differ only in case.
            $storeFolder = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
            $null = New-Item -Path $storeFolder -ItemType Directory
            $storeTemplate = Join-Path -Path (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").ModuleBase -ChildPath "bin\RegSrvr.xml"
            $storeFiles = foreach ($storeName in "a", "b", "c") {
                $storeFile = "$storeFolder\$storeName.xml"
                Copy-Item -Path $storeTemplate -Destination $storeFile
                $storeFile
            }
            # One store per file: a store writes what it holds back to its file.
            $storeClass = [Microsoft.SqlServer.Management.RegisteredServers.RegisteredServersStore]
            $localStores = foreach ($storeFile in $storeFiles) {
                $storeClass::InitializeLocalRegisteredServersStore($storeFile)
            }
            $groupClass = "Microsoft.SqlServer.Management.RegisteredServers.ServerGroup"
            $localGroups = foreach ($groupSpec in @(@(0, "dbatoolsci-ops"), @(1, "dbatoolsci-ops"), @(2, "dbatoolsci-Ops"), @(2, "dbatoolsci-ops"))) {
                $localGroup = New-Object -TypeName $groupClass -ArgumentList $localStores[$groupSpec[0]].DatabaseEngineServerGroup, $groupSpec[1]
                $localGroup.Create()
                $localGroup
            }

            function Test-GroupInFile {
                param (
                    [string]$Path,
                    [string]$GroupName
                )
                (Get-Content -Path $Path -Raw) -cmatch ">$([regex]::Escape($GroupName))</RegisteredServers:Name>"
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            Remove-Item -Path $storeFolder -Recurse -ErrorAction SilentlyContinue
        }

        It "Has every group in its file" {
            Test-GroupInFile -Path $storeFiles[0] -GroupName "dbatoolsci-ops" | Should -BeTrue
            Test-GroupInFile -Path $storeFiles[1] -GroupName "dbatoolsci-ops" | Should -BeTrue
            Test-GroupInFile -Path $storeFiles[2] -GroupName "dbatoolsci-Ops" | Should -BeTrue
            Test-GroupInFile -Path $storeFiles[2] -GroupName "dbatoolsci-ops" | Should -BeTrue
        }

        It "Drops the group of the same name in each of two local stores" {
            $storeResults = Remove-DbaRegServerGroup -InputObject $localGroups[0], $localGroups[1]
            $WarnVar | Should -BeNullOrEmpty
            @($storeResults).Count | Should -Be 2
            $storeResults.Status | Should -Be @("Dropped", "Dropped")
            Test-GroupInFile -Path $storeFiles[0] -GroupName "dbatoolsci-ops" | Should -BeFalse
            Test-GroupInFile -Path $storeFiles[1] -GroupName "dbatoolsci-ops" | Should -BeFalse
        }

        It "Drops both groups whose names differ only in case" {
            $caseResults = Remove-DbaRegServerGroup -InputObject $localGroups[2], $localGroups[3]
            $WarnVar | Should -BeNullOrEmpty
            @($caseResults).Count | Should -Be 2
            $caseResults.Status | Should -Be @("Dropped", "Dropped")
            Test-GroupInFile -Path $storeFiles[2] -GroupName "dbatoolsci-Ops" | Should -BeFalse
            Test-GroupInFile -Path $storeFiles[2] -GroupName "dbatoolsci-ops" | Should -BeFalse
        }
    }

    Context "Local stores in two files whose names differ only in case" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Prod.xml and prod.xml are two files only in a case sensitive folder, so the folder is a local one that fsutil
            # makes case sensitive. Where it cannot, the folder keeps one file and the test is skipped.
            $caseFolder = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "RegServerGroupCase-$(Get-Random)"
            $null = New-Item -Path $caseFolder -ItemType Directory
            if ($PSVersionTable.Platform -ne "Unix") {
                $null = fsutil.exe file setCaseSensitiveInfo $caseFolder enable 2>&1
            }
            $caseStoreTemplate = Join-Path -Path (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").ModuleBase -ChildPath "bin\RegSrvr.xml"
            $caseStoreFiles = foreach ($caseStoreName in "Prod", "prod") {
                $caseStoreFile = Join-Path -Path $caseFolder -ChildPath "$caseStoreName.xml"
                Copy-Item -Path $caseStoreTemplate -Destination $caseStoreFile
                $caseStoreFile
            }
            $caseSensitiveFolder = @(Get-ChildItem -Path $caseFolder -File).Count -eq 2
            if ($caseSensitiveFolder) {
                # One store per file with a group of the same name, so the two groups have the same URN.
                $caseStoreClass = [Microsoft.SqlServer.Management.RegisteredServers.RegisteredServersStore]
                $caseGroups = foreach ($caseStoreFile in $caseStoreFiles) {
                    $caseStore = $caseStoreClass::InitializeLocalRegisteredServersStore($caseStoreFile)
                    $caseGroup = New-Object -TypeName Microsoft.SqlServer.Management.RegisteredServers.ServerGroup -ArgumentList $caseStore.DatabaseEngineServerGroup, "dbatoolsci-ops"
                    $caseGroup.Create()
                    $caseGroup
                }
            }

            function Test-GroupInCaseFile {
                param (
                    [string]$Path,
                    [string]$GroupName
                )
                (Get-Content -Path $Path -Raw) -cmatch ">$([regex]::Escape($GroupName))</RegisteredServers:Name>"
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            Remove-Item -Path $caseFolder -Recurse -Force -ErrorAction SilentlyContinue
        }

        It "Drops the group of the same name in both files" {
            if (-not $caseSensitiveFolder) {
                Set-ItResult -Skipped -Because "the temp folder cannot be made case sensitive on this computer"
                return
            }
            Test-GroupInCaseFile -Path $caseStoreFiles[0] -GroupName "dbatoolsci-ops" | Should -BeTrue
            Test-GroupInCaseFile -Path $caseStoreFiles[1] -GroupName "dbatoolsci-ops" | Should -BeTrue

            $caseFileResults = Remove-DbaRegServerGroup -InputObject $caseGroups
            $WarnVar | Should -BeNullOrEmpty
            @($caseFileResults).Count | Should -Be 2
            $caseFileResults.Status | Should -Be @("Dropped", "Dropped")
            Test-GroupInCaseFile -Path $caseStoreFiles[0] -GroupName "dbatoolsci-ops" | Should -BeFalse
            Test-GroupInCaseFile -Path $caseStoreFiles[1] -GroupName "dbatoolsci-ops" | Should -BeFalse
        }
    }

    Context "Local stores in two files whose names differ only in the Unicode form" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Cafe.xml with an e with acute as one character (U+00E9) and with an e and a combining accent (U+0301) are two
            # files in any NTFS folder, but -ceq takes the two names for the same. Where the file system keeps one file, the
            # test is skipped.
            $unicodeFolder = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "RegServerGroupUnicode-$(Get-Random)"
            $null = New-Item -Path $unicodeFolder -ItemType Directory
            $unicodeStoreTemplate = Join-Path -Path (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").ModuleBase -ChildPath "bin\RegSrvr.xml"
            $unicodeStoreFiles = foreach ($unicodeStoreName in "Caf$([char]0x00E9)", "Cafe$([char]0x0301)") {
                $unicodeStoreFile = Join-Path -Path $unicodeFolder -ChildPath "$unicodeStoreName.xml"
                Copy-Item -LiteralPath $unicodeStoreTemplate -Destination $unicodeStoreFile
                $unicodeStoreFile
            }
            $unicodeTwoFiles = @(Get-ChildItem -LiteralPath $unicodeFolder -File).Count -eq 2
            if ($unicodeTwoFiles) {
                # One store per file with a group of the same name, so the two groups have the same URN.
                $unicodeStoreClass = [Microsoft.SqlServer.Management.RegisteredServers.RegisteredServersStore]
                $unicodeGroups = foreach ($unicodeStoreFile in $unicodeStoreFiles) {
                    $unicodeStore = $unicodeStoreClass::InitializeLocalRegisteredServersStore($unicodeStoreFile)
                    $unicodeGroup = New-Object -TypeName Microsoft.SqlServer.Management.RegisteredServers.ServerGroup -ArgumentList $unicodeStore.DatabaseEngineServerGroup, "dbatoolsci-ops"
                    $unicodeGroup.Create()
                    $unicodeGroup
                }
            }

            function Test-GroupInUnicodeFile {
                param (
                    [string]$Path,
                    [string]$GroupName
                )
                (Get-Content -LiteralPath $Path -Raw) -cmatch ">$([regex]::Escape($GroupName))</RegisteredServers:Name>"
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            Remove-Item -LiteralPath $unicodeFolder -Recurse -Force -ErrorAction SilentlyContinue
        }

        It "Drops the group of the same name in both files" {
            if (-not $unicodeTwoFiles) {
                Set-ItResult -Skipped -Because "the file system of the temp folder keeps only one of the two names"
                return
            }
            Test-GroupInUnicodeFile -Path $unicodeStoreFiles[0] -GroupName "dbatoolsci-ops" | Should -BeTrue
            Test-GroupInUnicodeFile -Path $unicodeStoreFiles[1] -GroupName "dbatoolsci-ops" | Should -BeTrue

            $unicodeFileResults = Remove-DbaRegServerGroup -InputObject $unicodeGroups
            $WarnVar | Should -BeNullOrEmpty
            @($unicodeFileResults).Count | Should -Be 2
            $unicodeFileResults.Status | Should -Be @("Dropped", "Dropped")
            Test-GroupInUnicodeFile -Path $unicodeStoreFiles[0] -GroupName "dbatoolsci-ops" | Should -BeFalse
            Test-GroupInUnicodeFile -Path $unicodeStoreFiles[1] -GroupName "dbatoolsci-ops" | Should -BeFalse
        }
    }
}