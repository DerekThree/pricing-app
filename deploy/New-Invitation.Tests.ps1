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
        [pscustomobject]@{ url = 'https://www.flasearell.com/?invitation=test-token' }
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
}
