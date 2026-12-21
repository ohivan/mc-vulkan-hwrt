# Source this script before running builds, shader checks, or headless smoke tests:
#   . .\scripts\env.ps1

$script:ProjectRoot = Split-Path -Parent $PSScriptRoot
$env:MC_HWRT_ROOT = $script:ProjectRoot

# Prefer JDK 25 if not already set in JAVA_HOME
if (-not $env:JAVA_HOME -or -not (Test-Path "$env:JAVA_HOME\bin\java.exe")) {
    $jdk25 = @(
        (Get-ChildItem "C:\Program Files\Eclipse Adoptium\jdk-25*" -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1),
        (Get-ChildItem "C:\Program Files\BellSoft\LibericaJDK-25*" -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1)
    ) | Where-Object { $_ -and (Test-Path "$($_.FullName)\bin\java.exe") } | Select-Object -First 1
    if ($jdk25) {
        $env:JAVA_HOME = $jdk25.FullName
    }
}

$extraPaths = @(
    "$env:JAVA_HOME\bin",
    "$script:ProjectRoot\binaries\tools\glslang\bin",
    "$script:ProjectRoot\binaries\tools\headlessmc"
)

# Add portable RenderDoc x64 directory if extracted
$rdCmd = Get-ChildItem -Path "$script:ProjectRoot\binaries\tools\renderdoc" -Filter "renderdoccmd.exe" -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '\\x86\\' } | Select-Object -First 1
if ($rdCmd) {
    $extraPaths += $rdCmd.DirectoryName
}

# Add PrismLauncher if installed
if (Test-Path "$env:LOCALAPPDATA\Programs\PrismLauncher\prismlauncher.exe") {
    $extraPaths += "$env:LOCALAPPDATA\Programs\PrismLauncher"
}

$env:PATH = (($extraPaths | Where-Object { Test-Path $_ }) -join ";") + ";" + $env:PATH
$env:PRISM_ASSETS_DIR = "$env:APPDATA\PrismLauncher\assets"

Write-Host "MC HWRT env loaded:"
Write-Host "  MC_HWRT_ROOT     = $env:MC_HWRT_ROOT"
Write-Host "  JAVA_HOME        = $env:JAVA_HOME"
Write-Host "  PRISM_ASSETS_DIR = $env:PRISM_ASSETS_DIR"
