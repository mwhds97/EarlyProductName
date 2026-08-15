#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [string]$CertificatePath
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot

if (-not $CertificatePath) {
    $CertificatePath = Join-Path $projectRoot 'out\certificates\EarlyProductName-Test.cer'
}

$CertificatePath = (Resolve-Path -LiteralPath $CertificatePath).Path
$certificate = New-Object `
    -TypeName System.Security.Cryptography.X509Certificates.X509Certificate2 `
    -ArgumentList $CertificatePath

Import-Certificate -FilePath $CertificatePath -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
Import-Certificate -FilePath $CertificatePath -CertStoreLocation 'Cert:\LocalMachine\TrustedPublisher' | Out-Null

Write-Host 'The public test certificate is now trusted on this computer.' -ForegroundColor Green
Write-Host "Thumbprint: $($certificate.Thumbprint)"
Write-Warning 'Trust only a certificate that came directly from your controlled build computer.'
