<#
.SYNOPSIS
    Builds the version-agnostic Fabric patcher mod jar (mc-vulkan-hwrt-patcher-0.1.0.jar)
    using only JDK 25 (no Gradle or Minecraft jar required).
.EXAMPLE
    .\scripts\build-mod.ps1
#>
param(
    [string]$Version = "0.1.0",
    [string]$OutJar = ""
)

$ErrorActionPreference = "Stop"

. "$PSScriptRoot\env.ps1" | Out-Null

$root = $env:MC_HWRT_ROOT
if (-not $OutJar) {
    $OutJar = Join-Path $root "hwrt-patcher\build\libs\mc-vulkan-hwrt-patcher-$Version.jar"
}

$buildRoot   = Join-Path $root "hwrt-patcher\build\mod"
$stubsBuild  = Join-Path $buildRoot "stubs-classes"
$classesDir  = Join-Path $buildRoot "classes"
$stageDir    = Join-Path $buildRoot "jar-stage"

if (Test-Path $buildRoot) { Remove-Item -Recurse -Force $buildRoot }
New-Item -ItemType Directory -Path $stubsBuild, $classesDir, $stageDir -Force | Out-Null

# 1. Compile minimal compile-only Fabric Loader stubs (never packaged into the output jar)
$stubFiles = (Get-ChildItem (Join-Path $root "hwrt-patcher\fabric-stubs") -Recurse -Filter "*.java").FullName
& javac --release 25 -d $stubsBuild @stubFiles
if ($LASTEXITCODE -ne 0) { throw "Failed to compile Fabric stubs" }

# 2. Compile HwrtPatcher + HwrtPatcherMod
$srcFiles = (Get-ChildItem (Join-Path $root "hwrt-patcher\src") -Recurse -Filter "*.java").FullName
& javac --release 25 -Xlint:all -cp $stubsBuild -d $classesDir @srcFiles
if ($LASTEXITCODE -ne 0) { throw "Failed to compile HwrtPatcher mod classes" }

# 3. Stage classes, fabric.mod.json, LICENSE, and original HWRT shaders + recipes
Copy-Item -Path "$classesDir\*" -Destination $stageDir -Recurse -Force
Copy-Item -Path (Join-Path $root "hwrt-patcher\resources\fabric.mod.json") -Destination $stageDir -Force
if (Test-Path (Join-Path $root "LICENSE")) {
    Copy-Item -Path (Join-Path $root "LICENSE") -Destination $stageDir -Force
}

$assetsDir = Join-Path $stageDir "hwrt-assets"
$shadersDst = Join-Path $assetsDir "shaders\lib\hwrt"
$recipesDst = Join-Path $assetsDir "recipes"
New-Item -ItemType Directory -Path $shadersDst, $recipesDst -Force | Out-Null

Copy-Item -Path (Join-Path $root "hwrt-pack\shaders\lib\hwrt\*") -Destination $shadersDst -Recurse -Force
Copy-Item -Path (Join-Path $root "hwrt-patcher\recipes\*.recipe") -Destination $recipesDst -Force

# 4. Write deterministic manifest of bundled assets for classpath extraction
$manifestLines = Get-ChildItem $assetsDir -Recurse -File | ForEach-Object {
    $_.FullName.Substring($assetsDir.Length + 1).Replace('\', '/')
} | Sort-Object
[System.IO.File]::WriteAllText((Join-Path $assetsDir "manifest.txt"), ($manifestLines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($false))

# 5. Package jar with Main-Class so the same jar also works as a CLI tool
$outParent = Split-Path -Parent $OutJar
New-Item -ItemType Directory -Path $outParent -Force | Out-Null
$manifestFile = Join-Path $buildRoot "MANIFEST.MF"
"Manifest-Version: 1.0`r`nMain-Class: com.mcvulkanhwrt.patcher.HwrtPatcher`r`n" | Set-Content -Path $manifestFile -Encoding ASCII -NoNewline

& jar --create --file $OutJar --manifest $manifestFile -C $stageDir .
if ($LASTEXITCODE -ne 0) { throw "jar packaging failed" }

$info = Get-Item $OutJar
Write-Host "Built Fabric patcher mod jar: $($info.FullName) ($([Math]::Round($info.Length / 1024.0, 1)) KB)" -ForegroundColor Green
