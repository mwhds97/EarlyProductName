#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('On', 'Off')]
    [string]$State,

    [switch]$Restart
)

$ErrorActionPreference = 'Stop'
$setting = $State.ToLowerInvariant()

if ($State -eq 'On') {
    Write-Warning 'TESTSIGNING reduces boot trust. Use it only on an isolated test computer or VM.'
    Write-Warning 'Suspend BitLocker protection before changing Secure Boot or boot configuration, and keep the recovery key available.'
}

& bcdedit.exe /set testsigning $setting
if ($LASTEXITCODE -ne 0) {
    throw 'BCDEdit failed. If enabling TESTSIGNING, Secure Boot policy may be blocking the change.'
}

Write-Host "TESTSIGNING is configured $State. A restart is required." -ForegroundColor Green

if ($Restart) {
    Restart-Computer -Force
}
