<#
.SYNOPSIS
    Compiles (if needed) and runs the standalone Java 25 HwrtPatcher tool to patch
    a user-supplied Complementary r5.10.1 (Reimagined/Unbound) or Complementary +
    Euphoria Patches 1.11.7 shaderpack with our original Option C HWRT shaders.
.EXAMPLE
    .\scripts\patch-pack.ps1 -InputPack .\binaries\shaderpacks\ComplementaryReimagined_r5.10.1.zip
    .\scripts\patch-pack.ps1 -InputPack .\binaries\shaderpacks\ComplementaryUnbound_r5.10.1.zip -OutputDir .\workspace\patched-unbound-hwrt
    .\scripts\patch-pack.ps1 -InputPack .\workspace\ep-base -OutputDir .\workspace\patched-ep-hwrt
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$InputPack,

    [string]$OutputDir,

    [string]$ShadersDir,

    [string]$RecipesDir,

    [switch]$StrictShaders,

    [switch]$Rebuild
)

$ErrorActionPreference = "Stop"

. "$PSScriptRoot\env.ps1" | Out-Null

$root = $env:MC_HWRT_ROOT
if (-not $OutputDir)  { $OutputDir  = Join-Path $root "workspace\patched-complementary-hwrt" }
if (-not $ShadersDir) { $ShadersDir = Join-Path $root "hwrt-pack\shaders" }
if (-not $RecipesDir) { $RecipesDir = Join-Path $root "hwrt-patcher\recipes" }

$srcFile   = Join-Path $root "hwrt-patcher\src\com\mcvulkanhwrt\patcher\HwrtPatcher.java"
$buildDir  = Join-Path $root "hwrt-patcher\build"
$classFile = Join-Path $buildDir "com\mcvulkanhwrt\patcher\HwrtPatcher.class"

if (-not (Test-Path $srcFile)) {
    Write-Error "HwrtPatcher.java not found at $srcFile"
    exit 1
}

$needsCompile = $Rebuild -or (-not (Test-Path $classFile)) -or ((Get-Item $srcFile).LastWriteTimeUtc -gt (Get-Item $classFile).LastWriteTimeUtc)
if ($needsCompile) {
    Write-Host "Compiling HwrtPatcher.java -> $buildDir ..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $buildDir -Force | Out-Null
    & javac --release 25 -Xlint:all -d $buildDir $srcFile
    if ($LASTEXITCODE -ne 0) {
        Write-Error "javac compilation failed with exit code $LASTEXITCODE"
        exit $LASTEXITCODE
    }
}

$javaArgs = @(
    "-cp", $buildDir,
    "com.mcvulkanhwrt.patcher.HwrtPatcher",
    "--input", $InputPack,
    "--shaders", $ShadersDir,
    "--recipes", $RecipesDir,
    "--output", $OutputDir
)
if ($StrictShaders) {
    $javaArgs += "--strict-shaders"
}

& java @javaArgs
exit $LASTEXITCODE
