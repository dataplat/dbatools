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

        It "Moves a character outside of the basic plane of Unicode as one character" {
            # U+1F600 is two characters for .NET. A shuffle of those turned the two halves around, and the swap for
            # an unchanged order did so every time for such a character on its own. Neither is valid Unicode.
            $emoji = [char]::ConvertFromUtf32(0x1F600)
            $rareLetter = [char]::ConvertFromUtf32(0x20BB7)
            $tornPair = "[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]"
            $splatShuffleEmoji = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Shuffle"
                Value             = $emoji
            }
            foreach ($shuffleAttempt in 1..20) {
                Get-DbaRandomizedValue @splatShuffleEmoji | Should -BeExactly $emoji
            }

            # With a second character there is one other order
            $splatShuffleEmoji.Value = "$($emoji)A"
            foreach ($shuffleAttempt in 1..20) {
                Get-DbaRandomizedValue @splatShuffleEmoji | Should -BeExactly "A$emoji"
            }

            # The space and the dot keep their position, counted in characters of Unicode
            $splatShuffleEmoji.Value = "$($emoji)12 $($rareLetter)34.$($emoji)AB"
            $wholePair = "[\uD800-\uDBFF][\uDC00-\uDFFF]"
            foreach ($shuffleAttempt in 1..50) {
                $shuffledPairs = Get-DbaRandomizedValue @splatShuffleEmoji
                $shuffledPairs | Should -Not -MatchExactly $tornPair
                $shuffledPairs.Length | Should -Be $splatShuffleEmoji.Value.Length
                ($shuffledPairs -replace $wholePair, "#" -replace "[^,.\s]", "#") | Should -BeExactly "### ###.###"
            }
        }

        It "Keeps a combining mark with its letter" {
            # An e with a combining acute accent, U+0301, and an a: the accent went to the a or to the front
            $accentedLetter = "e$([char]0x0301)"
            $splatShuffleAccent = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Shuffle"
                Value             = "$($accentedLetter)a"
            }
            foreach ($shuffleAttempt in 1..20) {
                Get-DbaRandomizedValue @splatShuffleAccent | Should -BeExactly "a$accentedLetter"
            }

            # A dot stays where it is, also when a combining mark follows it
            $accentedDot = ".$([char]0x0301)"
            $splatShuffleAccent.Value = "ab$($accentedDot)c"
            foreach ($shuffleAttempt in 1..20) {
                $shuffledAccent = Get-DbaRandomizedValue @splatShuffleAccent
                $shuffledAccent.Substring(2, 2) | Should -BeExactly $accentedDot
                $shuffledAccent | Should -Not -BeExactly "ab$($accentedDot)c"
            }
        }

        It "Keeps the sign of a number in front of its digits" {
            # -1250 became 12-50, which SQL Server reads as a subtraction, and 1250-, which it rejects
            $splatShuffleNegative = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Shuffle"
                Value             = "-1250.75"
            }
            foreach ($shuffleAttempt in 1..50) {
                $shuffledNegative = Get-DbaRandomizedValue @splatShuffleNegative
                $shuffledNegative | Should -MatchExactly "^-[0-9]{4}\.[0-9]{2}$"
                $shuffledNegative | Should -Not -BeExactly "-1250.75"
                (($shuffledNegative -replace "[^0-9]", "").ToCharArray() | Sort-Object) -join "" | Should -BeExactly "012557"
            }

            # A number can start with its decimal separator: -.57 became 5.-7
            $splatShuffleNegative.Value = "-.57"
            foreach ($shuffleAttempt in 1..20) {
                Get-DbaRandomizedValue @splatShuffleNegative | Should -BeExactly "-.75"
            }
        }
    }

    Context "Keeping the format of a value" {
        BeforeDiscovery {
            $keepFormatCases = @(
                @{ KeepFormatSource = "19650921-3384" }
                @{ KeepFormatSource = "241087A695D" }
                @{ KeepFormatSource = "2 72 11 53 089 166 41" }
                @{ KeepFormatSource = "756.3130.5925.22" }
                @{ KeepFormatSource = "Ab-12/cd 0" }
            )
        }

        It "Replaces every digit and every letter of <KeepFormatSource> and leaves the other characters in place" -ForEach $keepFormatCases {
            $splatKeepFormat = @{
                RandomizerType    = "Random"
                RandomizerSubType = "KeepFormat"
                Value             = $KeepFormatSource
            }
            $keptFormat = Get-DbaRandomizedValue @splatKeepFormat

            # A digit stays a digit, an upper case letter an upper case letter and a lower case letter a lower case
            # letter. Everything else, such as the hyphen of 19650921-3384, is the same character at the same position.
            $keptFormat.Length | Should -Be $KeepFormatSource.Length
            $keptFormatShape = $keptFormat -creplace "[0-9]", "9" -creplace "[A-Z]", "A" -creplace "[a-z]", "a"
            $sourceShape = $KeepFormatSource -creplace "[0-9]", "9" -creplace "[A-Z]", "A" -creplace "[a-z]", "a"
            $keptFormatShape | Should -BeExactly $sourceShape

            # No digit or letter keeps its own value
            for ($position = 0; $position -lt $KeepFormatSource.Length; $position++) {
                if ([char]::IsLetterOrDigit($KeepFormatSource[$position])) {
                    "$($keptFormat[$position])" | Should -Not -BeExactly "$($KeepFormatSource[$position])"
                }
            }
        }

        It "Never starts a number with a 0, so that it keeps its number of digits" {
            $splatKeepNumber = @{
                RandomizerType    = "Random"
                RandomizerSubType = "KeepFormat"
                Value             = "1234"
            }
            $keptNumbers = foreach ($keepAttempt in 1..200) {
                Get-DbaRandomizedValue @splatKeepNumber
            }

            @($keptNumbers | Where-Object { $PSItem -notmatch "^[1-9][0-9]{3}$" }).Count | Should -Be 0
            @($keptNumbers | Where-Object { $PSItem -eq "1234" }).Count | Should -Be 0
        }

        It "Replaces the letters of a script without upper and lower case" {
            # Built from code points, so that the test file itself stays ASCII for Windows PowerShell. Such a letter
            # is neither upper nor lower case, and a value made of them would come back as it was.
            $uncasedSource = "$([char]0x65E5)$([char]0x672C) 12"
            $splatKeepUncased = @{
                RandomizerType    = "Random"
                RandomizerSubType = "KeepFormat"
                Value             = $uncasedSource
            }
            $keptUncased = Get-DbaRandomizedValue @splatKeepUncased

            $keptUncased | Should -MatchExactly "^[a-z]{2} [1-9][0-9]$"
        }

        It "Replaces a letter and a digit outside of the basic plane of Unicode and leaves an emoji as it is" {
            # U+20BB7 is a Chinese character and U+1D7D7 a mathematical digit 9. Each is two characters for .NET, like
            # the emoji U+1F600. Looked at one by one, the two halves are neither letters nor digits, and the letter
            # came back as it was.
            $rareLetter = [char]::ConvertFromUtf32(0x20BB7)
            $rareDigit = [char]::ConvertFromUtf32(0x1D7D7)
            $emoji = [char]::ConvertFromUtf32(0x1F600)
            $splatKeepRare = @{
                RandomizerType    = "Random"
                RandomizerSubType = "KeepFormat"
                Value             = "$rareLetter-$rareDigit-$emoji-7"
            }
            $keptRare = Get-DbaRandomizedValue @splatKeepRare

            # Another letter and another digit from outside of that plane, so the value is as long as it was, counted
            # in characters of .NET and counted in characters of Unicode
            $keptRare.Length | Should -Be 10
            [char]::IsLetter($keptRare, 0) | Should -BeTrue
            [char]::ConvertToUtf32($keptRare, 0) | Should -BeGreaterThan 0xFFFF
            $keptRare.Substring(0, 2) | Should -Not -Be $rareLetter
            [char]::IsDigit($keptRare, 3) | Should -BeTrue
            [char]::ConvertToUtf32($keptRare, 3) | Should -BeGreaterThan 0xFFFF
            $keptRare.Substring(3, 2) | Should -Not -Be $rareDigit
            $keptRare.Substring(2) | Should -MatchExactly "^-..-$([regex]::Escape($emoji))-[1-9]$"
        }

        It "Warns when there is no value to keep the format of" {
            $splatNoValue = @{
                RandomizerType    = "Random"
                RandomizerSubType = "KeepFormat"
                WarningAction     = "SilentlyContinue"
            }
            $noValueResult = Get-DbaRandomizedValue @splatNoValue

            $noValueResult | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*Value cannot be empty when using sub type KeepFormat*"
        }
    }

    Context "Bounds outside of the type of a whole number sub type" {
        BeforeDiscovery {
            # Every whole number sub type of Random, with the range of the type that Bogus takes its bounds as
            $boundCases = @(
                @{ BoundSubType = "Byte"; TypeMin = 0; TypeMax = 255 }
                @{ BoundSubType = "Even"; TypeMin = -2147483648; TypeMax = 2147483647 }
                @{ BoundSubType = "Int"; TypeMin = -2147483648; TypeMax = 2147483647 }
                @{ BoundSubType = "Long"; TypeMin = -9223372036854775808; TypeMax = 9223372036854775807 }
                @{ BoundSubType = "Number"; TypeMin = -2147483648; TypeMax = 2147483647 }
                @{ BoundSubType = "Odd"; TypeMin = -2147483648; TypeMax = 2147483647 }
                @{ BoundSubType = "SByte"; TypeMin = -128; TypeMax = 127 }
                @{ BoundSubType = "Short"; TypeMin = -32768; TypeMax = 32767 }
                @{ BoundSubType = "UInt"; TypeMin = 0; TypeMax = 4294967295 }
                @{ BoundSubType = "ULong"; TypeMin = 0; TypeMax = 18446744073709551615 }
                @{ BoundSubType = "UShort"; TypeMin = 0; TypeMax = 65535 }
            )
        }

        It "Generates a Random/<BoundSubType> with the bounds of a bigint column" -ForEach $boundCases {
            # New-DbaDbMaskingConfig writes these bounds for a bigint column. A bound outside of the type of the sub
            # type used to fail the call with "Value was either too large or too small", which left the column unmasked.
            $splatBigintBounds = @{
                RandomizerType    = "Random"
                RandomizerSubType = $BoundSubType
                Min               = 1
                Max               = 9223372036854775807
            }
            $boundResult = Get-DbaRandomizedValue @splatBigintBounds

            $WarnVar | Should -BeNullOrEmpty
            @($boundResult).Count | Should -Be 1
            [decimal]$boundResult | Should -BeGreaterOrEqual ([decimal]$TypeMin)
            [decimal]$boundResult | Should -BeLessOrEqual ([decimal]$TypeMax)
        }

        It "Keeps a bound next to the end of a 64 bit type as it is" {
            # A comparison as double takes 9223372036854775806 for the maximum of a bigint
            $splatLongBounds = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Long"
                Min               = 9223372036854775806
                Max               = 9223372036854775806
            }
            Get-DbaRandomizedValue @splatLongBounds | Should -Be 9223372036854775806

            $splatULongBounds = @{
                RandomizerType    = "Random"
                RandomizerSubType = "ULong"
                Min               = 18446744073709551614
                Max               = 18446744073709551614
            }
            [decimal](Get-DbaRandomizedValue @splatULongBounds) | Should -Be 18446744073709551614
        }

        It "Fails as before when nothing between the bounds is inside the type" {
            # Both bounds brought into the range of a byte would give 255 for every row, which is not what was asked
            # for. The call throws, so that Invoke-DbaDbDataMasking leaves the value of the row as it is.
            $splatOutsideBounds = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Byte"
                Min               = 300
                Max               = 400
            }
            { Get-DbaRandomizedValue @splatOutsideBounds } | Should -Throw
        }

        It "Keeps a bound that is inside the type" {
            $splatInsideBounds = @{
                RandomizerType    = "Random"
                RandomizerSubType = "Even"
                Min               = 1
                Max               = 100
            }
            $insideResults = foreach ($insideAttempt in 1..50) {
                Get-DbaRandomizedValue @splatInsideBounds
            }

            @($insideResults | Where-Object { $PSItem -lt 1 -or $PSItem -gt 100 -or $PSItem % 2 -ne 0 }).Count | Should -Be 0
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