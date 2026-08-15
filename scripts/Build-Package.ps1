#Requires -Version 5.1

[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Release',

    [ValidateSet('x64')]
    [string]$Platform = 'x64',

    [switch]$Clean
)

$ErrorActionPreference = 'Stop'

function Find-MSBuild {
    $fromPath = Get-Command 'MSBuild.exe' -ErrorAction SilentlyContinue
    if ($fromPath) {
        return $fromPath.Source
    }

    $vsWhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vsWhere) {
        $candidate = & $vsWhere -latest -products '*' -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' |
            Select-Object -First 1

        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }

    throw 'MSBuild.exe was not found. Install Visual Studio 2022 or Build Tools with Desktop development with C++, the Windows SDK, and the WDK.'
}

$projectRoot = Split-Path -Parent $PSScriptRoot
$solutionPath = Join-Path $projectRoot 'EarlyProductName.sln'
$driverPath = Join-Path $projectRoot "$Platform\$Configuration\EarlyProductName.sys"
$pdbPath = Join-Path $projectRoot "$Platform\$Configuration\EarlyProductName.pdb"
$infPath = Join-Path $projectRoot 'EarlyProductName\EarlyProductName.inf'
$packageDirectory = Join-Path $projectRoot "out\$Platform\$Configuration\package"
$symbolDirectory = Join-Path $projectRoot "out\$Platform\$Configuration\symbols"

$msBuild = Find-MSBuild
$target = if ($Clean) { 'Rebuild' } else { 'Build' }

Write-Host "Building $Configuration|$Platform with $msBuild"
& $msBuild $solutionPath /m "/t:$target" "/p:Configuration=$Configuration" "/p:Platform=$Platform" '/p:SignMode=Off'
if ($LASTEXITCODE -ne 0) {
    throw "MSBuild failed with exit code $LASTEXITCODE."
}

if (-not (Test-Path -LiteralPath $driverPath)) {
    throw "The build succeeded but the expected driver was not found: $driverPath"
}

if (Test-Path -LiteralPath $packageDirectory) {
    Remove-Item -LiteralPath $packageDirectory -Recurse -Force
}

New-Item -ItemType Directory -Path $packageDirectory -Force | Out-Null
Copy-Item -LiteralPath $driverPath -Destination $packageDirectory
Copy-Item -LiteralPath $infPath -Destination $packageDirectory

if (Test-Path -LiteralPath $pdbPath) {
    New-Item -ItemType Directory -Path $symbolDirectory -Force | Out-Null
    Copy-Item -LiteralPath $pdbPath -Destination $symbolDirectory -Force
}

Write-Host "Unsigned package staged at: $packageDirectory" -ForegroundColor Green
Write-Host 'Next: run New-TestCertificate.ps1 once, then Sign-TestPackage.ps1.'
