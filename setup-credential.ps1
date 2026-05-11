param(
    [string]$ConfigPath = "$PSScriptRoot\config.json",
    [string]$TemplatePath = "$PSScriptRoot\config.template.json"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Expand-EnvPath {
    param([string]$PathValue)
    if ([string]::IsNullOrWhiteSpace($PathValue)) {
        return $PathValue
    }
    return [Environment]::ExpandEnvironmentVariables($PathValue)
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    if (-not (Test-Path -LiteralPath $TemplatePath)) {
        throw "Template not found: $TemplatePath"
    }
    Copy-Item -Path $TemplatePath -Destination $ConfigPath -Force
    Write-Output "Created config.json from template. Please edit LoginUrl/FormFields first if needed."
}

$config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
$credentialPath = Expand-EnvPath -PathValue $config.CredentialPath

$credentialDir = Split-Path -Path $credentialPath -Parent
if (-not (Test-Path -LiteralPath $credentialDir)) {
    New-Item -ItemType Directory -Path $credentialDir -Force | Out-Null
}

$cred = Get-Credential -Message "Input your campus network account"
$cred | Export-Clixml -Path $credentialPath

Write-Output "Credential saved: $credentialPath"
