<#
.SYNOPSIS
    Fast CLI shader syntax & SPIR-V compiler check using bundled glslangValidator (16.7.0).
.EXAMPLE
    .\scripts\compile-shaders.ps1 -ShaderDir .\repos\vulkanite-modified\src\smoke\shaderpack\shaders
    .\scripts\compile-shaders.ps1 -File .\path\to\ray0.rgen -IncludeRoot .\path\to\shaders
#>
param(
    [string]$ShaderDir,
    [string]$File,
    [string]$IncludeRoot,
    [string]$TargetEnv = "vulkan1.3"
)

. "$PSScriptRoot\env.ps1" | Out-Null

$glslang = "$env:MC_HWRT_ROOT\binaries\tools\glslang\bin\glslangValidator.exe"
if (-not (Test-Path $glslang)) {
    Write-Error "glslangValidator.exe not found at $glslang"
    exit 1
}

$stageMap = @{
    ".rgen"  = "rgen"
    ".rchit" = "rchit"
    ".rahit" = "rahit"
    ".rmiss" = "rmiss"
    ".rint"  = "rint"
    ".rcall" = "rcall"
    ".comp"  = "comp"
    ".csh"   = "comp"
    ".vert"  = "vert"
    ".vsh"   = "vert"
    ".frag"  = "frag"
    ".fsh"   = "frag"
}

function Test-OneShader([string]$path, [string]$inc) {
    $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
    if (-not $stageMap.ContainsKey($ext)) { return $true }
    $stage = $stageMap[$ext]
    $argsList = @("--target-env", $TargetEnv, "-S", $stage, "-V")
    if ($inc) { $argsList += @("-I$inc") }
    $tmpOut = [System.IO.Path]::GetTempFileName()
    $argsList += @("-o", $tmpOut, $path)
    $out = & $glslang @argsList 2>&1
    $ok = ($LASTEXITCODE -eq 0)
    Remove-Item $tmpOut -Force -ErrorAction SilentlyContinue
    if ($ok) {
        Write-Host "[OK]   $path" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] $path" -ForegroundColor Red
        $out | ForEach-Object { Write-Host "       $_" }
    }
    return $ok
}

$failed = 0
if ($File) {
    $inc = if ($IncludeRoot) { $IncludeRoot } else { Split-Path -Parent $File }
    if (-not (Test-OneShader $File $inc)) { $failed++ }
} elseif ($ShaderDir) {
    $inc = if ($IncludeRoot) { $IncludeRoot } else { $ShaderDir }
    $files = Get-ChildItem -Path $ShaderDir -Recurse -File | Where-Object { $stageMap.ContainsKey($_.Extension.ToLowerInvariant()) }
    foreach ($f in $files) {
        if (-not (Test-OneShader $f.FullName $inc)) { $failed++ }
    }
} else {
    Write-Host "Usage: .\scripts\compile-shaders.ps1 -ShaderDir <dir>  OR  -File <shader> [-IncludeRoot <dir>]"
    exit 2
}

exit $failed
