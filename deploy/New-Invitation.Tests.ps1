. (Join-Path $PSScriptRoot 'setup.ps1')

Describe 'New-Invitation' {
    $awsRequests = [System.Collections.Generic.List[object]]::new()
    $httpRequests = [System.Collections.Generic.List[object]]::new()

    function aws {
        $awsRequests.Add($args)
        $global:LASTEXITCODE = 0
        '{"SecretString":"test-owner-key"}'
    }

    function Invoke-RestMethod {
        param($Method, $Uri, $Headers, $Body)
        $httpRequests.Add($PSBoundParameters)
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
            'PRICING_BACKEND_PASSWORD=database-password'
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
}
