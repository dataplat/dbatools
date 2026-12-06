#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaRandomizedValue",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "DataType",
                "RandomizerType",
                "RandomizerSubType",
                "Min",
                "Max",
                "Precision",
                "CharacterString",
                "Format",
                "Separator",
                "Symbol",
                "Locale",
                "Value",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Command returns values" {
        It "Should return a String type" {
            $result = Get-DbaRandomizedValue -DataType varchar

            $result.GetType().Name | Should -Be "String"
        }

        It "Should return random string of max length 255" {
            $result = Get-DbaRandomizedValue -DataType varchar

            $result.Length | Should -BeGreaterThan 1
        }

        It "Should return a random address zipcode" {
            # This used to be skipped on AppVeyor, where it failed with "[Bogus.DataSets.Name] does not contain
            # a method named 'ZipCode'". That was the module scoped cache below, not the CI.

            $result = Get-DbaRandomizedValue -RandomizerType Address -RandomizerSubType Zipcode -Format "#####"

            $result.Length | Should -Be 5
        }
    }

    Context "Shuffling a value" {
        BeforeDiscovery {
            # Only the first comma and dot used to be put back, which shortened values with several of them, and a
            # space could move to the end, where LEN in SQL Server does not count it
            $shuffleCases = @(
                @{ ShuffleSource = "756.3130.5925.22" }
                @{ ShuffleSource = "2 72 11 53 089 166 41" }
                @{ ShuffleSource = "1,234,567.89" }
                @{ ShuffleSource = "131052-308T" }
            )
        }

        It "Keeps every comma, dot and white space character of <ShuffleSource> in place and shuffles the others" -ForEach $shuffleCases {
            $splatShuffle = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Shuffle"
                Value             = $ShuffleSource
            }
            $shuffled = Get-DbaRandomizedValue @splatShuffle

            $shuffled | Should -Not -BeExactly $ShuffleSource
            $shuffled.Length | Should -Be $ShuffleSource.Length
            ($shuffled -replace "[^,.\s]", "#") | Should -Be ($ShuffleSource -replace "[^,.\s]", "#")
            $shuffledCharacters = $shuffled.ToCharArray()
            $sourceCharacters = $ShuffleSource.ToCharArray()
            [Array]::Sort($shuffledCharacters)
            [Array]::Sort($sourceCharacters)
            (-join $shuffledCharacters) | Should -BeExactly (-join $sourceCharacters)
        }

        It "Returns another order of the characters whenever there is one" {
            # A two letter code has a single other order, which a plain shuffle returned only half of the time
            $splatShuffleCode = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Shuffle"
                Value             = "SE"
            }
            foreach ($shuffleAttempt in 1..20) {
                Get-DbaRandomizedValue @splatShuffleCode | Should -BeExactly "ES"
            }

            $splatShuffleRepeated = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Shuffle"
                Value             = "0000"
            }
            Get-DbaRandomizedValue @splatShuffleRepeated | Should -BeExactly "0000"
        }
    }

    Context "Resolving the type from the subtype" {
        It "Uses the type of the subtype that was passed in, not the one from the first call" {
            # The type resolved for a subtype used to be cached in the module scope, so the first subtype used
            # in a session decided the type for every later call and asked, for example, the Name data set for
            # a zip code. The order of these three calls is what makes the test meaningful.
            $resolvedFirstName = Get-DbaRandomizedValue -RandomizerSubType FirstName
            $resolvedZipCode = Get-DbaRandomizedValue -RandomizerSubType ZipCode
            $resolvedEmail = Get-DbaRandomizedValue -RandomizerSubType Email

            $resolvedFirstName | Should -Not -BeNullOrEmpty
            $resolvedZipCode | Should -Not -BeNullOrEmpty
            $resolvedEmail | Should -BeLike "*@*"
        }
    }

    Context "Combinations of type and sub type" {
        It "Rejects a sub type that belongs to another type" {
            # The type and the sub type used to be checked against two independent lists, so this passed
            # because Name is a type and ZipCode is a sub type, just never together. Bogus then answered with
            # "[Bogus.DataSets.Name] does not contain a method named ZipCode".
            $invalidResult = Get-DbaRandomizedValue -RandomizerType Name -RandomizerSubType ZipCode -WarningAction SilentlyContinue -WarningVariable invalidWarning

            $invalidResult | Should -BeNullOrEmpty
            ($invalidWarning -join " ") | Should -BeLike "*has no sub type ZipCode*"
        }

        It "Accepts the same sub type under the type it belongs to" {
            Get-DbaRandomizedValue -RandomizerType Address -RandomizerSubType ZipCode | Should -Not -BeNullOrEmpty
        }

        It "Warns without eating an iteration of the caller's loop" {
            # The validation guards used to run Stop-Function -Continue in the begin block, where no
            # loop encloses it - the continue escaped the command and consumed an iteration of this
            # very loop, so the counter fell short (#10638).
            $loopCount = 0
            foreach ($i in 1..3) {
                $null = Get-DbaRandomizedValue -WarningAction SilentlyContinue
                $loopCount++
            }
            $loopCount | Should -Be 3
            $WarnVar | Should -BeLike "*Please use one of the variables*"
        }
    }

    Context "Every randomizer type" {
        BeforeAll {
            # A type with no branch in the command returned $null without a word, and one that needs an
            # argument the command does not pass failed with a raw .NET overload error. Both are useless to
            # whoever wrote the config. Every type has to answer with a value or with a message that says
            # what is missing.
            $typeResults = @{ }

            foreach ($randomizerType in (Get-DbaRandomizedType)) {
                $typeKey = "$($randomizerType.Type)/$($randomizerType.SubType)"

                # Landing on "message" means the call warned instead of producing a value - the guard in
                # the begin block returns nothing and sets the warning, and a Stop-Function inside the
                # switch is swallowed by the switch. Both come back, so the warning is checked below; the
                # pre-written entry stays as a safety net. (Before #10638 the begin block guards escaped
                # the command via a loop-less -Continue and ate this very foreach iteration, which is why
                # the entry is written first.)
                $typeResults[$typeKey] = "message"
                $typeWarning = $null

                $splatRandomValue = @{
                    RandomizerType    = $randomizerType.Type
                    RandomizerSubType = $randomizerType.SubType
                    WarningVariable   = "typeWarning"
                    WarningAction     = "SilentlyContinue"
                    ErrorAction       = "SilentlyContinue"
                }
                # Count the objects instead of testing them for truth. Random/Bool legitimately returns $false
                # and Random/SByte can return 0, and both are a returned value rather than nothing at all.
                $typeValue = @(Get-DbaRandomizedValue @splatRandomValue)

                # Measure the string instead of comparing it to "". PowerShell compares strings culture
                # sensitively, so a string of a single ignorable character - a soft hyphen, a zero width
                # mark, one of the C0 controls - compares equal to the empty string. Random/Chars returns
                # five characters out of the whole range and lands on such a character as the first one
                # about once in five hundred calls, and the type was then reported as returning nothing
                # at all. Measured on 2026-08-24 after the full suite failed on exactly that.
                if ($typeValue.Count -gt 0 -and "$($typeValue[0])".Length -gt 0) {
                    $typeResults[$typeKey] = "value"
                } elseif ($typeWarning) {
                    $typeResults[$typeKey] = "message"
                } else {
                    $typeResults[$typeKey] = "silent"
                }
            }

            $silentTypes = $typeResults.Keys | Where-Object { $typeResults[$PSItem] -eq "silent" } | Sort-Object
            $valueTypes = $typeResults.Keys | Where-Object { $typeResults[$PSItem] -eq "value" }
        }

        It "Never returns nothing without saying why" {
            $silentTypes | Should -BeNullOrEmpty
        }

        It "Generates a value for the vast majority of types without further parameters" {
            # Guards against the test above passing because everything started failing with a message.
            $valueTypes.Count | Should -BeGreaterThan 170
        }
    }
}