#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaLocalDbInstance",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Name",
                "InputObject",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }

        It "asks for confirmation by default" {
            (Get-Command $CommandName).ScriptBlock.Attributes |
                Where-Object { $PSItem -is [System.Management.Automation.CmdletBindingAttribute] } |
                ForEach-Object ConfirmImpact |
                Should -Be ([System.Management.Automation.ConfirmImpact]::High)
        }

        It "refuses -Name together with -InputObject, given directly or piped, before loading LocalDB" {
            @(Remove-DbaLocalDbInstance -Name "a" -InputObject "b").Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
            @("b" | Remove-DbaLocalDbInstance -Name "a").Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
            @(Remove-DbaLocalDbInstance).Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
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
        $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

        # A running instance that the tests must leave in place.
        $keepName = "dbatoolsci_keep_$(Get-Random)"
        # A running instance with a user database that one test removes.
        $removeName = "dbatoolsci_remove_$(Get-Random)"
        foreach ($instanceName in $keepName, $removeName) {
            $null = & $localDb create $instanceName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not create LocalDB instance $instanceName."
            }
            $null = & $localDb start $instanceName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not start LocalDB instance $instanceName."
            }
        }

        $instanceFolder = Join-Path $env:LOCALAPPDATA "Microsoft\Microsoft SQL Server Local DB\Instances\$removeName"
        # A user database in the default data path shows what removing the instance leaves on disk.
        $testDbName = "dbatoolsci_removedb_$(Get-Random)"
        $server = Connect-DbaInstance -SqlInstance "(localdb)\$removeName" -NonPooledConnection
        try {
            $null = $server.Query("CREATE DATABASE [$testDbName]")
            $databaseFiles = @($server.Query("SELECT physical_name FROM sys.master_files WHERE database_id = DB_ID('$testDbName')").physical_name)
        } finally {
            $server.ConnectionContext.Disconnect()
        }
        if ($databaseFiles.Count -lt 2) {
            throw "Could not read the files of database $testDbName."
        }
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        try {
            foreach ($instanceName in $keepName, $removeName) {
                $null = & $localDb stop $instanceName -k
                $null = & $localDb delete $instanceName
            }
            Remove-Item -LiteralPath $databaseFiles -ErrorAction SilentlyContinue
        } finally {
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }
    }

    It "keeps the instance with WhatIf" {
        $splatWhatIf = @{
            Name   = $keepName
            Force  = $true
            WhatIf = $true
        }
        $result = @(Remove-DbaLocalDbInstance @splatWhatIf)
        $result.Count | Should -Be 0
        $kept = @(Get-DbaLocalDbInstance -Name $keepName)
        $kept.Count | Should -Be 1
        # With -Force a real run would stop the instance first; WhatIf must not.
        $kept[0].State | Should -Be "Running"
    }

    It "removes nothing when -Name and -InputObject are both given" {
        # Both are eligible: each one alone would be removed with -Force.
        $splatBoth = @{
            Name        = $keepName
            InputObject = Get-DbaLocalDbInstance -Name $removeName
            Force       = $true
        }
        @(Remove-DbaLocalDbInstance @splatBoth).Count | Should -Be 0
        $WarnVar | Should -Match "not both and not neither"
        @(Get-DbaLocalDbInstance -Name $keepName, $removeName).Count | Should -Be 2
    }

    It "refuses a report whose owner SID differs, even when the account name matches" {
        # An account that was deleted and created again keeps its name but gets a new SID.
        $report = Get-DbaLocalDbInstance -Name $keepName
        $report.OwnerSid | Should -Be ([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        $serializer = [System.Management.Automation.PSSerializer]
        $staleReport = $serializer::Deserialize($serializer::Serialize($report))
        $staleReport.OwnerSid = "S-1-5-21-1000000000-1000000000-1000000000-1001"
        $staleReport.Owner | Should -Be $currentUser
        @($staleReport | Remove-DbaLocalDbInstance -Force).Count | Should -Be 0
        $WarnVar | Should -Match "describes LocalDB instance $keepName of"
        (Get-DbaLocalDbInstance -Name $keepName).State | Should -Be "Running"
    }

    It "refuses a report without SID whose owner differs only in a character that culture rules ignore" {
        # A soft hyphen makes another account name, which a culture comparison still calls equal.
        $report = Get-DbaLocalDbInstance -Name $keepName
        $serializer = [System.Management.Automation.PSSerializer]
        $lookalikeReport = $serializer::Deserialize($serializer::Serialize($report))
        $lookalikeReport.OwnerSid = $null
        $lookalikeReport.Owner = $currentUser.Insert($currentUser.Length - 2, [string][char]0xAD)
        ($lookalikeReport.Owner -eq $currentUser) | Should -BeTrue
        @($lookalikeReport | Remove-DbaLocalDbInstance -Force).Count | Should -Be 0
        $WarnVar | Should -Match "describes LocalDB instance $keepName of"
        (Get-DbaLocalDbInstance -Name $keepName).State | Should -Be "Running"
    }

    It "refuses a name with a null character instead of removing the instance before it" {
        # LocalDB would read only the part before the null character, which names $keepName.
        $result = @(Remove-DbaLocalDbInstance -Name "$keepName$([char]0)suffix" -Force)
        $result.Count | Should -Be 0
        $WarnVar | Should -Match "null character"
        @(Get-DbaLocalDbInstance -Name $keepName).Count | Should -Be 1
    }

    It "refuses a report that was read on another computer" {
        # A report serialized on another computer names an instance of that computer, even when
        # this computer has an instance with the same name.
        $report = Get-DbaLocalDbInstance -Name $keepName
        $serializer = [System.Management.Automation.PSSerializer]
        $foreignReport = $serializer::Deserialize($serializer::Serialize($report))
        $foreignReport.MachineName = "DBATOOLSCI-OTHER"
        @($foreignReport | Remove-DbaLocalDbInstance -Force).Count | Should -Be 0
        $WarnVar | Should -Match "was read on DBATOOLSCI-OTHER"
        @($foreignReport | Stop-DbaLocalDbInstance).Count | Should -Be 0
        $WarnVar | Should -Match "was read on DBATOOLSCI-OTHER"
        (Get-DbaLocalDbInstance -Name $keepName).State | Should -Be "Running"
    }

    Context "Replacement with the same version" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $replacementName = "dbatoolsci_recreated_$(Get-Random)"
            $original = New-DbaLocalDbInstance -Name $replacementName
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            if ($original) {
                $null = & $localDb delete $replacementName
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "leaves the replacement intact when it was created during the removal prompt" {
            $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
            $splatReplace = @{
                ScriptBlock = { param($Name) Remove-DbaLocalDbInstance -Name $Name -Confirm }
                Parameters  = @{ Name = $replacementName }
                Program     = @(
                    @{ FilePath = $localDb; ArgumentList = "delete", $replacementName },
                    @{ FilePath = $localDb; ArgumentList = "create", $replacementName, "$($original.Version.Major).0" }
                )
            }
            $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatReplace
            $confirmed.PromptCount | Should -Be 1
            $confirmed.Output.Count | Should -Be 0
            ($confirmed.Warnings -join " ") | Should -Match "was replaced.*not removed"
            $replacement = Get-DbaLocalDbInstance -Name $replacementName
            $replacement.Version | Should -Be $original.Version
            $replacement.State | Should -Be "Stopped"
        }
    }

    It "refuses with Force an instance that was started while waiting for confirmation" {
        # The prompt for a stopped instance does not mention a shutdown. The command prompts for
        # real, and LocalDB starts the instance while the prompt waits.
        $startedName = "dbatoolsci_started_$(Get-Random)"
        $null = & $localDb create $startedName
        $LASTEXITCODE | Should -Be 0
        try {
            (Get-DbaLocalDbInstance -Name $startedName).State | Should -Be "Stopped"
            $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
            $splatStartDuringConfirmation = @{
                ScriptBlock = { param($Name) Remove-DbaLocalDbInstance -Name $Name -Force -Confirm }
                Parameters  = @{ Name = $startedName }
                Program     = @(
                    @{ FilePath = $localDb; ArgumentList = "start", $startedName }
                )
            }
            $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatStartDuringConfirmation
            $confirmed.PromptCount | Should -Be 1
            $confirmed.Output.Count | Should -Be 0
            $confirmedWarnings = $confirmed.Warnings -join " "
            $confirmedWarnings | Should -Match "was started while waiting for confirmation"
            $remaining = @(Get-DbaLocalDbInstance -Name $startedName)
            $remaining.Count | Should -Be 1
            $remaining[0].State | Should -Be "Running"
        } finally {
            $null = & $localDb stop $startedName -k
            $null = & $localDb delete $startedName
        }
    }

    It "refuses a running instance without Force" {
        $result = @(Remove-DbaLocalDbInstance -Name $keepName)
        $result.Count | Should -Be 0
        $WarnVar | Should -Match "is running"
        (Get-DbaLocalDbInstance -Name $keepName).State | Should -Be "Running"
    }

    It "stops and removes the instance from the pipeline with Force and warns on a repeated call" {
        $result = @(Get-DbaLocalDbInstance -Name $removeName | Remove-DbaLocalDbInstance -Force)
        $WarnVar | Should -BeNullOrEmpty
        $result.Count | Should -Be 1
        $result[0].Name | Should -Be $removeName
        $result[0].SqlInstance | Should -Be "(localdb)\$removeName"
        $result[0].Owner | Should -Be $currentUser
        $result[0].OwnerSid | Should -Be ([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        $result[0].Version | Should -BeOfType System.Version
        $result[0].Status | Should -Be "Removed"
        @(Get-DbaLocalDbInstance -Name $removeName).Count | Should -Be 0

        # LocalDB deletes the system databases in the instance folder; it can leave log files there.
        # User database files in the default data path stay on disk.
        Test-Path -LiteralPath (Join-Path $instanceFolder "master.mdf") | Should -BeFalse
        foreach ($databaseFile in $databaseFiles) {
            Test-Path -LiteralPath $databaseFile | Should -BeTrue
        }

        $repeated = @(Remove-DbaLocalDbInstance -Name $removeName)
        $repeated.Count | Should -Be 0
        $WarnVar | Should -Match "does not exist"

        # The output keeps the owner SID through serialization, so piping it back is compared by
        # SID and reports the missing instance, not a different owner.
        $serializer = [System.Management.Automation.PSSerializer]
        $replayed = $serializer::Deserialize($serializer::Serialize($result[0]))
        $replayed.OwnerSid | Should -Be $result[0].OwnerSid
        @($replayed | Remove-DbaLocalDbInstance -Force).Count | Should -Be 0
        $WarnVar | Should -Match "does not exist"
        $WarnVar | Should -Not -Match "describes LocalDB instance"
    }

    # The automatic instance belongs to the account running the tests. Only touch it on the
    # disposable hosted Windows runner, never on a developer's computer.
    Context "Automatic instance" -Skip:($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            # Creating the automatic instance is a no-op when it exists already.
            $null = & $localDb create MSSQLLocalDB
            if ($LASTEXITCODE -ne 0) {
                throw "Could not create the automatic LocalDB instance."
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "refuses the automatic instance without Force" {
            $result = @(Remove-DbaLocalDbInstance -Name MSSQLLocalDB)
            $result.Count | Should -Be 0
            $WarnVar | Should -Match "automatic LocalDB instance"
            @(Get-DbaLocalDbInstance -Name MSSQLLocalDB).Count | Should -Be 1
        }

        It "removes the automatic instance with Force and deletes its system databases" {
            $automaticFolder = Join-Path $env:LOCALAPPDATA "Microsoft\Microsoft SQL Server Local DB\Instances\MSSQLLocalDB"
            $null = & $localDb start MSSQLLocalDB
            $LASTEXITCODE | Should -Be 0
            Test-Path -LiteralPath (Join-Path $automaticFolder "master.mdf") | Should -BeTrue

            $result = @(Remove-DbaLocalDbInstance -Name MSSQLLocalDB -Force)
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $result[0].Name | Should -Be "MSSQLLocalDB"
            $result[0].Status | Should -Be "Removed"
            @(Get-DbaLocalDbInstance -Name MSSQLLocalDB).Count | Should -Be 0
            Test-Path -LiteralPath (Join-Path $automaticFolder "master.mdf") | Should -BeFalse
        }

        AfterAll {
            # The runner keeps its automatic instance for the tests that follow.
            $null = & $localDb create MSSQLLocalDB
        }
    }

    # Sharing needs elevation and a second Windows account. Only change accounts and shared
    # names on the disposable hosted Windows runner.
    Context "Instance of another user with the same name" -Skip:($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $sameName = "dbatoolsci_same_$(Get-Random)"
            $otherUser = "dbaci$(Get-Random -Maximum 99999)"
            $otherPassword = "Aa1!$([guid]::NewGuid())"
            $userCreated = $false
            $otherCreated = $false
            $shared = $false
            $ownCreated = $false

            # ADSI keeps the password out of any process command line.
            $localComputer = [ADSI]"WinNT://$env:COMPUTERNAME,computer"
            $account = $localComputer.Create("User", $otherUser)
            $account.SetPassword($otherPassword)
            $account.SetInfo()
            $userCreated = $true
            $securePassword = (New-Object System.Net.NetworkCredential("", $otherPassword)).SecurePassword
            $otherCredential = New-Object System.Management.Automation.PSCredential("$env:COMPUTERNAME\$otherUser", $securePassword)

            $splatOtherCreate = @{
                FilePath        = $localDb
                ArgumentList    = "create", $sameName
                Credential      = $otherCredential
                LoadUserProfile = $true
                WindowStyle     = "Hidden"
                Wait            = $true
                PassThru        = $true
            }
            $otherCreate = Start-Process @splatOtherCreate
            if ($otherCreate.ExitCode -ne 0) {
                throw "Could not create LocalDB instance $sameName as $otherUser (exit code $($otherCreate.ExitCode))."
            }
            $otherCreated = $true

            # The shared name of the other user's instance equals the private name of ours.
            $null = & $localDb share "$env:COMPUTERNAME\$otherUser" $sameName $sameName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not share LocalDB instance $sameName of $otherUser."
            }
            $shared = $true

            $null = & $localDb create $sameName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not create LocalDB instance $sameName."
            }
            $ownCreated = $true
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                if ($ownCreated) {
                    $null = & $localDb stop $sameName -k
                    $null = & $localDb delete $sameName
                }
                if ($otherCreated) {
                    # Unshare takes the private name in the namespace of the caller, so the owner
                    # removes the shared name of its instance before deleting it.
                    if ($shared) {
                        $splatOtherUnshare = @{
                            FilePath        = $localDb
                            ArgumentList    = "unshare", $sameName
                            Credential      = $otherCredential
                            LoadUserProfile = $true
                            WindowStyle     = "Hidden"
                            Wait            = $true
                        }
                        Start-Process @splatOtherUnshare
                    }
                    $splatOtherDelete = @{
                        FilePath        = $localDb
                        ArgumentList    = "delete", $sameName
                        Credential      = $otherCredential
                        LoadUserProfile = $true
                        WindowStyle     = "Hidden"
                        Wait            = $true
                    }
                    Start-Process @splatOtherDelete
                }
                if ($userCreated) {
                    $localComputer.Delete("User", $otherUser)
                    Get-CimInstance -ClassName Win32_UserProfile |
                        Where-Object { $PSItem.LocalPath -like "*\$otherUser" } |
                        Remove-CimInstance -ErrorAction SilentlyContinue
                }
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "lists the owned instance and the shared instance of the other user apart" {
            $own = @(Get-DbaLocalDbInstance -Name $sameName)
            $own.Count | Should -Be 1
            $own[0].Owner | Should -Be $currentUser
            $other = @(Get-DbaLocalDbInstance -Name ".\$sameName")
            $other.Count | Should -Be 1
            $other[0].Owner | Should -Be "$env:COMPUTERNAME\$otherUser"
        }

        It "never starts or stops the shared instance of the other user" {
            @(Start-DbaLocalDbInstance -Name ".\$sameName").Count | Should -Be 0
            $WarnVar | Should -Match "belongs to $([regex]::Escape("$env:COMPUTERNAME\$otherUser"))"
            @(Stop-DbaLocalDbInstance -Name ".\$sameName").Count | Should -Be 0
            $WarnVar | Should -Match "belongs to"
        }

        It "never applies the other user's report to the owned instance with the same name" {
            # The other user would list its instance under the private name. The report of the
            # shared name carries the same owner and computer, so a serialized copy with the
            # private name is the report as it would arrive from the other user's session.
            $otherReport = Get-DbaLocalDbInstance -Name ".\$sameName"
            $serializer = [System.Management.Automation.PSSerializer]
            $piped = $serializer::Deserialize($serializer::Serialize($otherReport))
            $piped.Name = $sameName
            $piped.Owner | Should -Be "$env:COMPUTERNAME\$otherUser"

            @($piped | Start-DbaLocalDbInstance).Count | Should -Be 0
            $WarnVar | Should -Match "describes LocalDB instance $sameName of"
            @($piped | Stop-DbaLocalDbInstance).Count | Should -Be 0
            $WarnVar | Should -Match "describes LocalDB instance $sameName of"
            @($piped | Remove-DbaLocalDbInstance -Force).Count | Should -Be 0
            $WarnVar | Should -Match "describes LocalDB instance $sameName of"

            $own = @(Get-DbaLocalDbInstance -Name $sameName)
            $own.Count | Should -Be 1
            $own[0].Owner | Should -Be $currentUser
            $own[0].State | Should -Be "Stopped"
        }

        It "removes only the owned instance when both are piped" {
            $result = @(Get-DbaLocalDbInstance -Name $sameName, ".\$sameName" | Remove-DbaLocalDbInstance)
            $WarnVar | Should -Match "is a shared name"
            $result.Count | Should -Be 1
            $result[0].Name | Should -Be $sameName
            $result[0].Owner | Should -Be $currentUser
            @(Get-DbaLocalDbInstance -Name $sameName).Count | Should -Be 0
            @(Get-DbaLocalDbInstance -Name ".\$sameName").Count | Should -Be 1
        }

        # A shared name can be pointed to another instance while a confirmation prompt waits.
        # The commands prompt for real, and LocalDB moves the shared name while the prompt waits.
        # An instance has one shared name, and only an administrator can share, so every test
        # moves a name of its own to an instance of its own of the other user, and nothing has
        # to be unshared between.
        Context "Shared name moved to the other user while waiting for confirmation" {
            BeforeAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $movedOwn = "dbatoolsci_movedown_$(Get-Random)"
                $movedOtherStart = "dbatoolsci_movedstart_$(Get-Random)"
                $movedOtherStop = "dbatoolsci_movedstop_$(Get-Random)"
                $aliasStart = "dbatoolsci_aliasstart_$(Get-Random)"
                $aliasStop = "dbatoolsci_aliasstop_$(Get-Random)"
                $movedOwnCreated = $false
                $movedOtherCreated = @()

                # Runs SqlLocalDB.exe as the other user and returns its exit code.
                function Invoke-OtherLocalDb {
                    param (
                        [string[]]$Arguments
                    )
                    $splatOtherLocalDb = @{
                        FilePath        = $localDb
                        ArgumentList    = $Arguments
                        Credential      = $otherCredential
                        LoadUserProfile = $true
                        WindowStyle     = "Hidden"
                        Wait            = $true
                        PassThru        = $true
                    }
                    (Start-Process @splatOtherLocalDb).ExitCode
                }

                $null = & $localDb create $movedOwn
                if ($LASTEXITCODE -ne 0) {
                    throw "Could not create LocalDB instance $movedOwn."
                }
                $movedOwnCreated = $true
                foreach ($otherName in $movedOtherStart, $movedOtherStop) {
                    $otherExitCode = Invoke-OtherLocalDb -Arguments "create", $otherName
                    if ($otherExitCode -ne 0) {
                        throw "Could not create LocalDB instance $otherName as $otherUser (exit code $otherExitCode)."
                    }
                    $movedOtherCreated += $otherName
                }
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            AfterAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                try {
                    if ($movedOwnCreated) {
                        $null = & $localDb stop $movedOwn -k
                        $null = & $localDb delete $movedOwn
                    }
                    foreach ($otherName in $movedOtherCreated) {
                        $null = Invoke-OtherLocalDb -Arguments "unshare", $otherName
                        $null = Invoke-OtherLocalDb -Arguments "delete", $otherName
                    }
                } finally {
                    $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
                }
            }

            It "does not start the instance of the other user" {
                $null = & $localDb share $movedOwn $aliasStart
                $LASTEXITCODE | Should -Be 0
                (Get-DbaLocalDbInstance -Name ".\$aliasStart").Owner | Should -Be $currentUser
                $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
                $splatMoveStart = @{
                    ScriptBlock = { param($Name) Start-DbaLocalDbInstance -Name $Name -Confirm }
                    Parameters  = @{ Name = ".\$aliasStart" }
                    Program     = @(
                        @{ FilePath = $localDb; ArgumentList = "unshare", $movedOwn },
                        @{ FilePath = $localDb; ArgumentList = "share", "$env:COMPUTERNAME\$otherUser", $movedOtherStart, $aliasStart }
                    )
                }
                $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatMoveStart
                $confirmed.PromptCount | Should -Be 1
                $confirmed.Output.Count | Should -Be 0
                $confirmedWarnings = $confirmed.Warnings -join " "
                $confirmedWarnings | Should -Match "belongs to $([regex]::Escape("$env:COMPUTERNAME\$otherUser")) since the confirmation"
                $confirmedWarnings | Should -Match "It was not started"
                $moved = Get-DbaLocalDbInstance -Name ".\$aliasStart"
                $moved.Owner | Should -Be "$env:COMPUTERNAME\$otherUser"
                $moved.State | Should -Be "Stopped"
            }

            It "does not stop through the moved name" {
                (Get-DbaLocalDbInstance -Name $movedOwn).SharedName | Should -BeNullOrEmpty
                $null = & $localDb share $movedOwn $aliasStop
                $LASTEXITCODE | Should -Be 0
                $null = & $localDb start $movedOwn
                $LASTEXITCODE | Should -Be 0
                (Get-DbaLocalDbInstance -Name ".\$aliasStop").Owner | Should -Be $currentUser
                $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
                $splatMoveStop = @{
                    ScriptBlock = { param($Name) Stop-DbaLocalDbInstance -Name $Name -Confirm }
                    Parameters  = @{ Name = ".\$aliasStop" }
                    Program     = @(
                        @{ FilePath = $localDb; ArgumentList = "unshare", $movedOwn },
                        @{ FilePath = $localDb; ArgumentList = "share", "$env:COMPUTERNAME\$otherUser", $movedOtherStop, $aliasStop }
                    )
                }
                $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatMoveStop
                $confirmed.PromptCount | Should -Be 1
                $confirmed.Output.Count | Should -Be 0
                $confirmedWarnings = $confirmed.Warnings -join " "
                $confirmedWarnings | Should -Match "belongs to $([regex]::Escape("$env:COMPUTERNAME\$otherUser")) since the confirmation"
                $confirmedWarnings | Should -Match "It was not stopped"
                (Get-DbaLocalDbInstance -Name ".\$aliasStop").Owner | Should -Be "$env:COMPUTERNAME\$otherUser"
                (Get-DbaLocalDbInstance -Name $movedOwn).State | Should -Be "Running"
            }
        }
    }

    Context "Shared name moved between instances of the same owner" -Skip:($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        BeforeDiscovery {
            $moveCases = @(
                @{
                    Action       = "start"
                    InitialState = "Stopped"
                    Command      = { param($Name) Start-DbaLocalDbInstance -Name $Name -Confirm }
                },
                @{
                    Action       = "stop"
                    InitialState = "Running"
                    Command      = { param($Name) Stop-DbaLocalDbInstance -Name $Name -Kill -Confirm }
                }
            )
        }

        BeforeEach {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $firstName = "dbatoolsci_first_$(Get-Random)"
            $secondName = "dbatoolsci_second_$(Get-Random)"
            $movingAlias = "dbatoolsci_moving_$(Get-Random)"
            $createdNames = @()
            foreach ($privateName in $firstName, $secondName) {
                $null = New-DbaLocalDbInstance -Name $privateName
                $createdNames += $privateName
            }
            $null = & $localDb share $firstName $movingAlias
            if ($LASTEXITCODE -ne 0) {
                throw "Could not share LocalDB instance $firstName."
            }
            if ($InitialState -eq "Running") {
                $null = Start-DbaLocalDbInstance -Name $createdNames
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterEach {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            foreach ($privateName in $createdNames) {
                $null = & $localDb unshare $privateName
                $null = & $localDb stop $privateName -k
                $null = & $localDb delete $privateName
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "does not <Action> either instance when the alias moves during confirmation" -ForEach $moveCases {
            $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
            $splatMove = @{
                ScriptBlock = $Command
                Parameters  = @{ Name = ".\$movingAlias" }
                Program     = @(
                    @{ FilePath = $localDb; ArgumentList = "unshare", $firstName },
                    @{ FilePath = $localDb; ArgumentList = "share", $secondName, $movingAlias }
                )
            }
            $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatMove
            $confirmed.PromptCount | Should -Be 1
            $confirmed.Output.Count | Should -Be 0
            ($confirmed.Warnings -join " ") | Should -Match "changed from $firstName to $secondName"
            $first = Get-DbaLocalDbInstance -Name $firstName
            $second = Get-DbaLocalDbInstance -Name $secondName
            $second.SharedName | Should -Be $movingAlias
            $second.Version | Should -Be $first.Version
            $first.State | Should -Be $InitialState
            $second.State | Should -Be $InitialState
        }
    }

    Context "Shared instance of the current user" -Skip:($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $sharedOwnName = "dbatoolsci_sharedown_$(Get-Random)"
            $aliasName = "dbatoolsci_alias_$(Get-Random)"
            $sharedOwnCreated = $false
            $aliasShared = $false
            $null = & $localDb create $sharedOwnName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not create LocalDB instance $sharedOwnName."
            }
            $sharedOwnCreated = $true
            $null = & $localDb share $sharedOwnName $aliasName
            if ($LASTEXITCODE -ne 0) {
                throw "Could not share LocalDB instance $sharedOwnName."
            }
            $aliasShared = $true
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                if ($aliasShared) {
                    $null = & $localDb unshare $sharedOwnName
                }
                if ($sharedOwnCreated) {
                    $null = & $localDb delete $sharedOwnName
                }
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "starts and stops the owned instance through its shared name" {
            $started = @(Start-DbaLocalDbInstance -Name ".\$aliasName")
            $WarnVar | Should -BeNullOrEmpty
            $started.Count | Should -Be 1
            $started[0].Name | Should -Be $sharedOwnName
            $started[0].State | Should -Be "Running"
            (Get-DbaLocalDbInstance -Name $sharedOwnName).State | Should -Be "Running"

            $stopped = @(Stop-DbaLocalDbInstance -Name ".\$aliasName")
            $WarnVar | Should -BeNullOrEmpty
            $stopped.Count | Should -Be 1
            $stopped[0].Name | Should -Be $sharedOwnName
            $stopped[0].State | Should -Be "Stopped"
            (Get-DbaLocalDbInstance -Name $sharedOwnName).State | Should -Be "Stopped"
        }

        It "refuses to remove an instance through its shared name" {
            @(Remove-DbaLocalDbInstance -Name ".\$aliasName" -Force).Count | Should -Be 0
            $WarnVar | Should -Match "is a shared name"
        }

        It "refuses to remove an instance that is still shared and removes it once the shared name is gone" {
            @(Remove-DbaLocalDbInstance -Name $sharedOwnName -Force).Count | Should -Be 0
            $WarnVar | Should -Match "is shared as"
            @(Get-DbaLocalDbInstance -Name $sharedOwnName).Count | Should -Be 1

            # The command the warning names: unshare takes the private name, not the shared one.
            $null = & $localDb unshare $sharedOwnName
            $LASTEXITCODE | Should -Be 0
            (Get-DbaLocalDbInstance -Name $sharedOwnName).SharedName | Should -BeNullOrEmpty
            $result = @(Remove-DbaLocalDbInstance -Name $sharedOwnName)
            $WarnVar | Should -BeNullOrEmpty
            $result[0].Status | Should -Be "Removed"
            @(Get-DbaLocalDbInstance -Name $sharedOwnName).Count | Should -Be 0
        }
    }
}
