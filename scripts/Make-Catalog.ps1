#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Release',

    [ValidateSet('x64')]
    [string]$Platform = 'x64',

    [string]$PackageDirectory,

    [string]$TargetOS = '10_X64'
)

$ErrorActionPreference = 'Stop'

function Find-WindowsKitTool {
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $fromPath = Get-Command $Name -ErrorAction SilentlyContinue
    if ($fromPath) {
        return $fromPath.Source
    }

    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    if (-not (Test-Path -LiteralPath $kitsRoot)) {
        throw "$Name was not found because the Windows Kits bin directory does not exist. Install the latest Windows SDK and WDK."
    }

    $versionDirectories = Get-ChildItem -LiteralPath $kitsRoot -Directory |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
        Sort-Object { [version]$_.Name } -Descending

    foreach ($directory in $versionDirectories) {
        foreach ($architecture in @('x64', 'x86')) {
            $candidate = Join-Path $directory.FullName "$architecture\$Name"
            if (Test-Path -LiteralPath $candidate) {
                return $candidate
            }
        }
    }

    foreach ($architecture in @('x64', 'x86')) {
        $candidate = Join-Path $kitsRoot "$architecture\$Name"
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    throw "$Name was not found. Install the latest Windows SDK and WDK."
}

function Invoke-CheckedTool {
    param(
        [Parameter(Mandatory)]
        [string]$Tool,

        [Parameter(Mandatory)]
        [string[]]$Arguments
    )

    & $Tool @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$(Split-Path -Leaf $Tool) failed with exit code $LASTEXITCODE."
    }
}

$projectRoot = Split-Path -Parent $PSScriptRoot
if (-not $PackageDirectory) {
    $PackageDirectory = Join-Path $projectRoot "out\$Platform\$Configuration\package"
}
$PackageDirectory = (Resolve-Path -LiteralPath $PackageDirectory).Path

$driverPath = Join-Path $PackageDirectory 'EarlyProductName.sys'
$infPath = Join-Path $PackageDirectory 'EarlyProductName.inf'
$catalogPath = Join-Path $PackageDirectory 'EarlyProductName.cat'

foreach ($requiredPath in @($driverPath, $infPath)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "Required package file not found: $requiredPath"
    }
}

$inf2Cat = Find-WindowsKitTool -Name 'Inf2Cat.exe'

if (Test-Path -LiteralPath $catalogPath) {
    Remove-Item -LiteralPath $catalogPath -Force
}

Write-Host "Generating the catalog for $TargetOS..."
Invoke-CheckedTool -Tool $inf2Cat -Arguments @(
    "/driver:$PackageDirectory", "/os:$TargetOS", '/verbose'
)

if (-not (Test-Path -LiteralPath $catalogPath)) {
    throw "Inf2Cat completed but did not create $catalogPath"
}

Write-Host "Catalog file ready at: $catalogPath" -ForegroundColor Green
