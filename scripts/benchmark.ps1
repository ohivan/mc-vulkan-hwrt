<#
.SYNOPSIS
    Runs a deterministic 4-scene automated GPU/shader flythrough benchmark on MC 26.4.1 Vulkan.
    Records every rendered frame (Avg FPS, Median FPS, 1% Low, 0.1% Low) across:
      1. Daylight Outdoor Overworld (RD=12)
      2. Lit Copper/Torch Chamber & Stained Glass + Mobs
      3. Deep Lava Cavern & Water Pool
      4. Night Forest + Handheld Torch
.EXAMPLE
    # Run the full 4-config comparison suite at 2560x1440:
    .\scripts\benchmark.ps1

    # Run at 1920x1080:
    .\scripts\benchmark.ps1 -Width 1920 -Height 1080

    # Run a single pack visibly on screen:
    .\scripts\benchmark.ps1 -SinglePack .\workspace\patched-ep-hwrt -Label "My Test" -ShowWindow
#>
param(
    [int]$Width = 2560,
    [int]$Height = 1440,
    [int]$RenderDistance = 12,
    [string]$SinglePack = "",
    [string]$ShaderOptions = "",
    [string]$Label = "Custom",
    [switch]$ShowWindow,
    [string]$OutJson = ""
)

. "$PSScriptRoot\env.ps1" | Out-Null

$vltRepo = "$env:MC_HWRT_ROOT\repos\vulkanite-modified"
$irisJar = Get-ChildItem "$env:MC_HWRT_ROOT\binaries\mods\26.4.1\iris-fabric-*.jar" | Select-Object -First 1
if (-not $irisJar) {
    Write-Error "Missing iris jar in binaries\mods\26.4.1\"
    exit 1
}

function Run-OneBench([string]$benchLabel, [string]$packPath, [string]$opts) {
    Write-Host "`n============================================================" -ForegroundColor Cyan
    Write-Host "Benchmark: $benchLabel ($($Width)x$($Height), RD=$RenderDistance)" -ForegroundColor Cyan
    Write-Host "Pack: $packPath | Options: $opts" -ForegroundColor DarkGray
    Write-Host "============================================================" -ForegroundColor Cyan

    $argsList = @(
        "runSmokeClient", "-PsmokeTest", "-Pbenchmark", "--no-daemon",
        "-PirisJar=$($irisJar.FullName)",
        "-Pshaderpack=$packPath",
        "-PbenchmarkLabel=$benchLabel",
        "-PsmokeWidth=$Width",
        "-PsmokeHeight=$Height",
        "-PrenderDistance=$RenderDistance"
    )
    if ($opts) { $argsList += "-PshaderOptions=$opts" }
    if ($ShowWindow) { $argsList += "-PshowWindow" }
    if (Test-Path "$env:PRISM_ASSETS_DIR\indexes\36.json") {
        $argsList += @("-PassetsDir=$env:PRISM_ASSETS_DIR", "-PassetIndex=36", "-x", "downloadAssets")
    }

    Push-Location $vltRepo
    & .\gradlew.bat @argsList | Out-Host
    $code = $LASTEXITCODE
    Pop-Location
    if ($code -ne 0) {
        throw "Benchmark '$benchLabel' failed with exit code $code"
    }
    $resPath = "$vltRepo\build\benchmark-client\benchmark-result.json"
    if (-not (Test-Path $resPath)) {
        throw "Missing $resPath"
    }
    return (Get-Content $resPath -Raw | ConvertFrom-Json)
}

$results = @()
if ($SinglePack) {
    $results += Run-OneBench $Label (Resolve-Path $SinglePack).Path $ShaderOptions
} else {
    $epBaseRoot = "$env:MC_HWRT_ROOT\workspace\ep-base"
    if (-not (Test-Path "$epBaseRoot\shaders")) {
        $nested = Get-ChildItem $epBaseRoot -Directory | Where-Object { Test-Path (Join-Path $_.FullName "shaders") } | Select-Object -First 1
        if ($nested) { $epBaseRoot = $nested.FullName }
    }
    $epHwrt = "$env:MC_HWRT_ROOT\workspace\patched-ep-hwrt"
    $configs = @(
        @{ label = "Complementary + EP (Baseline, No HWRT)";          pack = $epBaseRoot; opts = "" },
        @{ label = "Complementary + EP (ACT 6ch + SSCL)";              pack = $epBaseRoot; opts = "COLORED_LIGHTING=192;MCBL_MAIN_DEFINE=2" },
        @{ label = "HWRT Half-Res (Default)";                          pack = $epHwrt;     opts = "HWRT_HALF_RES=1;HWRT_REFLECTIONS=0" },
        @{ label = "HWRT Full-Res (Ultra)";                            pack = $epHwrt;     opts = "HWRT_HALF_RES=0;HWRT_REFLECTIONS=0" },
        @{ label = "HWRT Half-Res + Reflections";                      pack = $epHwrt;     opts = "HWRT_HALF_RES=1;HWRT_REFLECTIONS=1" }
    )
    foreach ($c in $configs) {
        $results += Run-OneBench $c.label $c.pack $c.opts
    }
}

Write-Host "`n==================== BENCHMARK SUMMARY ($($Width)x$($Height), RD=$RenderDistance) ====================" -ForegroundColor Green
Write-Host "| Config | Avg FPS | Median FPS | 1% Low | 0.1% Low | Avg ms |"
Write-Host "| :--- | ---: | ---: | ---: | ---: | ---: |"
foreach ($r in $results) {
    $o = $r.overall
    Write-Host ("| {0} | {1:F1} | {2:F1} | {3:F1} | {4:F1} | {5:F2} ms |" -f $r.label, $o.avgFps, $o.medianFps, $o.onePercentLowFps, $o.pointOnePercentLowFps, $o.avgMs)
}

if ($OutJson) {
    $results | ConvertTo-Json -Depth 6 | Set-Content -Path $OutJson -Encoding UTF8
    Write-Host "Saved JSON results to $OutJson" -ForegroundColor Green
}
