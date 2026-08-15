#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [string]$Subject = 'CN=EarlyProductName Test Driver',

    [ValidateRange(1, 5)]
    [int]$ValidityYears = 2,

    [switch]$ForceNew
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$certificateDirectory = Join-Path $projectRoot 'out\certificates'
$cerPath = Join-Path $certificateDirectory 'EarlyProductName-Test.cer'
$thumbprintPath = Join-Path $certificateDirectory 'TestCertificateThumbprint.txt'

New-Item -ItemType Directory -Path $certificateDirectory -Force | Out-Null

$certificate = $null
if (-not $ForceNew) {
    $minimumExpiry = (Get-Date).AddDays(30)
    $certificate = Get-ChildItem 'Cert:\LocalMachine\My' |
        Where-Object {
            $_.Subject -eq $Subject -and
            $_.HasPrivateKey -and
            $_.NotAfter -gt $minimumExpiry
        } |
        Sort-Object NotAfter -Descending |
        Select-Object -First 1
}

if (-not $certificate) {
    $certificate = New-SelfSignedCertificate `
        -Subject $Subject `
        -FriendlyName 'EarlyProductName test-signing certificate' `
        -Type CodeSigningCert `
        -KeyAlgorithm RSA `
        -KeyLength 3072 `
        -HashAlgorithm SHA256 `
        -KeyExportPolicy NonExportable `
        -CertStoreLocation 'Cert:\LocalMachine\My' `
        -NotAfter (Get-Date).AddYears($ValidityYears)
}

Export-Certificate -Cert $certificate -FilePath $cerPath -Force | Out-Null
Import-Certificate -FilePath $cerPath -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
Import-Certificate -FilePath $cerPath -CertStoreLocation 'Cert:\LocalMachine\TrustedPublisher' | Out-Null
Set-Content -LiteralPath $thumbprintPath -Value $certificate.Thumbprint -Encoding Ascii

Write-Host 'Test certificate created or reused and trusted on this computer.' -ForegroundColor Green
Write-Host "Thumbprint: $($certificate.Thumbprint)"
Write-Host "Public certificate: $cerPath"
Write-Warning 'This certificate is for isolated test machines only. Its private key was not exported.'
