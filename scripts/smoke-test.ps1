<#
.SYNOPSIS
    Runs Vulkanite's automated hidden-window Minecraft Vulkan smoke client via Gradle (auto-detects MC 26.3 vs 26.4.1).
.EXAMPLE
    # Default built-in Vulkanite ray hit/miss probe:
    .\scripts\smoke-test.ps1

    # Built-in post-gbuffers engine probe (set=4 G-buffers, storage images, 512B CameraInfo, held light, vanilla Light BVH):
    .\scripts\smoke-test.ps1 -PostGbuffers

    # Option C patched Complementary/Euphoria HWRT smoke test (dark chamber occlusion + held torch + 1-bounce GI):
    .\scripts\smoke-test.ps1 -Shaderpack ".\workspace\patched-reimagined-hwrt" -OptionC

    # Smoke test with Light BVH + Dirt-RT reference pack:
    .\scripts\smoke-test.ps1 -Shaderpack "$env:MC_HWRT_ROOT\repos\reference\Dirt-RT" -LightBvh

    # Smoke test with custom shaderpack + Vulkan validation layers (if Vulkan SDK is installed):
    .\scripts\smoke-test.ps1 -Shaderpack "C:\path\to\pack" -Validation
#>
param(
    [string]$Shaderpack = "",
    [switch]$LightBvh,
    [switch]$EntityPbr,
    [switch]$PostGbuffers,
    [switch]$OptionC,
    [string]$Dh = "",         # "", "on", "stress", "off"
    [int]$Width = 0,
    [int]$Height = 0,
    [switch]$Validation,
    [switch]$RebuildIris
)

. "$PSScriptRoot\env.ps1"

$irisRepo = "$env:MC_HWRT_ROOT\repos\iris"
$vltRepo  = "$env:MC_HWRT_ROOT\repos\vulkanite-modified"

if ($OptionC -and -not $Shaderpack) {
    Write-Error "-OptionC requires -Shaderpack <path-to-patched-option-c-pack>"
    exit 2
}

if ($RebuildIris) {
    Write-Host "=== Rebuilding Iris (:fabric:jar) ===" -ForegroundColor Cyan
    Push-Location $irisRepo
    & .\gradlew.bat :fabric:jar --configure-on-demand --no-daemon
    $code = $LASTEXITCODE
    Pop-Location
    if ($code -ne 0) { exit $code }
}

# Auto-detect Minecraft version from repos/vulkanite-modified/gradle.properties
$mcVersion = "26.3"
$gradlePropsPath = Join-Path $vltRepo "gradle.properties"
if (Test-Path $gradlePropsPath) {
    $mcMatch = Select-String -Path $gradlePropsPath -Pattern '^\s*minecraft_version\s*=\s*(.+?)\s*$' | Select-Object -First 1
    if ($mcMatch) { $mcVersion = $mcMatch.Matches[0].Groups[1].Value.Trim() }
}
$isMc264 = $mcVersion -like '26.4*'

if ($isMc264) {
    $irisJar = Get-ChildItem "$irisRepo\build\libs\iris-fabric-*+mc26.4*.jar" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '*-sources*' } | Select-Object -First 1
    if (-not $irisJar) {
        $irisJar = Get-ChildItem "$env:MC_HWRT_ROOT\binaries\mods\26.4.1\iris-fabric-*.jar" -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike '*-sources*' } | Select-Object -First 1
    }
    $assetIndex = "36"
} else {
    $irisJar = Get-ChildItem "$irisRepo\build\libs\iris-fabric-*+mc26.3*.jar" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '*-sources*' } | Select-Object -First 1
    if (-not $irisJar) {
        $irisJar = Get-ChildItem "$irisRepo\build\libs\iris-fabric-*.jar" -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike '*-sources*' -and $_.Name -notlike '*+mc26.4*' } | Select-Object -First 1
    }
    if (-not $irisJar) {
        $irisJar = Get-ChildItem "$env:MC_HWRT_ROOT\binaries\mods\26.3\iris-fabric-1.12.1-snapshot*.jar" -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    $assetIndex = "34"
}
Write-Host "Detected MC $mcVersion (Iris: $(if ($irisJar) { $irisJar.Name } else { 'default' }), assetIndex: $assetIndex)" -ForegroundColor DarkCyan

$gradleArgs = @("runSmokeClient", "-PsmokeTest", "--no-daemon")
if ($irisJar) { $gradleArgs += "-PirisJar=$($irisJar.FullName)" }
if ($Shaderpack) { $gradleArgs += "-Pshaderpack=$Shaderpack" }
if ($LightBvh) { $gradleArgs += "-PlightBvhSmoke" }
if ($EntityPbr) { $gradleArgs += "-PentityPbrSmoke" }
if ($PostGbuffers) { $gradleArgs += "-PpostGbuffersSmoke" }
if ($OptionC) { $gradleArgs += "-PoptionCSmoke" }
if ($Dh -eq "on") { $gradleArgs += "-PdhSmoke" }
elseif ($Dh -eq "stress" -or $Dh -eq "off") { $gradleArgs += "-PdhSmoke=$Dh" }
if ($Width -gt 0) { $gradleArgs += "-PsmokeWidth=$Width" }
if ($Height -gt 0) { $gradleArgs += "-PsmokeHeight=$Height" }

# Determine exact smoke run directory for reporting smoke-result.txt
$smokeSubDir = if ($Dh -eq "stress") { "build\smoke-dh-stress" }
    elseif ($Dh -eq "on" -or $Dh -eq "off") { "build\smoke-dh-client" }
    elseif ($EntityPbr) { "build\smoke-entity-pbr-client" }
    elseif ($PostGbuffers) { "build\smoke-post-gbuffers-client" }
    elseif ($OptionC) { "build\smoke-optionc-client" }
    elseif ($LightBvh) { "build\smoke-light-bvh-client" }
    else { "build\smoke-client" }

# Reuse PrismLauncher's cached MC assets (index 34 for 26.3, 36 for 26.4+) when available
if (Test-Path "$env:PRISM_ASSETS_DIR\indexes\$assetIndex.json") {
    $gradleArgs += @("-PassetsDir=$env:PRISM_ASSETS_DIR", "-PassetIndex=$assetIndex", "-x", "downloadAssets")
}

if ($Validation) {
    $env:VK_INSTANCE_LAYERS = "VK_LAYER_KHRONOS_validation"
    Write-Host "Enabled VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation" -ForegroundColor Yellow
}

Write-Host "Running: .\gradlew.bat $($gradleArgs -join ' ')" -ForegroundColor Cyan
Push-Location $vltRepo
& .\gradlew.bat @gradleArgs
$exitCode = $LASTEXITCODE
Pop-Location

# Print smoke-result.txt from the active run directory if written
$resPath = Join-Path $vltRepo "$smokeSubDir\smoke-result.txt"
if (Test-Path $resPath) {
    $content = (Get-Content $resPath -Raw).Trim()
    $color = if ($content.StartsWith("PASS:")) { "Green" } else { "Red" }
    Write-Host "`n=== $resPath ===" -ForegroundColor $color
    Write-Host $content -ForegroundColor $color
}

exit $exitCode
