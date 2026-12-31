#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Test-Bound",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    InModuleScope dbatools {
        Context "Binding in the calling function" {
            BeforeDiscovery {
                $boundValues = @(
                    @{ Case = "null"; Value = $null }
                    @{ Case = "false"; Value = $false }
                    @{ Case = "zero"; Value = 0 }
                    @{ Case = "an empty string"; Value = "" }
                    @{ Case = "an empty array"; Value = @() }
                )
            }

            BeforeAll {
                function Test-CallerBinding {
                    [CmdletBinding()]
                    param (
                        [Parameter(ValueFromPipeline)]
                        [Alias("Name")]
                        [object]$Value = "default"
                    )
                    process {
                        Test-Bound Value
                    }
                }

                function Test-ReadOnlyBinding {
                    param ([switch]$ReadOnly)
                    Test-Bound ReadOnly
                }
            }

            It "ignores a default in the parameter declaration" {
                Test-CallerBinding | Should -BeFalse
            }

            It "counts an explicit value of <Case> as bound" -ForEach $boundValues {
                Test-CallerBinding -Value $Value | Should -BeTrue
            }

            It "uses the declared name when the caller uses an alias" {
                Test-CallerBinding -Name "Sales" | Should -BeTrue
            }

            It "counts a value supplied by PSDefaultParameterValues" {
                $PSDefaultParameterValues = @{ "Test-CallerBinding:Value" = "Sales" }
                Test-CallerBinding | Should -BeTrue
            }

            It "sees the pipeline parameter for each input object" {
                $results = @("Sales", "Archive" | Test-CallerBinding)
                $results | Should -Be @($true, $true)
            }

            It "distinguishes an omitted switch from an explicitly disabled switch" {
                Test-ReadOnlyBinding | Should -BeFalse
                Test-ReadOnlyBinding -ReadOnly:$false | Should -BeTrue
            }
        }

        Context "Counting named parameters" {
            BeforeAll {
                $bound = @{ Database = $null; ReadOnly = $false; Other = 0 }
            }

            It "requires at least one requested name by default" {
                Test-Bound Database, Login -BoundParameters $bound | Should -BeTrue
                Test-Bound Login, User -BoundParameters $bound | Should -BeFalse
            }

            It "requires all requested names with And" {
                $splatAll = @{
                    And             = $true
                    BoundParameters = $bound
                }
                Test-Bound Database, ReadOnly @splatAll | Should -BeTrue
                Test-Bound Database, Login @splatAll | Should -BeFalse
            }

            It "negates the combined result with Not" {
                $splatNone = @{
                    Not             = $true
                    BoundParameters = $bound
                }
                Test-Bound Login, User @splatNone | Should -BeTrue
                Test-Bound Database, Login @splatNone | Should -BeFalse
            }

            It "returns true with Not and And unless all requested names are bound" {
                $splatNotAll = @{
                    Not             = $true
                    And             = $true
                    BoundParameters = $bound
                }
                Test-Bound Login, User @splatNotAll | Should -BeTrue
                Test-Bound Database, Login @splatNotAll | Should -BeTrue
                Test-Bound Database, ReadOnly @splatNotAll | Should -BeFalse
            }

            It "returns true with Not and Max 1 unless exactly one requested name is bound" {
                $splatNotOne = @{
                    Not             = $true
                    Max             = 1
                    BoundParameters = $bound
                }
                Test-Bound Login, User @splatNotOne | Should -BeTrue
                Test-Bound Database, Login @splatNotOne | Should -BeFalse
                Test-Bound Database, ReadOnly @splatNotOne | Should -BeTrue
            }

            It "counts only the requested names and includes both limits" {
                $splatCount = @{
                    BoundParameters = $bound
                    Min             = 2
                    Max             = 2
                }
                Test-Bound Database, Login, User @splatCount | Should -BeFalse
                Test-Bound Database, ReadOnly, Login @splatCount | Should -BeTrue
                Test-Bound Database, ReadOnly, Other @splatCount | Should -BeFalse
            }

            It "allows an omitted optional selection with Min zero" {
                $splatOptional = @{
                    BoundParameters = @{}
                    Min             = 0
                    Max             = 1
                }
                Test-Bound Database, AllDatabases @splatOptional | Should -BeTrue
            }
        }
    }
}
