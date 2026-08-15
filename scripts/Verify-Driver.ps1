#Requires -Version 5.1

[CmdletBinding()]
param(
    [ValidateLength(1, 127)]
    [string]$ExpectedProductName
)

$ErrorActionPreference = 'Stop'

function Resolve-DriverImagePath {
    param([string]$ImagePath)

    if ([string]::IsNullOrWhiteSpace($ImagePath)) {
        return $null
    }

    $path = [Environment]::ExpandEnvironmentVariables($ImagePath.Trim('"'))
    if ($path.StartsWith('\SystemRoot\', [StringComparison]::OrdinalIgnoreCase)) {
        return Join-Path $env:SystemRoot $path.Substring('\SystemRoot\'.Length)
    }
    if ($path.StartsWith('System32\', [StringComparison]::OrdinalIgnoreCase)) {
        return Join-Path $env:SystemRoot $path
    }
    return $path
}

function Get-OptionalPropertyValue {
    param(
        [object]$InputObject,
        [string]$Name
    )

    if ($null -eq $InputObject) {
        return $null
    }

    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }

    return $null
}

function Format-NtStatus {
    param([object]$Value)

    if ($null -eq $Value) {
        return $null
    }

    $unsignedValue = [Convert]::ToInt64($Value)

    # REG_DWORD values may be surfaced as signed Int32 or unsigned UInt32.
    # Normalize both without narrowing 0xC0000034 to Int32 first.
    if ($unsignedValue -lt 0) {
        $unsignedValue += 4294967296L
    }

    if ($unsignedValue -lt 0 -or $unsignedValue -gt 4294967295L) {
        throw "NTSTATUS value is outside the 32-bit range: $Value"
    }

    return ('0x{0:X8}' -f $unsignedValue)
}

function ConvertTo-OptionalBoolean {
    param([object]$Value)

    if ($null -eq $Value) {
        return $null
    }

    return [bool]([Convert]::ToInt64($Value))
}

function Read-SystemProductName {
    param([string]$RegistryPath)

    if (-not (Test-Path -LiteralPath $RegistryPath)) {
        return $null
    }

    $properties = Get-ItemProperty `
        -LiteralPath $RegistryPath `
        -Name 'SystemProductName' `
        -ErrorAction SilentlyContinue

    return Get-OptionalPropertyValue `
        -InputObject $properties `
        -Name 'SystemProductName'
}

$targets = @(
    [pscustomobject]@{
        Prefix = 'Bios'
        RegistryPath = 'HKLM:\HARDWARE\DESCRIPTION\System\BIOS'
    },
    [pscustomobject]@{
        Prefix = 'SystemInfo'
        RegistryPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\SystemInformation'
    },
    [pscustomobject]@{
        Prefix = 'HardwareConfig'
        RegistryPath = 'HKLM:\SYSTEM\HardwareConfig\Current'
    }
)

$service = Get-CimInstance `
    -ClassName Win32_SystemDriver `
    -Filter "Name='EarlyProductName'" `
    -ErrorAction SilentlyContinue

$serviceRegistryPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\EarlyProductName'
$configuredName = $null
$imagePath = $null
$driverFileVersion = $null
$signatureStatus = $null
$parameterProperties = $null
$diagnosticSchema = $null
$observedNames = [ordered]@{}
$targetDiagnostics = @{}
$targetMonitorReady = @{}
$valid = $true

if (Test-Path -LiteralPath "$serviceRegistryPath\Parameters") {
    $parameterProperties = Get-ItemProperty `
        -LiteralPath "$serviceRegistryPath\Parameters" `
        -ErrorAction SilentlyContinue
    $configuredName = Get-OptionalPropertyValue `
        -InputObject $parameterProperties `
        -Name 'ProductName'
}

if (Test-Path -LiteralPath $serviceRegistryPath) {
    $serviceProperties = Get-ItemProperty `
        -LiteralPath $serviceRegistryPath `
        -Name 'ImagePath' `
        -ErrorAction SilentlyContinue
    $nativeImagePath = Get-OptionalPropertyValue `
        -InputObject $serviceProperties `
        -Name 'ImagePath'
    $imagePath = Resolve-DriverImagePath -ImagePath $nativeImagePath

    if ($imagePath -and (Test-Path -LiteralPath $imagePath)) {
        $driverFileVersion = (Get-Item -LiteralPath $imagePath).VersionInfo.FileVersion
        $signatureStatus = (Get-AuthenticodeSignature -LiteralPath $imagePath).Status
    }
}

if (-not $service -or $service.State -ne 'Running' -or $service.StartMode -ne 'Boot') {
    $valid = $false
}

$nameToVerify = if ($ExpectedProductName) {
    $ExpectedProductName
} else {
    $configuredName
}

# Notifications are asynchronous. Retry briefly so verification does not
# sample any target between another writer changing it and its monitor fixing it.
for ($attempt = 0; $attempt -lt 20; $attempt++) {
    $allNamesMatch = [bool]$nameToVerify

    foreach ($target in $targets) {
        $observedName = Read-SystemProductName `
            -RegistryPath $target.RegistryPath
        $observedNames[$target.Prefix] = $observedName

        if (-not $nameToVerify -or $observedName -cne $nameToVerify) {
            $allNamesMatch = $false
        }
    }

    if ($allNamesMatch -or -not $nameToVerify) {
        break
    }

    if ($attempt -lt 19) {
        Start-Sleep -Milliseconds 50
    }
}

if ($parameterProperties) {
    $diagnosticSchema = Get-OptionalPropertyValue `
        -InputObject $parameterProperties `
        -Name 'DiagnosticSchema'
}

foreach ($target in $targets) {
    $prefix = $target.Prefix
    $diagnostic = [ordered]@{}

    foreach ($suffix in @(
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
    )) {
        $diagnostic[$suffix] = Get-OptionalPropertyValue `
            -InputObject $parameterProperties `
            -Name ($prefix + $suffix)
    }

    $targetDiagnostics[$prefix] = $diagnostic
    $targetMonitorReady[$prefix] = (
        $null -ne $diagnostic.MonitorThreadCreateStatus -and
            [Convert]::ToInt64($diagnostic.MonitorThreadCreateStatus) -eq 0L -and
        $null -ne $diagnostic.MonitorEventCreateStatus -and
            [Convert]::ToInt64($diagnostic.MonitorEventCreateStatus) -eq 0L -and
        $null -ne $diagnostic.MonitorOpenStatus -and
            [Convert]::ToInt64($diagnostic.MonitorOpenStatus) -eq 0L -and
        $null -ne $diagnostic.MonitorActive -and
            [Convert]::ToInt64($diagnostic.MonitorActive) -ne 0L
    )
}

$schemaReady = (
    $null -ne $diagnosticSchema -and
    [Convert]::ToInt64($diagnosticSchema) -ge 65539L
)

$monitorReady = $schemaReady
foreach ($target in $targets) {
    if (-not $targetMonitorReady[$target.Prefix]) {
        $monitorReady = $false
    }
}

if (-not $nameToVerify -or $configuredName -cne $nameToVerify) {
    $valid = $false
}

foreach ($target in $targets) {
    if ($observedNames[$target.Prefix] -cne $nameToVerify) {
        $valid = $false
    }
}

if (-not $monitorReady) {
    $valid = $false
}

$result = [ordered]@{
    ServiceFound = [bool]$service
    ServiceState = if ($service) { $service.State } else { $null }
    ServiceStartMode = if ($service) { $service.StartMode } else { $null }
    ConfiguredProductName = $configuredName
    ObservedBiosProductName = $observedNames.Bios
    ObservedSystemInfoProductName = $observedNames.SystemInfo
    ObservedHardwareConfigProductName = $observedNames.HardwareConfig
    ExpectedProductName = $nameToVerify
    DriverImagePath = $imagePath
    DriverFileVersion = $driverFileVersion
    AuthenticodeStatus = $signatureStatus
    DiagnosticSchema = $diagnosticSchema
    RegistryPathCaptureStatus = Format-NtStatus (
        Get-OptionalPropertyValue `
            -InputObject $parameterProperties `
            -Name 'RegistryPathCaptureStatus'
    )
    ConfigurationReadStatus = Format-NtStatus (
        Get-OptionalPropertyValue `
            -InputObject $parameterProperties `
            -Name 'ConfigurationReadStatus'
    )
    ReinitializeCount = Get-OptionalPropertyValue `
        -InputObject $parameterProperties `
        -Name 'ReinitializeCount'
}

foreach ($target in $targets) {
    $prefix = $target.Prefix
    $diagnostic = $targetDiagnostics[$prefix]

    $result["${prefix}InitialWriteStatus"] = Format-NtStatus $diagnostic.InitialWriteStatus
    $result["${prefix}InitialReadbackStatus"] = Format-NtStatus $diagnostic.InitialReadbackStatus
    $result["${prefix}InitialReadbackMatches"] = ConvertTo-OptionalBoolean $diagnostic.InitialReadbackMatches
    $result["${prefix}ReinitializeWriteStatus"] = Format-NtStatus $diagnostic.ReinitializeWriteStatus
    $result["${prefix}ReinitializeReadbackStatus"] = Format-NtStatus $diagnostic.ReinitializeReadbackStatus
    $result["${prefix}ReinitializeReadbackMatches"] = ConvertTo-OptionalBoolean $diagnostic.ReinitializeReadbackMatches
    $result["${prefix}MonitorThreadCreateStatus"] = Format-NtStatus $diagnostic.MonitorThreadCreateStatus
    $result["${prefix}MonitorEventCreateStatus"] = Format-NtStatus $diagnostic.MonitorEventCreateStatus
    $result["${prefix}MonitorOpenStatus"] = Format-NtStatus $diagnostic.MonitorOpenStatus
    $result["${prefix}MonitorActive"] = ConvertTo-OptionalBoolean $diagnostic.MonitorActive
    $result["${prefix}MonitorNotifyStatus"] = Format-NtStatus $diagnostic.MonitorNotifyStatus
    $result["${prefix}MonitorQueryStatus"] = Format-NtStatus $diagnostic.MonitorQueryStatus
    $result["${prefix}MonitorQueryMatches"] = ConvertTo-OptionalBoolean $diagnostic.MonitorQueryMatches
    $result["${prefix}MonitorWriteStatus"] = Format-NtStatus $diagnostic.MonitorWriteStatus
    $result["${prefix}MonitorReadbackStatus"] = Format-NtStatus $diagnostic.MonitorReadbackStatus
    $result["${prefix}MonitorReadbackMatches"] = ConvertTo-OptionalBoolean $diagnostic.MonitorReadbackMatches
    $result["${prefix}MonitorWaitStatus"] = Format-NtStatus $diagnostic.MonitorWaitStatus
    $result["${prefix}MonitorNotificationCompletionStatus"] = Format-NtStatus $diagnostic.MonitorNotificationCompletionStatus
    $result["${prefix}MonitorCorrectionCount"] = $diagnostic.MonitorCorrectionCount
    $result["${prefix}MonitorWakeCount"] = $diagnostic.MonitorWakeCount
    $result["${prefix}MonitorReady"] = [bool]($targetMonitorReady[$prefix])
}

$result['MonitorReady'] = [bool]$monitorReady
$result['VerificationPassed'] = [bool]$valid

[pscustomobject]$result | Format-List

if (-not $valid) {
    Write-Error 'Verification failed. Check all three observed values, monitor diagnostics, service state, and Code Integrity logs.' -ErrorAction Continue
    exit 1
}

Write-Host 'Verification passed for all three SystemProductName registry projections.' -ForegroundColor Green
