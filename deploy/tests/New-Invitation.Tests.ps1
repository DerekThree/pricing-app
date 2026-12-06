. (Join-Path $PSScriptRoot '../setup.ps1')

Describe 'Invitation commands' {
    $awsRequests = [System.Collections.Generic.List[object]]::new()
    $httpRequests = [System.Collections.Generic.List[object]]::new()

    function aws {
        $awsRequests.Add($args)
        $global:LASTEXITCODE = 0
        '{"SecretString":"test-owner-key"}'
    }

    function Invoke-RestMethod {
        param($Method, $Uri, $Headers, $Body, $ContentType)
        $httpRequests.Add($PSBoundParameters)
        if ($Uri -like '*/invitations/list') {
            Write-Output -NoEnumerate @(
                [pscustomobject]@{
                    id = 'd9687ebe-12ac-44dd-a4c2-4ed43abfff82'
                    reference = 'Application awaiting a visit'
                    expiresAt = '2030-04-01T06:00:00+08:00'
                    lastAccessedAt = $null
                    token = 'test-token'
                    tokenHash = 'test-token-hash'
                    url = 'https://www.flasearell.com/?invitation=test-token'
                }
                [pscustomobject]@{
                    id = '97d46592-0b02-4877-9f9a-3960d2fc90cc'
                    reference = 'Application with a visit'
                    expiresAt = '2030-05-01T06:00:00+08:00'
                    lastAccessedAt = '2030-03-01T06:00:00.123456+08:00'
                }
            )
            return
        }
        $dashboard = if ($Uri -like 'http://localhost:*') {
            'http://localhost:5173'
        } else {
            'https://www.flasearell.com'
        }
        [pscustomobject]@{ url = "$dashboard/?invitation=test-token" }
    }

    BeforeEach {
        $awsRequests.Clear()
        $httpRequests.Clear()
    }

    It 'retrieves the invitation key, submits the reference, and returns the link' {
        $result = New-Invitation 'application reference'

        $result | Should Be 'https://www.flasearell.com/?invitation=test-token'
        $awsRequests.Count | Should Be 1
        ($awsRequests[0] -contains 'get-secret-value') | Should Be $true
        ($awsRequests[0] -contains 'pricing-app/invitation-key') | Should Be $true
        $httpRequests.Count | Should Be 1
        $http = $httpRequests[0]
        $http.Uri | Should Be 'https://www.flasearell.com/api/v1/invitations/create'
        $http.Method | Should Be 'Post'
        $http.Headers.Authorization | Should Be 'Bearer test-owner-key'
        $request = ConvertFrom-Json $http.Body
        ($request.PSObject.Properties.Name -join ',') | Should Be 'reference'
        $request.reference | Should Be 'application reference'
    }

    It 'rejects a blank reference before making a request' {
        { New-Invitation ' ' } | Should Throw 'Reference is required.'
        $awsRequests.Count | Should Be 0
        $httpRequests.Count | Should Be 0
    }

    It 'uses the local env file and Backend when creating a local invitation' {
        $Local = $TestDrive
        Set-Content -LiteralPath (Join-Path $Local '.env') -Value @(
            'PRICING_DB_BACKEND_PASSWORD=database-password'
            'INVITATION_KEY="test local key" # owner key'
        )

        $result = New-Invitation 'local application' -LocalDocker

        $result | Should Be 'http://localhost:5173/?invitation=test-token'
        $awsRequests.Count | Should Be 0
        $httpRequests.Count | Should Be 1
        $http = $httpRequests[0]
        $http.Uri | Should Be 'http://localhost:8080/api/v1/invitations/create'
        $http.Method | Should Be 'Post'
        $http.Headers.Authorization | Should Be 'Bearer test local key'
        (ConvertFrom-Json $http.Body).reference | Should Be 'local application'
    }

    It 'deletes an AWS invitation using the owner key from Secrets Manager' {
        $id = 'd9687ebe-12ac-44dd-a4c2-4ed43abfff82'

        Remove-Invitation $id

        $awsRequests.Count | Should Be 1
        ($awsRequests[0] -contains 'get-secret-value') | Should Be $true
        ($awsRequests[0] -contains 'pricing-app/invitation-key') | Should Be $true
        $httpRequests.Count | Should Be 1
        $http = $httpRequests[0]
        $http.Uri | Should Be 'https://www.flasearell.com/api/v1/invitations/delete'
        $http.Method | Should Be 'Post'
        $http.Headers.Authorization | Should Be 'Bearer test-owner-key'
        $request = ConvertFrom-Json $http.Body
        ($request.PSObject.Properties.Name -join ',') | Should Be 'id'
        $request.id | Should Be $id
    }

    It 'deletes a local invitation using the owner key from the local env file' {
        $id = 'd9687ebe-12ac-44dd-a4c2-4ed43abfff82'
        $Local = $TestDrive
        Set-Content -LiteralPath (Join-Path $Local '.env') -Value 'INVITATION_KEY="local owner key"'

        Remove-Invitation $id -LocalDocker

        $awsRequests.Count | Should Be 0
        $httpRequests.Count | Should Be 1
        $http = $httpRequests[0]
        $http.Uri | Should Be 'http://localhost:8080/api/v1/invitations/delete'
        $http.Method | Should Be 'Post'
        $http.Headers.Authorization | Should Be 'Bearer local owner key'
        (ConvertFrom-Json $http.Body).id | Should Be $id
    }

    It 'lists AWS invitations with UTC metadata and hides credentials and links' {
        $invitations = @(Get-Invitation)

        $awsRequests.Count | Should Be 1
        ($awsRequests[0] -contains 'pricing-app/invitation-key') | Should Be $true
        $httpRequests.Count | Should Be 1
        $http = $httpRequests[0]
        $http.Uri | Should Be 'https://www.flasearell.com/api/v1/invitations/list'
        $http.Method | Should Be 'Post'
        $http.Headers.Authorization | Should Be 'Bearer test-owner-key'
        $http.ContainsKey('Body') | Should Be $false
        $invitations.Count | Should Be 2
        $invitations[0].Id | Should Be 'd9687ebe-12ac-44dd-a4c2-4ed43abfff82'
        $invitations[0].Reference | Should Be 'Application awaiting a visit'
        $invitations[0].'Expires (UTC)' | Should Be '2030-03-31T22:00:00.0000000Z'
        $invitations[0].'Last accessed (UTC)' | Should Be 'Never'
        $invitations[1].Id | Should Be '97d46592-0b02-4877-9f9a-3960d2fc90cc'
        $invitations[1].Reference | Should Be 'Application with a visit'
        $invitations[1].'Expires (UTC)' | Should Be '2030-04-30T22:00:00.0000000Z'
        $invitations[1].'Last accessed (UTC)' | Should Be '2030-02-28T22:00:00.1234560Z'
        ($invitations[0].PSObject.Properties.Name -join ',') |
            Should Be 'Id,Reference,Expires (UTC),Last accessed (UTC)'
        ($invitations | Out-String -Width 160) | Should Not Match 'test-token|https?://'
    }

    It 'lists local Docker invitations using the local owner key' {
        $Local = $TestDrive
        Set-Content -LiteralPath (Join-Path $Local '.env') -Value 'INVITATION_KEY="local owner key"'

        @(Get-Invitation -LocalDocker).Count | Should Be 2

        $awsRequests.Count | Should Be 0
        $httpRequests.Count | Should Be 1
        $http = $httpRequests[0]
        $http.Uri | Should Be 'http://localhost:8080/api/v1/invitations/list'
        $http.Method | Should Be 'Post'
        $http.Headers.Authorization | Should Be 'Bearer local owner key'
    }
}
