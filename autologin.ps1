param(
    [string]$ConfigPath = "$PSScriptRoot\config.json",
    [switch]$ForceLogin
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR")]
        [string]$Level = "INFO"
    )

    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts][$Level] $Message"
    Write-Output $line

    if ($script:LogPath) {
        $logDir = Split-Path -Path $script:LogPath -Parent
        if (-not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }
        Add-Content -Path $script:LogPath -Value $line
    }
}

function Expand-EnvPath {
    param([string]$PathValue)
    if ([string]::IsNullOrWhiteSpace($PathValue)) {
        return $PathValue
    }
    return [Environment]::ExpandEnvironmentVariables($PathValue)
}

function Convert-SecureStringToPlainText {
    param([Security.SecureString]$SecurePassword)
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecurePassword)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
    }
}

function Expand-Template {
    param(
        [string]$Text,
        [hashtable]$Values
    )

    $result = $Text
    foreach ($k in $Values.Keys) {
        $token = '${' + $k + '}'
        $replacement = [string]$Values[$k]
        $result = $result.Replace($token, $replacement)
    }
    return $result
}

function Convert-AnyContentToText {
    param($Content)

    if ($null -eq $Content) {
        return ""
    }

    if ($Content -is [string]) {
        return $Content
    }

    if ($Content -is [byte[]]) {
        $utf8 = [Text.Encoding]::UTF8.GetString($Content)
        if (-not [string]::IsNullOrWhiteSpace($utf8)) {
            return $utf8
        }
        return [Text.Encoding]::GetEncoding("GB18030").GetString($Content)
    }

    return [string]$Content
}

function Get-ResponseContentText {
    param($Response)

    if ($null -eq $Response) {
        return ""
    }

    if ($Response.PSObject.Properties.Name -contains "Content") {
        return Convert-AnyContentToText -Content $Response.Content
    }

    return ""
}

function Convert-HexToBigInteger {
    param([string]$Hex)

    $clean = ($Hex -replace '^0x', '' -replace '\s', '')
    if ([string]::IsNullOrWhiteSpace($clean)) {
        throw "Empty hex string."
    }
    if (($clean.Length % 2) -ne 0) {
        $clean = "0$clean"
    }

    $bytes = New-Object byte[] ($clean.Length / 2 + 1)
    $sourceIndex = 0
    for ($i = $clean.Length - 2; $i -ge 0; $i -= 2) {
        $bytes[$sourceIndex] = [Convert]::ToByte($clean.Substring($i, 2), 16)
        $sourceIndex++
    }
    $bytes[$bytes.Length - 1] = 0
    return [System.Numerics.BigInteger]::new($bytes)
}

function Convert-BigIntegerToHex {
    param([System.Numerics.BigInteger]$Value)
    if ($Value -eq [System.Numerics.BigInteger]::Zero) {
        return "0"
    }
    return $Value.ToString("x")
}

function Get-QueryStringValue {
    param(
        [string]$QueryString,
        [string]$Name
    )

    if ([string]::IsNullOrWhiteSpace($QueryString) -or [string]::IsNullOrWhiteSpace($Name)) {
        return $null
    }

    foreach ($pair in ($QueryString -split '&')) {
        $idx = $pair.IndexOf('=')
        if ($idx -lt 0) {
            continue
        }
        $k = $pair.Substring(0, $idx)
        if ($k -eq $Name) {
            return $pair.Substring($idx + 1)
        }
    }
    return $null
}

function Encrypt-PortalPassword {
    param(
        [string]$PlainPassword,
        [string]$PublicExponentHex,
        [string]$PublicModulusHex
    )

    if ([string]::IsNullOrWhiteSpace($PlainPassword)) {
        return ""
    }
    if ([string]::IsNullOrWhiteSpace($PublicExponentHex) -or [string]::IsNullOrWhiteSpace($PublicModulusHex)) {
        throw "Public key is missing."
    }

    $n = Convert-HexToBigInteger -Hex $PublicModulusHex
    $e = Convert-HexToBigInteger -Hex $PublicExponentHex

    $modHexClean = ($PublicModulusHex -replace '^0x', '' -replace '\s', '')
    if (($modHexClean.Length % 2) -ne 0) {
        $modHexClean = "0$modHexClean"
    }
    $modulusByteLen = [int]($modHexClean.Length / 2)
    $chunkSize = $modulusByteLen - 2
    if ($chunkSize -le 0) {
        throw "Invalid RSA modulus length."
    }

    $chars = $PlainPassword.ToCharArray()
    [array]::Reverse($chars)
    $reversed = -join $chars
    $payload = [Text.Encoding]::UTF8.GetBytes($reversed)
    $payloadList = New-Object System.Collections.Generic.List[byte]
    $payloadList.AddRange($payload)

    while (($payloadList.Count % $chunkSize) -ne 0) {
        $payloadList.Add(0)
    }

    $cipherBlocks = New-Object System.Collections.Generic.List[string]
    for ($offset = 0; $offset -lt $payloadList.Count; $offset += $chunkSize) {
        $block = New-Object byte[] ($chunkSize + 1)
        for ($i = 0; $i -lt $chunkSize; $i++) {
            $block[$i] = $payloadList[$offset + $i]
        }
        $block[$chunkSize] = 0
        $m = [System.Numerics.BigInteger]::new($block)
        $c = [System.Numerics.BigInteger]::ModPow($m, $e, $n)
        $cipherBlocks.Add((Convert-BigIntegerToHex -Value $c))
    }

    return ($cipherBlocks -join " ")
}

function Fill-PortalCryptoFromPageInfo {
    param(
        [hashtable]$Context,
        [string]$QueryString,
        [pscustomobject]$Config
    )

    if ([string]::IsNullOrWhiteSpace($QueryString)) {
        return
    }

    $pageInfoUrl = $null
    if ($Config.PSObject.Properties.Name -contains "PageInfoUrl" -and -not [string]::IsNullOrWhiteSpace($Config.PageInfoUrl)) {
        $pageInfoUrl = [string]$Config.PageInfoUrl
    }
    elseif ($Config.PSObject.Properties.Name -contains "LoginUrl" -and -not [string]::IsNullOrWhiteSpace($Config.LoginUrl)) {
        $pageInfoUrl = ([string]$Config.LoginUrl) -replace 'method=login.*$', 'method=pageInfo'
    }

    if ([string]::IsNullOrWhiteSpace($pageInfoUrl)) {
        return
    }

    try {
        $encodedQuery = [uri]::EscapeDataString([uri]::EscapeDataString($QueryString))
        $resp = Invoke-WebRequest -Uri $pageInfoUrl -Method Post -Body @{ queryString = $encodedQuery } -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop -ContentType "application/x-www-form-urlencoded"
        $jsonText = Get-ResponseContentText -Response $resp
        if ([string]::IsNullOrWhiteSpace($jsonText)) {
            return
        }

        $obj = $jsonText | ConvertFrom-Json
        if ($obj.PSObject.Properties.Name -contains "passwordEncrypt" -and -not [string]::IsNullOrWhiteSpace($obj.passwordEncrypt)) {
            $Context["PasswordEncrypt"] = [string]$obj.passwordEncrypt
        }
        if ($obj.PSObject.Properties.Name -contains "publicKeyExponent" -and -not [string]::IsNullOrWhiteSpace($obj.publicKeyExponent)) {
            $Context["PublicKeyExponent"] = [string]$obj.publicKeyExponent
        }
        if ($obj.PSObject.Properties.Name -contains "publicKeyModulus" -and -not [string]::IsNullOrWhiteSpace($obj.publicKeyModulus)) {
            $Context["PublicKeyModulus"] = [string]$obj.publicKeyModulus
        }
    }
    catch {
        # Ignore pageInfo parse errors.
    }
}

function Get-PortalContext {
    param([pscustomobject]$Config)

    $sourceUrls = @()
    if ($Config.PSObject.Properties.Name -contains "PortalDetectUrls" -and $Config.PortalDetectUrls) {
        $sourceUrls = @($Config.PortalDetectUrls)
    }
    else {
        $sourceUrls = @($Config.ProbeUrls)
    }

    foreach ($sourceUrl in $sourceUrls) {
        try {
            $resp = Invoke-WebRequest -Uri $sourceUrl -Method Get -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
            $candidates = @()

            if ($resp.BaseResponse -and $resp.BaseResponse.ResponseUri) {
                $candidates += $resp.BaseResponse.ResponseUri.AbsoluteUri
            }

            if ($resp.Headers -and $resp.Headers.Location) {
                $candidates += [string]$resp.Headers.Location
            }

            $contentText = Get-ResponseContentText -Response $resp
            $match = [regex]::Match($contentText, 'https?://[^''"">\s]+/eportal/index\.jsp\?[^''"">\s]+')
            if ($match.Success) {
                $candidates += $match.Value
            }

            foreach ($candidate in $candidates) {
                $candidateText = [string]$candidate
                if (-not ($candidateText.Contains("?") -and $candidateText -match "wlanuserip=")) {
                    continue
                }

                $queryString = $candidateText.Substring($candidateText.IndexOf("?") + 1)
                $ctx = @{
                    QueryString       = $queryString
                    PasswordEncrypt   = "false"
                    PublicKeyExponent = $null
                    PublicKeyModulus  = $null
                }
                Fill-PortalCryptoFromPageInfo -Context $ctx -QueryString $queryString -Config $Config

                return $ctx
            }
        }
        catch {
            continue
        }
    }

    # Fallback: parse from static queryString in config.
    if ($Config.PSObject.Properties.Name -contains "FormFields" -and
        $Config.FormFields -and
        $Config.FormFields.PSObject.Properties.Name -contains "queryString") {
        $staticQuery = [string]$Config.FormFields.queryString
        if (-not [string]::IsNullOrWhiteSpace($staticQuery) -and $staticQuery -match "wlanuserip=") {
            $portalIndexUrl = $null
            if ($Config.PSObject.Properties.Name -contains "PortalIndexUrl" -and -not [string]::IsNullOrWhiteSpace($Config.PortalIndexUrl)) {
                $portalIndexUrl = [string]$Config.PortalIndexUrl
            }
            elseif ($Config.PSObject.Properties.Name -contains "LoginUrl" -and -not [string]::IsNullOrWhiteSpace($Config.LoginUrl)) {
                $portalIndexUrl = ([string]$Config.LoginUrl) -replace '/InterFace\.do\?method=login.*$', '/index.jsp'
            }

            if (-not [string]::IsNullOrWhiteSpace($portalIndexUrl)) {
                $candidateText = "${portalIndexUrl}?${staticQuery}"
                $ctx = @{
                    QueryString       = $staticQuery
                    PasswordEncrypt   = "false"
                    PublicKeyExponent = $null
                    PublicKeyModulus  = $null
                }
                Fill-PortalCryptoFromPageInfo -Context $ctx -QueryString $staticQuery -Config $Config
                return $ctx
            }
        }
    }

    return $null
}

function Test-Online {
    param([pscustomobject]$Config)

    $expectedStatuses = @()
    if ($Config.PSObject.Properties.Name -contains "ProbeExpectedStatuses" -and $Config.ProbeExpectedStatuses) {
        $expectedStatuses = @($Config.ProbeExpectedStatuses | ForEach-Object { [int]$_ })
    }
    elseif ($Config.PSObject.Properties.Name -contains "ProbeExpectedStatus") {
        $expectedStatuses = @([int]$Config.ProbeExpectedStatus)
    }

    foreach ($probeUrl in $Config.ProbeUrls) {
        try {
            $resp = Invoke-WebRequest -Uri $probeUrl -Method Get -TimeoutSec 8 -MaximumRedirection 0 -UseBasicParsing -ErrorAction Stop
            $statusCode = [int]$resp.StatusCode
            if ($expectedStatuses.Count -gt 0 -and $expectedStatuses -contains $statusCode) {
                return $true
            }
            if ($Config.PSObject.Properties.Name -contains "ProbeExpectedContentRegex" -and -not [string]::IsNullOrWhiteSpace($Config.ProbeExpectedContentRegex)) {
                $contentText = Convert-AnyContentToText -Content $resp.Content
                if ($contentText -match $Config.ProbeExpectedContentRegex) {
                    return $true
                }
            }
        }
        catch {
            if ($_.Exception.Response) {
                $statusCode = [int]$_.Exception.Response.StatusCode
                if ($expectedStatuses.Count -gt 0 -and $expectedStatuses -contains $statusCode) {
                    return $true
                }
            }
        }
    }

    return $false
}

function Build-RequestBody {
    param(
        [pscustomobject]$Config,
        [hashtable]$TokenValues
    )

    if ($Config.FormType -eq "Json") {
        return Expand-Template -Text $Config.JsonBodyTemplate -Values $TokenValues
    }

    $body = @{}
    foreach ($prop in $Config.FormFields.PSObject.Properties) {
        $body[$prop.Name] = Expand-Template -Text ([string]$prop.Value) -Values $TokenValues
    }
    return $body
}

function Invoke-Login {
    param(
        [pscustomobject]$Config,
        [System.Management.Automation.PSCredential]$Credential
    )

    $plainPassword = Convert-SecureStringToPlainText -SecurePassword $Credential.Password
    $tokenValues = @{
        username  = $Credential.UserName
        password  = $plainPassword
        timestamp = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds().ToString()
        passwordEncrypt = "false"
    }

    if ($Config.PSObject.Properties.Name -contains "ExtraValues" -and $Config.ExtraValues) {
        foreach ($extra in $Config.ExtraValues.PSObject.Properties) {
            $tokenValues[$extra.Name] = [string]$extra.Value
        }
    }

    $portalContext = $null
    $needPortalContext = $false
    if (($Config.PSObject.Properties.Name -contains "AutoFetchQueryString" -and [bool]$Config.AutoFetchQueryString) -or
        ($Config.PSObject.Properties.Name -contains "AutoEncryptPassword" -and [bool]$Config.AutoEncryptPassword)) {
        $needPortalContext = $true
    }

    if ($needPortalContext) {
        $portalContext = Get-PortalContext -Config $Config
        if ($portalContext -and $portalContext.QueryString) {
            $tokenValues["queryString"] = [string]$portalContext.QueryString
            Write-Log -Message "Refreshed queryString from captive portal." | Out-Null
        }
        elseif ($Config.FormFields.PSObject.Properties.Name -contains "queryString") {
            Write-Log -Level "WARN" -Message "Could not refresh queryString, fallback to static value in config." | Out-Null
        }
    }

    $portalRequiresEncrypt = $false
    if ($portalContext -and $portalContext.PasswordEncrypt) {
        $portalRequiresEncrypt = ([string]$portalContext.PasswordEncrypt).ToLowerInvariant() -eq "true"
    }
    $configEnableEncrypt = $Config.PSObject.Properties.Name -contains "AutoEncryptPassword" -and [bool]$Config.AutoEncryptPassword
    if ($configEnableEncrypt -and ($portalRequiresEncrypt -or $Config.PSObject.Properties.Name -contains "ForcePasswordEncrypt")) {
        $forceEncrypt = $false
        if ($Config.PSObject.Properties.Name -contains "ForcePasswordEncrypt") {
            $forceEncrypt = [bool]$Config.ForcePasswordEncrypt
        }

        if ($portalRequiresEncrypt -or $forceEncrypt) {
            if ($portalContext -and $portalContext.PublicKeyExponent -and $portalContext.PublicKeyModulus) {
                $mac = Get-QueryStringValue -QueryString ([string]$tokenValues["queryString"]) -Name "mac"
                if ([string]::IsNullOrWhiteSpace($mac)) {
                    $mac = "111111111"
                }
                $passwordToEncrypt = "$plainPassword>$mac"
                $tokenValues["password"] = Encrypt-PortalPassword -PlainPassword $passwordToEncrypt -PublicExponentHex ([string]$portalContext.PublicKeyExponent) -PublicModulusHex ([string]$portalContext.PublicKeyModulus)
                $tokenValues["passwordEncrypt"] = "true"
                Write-Log -Message "Password encrypted with portal RSA public key." | Out-Null
            }
            else {
                Write-Log -Level "WARN" -Message "Password encryption required but public key was not found." | Out-Null
            }
        }
    }

    $headers = @{}
    if ($Config.PSObject.Properties.Name -contains "Headers" -and $Config.Headers) {
        foreach ($h in $Config.Headers.PSObject.Properties) {
            $headers[$h.Name] = [string]$h.Value
        }
    }

    $requestBody = Build-RequestBody -Config $Config -TokenValues $tokenValues
    $contentType = if ($Config.FormType -eq "Json") { "application/json" } else { "application/x-www-form-urlencoded" }

    $invokeParams = @{
        Uri             = $Config.LoginUrl
        Method          = $Config.Method
        Body            = $requestBody
        Headers         = $headers
        TimeoutSec      = 12
        UseBasicParsing = $true
        ErrorAction     = "Stop"
        ContentType     = $contentType
    }

    return Invoke-WebRequest @invokeParams
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Config file not found: $ConfigPath"
}

$config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
$script:LogPath = Expand-EnvPath -PathValue $config.LogPath
$credentialPath = Expand-EnvPath -PathValue $config.CredentialPath

if (-not (Test-Path -LiteralPath $credentialPath)) {
    throw "Credential file not found: $credentialPath"
}

$credential = Import-Clixml -Path $credentialPath

$maxRetries = [int]$config.MaxRetries
$retryInterval = [int]$config.RetryIntervalSeconds

Write-Log -Message "Auto login started. MaxRetries=$maxRetries IntervalSec=$retryInterval"

if (-not $ForceLogin) {
    if (Test-Online -Config $config) {
        Write-Log -Message "Network already available. No login needed."
        exit 0
    }
}
else {
    Write-Log -Level "WARN" -Message "ForceLogin enabled, skip initial online check."
}

for ($attempt = 1; $attempt -le $maxRetries; $attempt++) {
    Write-Log -Message "Attempt ${attempt}/${maxRetries}: login request..."

    try {
        $resp = Invoke-Login -Config $config -Credential $credential
        $respText = Get-ResponseContentText -Response $resp
        $statusCode = [int]$resp.StatusCode
        $statusOk = $false
        if ($config.PSObject.Properties.Name -contains "SuccessStatusCodes" -and $config.SuccessStatusCodes) {
            $statusOk = @($config.SuccessStatusCodes | ForEach-Object { [int]$_ }) -contains $statusCode
        }
        $bodyOk = $false

        if (-not [string]::IsNullOrWhiteSpace($config.SuccessRegex)) {
            $bodyOk = ($respText -match $config.SuccessRegex)
        }

        if ($statusOk -or $bodyOk) {
            Start-Sleep -Seconds 3
            if (Test-Online -Config $config) {
                Write-Log -Message "Login succeeded. Network is available."
                exit 0
            }
            Write-Log -Level "WARN" -Message "Gateway responded as success, but online check still failed."
        }
        else {
            $bodySnippet = $respText.Replace("`r", " ").Replace("`n", " ")
            if ($bodySnippet.Length -gt 180) {
                $bodySnippet = $bodySnippet.Substring(0, 180)
            }
            Write-Log -Level "WARN" -Message "Login response indicates failure. Status=$statusCode Body=$bodySnippet"
        }
    }
    catch {
        Write-Log -Level "WARN" -Message ("Login request failed: " + $_.Exception.Message)
    }

    if ($attempt -lt $maxRetries) {
        Start-Sleep -Seconds $retryInterval
    }
}

Write-Log -Level "ERROR" -Message "All retries exhausted. Auto login failed."
exit 1
