#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Invoke-DbaDbPiiScan",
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
                "Database",
                "Table",
                "Column",
                "Country",
                "CountryCode",
                "ExcludeTable",
                "ExcludeColumn",
                "SampleCount",
                "KnownNameFilePath",
                "PatternFilePath",
                "ExcludeDefaultKnownName",
                "ExcludeDefaultPattern",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "Table name normalization" {
            BeforeAll {
                function Write-Message { }

                function New-MockPiiTable {
                    param(
                        [string]$Schema,
                        [string]$Name,
                        [string]$ColumnName
                    )

                    [PSCustomObject]@{
                        Name    = $Name
                        Schema  = $Schema
                        Columns = @(
                            [PSCustomObject]@{
                                Name     = $ColumnName
                                DataType = [PSCustomObject]@{
                                    Name = "geography"
                                }
                            }
                        )
                    }
                }
            }

            It "honors schema-qualified -Table input" {
                $mockServer = [PSCustomObject]@{
                    ComputerName       = "sql1"
                    ServiceName        = "MSSQLSERVER"
                    DomainInstanceName = "sql1"
                }
                $mockDatabase = [PSCustomObject]@{
                    Name         = "db1"
                    IsAccessible = $true
                    Parent       = $mockServer
                    Tables       = @(
                        (New-MockPiiTable -Schema "dbo" -Name "Customer" -ColumnName "GeoDbo"),
                        (New-MockPiiTable -Schema "sales" -Name "Customer" -ColumnName "GeoSales")
                    )
                }
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Databases -Value @{
                    db1 = $mockDatabase
                }

                Mock Connect-DbaInstance { $mockServer }

                $results = @(Invoke-DbaDbPiiScan -SqlInstance "sql1" -Database "db1" -Table "sales.Customer")

                $results.Count | Should -Be 1
                $results[0].Schema | Should -Be "sales"
                $results[0].Column | Should -Be "GeoSales"
            }

            It "honors schema-qualified -ExcludeTable input" {
                $mockServer = [PSCustomObject]@{
                    ComputerName       = "sql1"
                    ServiceName        = "MSSQLSERVER"
                    DomainInstanceName = "sql1"
                }
                $mockDatabase = [PSCustomObject]@{
                    Name         = "db1"
                    IsAccessible = $true
                    Parent       = $mockServer
                    Tables       = @(
                        (New-MockPiiTable -Schema "dbo" -Name "Customer" -ColumnName "GeoDbo"),
                        (New-MockPiiTable -Schema "sales" -Name "Customer" -ColumnName "GeoSales")
                    )
                }
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Databases -Value @{
                    db1 = $mockDatabase
                }

                Mock Connect-DbaInstance { $mockServer }

                $results = @(Invoke-DbaDbPiiScan -SqlInstance "sql1" -Database "db1" -ExcludeTable "sales.Customer")

                $results.Count | Should -Be 1
                $results[0].Schema | Should -Be "dbo"
                $results[0].Column | Should -Be "GeoDbo"
            }
        }

        Context "Reading the default known names" {
            BeforeDiscovery {
                $nonAsciiKnownNameCases = @(
                    # Built from code points, so that the test file itself stays ASCII for Windows PowerShell
                    @{ ColumnName = "K$([char]0x00F6)n"; Expected = "Gender" }
                    @{ ColumnName = "F$([char]0x00F6)rnamn"; Expected = "First name" }
                    @{ ColumnName = "F$([char]0x00F8)dselsnummer"; Expected = "National ID" }
                )
            }

            It "finds the column name <ColumnName> with a non-ASCII letter as <Expected>" -ForEach $nonAsciiKnownNameCases {
                $mockServer = [PSCustomObject]@{
                    ComputerName       = "sql1"
                    ServiceName        = "MSSQLSERVER"
                    DomainInstanceName = "sql1"
                }
                $mockDatabase = [PSCustomObject]@{
                    Name         = "db1"
                    IsAccessible = $true
                    Parent       = $mockServer
                    Tables       = @(
                        [PSCustomObject]@{
                            Name    = "Customer"
                            Schema  = "dbo"
                            Columns = @(
                                [PSCustomObject]@{
                                    Name     = $ColumnName
                                    DataType = [PSCustomObject]@{
                                        Name = "nvarchar"
                                    }
                                }
                            )
                        }
                    )
                }
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Databases -Value @{
                    db1 = $mockDatabase
                }

                Mock Connect-DbaInstance { $mockServer }

                # -ExcludeDefaultPattern, so that no rows are read
                $results = @(Invoke-DbaDbPiiScan -SqlInstance "sql1" -Database "db1" -ExcludeDefaultPattern)

                $results.Count | Should -Be 1
                $results[0].Column | Should -Be $ColumnName
                $results[0].FoundWith | Should -Be "KnownName"
                $results[0]."PII-Name" | Should -Be $Expected
            }
        }
    }

    Context "Default rule files" {
        # The scan matches column names with -match against every known-name pattern, and sampled values against
        # every data pattern. These tests do the same on synthetic values only.
        BeforeDiscovery {
            $nordicKnownNameCases = @(
                @{ ColumnName = "Personnummer"; Expected = "National ID" }
                @{ ColumnName = "Samordningsnummer"; Expected = "National ID" }
                @{ ColumnName = "Fodselsnummer"; Expected = "National ID" }
                @{ ColumnName = "CprNr"; Expected = "National ID" }
                @{ ColumnName = "Henkilotunnus"; Expected = "National ID" }
                @{ ColumnName = "Fornamn"; Expected = "First name" }
                @{ ColumnName = "Fornavn"; Expected = "First name" }
                @{ ColumnName = "Etunimi"; Expected = "First name" }
                @{ ColumnName = "Efternamn"; Expected = "Last name" }
                @{ ColumnName = "Etternavn"; Expected = "Last name" }
                @{ ColumnName = "Sukunimi"; Expected = "Last name" }
                @{ ColumnName = "Fodelsedatum"; Expected = "Date" }
                @{ ColumnName = "Fodselsdato"; Expected = "Date" }
                @{ ColumnName = "Syntymaaika"; Expected = "Date" }
                @{ ColumnName = "KundEpost"; Expected = "E-mail" }
                @{ ColumnName = "Epost"; Expected = "E-mail" }
                @{ ColumnName = "epost"; Expected = "E-mail" }
                @{ ColumnName = "kund_epost"; Expected = "E-mail" }
                @{ ColumnName = "E_post"; Expected = "E-mail" }
                # Written as one word without a capital, Epost is found at the end of the name, in front of an address or
                # in front of the capital of the next word
                @{ ColumnName = "Kundepost"; Expected = "E-mail" }
                @{ ColumnName = "kundepostadress"; Expected = "E-mail" }
                @{ ColumnName = "kundepostAdress"; Expected = "E-mail" }
                @{ ColumnName = "KUNDEPOST"; Expected = "E-mail" }
                @{ ColumnName = "Sahkoposti"; Expected = "E-mail" }
                @{ ColumnName = "Telefon"; Expected = "Phone" }
                @{ ColumnName = "Puhelin"; Expected = "Phone" }
                @{ ColumnName = "Postnummer"; Expected = "Zipcode" }
                @{ ColumnName = "Postinumero"; Expected = "Zipcode" }
                @{ ColumnName = "Osoite"; Expected = "Address" }
                @{ ColumnName = "Kotiosoite"; Expected = "Address" }
                @{ ColumnName = "Laskutusosoite"; Expected = "Address" }
                # The address of a computer is no street address. New-DbaDbMaskingConfig takes the first rule that
                # finds a name, and Address comes before IPAddress in the file.
                @{ ColumnName = "IpOsoite"; Expected = "IPAddress" }
                @{ ColumnName = "Postort"; Expected = "City" }
                @{ ColumnName = "Medborgarskap"; Expected = "Nationality" }
                @{ ColumnName = "Sukupuoli"; Expected = "Gender" }
                @{ ColumnName = "Kon"; Expected = "Gender" }
                @{ ColumnName = "Koen"; Expected = "Gender" }
                @{ ColumnName = "Kjonn"; Expected = "Gender" }
                # Built from code points, so that the test file itself stays ASCII for Windows PowerShell
                @{ ColumnName = "K$([char]0x00F6)n"; Expected = "Gender" }
                @{ ColumnName = "K$([char]0x00F8)n"; Expected = "Gender" }
                # The word is found at the start of a name, after another word and in front of a capital, an
                # underscore, a digit or the s that joins it to the next word
                @{ ColumnName = "PersonK$([char]0x00F6)n"; Expected = "Gender" }
                # The capital K starts a word, also after an s: only sk in one word is another word
                @{ ColumnName = "KundensK$([char]0x00F8)n"; Expected = "Gender" }
                @{ ColumnName = "kund_k$([char]0x00F8)n"; Expected = "Gender" }
                @{ ColumnName = "K$([char]0x00D6)N"; Expected = "Gender" }
                @{ ColumnName = "K$([char]0x00F6)nKod"; Expected = "Gender" }
                @{ ColumnName = "K$([char]0x00F6)n_Kod"; Expected = "Gender" }
                @{ ColumnName = "K$([char]0x00F6)nsidentitet"; Expected = "Gender" }
                @{ ColumnName = "Kj$([char]0x00F8)nn"; Expected = "Gender" }
                @{ ColumnName = "F$([char]0x00F6)rnamn"; Expected = "First name" }
                @{ ColumnName = "F$([char]0x00F8)dselsnummer"; Expected = "National ID" }
                @{ ColumnName = "Henkil$([char]0x00F6)tunnus"; Expected = "National ID" }
                @{ ColumnName = "S$([char]0x00E4)hk$([char]0x00F6)posti"; Expected = "E-mail" }
            )

            $notKnownNameCases = @(
                @{ ColumnName = "Reposted"; NotExpected = "E-mail" }
                # An e in front of Post is the end of another word here, so these are no Epost columns. E-mail comes
                # before Zipcode in the file, so it also took the postcode columns away from the Zipcode rule.
                @{ ColumnName = "HomePostcode"; NotExpected = "E-mail" }
                @{ ColumnName = "CodePostal"; NotExpected = "E-mail" }
                @{ ColumnName = "DatePosted"; NotExpected = "E-mail" }
                @{ ColumnName = "InvoicePosted"; NotExpected = "E-mail" }
                @{ ColumnName = "REPOST"; NotExpected = "E-mail" }
                @{ ColumnName = "Repost"; NotExpected = "E-mail" }
                @{ ColumnName = "REPostDate"; NotExpected = "E-mail" }
                @{ ColumnName = "TypePost"; NotExpected = "E-mail" }
                @{ ColumnName = "homepostcode"; NotExpected = "E-mail" }
                @{ ColumnName = "Konto"; NotExpected = "Gender" }
                @{ ColumnName = "Ikon"; NotExpected = "Gender" }
                @{ ColumnName = "CprStatus"; NotExpected = "National ID" }
                @{ ColumnName = "Hetupdate"; NotExpected = "National ID" }
                @{ ColumnName = "Kontakt"; NotExpected = "Gender" }
                @{ ColumnName = "KonId"; NotExpected = "Gender" }
                # The number and the name of a queue (ko with an umlaut), an estimate (skon, skjonn) and a king are no
                # gender. Built from code points, so that the test file itself stays ASCII for Windows PowerShell.
                @{ ColumnName = "K$([char]0x00F6)Nr"; NotExpected = "Gender" }
                @{ ColumnName = "K$([char]0x00F6)Nummer"; NotExpected = "Gender" }
                @{ ColumnName = "K$([char]0x00F6)Namn"; NotExpected = "Gender" }
                @{ ColumnName = "Sk$([char]0x00F6)n"; NotExpected = "Gender" }
                @{ ColumnName = "SK$([char]0x00D6)N"; NotExpected = "Gender" }
                @{ ColumnName = "Sk$([char]0x00F8)nBelob"; NotExpected = "Gender" }
                @{ ColumnName = "Skj$([char]0x00F8)nn"; NotExpected = "Gender" }
                @{ ColumnName = "Skjonn"; NotExpected = "Gender" }
                @{ ColumnName = "K$([char]0x00F6)nig"; NotExpected = "Gender" }
                @{ ColumnName = "IpOsoite"; NotExpected = "Address" }
                @{ ColumnName = "IP_OSOITE"; NotExpected = "Address" }
                @{ ColumnName = "Ipv4Osoite"; NotExpected = "Address" }
            )

            # Spellings that only the short forms of a rule find
            $shortKnownNameCases = @(
                @{ ColumnName = "First_Nm"; Expected = "First name" }
                @{ ColumnName = "FrstNme"; Expected = "First name" }
                @{ ColumnName = "f_name"; Expected = "First name" }
                @{ ColumnName = "Cust_F_Name"; Expected = "First name" }
                @{ ColumnName = "MidName"; Expected = "Middle name" }
                @{ ColumnName = "CustomerMidName"; Expected = "Middle name" }
                @{ ColumnName = "Middle_Nm"; Expected = "Middle name" }
                @{ ColumnName = "M_Name"; Expected = "Middle name" }
                @{ ColumnName = "BirthDate"; Expected = "Date" }
                @{ ColumnName = "birth_date"; Expected = "Date" }
                @{ ColumnName = "CustomerBirthDate"; Expected = "Date" }
                @{ ColumnName = "BirthDt"; Expected = "Date" }
                @{ ColumnName = "Birthday"; Expected = "Date" }
                @{ ColumnName = "DayOfBirth"; Expected = "Date" }
                @{ ColumnName = "DtOfB"; Expected = "Date" }
                @{ ColumnName = "B_Date"; Expected = "Date" }
                @{ ColumnName = "BDay"; Expected = "Date" }
                @{ ColumnName = "CustBDate"; Expected = "Date" }
                @{ ColumnName = "Street"; Expected = "Address" }
                @{ ColumnName = "StreetNo"; Expected = "Address" }
                @{ ColumnName = "Str_Addr"; Expected = "Address" }
                @{ ColumnName = "HomeStrAddr"; Expected = "Address" }
                @{ ColumnName = "Contact_Number"; Expected = "Phone" }
                @{ ColumnName = "ContactNo"; Expected = "Phone" }
                @{ ColumnName = "CntctNbr"; Expected = "Phone" }
                @{ ColumnName = "TelNo"; Expected = "Phone" }
                @{ ColumnName = "HomeTelNo"; Expected = "Phone" }
                @{ ColumnName = "TelNoHome"; Expected = "Phone" }
                @{ ColumnName = "Web_Address"; Expected = "Website" }
                @{ ColumnName = "WebAddr"; Expected = "Website" }
                @{ ColumnName = "Post_Code"; Expected = "Zipcode" }
                @{ ColumnName = "HomePostCd"; Expected = "Zipcode" }
                @{ ColumnName = "AccountNumber"; Expected = "Bank Account" }
                @{ ColumnName = "Account_No"; Expected = "Bank Account" }
                @{ ColumnName = "AccntNum"; Expected = "Bank Account" }
                @{ ColumnName = "Acct_Nbr"; Expected = "Bank Account" }
                # The letters of ID inside of another word are no ID
                @{ ColumnName = "AcctNoPaidTo"; Expected = "Bank Account" }
                @{ ColumnName = "AcctNo_Individual"; Expected = "Bank Account" }
                @{ ColumnName = "acctnopaid"; Expected = "Bank Account" }
                @{ ColumnName = "ACCTNOVALID"; Expected = "Bank Account" }
                @{ ColumnName = "BirthDateValid"; Expected = "Date" }
                @{ ColumnName = "StreetPaidTo"; Expected = "Address" }
                @{ ColumnName = "ContactNo_Individual"; Expected = "Phone" }
                @{ ColumnName = "WebAddressIsValid"; Expected = "Website" }
                @{ ColumnName = "AcctNo_Plaid"; Expected = "Bank Account" }
                @{ ColumnName = "AcctNoPlaid"; Expected = "Bank Account" }
                @{ ColumnName = "AcctNo_Plaid_US"; Expected = "Bank Account" }
                @{ ColumnName = "acctno_plaid"; Expected = "Bank Account" }
                @{ ColumnName = "acctnoplaid"; Expected = "Bank Account" }
                @{ ColumnName = "AcctNoHybrid"; Expected = "Bank Account" }
            )

            # IP is a word of its own in these names, or follows or precedes a word of a network in a name without capitals
            $ipKnownNameCases = @(
                "IP", "ip", "IPs", "IP1", "ClientIP", "client_ip", "LastLoginIP", "DescriptionIp", "IPNumber", "IPRange", "VPNIPRange",
                "clientip", "CLIENTIP", "srcip", "hostip", "remoteip", "iprange", "ipfrom", "ip_subnet_mask",
                "IPAddress", "ipaddress", "IP_Address", "IpAddr", "RemoteIPAddress", "srcipaddr",
                "IPv4", "ServerIPv6", "start_ipv6_address", "ip_v4", "IPAdresse", "ipadresse", "AdresseIP", "adresse_ip", "adresseip", "AdresIP", "adres_ip", "adresip", "DireccionIP", "direccionip"
            )

            # The letters of ip are a part of another word here
            $notIpKnownNameCases = @(
                "Zipcode", "ZIP", "ZIPCode", "TaxZIP", "Description", "event_description", "Recipient", "RecipientName",
                "ShipDate", "SHIPDATE", "ship_via", "ShipName", "ShipAddress", "SHIPADDRESS", "ShipAdresse", "is_ms_shipped",
                "Membership", "Relationship", "Tip", "TripId", "Equipment", "Script", "Principal", "principal_id", "Receipt", "iPhone", "ipad_id"
            )

            # These hold personal data, but were only found as IP addresses or behind that rule
            $formerIpKnownNameCases = @(
                @{ ColumnName = "ShipAddress"; Expected = "Address" }
                @{ ColumnName = "ship_address"; Expected = "Address" }
                @{ ColumnName = "ShippingAddress"; Expected = "Address" }
                @{ ColumnName = "ShipToAddress"; Expected = "Address" }
                @{ ColumnName = "RecipientAddress"; Expected = "Address" }
                @{ ColumnName = "ShipAdresse"; Expected = "Address" }
                @{ ColumnName = "Lieferadresse"; Expected = "Address" }
                @{ ColumnName = "Zipcode"; Expected = "Zipcode" }
                @{ ColumnName = "ShipPostalCode"; Expected = "Zipcode" }
                @{ ColumnName = "RecipientPhone"; Expected = "Phone" }
            )

            # An address of a person or a company has a word in front that tells whose or which address it is
            $addressKnownNameCases = @(
                "HomeAddress", "homeaddress", "HOME_ADDRESS", "HomeAddr", "HomeAddressLine1", "BillingAddress", "billing_address_2", "BillToAddress",
                "BillAddr", "DeliveryAddress", "InvoiceAddress", "CustomerAddress", "customerhomeaddress", "CustAddr", "EmployeeAddress", "emp_address",
                "WorkAddress", "OfficeAddress", "PostalAddress", "PrimaryAddress", "CurrentAddress", "PatientAddress", "ContactAddress",
                "SupplierAddress", "VendorAddress", "HomeAddressValid", "Address", "AddressLine1"
            )

            # The address of a computer, of memory or of a mailbox, and the ID or the type of an address
            $notAddressKnownNameCases = @(
                "net_address", "client_net_address", "network_address", "NetworkAddress", "DomainAddress", "MacAddress", "host_address",
                "memory_address", "worker_address", "parent_task_address", "lock_owner_address", "total_virtual_address_space_kb", "TempAddress", "restoreaddress",
                "EmailAddress", "HomeEmailAddress", "WebAddress", "CustomerIPAddress", "HomeAddressId", "BillingAddressType", "customer_address_id"
            )

            # The short forms start and end with a word: an underscore, a digit or a capital after a small letter. These
            # names have one inside of another word, or are the ID or the type of what the rule looks for.
            $notShortKnownNameCases = @(
                @{ ColumnName = "Staff_Name"; NotExpected = "First name" }
                @{ ColumnName = "Pdf_Name"; NotExpected = "First name" }
                @{ ColumnName = "Item_Name"; NotExpected = "Middle name" }
                @{ ColumnName = "program_name"; NotExpected = "Middle name" }
                @{ ColumnName = "is_system_named"; NotExpected = "Middle name" }
                @{ ColumnName = "Pyramid_Name"; NotExpected = "Middle name" }
                @{ ColumnName = "JobDate"; NotExpected = "Date" }
                @{ ColumnName = "Web_Date"; NotExpected = "Date" }
                @{ ColumnName = "SubDate"; NotExpected = "Date" }
                @{ ColumnName = "BlobData"; NotExpected = "Date" }
                @{ ColumnName = "tempdb_data_space_kb"; NotExpected = "Date" }
                @{ ColumnName = "freq_subday_type"; NotExpected = "Date" }
                @{ ColumnName = "B_Data"; NotExpected = "Date" }
                @{ ColumnName = "BirthDataType"; NotExpected = "Date" }
                @{ ColumnName = "StreetId"; NotExpected = "Address" }
                @{ ColumnName = "StreetType"; NotExpected = "Address" }
                @{ ColumnName = "Registraddr"; NotExpected = "Address" }
                @{ ColumnName = "ContactNotes"; NotExpected = "Phone" }
                @{ ColumnName = "CONTACTNOTES"; NotExpected = "Phone" }
                @{ ColumnName = "ContactNode"; NotExpected = "Phone" }
                @{ ColumnName = "HotelNo"; NotExpected = "Phone" }
                @{ ColumnName = "TelNoId"; NotExpected = "Phone" }
                @{ ColumnName = "Post_Content"; NotExpected = "Zipcode" }
                @{ ColumnName = "PostDate"; NotExpected = "Zipcode" }
                @{ ColumnName = "date_posted"; NotExpected = "Zipcode" }
                @{ ColumnName = "postcommand"; NotExpected = "Zipcode" }
                @{ ColumnName = "Compost_Code"; NotExpected = "Zipcode" }
                @{ ColumnName = "Post_Code_Id"; NotExpected = "Zipcode" }
                @{ ColumnName = "AccountName"; NotExpected = "Bank Account" }
                @{ ColumnName = "ServiceAccount"; NotExpected = "Bank Account" }
                @{ ColumnName = "AccountId"; NotExpected = "Bank Account" }
                @{ ColumnName = "AccountNotes"; NotExpected = "Bank Account" }
                @{ ColumnName = "AccountNumberId"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctType"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctId"; NotExpected = "Bank Account" }
                @{ ColumnName = "acctid"; NotExpected = "Bank Account" }
                @{ ColumnName = "ACCTID"; NotExpected = "Bank Account" }
                @{ ColumnName = "Acct_ID"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctIds"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctIDValue"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctIdentifier"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctNo_Type_Code"; NotExpected = "Bank Account" }
                @{ ColumnName = "acctcampaignid"; NotExpected = "Bank Account" }
                @{ ColumnName = "BirthDateId"; NotExpected = "Date" }
                @{ ColumnName = "WebAddressType"; NotExpected = "Website" }
                @{ ColumnName = "STREETTYPECODE"; NotExpected = "Address" }
                @{ ColumnName = "StreetIDFK"; NotExpected = "Address" }
                @{ ColumnName = "streetnameid2"; NotExpected = "Address" }
                @{ ColumnName = "StreetGUID_1"; NotExpected = "Address" }
                @{ ColumnName = "AccountNumberSEPAType"; NotExpected = "Bank Account" }
                @{ ColumnName = "AccountNumberSEPAIdentifier"; NotExpected = "Bank Account" }
                @{ ColumnName = "AccountNumberSEPAId"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctNo_CampaignId"; NotExpected = "Bank Account" }
                @{ ColumnName = "ACCTNO_ID"; NotExpected = "Bank Account" }
                @{ ColumnName = "AcctNo_Plaid_Id"; NotExpected = "Bank Account" }
                @{ ColumnName = "StreetNameIDFK"; NotExpected = "Address" }
                @{ ColumnName = "Street_IDFK"; NotExpected = "Address" }
                @{ ColumnName = "CustomerCTYGUID"; NotExpected = "City" }
                @{ ColumnName = "Streetnameid"; NotExpected = "Address" }
            )

            $patternCases = @(
                @{ CountryCode = "SE"; Name = "National ID"; Value = "121212-1212"; Expected = $true }
                @{ CountryCode = "SE"; Name = "National ID"; Value = "19121212-1212"; Expected = $true }
                @{ CountryCode = "SE"; Name = "National ID"; Value = "191212121212"; Expected = $true }
                @{ CountryCode = "SE"; Name = "National ID"; Value = "121272-1219"; Expected = $true }
                @{ CountryCode = "SE"; Name = "National ID"; Value = "0701234567"; Expected = $false }
                @{ CountryCode = "SE"; Name = "National ID"; Value = "20231301-1234"; Expected = $false }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "131052-308T"; Expected = $true }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "010594Y9032"; Expected = $true }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "01,594-9032"; Expected = $false }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "131352-308T"; Expected = $false }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "321052-308T"; Expected = $false }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "001052-308T"; Expected = $false }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "130052-308T"; Expected = $false }
                # G, I, O, Q and Z are no check characters
                @{ CountryCode = "FI"; Name = "National ID"; Value = "131052-308G"; Expected = $false }
                @{ CountryCode = "FI"; Name = "National ID"; Value = "131052-308Z"; Expected = $false }
                @{ CountryCode = "US"; Name = "National ID"; Value = "123-45-6789"; Expected = $true }
                @{ CountryCode = "US"; Name = "National ID"; Value = "123456789"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "1 85 05 78 006 084 36"; Expected = $true }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185057800608436"; Expected = $true }
                # Month 20 is one of the codes INSEE gives when the month of birth is unknown, with a valid key
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185209910908469"; Expected = $true }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "1 85 20 99 109 084 69"; Expected = $true }
                # 30 to 42 and 50 to 99 are the other codes for a month that the record of the birth does not give
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185309910908469"; Expected = $true }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185429910908469"; Expected = $true }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185509910908469"; Expected = $true }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "1 85 99 99 109 084 69"; Expected = $true }
                # 13 to 19, 21 to 29 and 43 to 49 are no codes for a month
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185199910908469"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185219910908485"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185299910908469"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "185439910908449"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "1 85 49 99 109 084 69"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "123456789012345678"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "123004567890123"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "123134567890123"; Expected = $false }
                @{ CountryCode = "FR"; Name = "National ID"; Value = "1 23 13 45 678 901 23"; Expected = $false }
                @{ CountryCode = "PL"; Name = "National ID"; Value = "44051401359"; Expected = $true }
                @{ CountryCode = "PL"; Name = "National ID"; Value = "02270803628"; Expected = $true }
                @{ CountryCode = "PL"; Name = "National ID"; Value = "44135401359"; Expected = $false }
                @{ CountryCode = "PL"; Name = "National ID"; Value = "12340567890123"; Expected = $false }
                @{ CountryCode = "DE"; Name = "Zipcode"; Value = "10115"; Expected = $true }
                @{ CountryCode = "DE"; Name = "Zipcode"; Value = "Order 12345 shipped"; Expected = $false }
                @{ CountryCode = "All"; Name = "Creditcard"; Value = "4111111111111111"; Expected = $true }
                @{ CountryCode = "All"; Name = "Creditcard"; Value = "5555555555554444"; Expected = $true }
                @{ CountryCode = "All"; Name = "Creditcard"; Value = "30569309025904"; Expected = $true }
                @{ CountryCode = "All"; Name = "IBAN Number"; Value = "SE45 5000 0000 0583 9825 7466"; Expected = $true }
                # The shortest IBAN, with a last group of three characters, and one with letters in the bank code
                @{ CountryCode = "All"; Name = "IBAN Number"; Value = "NO93 8601 1117 947"; Expected = $true }
                @{ CountryCode = "All"; Name = "IBAN Number"; Value = "GB82 WEST 1234 5698 7654 32"; Expected = $true }
                # Two letters, two digits and words of four letters are ordinary text. An IBAN starts at a word
                # boundary and has a digit in its third group.
                @{ CountryCode = "All"; Name = "IBAN Number"; Value = "Windows10 Home Edition"; Expected = $false }
                @{ CountryCode = "All"; Name = "IBAN Number"; Value = "Room AB12 Main Road"; Expected = $false }
                @{ CountryCode = "All"; Name = "Address"; Value = "12 Main St Apt 4"; Expected = $true }
                @{ CountryCode = "All"; Name = "Address"; Value = "12 Main St Suite 5"; Expected = $true }
                @{ CountryCode = "All"; Name = "Address"; Value = "Ste. 200, Dallas"; Expected = $true }
                @{ CountryCode = "All"; Name = "Address"; Value = "Suite B"; Expected = $true }
                @{ CountryCode = "All"; Name = "Address"; Value = "c/o John Doe"; Expected = $true }
                @{ CountryCode = "All"; Name = "Address"; Value = "Care of J. Doe"; Expected = $true }
                # A suite needs its number or letter, and the c/o its slash, else ordinary text is an address
                @{ CountryCode = "All"; Name = "Address"; Value = "a suite of tools"; Expected = $false }
                @{ CountryCode = "All"; Name = "Address"; Value = "Poste restante"; Expected = $false }
                @{ CountryCode = "All"; Name = "Address"; Value = "San Francisco CA"; Expected = $false }
                @{ CountryCode = "All"; Name = "Address"; Value = "take care of the dog"; Expected = $false }
                @{ CountryCode = "All"; Name = "Website"; Value = "https://example.com/page"; Expected = $true }
            )
        }

        BeforeAll {
            $moduleBase = (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script" | Select-Object -First 1).ModuleBase
            $dataMaskingPath = Join-Path -Path $moduleBase -ChildPath "bin\datamasking"
            $knownNames = Get-Content -Path (Join-Path -Path $dataMaskingPath -ChildPath "pii-knownnames.json") -Encoding UTF8 | ConvertFrom-Json
            $patterns = Get-Content -Path (Join-Path -Path $dataMaskingPath -ChildPath "pii-patterns.json") -Encoding UTF8 | ConvertFrom-Json

            function Get-KnownNameMatch {
                param([string]$ColumnName)
                foreach ($knownName in $knownNames) {
                    foreach ($pattern in $knownName.Pattern) {
                        if ($ColumnName -match $pattern) {
                            $knownName.Name
                            break
                        }
                    }
                }
            }

            function Test-PatternMatch {
                param([string]$CountryCode, [string]$Name, [string]$Value)
                $matchingPatterns = $patterns | Where-Object { $PSItem.CountryCode -eq $CountryCode -and $PSItem.Name -eq $Name }
                foreach ($patternObject in $matchingPatterns) {
                    if ($Value -match $patternObject.Pattern) {
                        return $true
                    }
                }
                return $false
            }
        }

        It "has no duplicate data patterns" {
            $patterns | Group-Object -Property Name, CountryCode, Pattern | Where-Object Count -gt 1 | Should -BeNullOrEmpty
        }

        It "has no control characters in data patterns" {
            $patterns | Where-Object { $PSItem.Pattern -match "[\x00-\x1F]" } | Should -BeNullOrEmpty
        }

        It "has no commas in character classes of data patterns" {
            # [0,1] is not a list, it also matches a comma. Website is the exception, a comma is valid in a URL.
            $patterns | Where-Object { $PSItem.Name -ne "Website" -and $PSItem.Pattern -match "\[[^\]]*,[^\]]*\]" } | Should -BeNullOrEmpty
        }

        It "has no literal pipe in the known names" {
            # A \| is the character and no alternative. No column name has it, so the pattern never matches.
            $knownNames.Pattern | Where-Object { $PSItem -match "\\\|" } | Should -BeNullOrEmpty
        }

        It "uses ISO 3166 country codes" {
            $patterns | Where-Object { $PSItem.CountryCode -cnotmatch "^([A-Z]{2}|All)$" -and $PSItem.CountryCode -ne "UK" } | Should -BeNullOrEmpty
        }

        It "finds the Nordic column name <ColumnName> as <Expected>" -ForEach $nordicKnownNameCases {
            Get-KnownNameMatch -ColumnName $ColumnName | Should -Contain $Expected
        }

        It "finds the short form <ColumnName> as <Expected>" -ForEach $shortKnownNameCases {
            Get-KnownNameMatch -ColumnName $ColumnName | Should -Contain $Expected
        }

        It "finds the name <_> as a street address" -ForEach $addressKnownNameCases {
            Get-KnownNameMatch -ColumnName $PSItem | Should -Contain "Address"
        }

        It "does not find the name <_> as a street address" -ForEach $notAddressKnownNameCases {
            Get-KnownNameMatch -ColumnName $PSItem | Should -Not -Contain "Address"
        }

        It "finds the name <_> as an IP address and not as a street address" -ForEach $ipKnownNameCases {
            $ipMatches = Get-KnownNameMatch -ColumnName $PSItem
            $ipMatches | Should -Contain "IPAddress"
            $ipMatches | Should -Not -Contain "Address"
        }

        It "does not find the name <_> as an IP address" -ForEach $notIpKnownNameCases {
            Get-KnownNameMatch -ColumnName $PSItem | Should -Not -Contain "IPAddress"
        }

        It "finds <ColumnName>, which has the letters of ip, as <Expected>" -ForEach $formerIpKnownNameCases {
            Get-KnownNameMatch -ColumnName $ColumnName | Should -Be $Expected
        }

        It "does not find a short form in <ColumnName>, so it is no <NotExpected>" -ForEach $notShortKnownNameCases {
            Get-KnownNameMatch -ColumnName $ColumnName | Should -Not -Contain $NotExpected
        }

        It "does not find <ColumnName> as <NotExpected>" -ForEach $notKnownNameCases {
            Get-KnownNameMatch -ColumnName $ColumnName | Should -Not -Contain $NotExpected
        }

        It "matches <Value> with the <CountryCode> <Name> pattern: <Expected>" -ForEach $patternCases {
            Test-PatternMatch -CountryCode $CountryCode -Name $Name -Value $Value | Should -Be $Expected
        }
    }
}

# returns different results when running with pwsh
# not sure which results are correct - so skipping test for now
<# This result is returned by powershell.exe, but not with pwsh.exe:
ComputerName   : CLIENT
InstanceName   : MSSQLSERVER
SqlInstance    : CLIENT
Database       : dbatoolsci_piiscan
Schema         : dbo
Table          : Customer
Column         : Address
PII-Category   : Personal
PII-Name       : National ID
FoundWith      : Pattern
MaskingType    : Random
MaskingSubType : Int
Country        : Greece
CountryCode    : GR
Pattern        : [A-Z][ -]?[0-9]{6}
Description    : National ID (Tautotita)
#>
Describe $CommandName -Tag IntegrationTests -Skip {
    # Skip IntegrationTests because command probably has bugs and needs to be reviewed.

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $piiscanDb = "dbatoolsci_piiscan"
        $sqlCreateTables = "CREATE TABLE [dbo].[Customer](
                    [CustomerID] [INT] IDENTITY(1,1) NOT NULL,
                    [Firstname] [VARCHAR](30) NULL,
                    [Lastname] [VARCHAR](50) NULL,
                    [FullName] [VARCHAR](100) NULL,
                    [Address] [VARCHAR](100) NULL,
                    [Zip] [VARCHAR](10) NULL,
                    [City] [VARCHAR](255) NULL,
                    [Randomtext] [VARCHAR](255) NULL,
                    [UnknownColumn] [VARCHAR](32) NULL, -- scenario is this column could contain both IPv4 or IPv6
                ) ON [PRIMARY]
                GO
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext], [UnknownColumn]) VALUES (NULL, N'Lakin', N' Lakin', N'74262 Cormier Inlet', N'43515', N'Port Karine', N'6011295760226704', '172.16.0.1')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext], [UnknownColumn]) VALUES (N'Monserrate', N'Schmidt', N'Monserrate Schmidt', NULL, N'45269', N'New Gussie', N'eu3geQ2dINZWhLzs2eMEclvEFOVEYxQTI084fD91hP', 'fe10::4837:3dec:8bc:b749%21')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Delores', N'Fay', N'Delores Fay', N'209 Howe Club', N'89464', N'Homenickberg', NULL)
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Chelsea', N'Williamson', N'Chelsea Williamson', N'0733 Ebert Keys', N'10237-6424', N'Luciochester', N'5Q2K5TAequaevwlQjvGU72uvg')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Bobby', N'Rogahn', N'Bobby Rogahn', N'555 Koch Pine', N'54869-8872', N'South Duaneberg', N'tsg8idvGDY9LlV1zHYWOkOF2YfbLf2PDKsmkEJyGk9baOuQe20QNEKAOWokdbUBKiFb2JR57ApElNFoDz7Tplb891HxpyvEAIA1itXFk5SnogparaQOeblyhHbbbuPJfVdMnNfjLCIuDYT3LHgpSRAywb')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Nestor', N'Miller', N'Nestor Miller', N'406 Carmella Crescent', N'69506-4893', NULL, N'izEnz1yvPql2D1Z8SetQp18TCulOX5EgBXkw8M0sUixwMUBOmNUXMMIqAUUePTHTVeBQRD9fna5hDMhR3GBjkREYo35o2VMaLNLHtU6TOPKLQBXYNdkjryIeKMBYHVnBx5G0bJyjJRFFh2hXghLYLDSmeH7Rshm3CioV46XdPbKJ2d6SEOSAky04mtVDMQ1BFMd8Nw3jtHjJ3iu')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Alec', N'McGlynn', N'Alec McGlynn', N'2356 Reichert Center', N'34911', N'East Zeldashire', N'iVJgNoqbd9U3xEncT39Q')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Emma', NULL, N'Emma ', N'70006 Cicero Lakes', N'08860', N'Baileyburgh', N'MAAeD6gux9rUvDLgHd0q95SrnAumeXkParPHJaSDOUQcuzRzoIHVkcGQSi1cM3qJYMUeYdGGvxMopQ6XT48FpzE8U8YAjP0VEgnSPNKkcbAXArBcmdtS4UuziVt0pfxPH1')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Nikki', N'Considine', N'Nikki Considine', N'29654 Rahsaan Mall', NULL, N'Olafberg', N'wi0TWXJ3tU56NVpIGsJ74nygrfB')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Hoyt', N'Emard', N'Hoyt Emard', N'003 Emanuel Knoll', N'62758-5524', N'Westberg', N'rmiUUCQwiQDABgxB0IF54sPBYnUFn9o3grJekOqIQtGJsjBAnV')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (NULL, N'McDermott', N' McDermott', N'95711 Legros Rest', N'45315', N'East Clinton', N'6pLWfjPWurCzXCYaLHESU0FkxhSZq34EyjEcQlAHqTx3QTOhGk5UWDHgUAz8A0FAw7bN8Vtzh')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Ulices', N'Koch', N'Ulices Koch', NULL, N'46463-1917', N'Morarbury', N'qWChAn7GSSbjU0FNZaGNi5WGZHzBmogbKEdNOZcWEfW4BCIpDG23fTiu95r3YGtDL9JpW18a8')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Nelle', N'Considine', N'Nelle Considine', N'96329 Wallace Dam', N'37675-1997', N'West Isabell', NULL)
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Sigmund', N'Hackett', N'Sigmund Hackett', N'011 Hartmann Pine', N'99656-1407', N'Beierberg', N'CZWks1INDPQviDrLpqIF2MotAik3ykyzysAgIAWtJnBp7mFNiBDNFSwZKDTjQOot')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Devan', N'Graham', N'Devan Graham', N'842 Chandler Causeway', N'61932-6579', N'Nilsside', N'5KFeRNN58i9QoPK7xPkrWROMiFHj3rMFys3CP8h0KaRd8O976XJbKM3o626lfDbQFEr6VirzItQWaLNDGKnfSL4VyPGWb5Uh8aHEwclXFkCq6houoDPFq684KGHgLFxMJJX9djgDyzJHiNZrBlHHqp0ccN30FemaW0Rwuoqfxlg0')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Francisco', N'Keebler', N'Francisco Keebler', N'83377 Johnston Villages', N'42293-2572', NULL, N'C7n4Cjei9QL17kpAWd6EwOJq0ZinWNXPD9nsBFEQrlSevIseS3BEYXJYy6eNb0vw26y8768qJqml5F4rHdE2ms1Qzy4FB1OAZwlzkuhW5k5HKy32bWg7vDkJeSIIbDZSLWvItEhm6S7bxtfbFbEOURewmMvCWIUCvn5YduJGP3aNFimUMGda9k74R8wQjOAx8FQjyq7kC791QB1dzKZpFUCkqbgf82waCNP9CdwwI3Ibkfnqgs')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Dudley', N'Marquardt', N'Dudley Marquardt', N'31815 Joana Tunnel', N'94078-6324', N'Leraville', N'alY08PLXlqUB77jamQQ8AlPjEpR4vuFqcKESIs4H7YXisv4Omnra5mbYFPwT7QB0VEywCBB3WjbLyG0jvdSidEvZJQm36lJqx6xY6HlUVyoVlzz8Yn')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Gerda', NULL, N'Gerda ', N'772 Camille Parkway', N'95572-4102', N'Stokesshire', N'PqKNjqoeSXOseihOwUAFnBNkBk7YWaKdb5h9J5NFaDoX5Bktcx0dBBjoNzl9tzsSnLqiahfAh4FTmZp9aNWykGLJW3wjUN')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Clinton', N'McKenzie', N'Clinton McKenzie', N'92495 Alexander Groves', NULL, N'Kautzertown', N'km8PN4IQaRwhV5QDS4IQo5Y8u1gUKfNv2I9HOG7q74tDPlkwTCXb2uJoxauWXXf4dapn6iYl7rTuMvsiRUbisMDH8VkOmlCkYzAO66AKOLdKLpMbRledW7MAHRok8j9WYJFn5OmUuADQJ26Tii6agzx1W9goSpMELqVcUzgd9uTvD51OVFcZn9QzlOA6H7bfY9esg49Tb3aWQcx')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Roxane', N'Casper', N'Roxane Casper', N'53809 Goodwin Plains', N'50365', N'Port Kelli', N'1GsXt94TjqJYfDY2bSCSUd3V1x8DbF39I3MQ487NQMRZywzIDWFVz0XYNH65bAROxKpm1i7cVYbhvdwE8z9pahKSgXdwcbMp5dBYgnQvYCaKZQCJlB7LBCOqaHgdeKaTmVmsMHxUSNAHg')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (NULL, N'Zemlak', N' Zemlak', N'0844 Lambert Center', N'85162', N'South Donatobury', N'Dk7Ndm2XbgjaOQ')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Mina', N'McLaughlin', N'Mina McLaughlin', NULL, N'19784-7861', N'East Barbara', N'LZ6lGHG1ibBsbX5B4QYbKlgTqG4pJWAYauyYTHe13Zd5sKz63mmQyepATm49NrrwLMsRygRwM7iVilAQh7vxJTA5f8fGNenLHRtQrSHWEZeA5DrHWo2P54W1lxLzblTIUGoB1UyyAJ2UPa9LQHUylHQM4CF4giVtgFQzp0QbZDpwccmlx9SEAuwm0LGzpDsrXJNjtKw01SJRrtK2qtHgz')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Drake', N'Swift', N'Drake Swift', N'7319 Hane Freeway', N'43087-6867', N'O''Reillyside', NULL)
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Justus', N'Altenwerth', N'Justus Altenwerth', N'780 Seth Mountain', N'07559-2537', N'South Cyrusview', N'CHOjaDIbNQh0y9fbUGccV5wcWHjLV2k6DmSv2H1GqaeZDeZGoTx7lz8HkLxDu7pVFkxmrUjnOFVU1GIRSNwbEnUenlkqkylsUsusRMoEKksQOoPOcQVRLnqsAt8fJ2dqtC9Jlq9fy2Bu4ez9GFoENERGbc2yOj4ShcwmogCWQPtTW6xv39JdOJNZUDHjyK')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Hipolito', N'Ferry', N'Hipolito Ferry', N'274 Samir Road', N'47919', N'Ashtonfurt', N'EPJ0dIzHBVItxfpeVdSGOQojamVQOWSBF2fVOgPPCkV91TdRRgmRwi1YBA01WT3PcgYF9DzOxdeD5orqid8IJbfwarunqY2Srf7U5HRnQItsey2mjJSSVvgabBFSjlyJkvmZr')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Kailyn', N'Harvey', N'Kailyn Harvey', N'363 Mireille Spur', N'06019', NULL, N'97SEc9eEjTiSld5LohwbDfrpi3tcgRDaxq0tY0IwQw19OJAvlCC8X6C3PDviQbyCphv4mLXyIauhnsLJD80OpFnBY6OvEzQO8zTGoFiKPdzXLuQx2WPRkTnT43gq7C3juQiYIeu7Zq8lgAZDqqDST8DolaMvy2MnkpC5l1ZXCS24VcNEdNaQ8kzvm4NIB9I7NVa074ryBPqbgJDjwirV26o90hTrorwCj4q9cXGjvLpt4yp')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Llewellyn', N'Kerluke', N'Llewellyn Kerluke', N'500 Boehm River', N'10113-8813', N'North Kenya', N'hAqR5fB1g0UfcUxZIDbXQ9vBe9gHeu7wMRKwYaL5I8ejzeqdEwTafV4ifZM584XW2xDvjabI1goR5lc9SdcSK6r0WCq9yP6OlsrbL53Duli9Gmn4XMm41fl6gMIQUckmjKGN4ayXkJxzYrtJpwlVCbWggv4')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Waylon', NULL, N'Waylon ', N'96507 Torey Street', N'47277', N'Lake Elyseshire', N'x0yUhYAGJfAB7Zey2Bx3PwzIdrEyunfOxVwCNlShqdBQX8XCNxpx5fVaB0R0tblvaVdmDLVRTpML5SUeDcU78RTr9vbWE1Xo2fQc4L8bMIOQDjfTf')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Lilla', N'Hills', N'Lilla Hills', N'2159 Alfreda Springs', NULL, N'Port Ivorybury', N'ZbSk2dSuAdcYZpsR1EF7NSy9jyZBOvXofAqRwCEoI37o97w3sqvw6AghMSaDorQfqYTz9KuzarzTUjalc6jx9AsOtifOBa9qn28kn64R66vObwwCSZBritfZGef0FQ79riG2l07fcBBdfNN7VM6MJSi4WjNj1dmp8vw30Dr21wpQ1cT3Bie3UvAJ9Mgbm')
                INSERT [dbo].[Customer] ([Firstname], [Lastname], [FullName], [Address], [Zip], [City], [Randomtext]) VALUES (N'Reese', N'Farrell', N'Reese Farrell', N'12307 Gottlieb Shoal', N'44074', N'Prohaskachester', N'tEN4W3nxqPciqAP7aLRaWIQJohGKwLBhFa6QBYE034eyTembwWziaRlUYdQPwNbPn4MpE8Gmh1h1Es0j4FnJmthXYl2xhYDp3ykYC6HxpnbiKuqGnHU1ACD4XYAsgjesx18fhcR880t8r8nE5wkKeMZB5qaNFoqgiTVTvkzk0W3JiENZL5xU9EoVbGj1cdCTJmZHmEjU69TrTqsBMlbK0GhOFaRZbHiWtja5OfMhWMX9U6bVnRo0b22cf')
                GO
                CREATE TABLE dbo.TestTable (
                    TestId  INTEGER
                ,   FirstName    NVARCHAR(64)
                )
                GO
                INSERT INTO dbo.TestTable VALUES (1, 'Firstname1')
                INSERT INTO dbo.TestTable VALUES (2, 'Firstname2')
                GO
                CREATE TABLE dbo.TestTable2 (
                    TestId  INTEGER
                ,   FirstName    NVARCHAR(64)
                )
                GO
                INSERT INTO dbo.TestTable2 VALUES (1, 'Firstname1')
                INSERT INTO dbo.TestTable2 VALUES (2, 'Firstname2')
                "

        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $piiscanDb
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Query $sqlCreateTables

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When scanning for PII data" {
        It "starts with the right data" {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Query "SELECT * FROM Customer WHERE FirstName = 'Delores'" | Should -Not -Be $null
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Query "SELECT * FROM Customer WHERE RandomText = '6011295760226704'" | Should -Not -Be $null
        }

        It "returns the proper output" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -SampleCount 500
            $results.Count | Should -Be 29
            $results."PII-Name" | Should -Contain "Creditcard Discover"
            $results."PII-Name" | Should -Contain "First name"
            $results."PII-Name" | Should -Contain "National ID"
        }

        It "ExcludeColumn param" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -ExcludeColumn @("CustomerID", "Firstname", "Lastname", "FullName", "Address", "Zip", "City", "Randomtext")
            $results.Count | Should -Be 2
            $results."PII-Name" | Should -Contain "IPv4 Address"
            $results."PII-Name" | Should -Contain "IPv6 Address"
        }

        It "Table param" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer
            $results.Count | Should -Be 27
            $results.Table | Should -Not -Contain TestTable
            $results.Table | Should -Not -Contain TestTable2

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer, TestTable
            $results.Count | Should -Be 28
            $results.Table | Should -Not -Contain TestTable2
        }

        It "Column param" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer -Column UnknownColumn
            $results.Count | Should -Be 2
            $results."PII-Name" | Should -Contain "IPv4 Address"
            $results."PII-Name" | Should -Contain "IPv6 Address"

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer -Column UnknownColumn, Firstname
            $results.Count | Should -Be 3
            $results."PII-Name" | Should -Contain "IPv4 Address"
            $results."PII-Name" | Should -Contain "IPv6 Address"
            $results."PII-Name" | Should -Contain "First name"

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer, TestTable -Column UnknownColumn, Firstname
            $results.Count | Should -Be 4
            $results."PII-Name" | Should -Contain "IPv4 Address"
            $results."PII-Name" | Should -Contain "IPv6 Address"
            ($results | Where-Object { $PSItem."PII-Name" -eq "First name" }).Count | Should -Be 2
        }

        It "Country param" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer -Country Austria
            $results.Count | Should -Be 9
            (($results | Where-Object { $PSItem.Country -eq "Austria" })."PII-Name" -eq "National ID") | Should -Be $true

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer -Country Austria, Slovakia
            $results.Count | Should -Be 10
            (($results | Where-Object { $PSItem.Country -eq "Austria" })."PII-Name" -eq "National ID") | Should -Be $true
            (($results | Where-Object { $PSItem.Country -eq "Slovakia" })."PII-Name" -eq "National ID") | Should -Be $true
        }

        It "CountryCode param" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer -CountryCode SK
            $results.Count | Should -Be 9
            (($results | Where-Object { $PSItem.CountryCode -eq "SK" })."PII-Name" -eq "National ID") | Should -Be $true

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -Table Customer -CountryCode AT, SK
            $results.Count | Should -Be 10
            (($results | Where-Object { $PSItem.CountryCode -eq "SK" })."PII-Name" -eq "National ID") | Should -Be $true
            (($results | Where-Object { $PSItem.CountryCode -eq "AT" })."PII-Name" -eq "National ID") | Should -Be $true
        }

        It "Custom scan definitions" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -KnownNameFilePath "$PSScriptRoot\ObjectDefinitions\Invoke-DbaDbPiiScan\custom-pii-knownnames.json" -PatternFilePath "$PSScriptRoot\ObjectDefinitions\Invoke-DbaDbPiiScan\custom-pii-patterns.json" -ExcludeDefaultKnownName -ExcludeDefaultPattern
            $results.Count | Should -Be 6
            ($results | Where-Object { $PSItem."PII-Name" -eq "First name" }).Count | Should -Be 3
            ($results | Where-Object { $PSItem."PII-Name" -eq "IPv4 Address" }).Count | Should -Be 2
            ($results | Where-Object { $PSItem."PII-Name" -eq "IPv6 Address" }).Column | Should -Be UnknownColumn
        }

        It "ExcludeColumn and ExcludeTable params" {
            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -ExcludeTable Customer
            $results.Count | Should -Be 2
            ($results | Where-Object { $PSItem."PII-Name" -eq "First name" }).Count | Should -Be 2

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -ExcludeTable Customer, TestTable
            $results.Table | Should -Be TestTable2

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -ExcludeColumn UnknownColumn
            $results.Count | Should -Be 27
            $results.Column | Should -Not -Contain UnknownColumn

            $results = Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $piiscanDb -ExcludeColumn UnknownColumn, FirstName
            $results.Count | Should -Be 24
            $results.Column | Should -Not -Contain UnknownColumn
            $results.Column | Should -Not -Contain FirstName
        }
    }
}

# The integration tests above are skipped as a whole. This Describe only checks that a scan completes its progress
# bar when it is stopped, which does not depend on what the scan finds.
Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Three tables with a few columns each, so that the scan runs a query per column for a while.
        $stopScanDb = "dbatoolsci_piistop_$(Get-Random)"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $stopScanDb
        $stopScanSql = @"
CREATE TABLE dbo.Person1 (Id INT IDENTITY(1,1) NOT NULL, FirstName VARCHAR(50) NULL, LastName VARCHAR(50) NULL, Email VARCHAR(100) NULL, Phone VARCHAR(30) NULL, City VARCHAR(50) NULL);
INSERT dbo.Person1 (FirstName, LastName, Email, Phone, City)
SELECT TOP (100) 'Jane', 'Doe', 'jane.doe@example.com', '555-0100', 'Springfield' FROM sys.all_columns;
SELECT * INTO dbo.Person2 FROM dbo.Person1;
SELECT * INTO dbo.Person3 FROM dbo.Person1;
"@
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $stopScanDb -Query $stopScanSql

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

        # The command runs in a runspace of its own, created by the PowerShell API without a host. There
        # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
        # as an Id whose last record is not a completed one. The pipeline is stopped as soon as the first
        # scan record arrives, which is what Ctrl+C does. The runspace imports the manifest: an import of the
        # psm1 without a command line skips the type data.
        $splatStopScan = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $stopScanDb
        }
        if ($TestConfig.SqlCred) {
            $splatStopScan.SqlCredential = $TestConfig.SqlCred
        }
        $stopRunspace = [runspacefactory]::CreateRunspace()
        $stopRunspace.Open()
        $importShell = [powershell]::Create()
        $importShell.Runspace = $stopRunspace
        $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
        $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
        $importShell.Dispose()

        $stopShell = [powershell]::Create()
        $stopShell.Runspace = $stopRunspace
        $null = $stopShell.AddCommand("Invoke-DbaDbPiiScan").AddParameters($splatStopScan)
        $stopAsync = $stopShell.BeginInvoke()
        $stopWatch = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not ($stopShell.Streams.Progress | Where-Object Activity -eq "Scanning databases for PII") -and -not $stopAsync.IsCompleted -and $stopWatch.Elapsed.TotalSeconds -lt 60) {
            Start-Sleep -Milliseconds 10
        }
        $stopShell.Stop()
        $stopState = $stopShell.InvocationStateInfo.State
        $stopRecords = @($stopShell.Streams.Progress)
        $stopShell.Dispose()
        $stopRunspace.Dispose()
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $stopScanDb

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When the pipeline is stopped" {
        It "Was stopped while it was running" {
            $stopState | Should -Be "Stopped"
        }

        It "Completes its progress bar" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $stopRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $stopRecords | Where-Object Activity -eq "Scanning databases for PII" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }
}

# Scans with the French and Finnish data patterns only and without known names, so that the result depends on nothing
# else. The invalid columns hold values with an impossible month or day, which the patterns matched before.
# FrUnknownMonth holds French numbers with month 20, a code INSEE gives when the month of birth is unknown, and with
# the codes 35 and 62 from the two other ranges for such a month. FrInvalidMonth holds the months 00, 13, 21 and 43.
Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $nationalIdDb = "dbatoolsci_piinatid_$(Get-Random)"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $nationalIdDb
        $nationalIdSql = @"
CREATE TABLE dbo.NationalId (Id INT IDENTITY(1,1) NOT NULL, FrValid NVARCHAR(30) NOT NULL, FrUnknownMonth NVARCHAR(30) NOT NULL, FrInvalidMonth NVARCHAR(30) NOT NULL, FiValid NVARCHAR(20) NOT NULL, FiInvalidDate NVARCHAR(20) NOT NULL);
INSERT dbo.NationalId (FrValid, FrUnknownMonth, FrInvalidMonth, FiValid, FiInvalidDate) VALUES (N'185057800608436', N'185209910908469', N'123004567890123', N'131052-308T', N'131352-308T');
INSERT dbo.NationalId (FrValid, FrUnknownMonth, FrInvalidMonth, FiValid, FiInvalidDate) VALUES (N'1 85 05 78 006 084 36', N'1 85 20 99 109 084 69', N'123134567890123', N'010594Y9032', N'321052-308T');
INSERT dbo.NationalId (FrValid, FrUnknownMonth, FrInvalidMonth, FiValid, FiInvalidDate) VALUES (N'185057800608436', N'185359910908469', N'185219910908485', N'131052-308T', N'131352-308T');
INSERT dbo.NationalId (FrValid, FrUnknownMonth, FrInvalidMonth, FiValid, FiInvalidDate) VALUES (N'1 85 05 78 006 084 36', N'1 85 62 99 109 084 69', N'185439910908449', N'010594Y9032', N'321052-308T');
"@
        $splatNationalIdTable = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $nationalIdDb
            Query       = $nationalIdSql
        }
        $null = Invoke-DbaQuery @splatNationalIdTable

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

        $splatNationalIdScan = @{
            SqlInstance             = $TestConfig.InstanceSingle
            Database                = $nationalIdDb
            CountryCode             = "FR", "FI"
            ExcludeDefaultKnownName = $true
        }
        $nationalIdResults = @(Invoke-DbaDbPiiScan @splatNationalIdScan)
        $nationalIdWarnings = @($WarnVar)
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $splatNationalIdCleanup = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $nationalIdDb
            ErrorAction = "SilentlyContinue"
        }
        $null = Remove-DbaDatabase @splatNationalIdCleanup

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When scanning values with the French and Finnish National ID patterns" {
        It "Does not warn" {
            $nationalIdWarnings | Should -BeNullOrEmpty
        }

        It "Finds the French National ID" {
            $frResults = @($nationalIdResults | Where-Object Column -eq "FrValid")
            $frResults.Count | Should -Be 1
            $frResults[0].CountryCode | Should -Be "FR"
            $frResults[0]."PII-Name" | Should -Be "National ID"
            $frResults[0].FoundWith | Should -Be "Pattern"
        }

        It "Finds the French National ID with an unknown month of birth" {
            $frUnknownResults = @($nationalIdResults | Where-Object Column -eq "FrUnknownMonth")
            $frUnknownResults.Count | Should -Be 1
            $frUnknownResults[0].CountryCode | Should -Be "FR"
            $frUnknownResults[0]."PII-Name" | Should -Be "National ID"
            $frUnknownResults[0].FoundWith | Should -Be "Pattern"
        }

        It "Finds the Finnish National ID" {
            $fiResults = @($nationalIdResults | Where-Object Column -eq "FiValid")
            $fiResults.Count | Should -Be 1
            $fiResults[0].CountryCode | Should -Be "FI"
            $fiResults[0]."PII-Name" | Should -Be "National ID"
            $fiResults[0].FoundWith | Should -Be "Pattern"
        }

        It "Does not report French values with month 00, 13, 21 or 43" {
            $nationalIdResults | Where-Object Column -eq "FrInvalidMonth" | Should -BeNullOrEmpty
        }

        It "Does not report Finnish values with month 13 or day 32" {
            $nationalIdResults | Where-Object Column -eq "FiInvalidDate" | Should -BeNullOrEmpty
        }

        It "Reports only the three valid columns" {
            @($nationalIdResults | Where-Object { $null -eq $PSItem }).Count | Should -Be 0
            $nationalIdResults.Count | Should -Be 3
        }
    }

    Context "When scanning names that have the letters of ip" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Created here, after the scan at the top, which reads every table of the database
            $shippingSql = @"
CREATE TABLE dbo.Shipping (Id INT IDENTITY(1,1) NOT NULL, ShipDate DATE NOT NULL, ShipVia INT NOT NULL, Description VARCHAR(30) NOT NULL, ShipAddress VARCHAR(60) NOT NULL, HomeAddress VARCHAR(60) NOT NULL, BillingAddress VARCHAR(60) NOT NULL, BillingAddressId INT NOT NULL, Zipcode VARCHAR(10) NOT NULL, ClientIP VARCHAR(45) NOT NULL);
INSERT dbo.Shipping (ShipDate, ShipVia, Description, ShipAddress, HomeAddress, BillingAddress, BillingAddressId, Zipcode, ClientIP) VALUES ('20200101', 1, 'a', 'b', 'e', 'f', 2, 'c', 'd');
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $nationalIdDb -Query $shippingSql

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $shippingResults = @(Invoke-DbaDbPiiScan -SqlInstance $TestConfig.InstanceSingle -Database $nationalIdDb -Table Shipping)
            $shippingWarnings = @($WarnVar)
        }

        It "Finds the addresses, the zip code and the IP address and nothing else" {
            $shippingWarnings | Should -BeNullOrEmpty
            $shippingResults.Count | Should -Be 5
            ($shippingResults | Where-Object Column -eq "ShipAddress")."PII-Name" | Should -Be "Address"
            ($shippingResults | Where-Object Column -eq "HomeAddress")."PII-Name" | Should -Be "Address"
            ($shippingResults | Where-Object Column -eq "BillingAddress")."PII-Name" | Should -Be "Address"
            ($shippingResults | Where-Object Column -eq "Zipcode")."PII-Name" | Should -Be "Zipcode"
            ($shippingResults | Where-Object Column -eq "ClientIP")."PII-Name" | Should -Be "IPAddress"
        }
    }

    Context "When scanning short forms of column names, a suite and a c/o address" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Created here, after the scan at the top, which reads every table of the database
            $shortFormSql = @"
CREATE TABLE dbo.ShortForm (Id INT IDENTITY(1,1) NOT NULL, BirthDate DATE NOT NULL, Contact_Number VARCHAR(30) NOT NULL, AccountNumber INT NOT NULL, Post_Code VARCHAR(10) NOT NULL, Item_Name VARCHAR(30) NOT NULL, Job_Date DATE NOT NULL, HotelNo INT NOT NULL, AccountId INT NOT NULL, Extra1 VARCHAR(30) NOT NULL, Extra2 VARCHAR(30) NOT NULL, Remark VARCHAR(30) NOT NULL, AccountNumberPaidTo VARCHAR(30) NOT NULL, AccountNumberId INT NOT NULL, AcctNo_Plaid VARCHAR(32) NOT NULL, AcctNo_Plaid_US VARCHAR(32) NOT NULL);
INSERT dbo.ShortForm (BirthDate, Contact_Number, AccountNumber, Post_Code, Item_Name, Job_Date, HotelNo, AccountId, Extra1, Extra2, Remark, AccountNumberPaidTo, AccountNumberId, AcctNo_Plaid, AcctNo_Plaid_US) VALUES ('19800101', 'a', 1, 'b', 'c', '20200101', 2, 3, 'Suite 5', 'c/o John Doe', 'a suite of tools', 'j', 7, 'l', 'm'), ('19810101', 'd', 4, 'e', 'f', '20210101', 5, 6, 'g', 'h', 'i', 'k', 8, 'n', 'o');
"@
            $splatShortFormTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $nationalIdDb
                Query       = $shortFormSql
            }
            $null = Invoke-DbaQuery @splatShortFormTable

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatShortFormScan = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $nationalIdDb
                Table       = "ShortForm"
                CountryCode = "All"
            }
            $shortFormResults = @(Invoke-DbaDbPiiScan @splatShortFormScan)
            $shortFormWarnings = @($WarnVar)
        }

        It "Does not warn" {
            $shortFormWarnings | Should -BeNullOrEmpty
        }

        It "Finds the short forms by their names" {
            $shortFormNames = $shortFormResults | Where-Object FoundWith -eq "KnownName"
            ($shortFormNames | Where-Object Column -eq "BirthDate")."PII-Name" | Should -Be "Date"
            ($shortFormNames | Where-Object Column -eq "Contact_Number")."PII-Name" | Should -Be "Phone"
            ($shortFormNames | Where-Object Column -eq "AccountNumber")."PII-Name" | Should -Be "Bank Account"
            ($shortFormNames | Where-Object Column -eq "AccountNumberPaidTo")."PII-Name" | Should -Be "Bank Account"
            ($shortFormNames | Where-Object Column -eq "AcctNo_Plaid")."PII-Name" | Should -Be "Bank Account"
            ($shortFormNames | Where-Object Column -eq "AcctNo_Plaid_US")."PII-Name" | Should -Be "Bank Account"
            ($shortFormNames | Where-Object Column -eq "Post_Code")."PII-Name" | Should -Be "Zipcode"
        }

        It "Does not report names that only have a short form inside of another word" {
            $shortFormResults | Where-Object { $PSItem.FoundWith -eq "KnownName" -and $PSItem.Column -in "Item_Name", "Job_Date", "HotelNo", "AccountId", "AccountNumberId" } | Should -BeNullOrEmpty
        }

        It "Finds a suite and a c/o address by their values and not a suite of tools" {
            $addressResults = @($shortFormResults | Where-Object { $PSItem.FoundWith -eq "Pattern" -and $PSItem."PII-Name" -eq "Address" })
            $addressResults.Column | Sort-Object | Should -Be "Extra1", "Extra2"
        }
    }

    Context "When scanning with the E-mail known name, the IBAN pattern with spaces and the Finnish check character" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Created here, after the scan above, which reads every table of the database. The first three columns are
            # scanned by their names, the others by their values.
            $ruleSql = @"
CREATE TABLE dbo.RuleCheck (Id INT IDENTITY(1,1) NOT NULL, KundEpost NVARCHAR(50) NOT NULL, HomePostcode NVARCHAR(10) NOT NULL, DatePosted NVARCHAR(20) NOT NULL, PayTo NVARCHAR(40) NOT NULL, Product NVARCHAR(40) NOT NULL, FiWrongCheck NVARCHAR(20) NOT NULL);
INSERT dbo.RuleCheck (KundEpost, HomePostcode, DatePosted, PayTo, Product, FiWrongCheck) VALUES (N'a', N'b', N'c', N'NO93 8601 1117 947', N'Windows10 Home Edition', N'131052-308G');
INSERT dbo.RuleCheck (KundEpost, HomePostcode, DatePosted, PayTo, Product, FiWrongCheck) VALUES (N'd', N'e', N'f', N'SE45 5000 0000 0583 9825 7466', N'Room AB12 Main Road', N'131052-308Z');
"@
            $splatRuleTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $nationalIdDb
                Query       = $ruleSql
            }
            $null = Invoke-DbaQuery @splatRuleTable

            # Nordic names that the known names take or leave: the gender of the customer, the number of a queue, the
            # address of a computer and a home address. Built from code points, so that this file stays ASCII for
            # Windows PowerShell.
            $genderColumnName = "KundensK$([char]0x00F6)n"
            $queueColumnName = "K$([char]0x00F6)Nummer"
            $nordicSql = @"
CREATE TABLE dbo.NordicCheck (Id INT IDENTITY(1,1) NOT NULL, [$genderColumnName] NVARCHAR(10) NOT NULL, [$queueColumnName] NVARCHAR(10) NOT NULL, IpOsoite NVARCHAR(40) NOT NULL, Kotiosoite NVARCHAR(40) NOT NULL);
INSERT dbo.NordicCheck ([$genderColumnName], [$queueColumnName], IpOsoite, Kotiosoite) VALUES (N'a', N'b', N'c', N'd');
"@
            $splatRuleTable.Query = $nordicSql
            $null = Invoke-DbaQuery @splatRuleTable

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatNordicScan = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Database              = $nationalIdDb
                Table                 = "NordicCheck"
                ExcludeDefaultPattern = $true
            }
            $nordicResults = @(Invoke-DbaDbPiiScan @splatNordicScan)
            $nordicWarnings = @($WarnVar)

            $splatKnownNameScan = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Database              = $nationalIdDb
                Table                 = "RuleCheck"
                ExcludeDefaultPattern = $true
            }
            $knownNameResults = @(Invoke-DbaDbPiiScan @splatKnownNameScan)
            $knownNameWarnings = @($WarnVar)

            $splatPatternScan = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $nationalIdDb
                Table                   = "RuleCheck"
                CountryCode             = "All", "FI"
                ExcludeDefaultKnownName = $true
            }
            $patternResults = @(Invoke-DbaDbPiiScan @splatPatternScan)
            $patternWarnings = @($WarnVar)
        }

        It "Does not warn" {
            $knownNameWarnings | Should -BeNullOrEmpty
            $patternWarnings | Should -BeNullOrEmpty
            $nordicWarnings | Should -BeNullOrEmpty
        }

        It "Finds a Nordic gender column and not the number of a queue" {
            ($nordicResults | Where-Object Column -eq $genderColumnName)."PII-Name" | Should -Contain "Gender"
            ($nordicResults | Where-Object Column -eq $queueColumnName)."PII-Name" | Should -Not -Contain "Gender"
        }

        It "Finds a Finnish home address and reports the address of a computer as an IP address only" {
            ($nordicResults | Where-Object Column -eq "Kotiosoite")."PII-Name" | Should -Contain "Address"
            $ipNames = ($nordicResults | Where-Object Column -eq "IpOsoite")."PII-Name"
            $ipNames | Should -Contain "IPAddress"
            $ipNames | Should -Not -Contain "Address"
        }

        It "Finds an Epost column as E-mail" {
            $epostResults = @($knownNameResults | Where-Object Column -eq "KundEpost")
            $epostResults.Count | Should -Be 1
            $epostResults[0]."PII-Name" | Should -Be "E-mail"
            $epostResults[0].FoundWith | Should -Be "KnownName"
        }

        It "Does not report a column whose name has Post after another word as E-mail" {
            # HomePostcode and DatePosted have epost in them, which the E-mail known name matched. It comes before
            # Zipcode in the file, so the postcode column was not reported as a Zipcode.
            $knownNameResults | Where-Object { $PSItem.Column -in "HomePostcode", "DatePosted" -and $PSItem."PII-Name" -eq "E-mail" } | Should -BeNullOrEmpty
            $postcodeResults = @($knownNameResults | Where-Object Column -eq "HomePostcode")
            $postcodeResults.Count | Should -Be 1
            $postcodeResults[0]."PII-Name" | Should -Be "Zipcode"
        }

        It "Finds an IBAN with spaces" {
            $ibanResults = @($patternResults | Where-Object { $PSItem.Column -eq "PayTo" -and $PSItem."PII-Name" -eq "IBAN Number" })
            $ibanResults.Count | Should -Be 1
            $ibanResults[0].FoundWith | Should -Be "Pattern"
        }

        It "Does not report ordinary text as an IBAN" {
            $patternResults | Where-Object { $PSItem.Column -eq "Product" -and $PSItem."PII-Name" -eq "IBAN Number" } | Should -BeNullOrEmpty
        }

        It "Does not report Finnish values with a letter that is no check character" {
            $patternResults | Where-Object { $PSItem.Column -eq "FiWrongCheck" -and $PSItem."PII-Name" -eq "National ID" } | Should -BeNullOrEmpty
        }
    }
}

# The query that reads the values of a column: names with a closing bracket, the connection it runs on, and databases
# that do not exist or are not accessible.
Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $sampleDb = "dbatoolsci_piisample_$(Get-Random)"
        $offlineDb = "dbatoolsci_piioffline_$(Get-Random)"
        $missingDb = "dbatoolsci_piimissing_$(Get-Random)"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $sampleDb, $offlineDb
        $wideColumns = (1..20 | ForEach-Object { "Value$PSItem NVARCHAR(100) NULL" }) -join ", "
        $sampleSql = @"
CREATE TABLE dbo.[Odd]]Table] (Id INT IDENTITY(1,1) NOT NULL, [Odd]]Name] NVARCHAR(100) NULL);
INSERT dbo.[Odd]]Table] ([Odd]]Name]) VALUES (N'jane.doe@example.com');
CREATE TABLE dbo.Wide (Id INT IDENTITY(1,1) NOT NULL, $wideColumns);
INSERT dbo.Wide (Value1) VALUES (N'jane.doe@example.com');
CREATE TABLE dbo.ArrayNamesOneRow (Id INT IDENTITY(1,1) NOT NULL, [Count] NVARCHAR(100) NULL, [Length] NVARCHAR(100) NULL);
INSERT dbo.ArrayNamesOneRow ([Count], [Length]) VALUES (N'jane.doe@example.com', N'john.doe@example.com');
CREATE TABLE dbo.ArrayNamesTwoRows (Id INT IDENTITY(1,1) NOT NULL, [Count] NVARCHAR(100) NULL, [Length] NVARCHAR(100) NULL);
INSERT dbo.ArrayNamesTwoRows ([Count], [Length]) VALUES (N'jane.doe@example.com', N'john.doe@example.com'), (N'no address', NULL);
"@
        $splatSampleTable = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $sampleDb
            Query       = $sampleSql
        }
        $null = Invoke-DbaQuery @splatSampleTable
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$offlineDb] SET OFFLINE WITH ROLLBACK IMMEDIATE"

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # The files of a database that is dropped while it is offline stay on the disk.
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$offlineDb') IS NOT NULL ALTER DATABASE [$offlineDb] SET ONLINE"
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $sampleDb, $offlineDb

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When the names of the table and the column hold a closing bracket" {
        It "Finds the column by its values and does not warn" {
            $splatOddScan = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $sampleDb
                Table                   = "Odd]Table"
                ExcludeDefaultKnownName = $true
            }
            $oddResults = @(Invoke-DbaDbPiiScan @splatOddScan)
            $WarnVar | Should -BeNullOrEmpty
            $oddResults.Count | Should -Be 1
            $oddResults[0].Table | Should -Be "Odd]Table"
            $oddResults[0].Column | Should -Be "Odd]Name"
            $oddResults[0]."PII-Name" | Should -Be "E-mail"
            $oddResults[0].FoundWith | Should -Be "Pattern"
        }
    }

    Context "When a table has one row and many columns" {
        BeforeAll {
            $counterServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $loginCountSql = "SELECT cntr_value FROM sys.dm_os_performance_counters WHERE counter_name = N'Logins/sec' AND object_name LIKE N'%General Statistics%'"
            $loginsBefore = $counterServer.Query($loginCountSql).cntr_value
            $splatWideScan = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $sampleDb
                Table                   = "Wide"
                ExcludeDefaultKnownName = $true
            }
            $wideResults = @(Invoke-DbaDbPiiScan @splatWideScan)
            $wideWarnings = @($WarnVar)
            $loginsAfter = $counterServer.Query($loginCountSql).cntr_value
        }

        It "Finds the value of the single row" {
            # Windows PowerShell has no Count for a single DataRow, so a table with one row was taken for an empty one.
            $wideWarnings | Should -BeNullOrEmpty
            $wideResults.Count | Should -Be 1
            $wideResults[0].Column | Should -Be "Value1"
            $wideResults[0]."PII-Name" | Should -Be "E-mail"
        }

        It "Does not log in for every column" {
            # The values of every column were read through Invoke-DbaQuery with the name of the instance, which opened a
            # connection of its own, and with it a login, for every column. The table has 21 columns. The counter counts
            # every login on the instance, so a few are allowed.
            ($loginsAfter - $loginsBefore) | Should -BeLessThan 10
        }
    }

    Context "When the names of the columns are also properties of an array" {
        BeforeDiscovery {
            $arrayNameCases = @(
                @{ TableName = "ArrayNamesOneRow"; Rows = "one row" }
                @{ TableName = "ArrayNamesTwoRows"; Rows = "two rows" }
            )
        }

        It "Finds the values of the columns Count and Length in a table with <Rows>" -ForEach $arrayNameCases {
            # The values were read as a property of the array of rows, which gave the Count and the Length of the array.
            $splatArrayNameScan = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $sampleDb
                Table                   = $TableName
                ExcludeDefaultKnownName = $true
            }
            $arrayNameResults = @(Invoke-DbaDbPiiScan @splatArrayNameScan)
            $WarnVar | Should -BeNullOrEmpty
            $arrayNameResults.Count | Should -Be 2
            ($arrayNameResults.Column | Sort-Object) -join "," | Should -Be "Count,Length"
            @($arrayNameResults | Where-Object { $PSItem."PII-Name" -eq "E-mail" -and $PSItem.FoundWith -eq "Pattern" }).Count | Should -Be 2
        }
    }

    Context "When a database does not exist or is not accessible" {
        It "Warns about both and scans the database after them" {
            # A missing database was scanned as one without tables. Reading the tables of an offline database threw, and
            # the databases after it were not scanned.
            $splatMixedScan = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $missingDb, $offlineDb, $sampleDb
                Table                   = "Odd]Table"
                ExcludeDefaultKnownName = $true
                WarningAction           = "SilentlyContinue"
            }
            $mixedResults = @(Invoke-DbaDbPiiScan @splatMixedScan)
            @($WarnVar | Where-Object { "$PSItem" -like "*$missingDb*does not exist*" }) | Should -HaveCount 1
            @($WarnVar | Where-Object { "$PSItem" -like "*$offlineDb*is not accessible*" }) | Should -HaveCount 1
            $mixedResults.Count | Should -Be 1
            $mixedResults[0].Database | Should -Be $sampleDb
        }
    }
}