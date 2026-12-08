#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-XpDirTreeRestoreFile",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    InModuleScope dbatools {
        BeforeAll {
            #mock Connect-DbaInstance { $true }
            Mock Test-DbaPath { $true }
        }

        Context "Test Connection and User Rights" {
            It "Should throw on an invalid SQL Connection" {
                #mock Test-SQLConnection {(1..12) | %{[System.Collections.ArrayList]$t += @{ConnectSuccess = $false}}}
                Mock Connect-DbaInstance { throw "Mocked connection failure" }
                { Get-XpDirTreeRestoreFile -path c:\dummy -SqlInstance bad\bad -EnableException } | Should -Throw -ExpectedMessage "Mocked connection failure"
            }
            It "Should throw if SQL Server can't see the path" {
                Mock Test-DbaPath { $false }
                Mock Connect-DbaInstance { [DbaInstanceParameter]"bad\bad" }
                { Get-XpDirTreeRestoreFile -path c:\dummy -SqlInstance bad\bad -EnableException } | Should -Throw -ExpectedMessage "*cannot access c:\dummy*"
            }
        }
        Context "Non recursive filestructure" {
            BeforeAll {
                $array = (@{ subdirectory = "full.bak"; depth = 1; file = 1 },
                    @{ subdirectory = "full2.bak"; depth = 1; file = 1 })
                Mock Connect-DbaInstance -MockWith {
                    $obj = [PSCustomObject]@{
                        Name                 = "BASEName"
                        NetName              = "BASENetName"
                        ComputerName         = "BASEComputerName"
                        InstanceName         = "BASEInstanceName"
                        DomainInstanceName   = "BASEDomainInstanceName"
                        InstallDataDirectory = "BASEInstallDataDirectory"
                        ErrorLogPath         = "BASEErrorLog_{0}_{1}_{2}_Path" -f "'", '"', ']'
                        ServiceName          = "BASEServiceName"
                        VersionMajor         = 9
                        ConnectionContext    = New-Object PSObject
                    }
                    Add-Member -InputObject $obj.ConnectionContext -Name ConnectionString  -MemberType NoteProperty -Value "put=an=equal=in=it"
                    Add-Member -InputObject $obj -Name Query -MemberType ScriptMethod -Value {
                        param($query)
                        if ($query -eq "EXEC master.sys.xp_dirtree N'c:\temp\',1,1;") {
                            return $array
                        }
                    }
                    $obj.PSObject.TypeNames.Clear()
                    $obj.PSObject.TypeNames.Add("Microsoft.SqlServer.Management.Smo.Server")
                    return $obj
                }
                $results = Get-XpDirTreeRestoreFile -path c:\temp -SqlInstance bad\bad -EnableException
            }
            It "Should return an array of 2 files" {
                $results.count | Should -BeExactly 2
            }
            It "Should return a file in c:\temp" {
                $results[0].Fullname | Should -BeLike "c:\temp\*bak"
            }
            It "Should return another file in C:\temp" {
                $results[1].Fullname | Should -BeLike "c:\temp\*bak"
            }
        }
        Context "Recursive Filestructure" {
            BeforeAll {
                $array = (@{ subdirectory = "full.bak"; depth = 1; file = 1 },
                    @{ subdirectory = "full2.bak"; depth = 1; file = 1 },
                    @{ subdirectory = "recurse"; depth = 1; file = 0 })
                $array2 = (@{ subdirectory = "fulllow.bak"; depth = 1; file = 1 },
                    @{ subdirectory = "full2low.bak"; depth = 1; file = 1 })
                Mock Connect-DbaInstance -MockWith {
                    $obj = [PSCustomObject]@{
                        Name                 = "BASEName"
                        NetName              = "BASENetName"
                        ComputerName         = "BASEComputerName"
                        InstanceName         = "BASEInstanceName"
                        DomainInstanceName   = "BASEDomainInstanceName"
                        InstallDataDirectory = "BASEInstallDataDirectory"
                        ErrorLogPath         = "BASEErrorLog_{0}_{1}_{2}_Path" -f "'", '"', ']'
                        ServiceName          = "BASEServiceName"
                        VersionMajor         = 9
                        ConnectionContext    = New-Object PSObject
                    }
                    Add-Member -InputObject $obj.ConnectionContext -Name ConnectionString  -MemberType NoteProperty -Value "put=an=equal=in=it"
                    Add-Member -InputObject $obj -Name Query -MemberType ScriptMethod -Value {
                        param($query)
                        if ($query -eq "EXEC master.sys.xp_dirtree N'c:\temp\recurse\',1,1;") {
                            return $array2
                        }
                        if ($query -eq "EXEC master.sys.xp_dirtree N'c:\temp\',1,1;") {
                            return $array
                        }
                    }
                    $obj.PSObject.TypeNames.Clear()
                    $obj.PSObject.TypeNames.Add("Microsoft.SqlServer.Management.Smo.Server")
                    return $obj
                }


                $results = Get-XpDirTreeRestoreFile -path c:\temp -SqlInstance bad\bad -EnableException
            }
            It "Should return array of 4 files - recursion" {
                $results.count | Should -BeExactly 4
            }
            It "Should return C:\temp\recurse\fulllow.bak" {
                ($results | Where-Object Fullname -eq "C:\temp\recurse\fulllow.bak" | Measure-Object).count | Should -BeExactly 1
            }
            It "Should return C:\temp\recurse\fulllow.bak" {
                ($results | Where-Object Fullname -eq "C:\temp\recurse\full2low.bak" | Measure-Object).count | Should -BeExactly 1
            }
            It "Should return C:\temp\recurse\fulllow.bak" {
                ($results | Where-Object Fullname -eq "C:\temp\full.bak" | Measure-Object).count | Should -BeExactly 1
            }
            It "Should return C:\temp\recurse\fulllow.bak" {
                ($results | Where-Object Fullname -eq "C:\temp\full2.bak" | Measure-Object).count | Should -BeExactly 1
            }
        }
        Context "A subfolder the instance cannot access" {
            BeforeAll {
                $array = (@{ subdirectory = "full.bak"; depth = 1; file = 1 },
                    @{ subdirectory = "recurse"; depth = 1; file = 0 },
                    @{ subdirectory = "zok"; depth = 1; file = 0 })
                $zokArray = @(@{ subdirectory = "log.trn"; depth = 1; file = 1 })
                Mock Test-DbaPath { $Path -notlike "*recurse*" }
                Mock Connect-DbaInstance -MockWith {
                    $obj = [PSCustomObject]@{
                        Name                 = "BASEName"
                        NetName              = "BASENetName"
                        ComputerName         = "BASEComputerName"
                        InstanceName         = "BASEInstanceName"
                        DomainInstanceName   = "BASEDomainInstanceName"
                        InstallDataDirectory = "BASEInstallDataDirectory"
                        ErrorLogPath         = "BASEErrorLog_{0}_{1}_{2}_Path" -f "'", '"', ']'
                        ServiceName          = "BASEServiceName"
                        VersionMajor         = 9
                        ConnectionContext    = New-Object PSObject
                    }
                    Add-Member -InputObject $obj.ConnectionContext -Name ConnectionString  -MemberType NoteProperty -Value "put=an=equal=in=it"
                    Add-Member -InputObject $obj -Name Query -MemberType ScriptMethod -Value {
                        param($query)
                        if ($query -eq "EXEC master.sys.xp_dirtree N'c:\temp\',1,1;") {
                            return $array
                        }
                        if ($query -eq "EXEC master.sys.xp_dirtree N'c:\temp\zok\',1,1;") {
                            return $zokArray
                        }
                    }
                    $obj.PSObject.TypeNames.Clear()
                    $obj.PSObject.TypeNames.Add("Microsoft.SqlServer.Management.Smo.Server")
                    return $obj
                }
            }
            It "Should throw with -EnableException also when the failure is in a subfolder" {
                # The integration tests cannot build a subfolder that the instance lists but cannot access, so the
                # passing on of -EnableException to the subfolders is checked here.
                { Get-XpDirTreeRestoreFile -path c:\temp -SqlInstance bad\bad -EnableException } | Should -Throw -ExpectedMessage "*cannot access c:\temp\recurse\*"
            }
            It "Should warn about that subfolder without -EnableException and list the folder and the other subfolders" {
                $output = Get-XpDirTreeRestoreFile -path c:\temp -SqlInstance bad\bad -WarningVariable subfolderWarnings 3> $null
                $output.FullName | Should -Be @("c:\temp\full.bak", "c:\temp\zok\log.trn")
                @($subfolderWarnings) | Should -HaveCount 1
                "$subfolderWarnings" | Should -BeLike "*cannot access c:\temp\recurse\*"
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # The function is private, so the tests call it in the scope of the module. They hand it a connected server,
        # which keeps the credential of the test configuration out of that scope.
        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle

        # A folder the instance can see, with a subfolder whose name the T-SQL has to quote: an apostrophe, a space and
        # two characters outside the code page of the server. The backup goes into that subfolder.
        $folderPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $subfolderPath = "$folderPath\O'Brien " + [char]0x6F22 + [char]0x5B57
        $null = New-Item -Path $subfolderPath -ItemType Directory

        $dbName = "dbatoolsci_xpdirtree_$(Get-Random)"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbName
        $splatBackup = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $dbName
            Path        = $folderPath
            FilePath    = "$dbName.bak"
        }
        $null = Backup-DbaDatabase @splatBackup
        Move-Item -LiteralPath "$folderPath\$dbName.bak" -Destination $subfolderPath
        $backupFile = "$subfolderPath\$dbName.bak"

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $folderPath -Recurse -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Folders whose names the T-SQL has to quote" {
        It "Lists such a folder" {
            $listedFiles = InModuleScope dbatools -Parameters @{ Server = $server; FolderPath = $subfolderPath } {
                Get-XpDirTreeRestoreFile -Path $FolderPath -SqlInstance $Server -EnableException
            }
            $listedFiles.FullName | Should -Be $backupFile
        }

        It "Lists such a folder as a subfolder" {
            $listedFiles = InModuleScope dbatools -Parameters @{ Server = $server; FolderPath = $folderPath } {
                Get-XpDirTreeRestoreFile -Path $FolderPath -SqlInstance $Server -EnableException
            }
            $listedFiles.FullName | Should -Be $backupFile
        }

        It "Lets Get-DbaBackupInformation find the backup in such a subfolder" {
            $backupInfo = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $folderPath
            $WarnVar | Should -BeNullOrEmpty
            $backupInfo.Database | Should -Be $dbName
        }
    }

    Context "Paths it cannot list" {
        BeforeDiscovery {
            $urlCases = @(
                @{ Kind = "an S3"; Url = "s3://dbatoolsci.invalid/bucket/FULL" }
                @{ Kind = "an Azure Blob Storage"; Url = "https://dbatoolsci.invalid/container/FULL" }
            )
        }

        It "Warns once about a folder the instance cannot access and lists nothing" {
            $missingPath = "$folderPath\dbatoolsci_missing"
            $listResult = InModuleScope dbatools -Parameters @{ Server = $server; FolderPath = $missingPath } {
                $listedFiles = Get-XpDirTreeRestoreFile -Path $FolderPath -SqlInstance $Server -WarningVariable listWarnings 3> $null
                [PSCustomObject]@{
                    Files    = @($listedFiles)
                    Warnings = @($listWarnings)
                }
            }
            $listResult.Files | Should -BeNullOrEmpty
            $listResult.Warnings.Count | Should -Be 1
            "$($listResult.Warnings)" | Should -BeLike "*cannot access $missingPath*"
        }

        It "Refuses <Kind> URL with one warning that says why, and lists nothing" -ForEach $urlCases {
            $listResult = InModuleScope dbatools -Parameters @{ Server = $server; FolderPath = $Url } {
                $listedFiles = Get-XpDirTreeRestoreFile -Path $FolderPath -SqlInstance $Server -WarningVariable listWarnings 3> $null
                [PSCustomObject]@{
                    Files    = @($listedFiles)
                    Warnings = @($listWarnings)
                }
            }
            $listResult.Files | Should -BeNullOrEmpty
            $listResult.Warnings.Count | Should -Be 1
            "$($listResult.Warnings)" | Should -BeLike "*Cannot list the files of $Url*"
        }
    }
}