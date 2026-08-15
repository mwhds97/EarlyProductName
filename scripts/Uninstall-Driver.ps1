#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [ValidatePattern('^oem\d+\.inf$')]
    [string]$PublishedInf,

    [switch]$Restart
)

$ErrorActionPreference = 'Stop'
$serviceRegistryPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\EarlyProductName'

if (Test-Path -LiteralPath $serviceRegistryPath) {
    Set-ItemProperty -LiteralPath $serviceRegistryPath -Name Start -Type DWord -Value 4
    Write-Host 'The driver service has been disabled.'
}

$service = Get-CimInstance -ClassName Win32_SystemDriver -Filter "Name='EarlyProductName'" -ErrorAction SilentlyContinue
if ($service -and $service.State -eq 'Running') {
    Write-Warning 'The driver is still loaded and deliberately has no unload routine.'
    Write-Host 'Restart Windows, then run this uninstall script again to remove the package.'
    if ($Restart) {
        Restart-Computer -Force
    }
    return
}

# After the disabled-driver restart, HKLM\HARDWARE contains the firmware-derived
# value again. Restore that value to the two persistent SYSTEM projections so
# uninstalling v1.3 does not leave the configured custom name cached there.
$biosPath = 'HKLM:\HARDWARE\DESCRIPTION\System\BIOS'
$persistentProjectionPaths = @(
    'HKLM:\SYSTEM\CurrentControlSet\Control\SystemInformation',
    'HKLM:\SYSTEM\HardwareConfig\Current'
)
$firmwareProductName = $null

if (Test-Path -LiteralPath $biosPath) {
    $firmwareProductName = (Get-ItemProperty `
        -LiteralPath $biosPath `
        -Name 'SystemProductName' `
        -ErrorAction SilentlyContinue).SystemProductName
}

if ([string]::IsNullOrEmpty($firmwareProductName)) {
    Write-Warning 'The firmware-derived BIOS SystemProductName is unavailable; persistent projections were not changed.'
} else {
    foreach ($projectionPath in $persistentProjectionPaths) {
        if (Test-Path -LiteralPath $projectionPath) {
            New-ItemProperty `
                -LiteralPath $projectionPath `
                -Name 'SystemProductName' `
                -PropertyType String `
                -Value $firmwareProductName `
                -Force | Out-Null
        } else {
            Write-Warning "Registry projection key not found and was not created: $projectionPath"
        }
    }

    Write-Host "Restored persistent SystemProductName projections to: $firmwareProductName"
}

if (-not $PublishedInf) {
    $matchingPackages = @(Get-WindowsDriver -Online -All |
        Where-Object {
            $_.OriginalFileName -and
            (Split-Path -Leaf $_.OriginalFileName) -ieq 'EarlyProductName.inf'
        })

    if ($matchingPackages.Count -gt 1) {
        throw 'More than one matching Driver Store package was found. Rerun with -PublishedInf oemNN.inf.'
    }

    if ($matchingPackages) {
        $PublishedInf = $matchingPackages.Driver
    }
}

if ($PublishedInf) {
    Write-Host "Removing Driver Store package $PublishedInf..."
    & pnputil.exe /delete-driver $PublishedInf /uninstall
    if ($LASTEXITCODE -ne 0) {
        throw "PnPUtil failed with exit code $LASTEXITCODE."
    }
} else {
    Write-Warning 'No matching Driver Store package was found. The service entry will still be removed if present.'
}

if (Test-Path -LiteralPath $serviceRegistryPath) {
    & sc.exe delete EarlyProductName | Out-Host
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 1060) {
        throw "Service deletion failed with exit code $LASTEXITCODE."
    }
}

Write-Host 'Uninstall completed.' -ForegroundColor Green
if ($Restart) {
    Restart-Computer -Force
}
