#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateLength(1, 127)]
    [string]$ProductName,

    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Release',

    [ValidateSet('x64')]
    [string]$Platform = 'x64',

    [string]$PackageDirectory,

    [switch]$Restart
)

$ErrorActionPreference = 'Stop'

if ($ProductName.Contains([char]0)) {
    throw 'ProductName cannot contain a null character.'
}

$projectRoot = Split-Path -Parent $PSScriptRoot
if (-not $PackageDirectory) {
    $PackageDirectory = Join-Path $projectRoot "out\$Platform\$Configuration\package"
}
$PackageDirectory = (Resolve-Path -LiteralPath $PackageDirectory).Path

$infPath = Join-Path $PackageDirectory 'EarlyProductName.inf'
$driverPath = Join-Path $PackageDirectory 'EarlyProductName.sys'
$catalogPath = Join-Path $PackageDirectory 'EarlyProductName.cat'

foreach ($requiredPath in @($infPath, $driverPath, $catalogPath)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "Required signed package file not found: $requiredPath"
    }
}

if (-not ('EarlyProductName.NativeMethods' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace EarlyProductName
{
    public static class NativeMethods
    {
        [DllImport("newdev.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool DiInstallDriver(
            IntPtr hwndParent,
            string fullInfPath,
            uint flags,
            [MarshalAs(UnmanagedType.Bool)] out bool needReboot);
    }
}
'@
}

$needReboot = $false
$installed = [EarlyProductName.NativeMethods]::DiInstallDriver(
    [IntPtr]::Zero,
    $infPath,
    0,
    [ref]$needReboot
)

if (-not $installed) {
    $errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
    throw ([ComponentModel.Win32Exception]::new($errorCode, 'DiInstallDriver failed'))
}

$parametersPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\EarlyProductName\Parameters'
New-Item -Path $parametersPath -Force | Out-Null
New-ItemProperty -Path $parametersPath -Name 'ProductName' -PropertyType String -Value $ProductName -Force | Out-Null

$diagnosticNames = @(
    'DiagnosticSchema',
    'RegistryPathCaptureStatus',
    'ConfigurationReadStatus',
    'ReinitializeCount',
    # Version 1.2 unprefixed diagnostics, cleared during an upgrade.
    'InitialWriteStatus',
    'InitialReadbackStatus',
    'InitialReadbackMatches',
    'ReinitializeWriteStatus',
    'ReinitializeReadbackStatus',
    'ReinitializeReadbackMatches',
    'MonitorThreadCreateStatus',
    'MonitorEventCreateStatus',
    'MonitorOpenStatus',
    'MonitorActive',
    'MonitorNotifyStatus',
    'MonitorQueryStatus',
    'MonitorQueryMatches',
    'MonitorWriteStatus',
    'MonitorReadbackStatus',
    'MonitorReadbackMatches',
    'MonitorWaitStatus',
    'MonitorNotificationCompletionStatus',
    'MonitorCorrectionCount',
    'MonitorWakeCount'
)

$targetDiagnosticSuffixes = @(
    'InitialWriteStatus',
    'InitialReadbackStatus',
    'InitialReadbackMatches',
    'ReinitializeWriteStatus',
    'ReinitializeReadbackStatus',
    'ReinitializeReadbackMatches',
    'MonitorThreadCreateStatus',
    'MonitorEventCreateStatus',
    'MonitorOpenStatus',
    'MonitorActive',
    'MonitorNotifyStatus',
    'MonitorQueryStatus',
    'MonitorQueryMatches',
    'MonitorWriteStatus',
    'MonitorReadbackStatus',
    'MonitorReadbackMatches',
    'MonitorWaitStatus',
    'MonitorNotificationCompletionStatus',
    'MonitorCorrectionCount',
    'MonitorWakeCount'
)

foreach ($prefix in @('Bios', 'SystemInfo', 'HardwareConfig')) {
    foreach ($suffix in $targetDiagnosticSuffixes) {
        $diagnosticNames += $prefix + $suffix
    }
}

$diagnosticNames | ForEach-Object {
    Remove-ItemProperty -Path $parametersPath -Name $_ -ErrorAction SilentlyContinue
}

Write-Host 'The driver package is installed and its ProductName is configured.' -ForegroundColor Green
Write-Host "Configured value: $ProductName"
Write-Host "Windows reported restart required: $needReboot"
Write-Host 'Restart Windows (do not use Shut down with Fast Startup) to load the v1.3 boot-start driver.'

if ($Restart) {
    Restart-Computer -Force
}
