param(
    [string]$ConfigPath = (Join-Path $PWD.Path "API-token.txt")
)

function Get-ZabbixConfig {
    [CmdletBinding(DefaultParameterSetName = 'Manual')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'FromPath')]
        [string]$PathConfig,
        
        [Parameter(Mandatory, ParameterSetName = 'Manual')]
        [string]$Url,

        [Parameter(Mandatory, ParameterSetName = 'Manual')]
        [string]$Token
    )

    $map = @{}
    switch ($PSCmdlet.ParameterSetName) {
        'FromPath' {
            if (-not (Test-Path -Path $PathConfig)) {
                throw "Config file not found: $PathConfig"
            }
            
            foreach ($line in Get-Content -Path $PathConfig) {
                $trimmed = $line.Trim()
                if ($trimmed.Length -eq 0 -or $trimmed.StartsWith("#")) {
                    continue
                }

                $pair = $trimmed -split '\s*=\s*', 2
                if ($pair.Count -lt 2) {
                    $pair = $trimmed -split '\s+', 2
                }
                if ($pair.Count -lt 2) {
                    continue
                }

                $key = $pair[0].Trim().ToLowerInvariant()
                $value = $pair[1].Trim()
                $map[$key] = $value
            }
        }
        'Manual' {
            $map["url"] = $Url
            $map["token"] = $Token
        }
    }
    $url = $map["url"]
    $token = $map["token"]

    if (-not $url) {
        throw "Missing 'url' in config file: $PathConfig"
    }
    if (-not $token) {
        throw "Missing 'token' in config file: $PathConfig"
    }

    [pscustomobject]@{
        Url   = $url
        Token = $token
    }
}

function New-JsonRequest($Method, [hashtable]$Params)
{
    $json = @{
        jsonrpc = "2.0"
        method  = $Method
        params  = $Params
        id      = 1
    } | ConvertTo-Json -Depth 20
    return $json
}


function Invoke-ZabbixApi {
    param(
        [Parameter(Mandatory = $true)][string]$Method,
        [Parameter()]$Params = @{},
        [Parameter(Mandatory = $true)][pscustomobject]$Config,
        [switch]$NoAuth
    )

    $body = @{
        jsonrpc = "2.0"
        method  = $Method
        params  = $Params
        id      = 1
    }
 
    $json = $body | ConvertTo-Json -Depth 10
    if ($NoAuth) {
        $response = Invoke-RestMethod -Method Post -Uri $Config.Url -ContentType "application/json" -Body $json
    }
    else {
        $headers = @{
            Authorization = "Bearer $($Config.Token)"
        }
        $response = Invoke-RestMethod -Method Post -Uri $Config.Url -Headers $headers -ContentType "application/json" -Body $json
    }

    if ($null -ne $response.error) {
        $message = $response.error.message
        $details = $response.error.data
        throw "Zabbix API error: $message $details"
    }

    return $response.result
}

$Script:OwnedToken = $false
#New-ApiZabbixSessionToken -ApiUrl "http://myserver/zabbix/api_jsonrpc.php" -Auth (Get-Credential MyAdminLogin)
function New-ApiZabbixSessionToken {
    [Parameter(Mandatory, ParameterSetName = 'ManualCred')]
    param(
        
        [Parameter(Mandatory = $true)]
        [string]$ApiUrl,

        [Parameter(Mandatory, ParameterSetName = 'RawAuth')]
        [string]$User,

        [Parameter(Mandatory, ParameterSetName = 'RawAuth')]
        [string]$Password,

        [Parameter(Mandatory, ParameterSetName = 'ManualCred')]
        [PSCredential]$Auth
    )

    switch ($PSCmdlet.ParameterSetName) {
        'ManualCred' {
            $User = $Auth.UserName;
            $Password = $Auth.GetNetworkCredential().Password 
        }
    }
    
    $cred = @{
        username = $User
        password = $Password
    }  

    $response = Invoke-ZabbixApi -Method "user.login" -Config $([PSCustomObject] @{url="$ApiUrl"} ) -Params $cred

    if ($null -ne $response.error) {
        throw "Zabbix API error: $($response.error.message)"
    }
    $Script:OwnedToken = $true
    return $response
}

try {

    $config_tmp = Get-ZabbixConfig -PathConfig $ConfigPath # Variant_1
    $user = 'zab-adm'
    $config = Get-ZabbixConfig -Url $api_url -Token (New-ApiZabbixSessionToken -ApiUrl $config_tmp.url -Auth (Get-Credential $user))  # Variant_2


    $version = Invoke-ZabbixApi -Method "apiinfo.version" -Params @{} -Config $config -NoAuth
    "Zabbix API version: $version"

    $hosts = Invoke-ZabbixApi -Method "host.get" -Params @{
        output           = @("hostid", "host")
        selectInterfaces = @("ip")
    } -Config $config

    $hosts | Select-Object hostid, host, @{Name = "ip"; Expression = { if ($_.interfaces -and $_.interfaces.Count -gt 0) { $_.interfaces[0].ip } else { $null } } }
    
} catch {
    Write-Warning $_
} finally {
    if ($Script:OwnedToken){
        $a =Invoke-ZabbixApi -Method "user.logout" -Params @{} -Config $config
    }
}