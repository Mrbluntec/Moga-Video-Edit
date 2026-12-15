<#
.SYNOPSIS
  Builds a portable Moga Video Edit folder for Windows (exe + Qt runtime + FFmpeg DLLs + MSVC runtime).

.EXAMPLE
  .\package.ps1 -BuildDir C:\Users\me\moga-win-build -QtDir C:\Qt\6.10.3\msvc2022_64 `
      -FfmpegBin C:\ffmpeg\bin
#>
param(
    [Parameter(Mandatory = $true)] [string] $BuildDir,
    [string] $QtDir = "C:\Qt\6.10.3\msvc2022_64",
    [Parameter(Mandatory = $true)] [string] $FfmpegBin,
    [string] $OutDir = "",
    [string] $QmlDir = "",
    [string] $VcRedistDir = "",
    [switch] $SkipSmoke
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $OutDir) { $OutDir = Join-Path $root "..\dist\MogaVideoEdit" }
if (-not $QmlDir) { $QmlDir = Join-Path $root "..\src\app\qml" }

$exe = Join-Path $BuildDir "moga_video_edit.exe"
if (-not (Test-Path $exe)) { throw "Build the Release target first: $exe not found" }
$windeploy = Join-Path $QtDir "bin\windeployqt.exe"
if (-not (Test-Path $windeploy)) { throw "windeployqt not found: $windeploy" }
if (-not (Test-Path (Join-Path $FfmpegBin "avcodec-*.dll"))) { throw "No FFmpeg DLLs in $FfmpegBin" }

$OutDir = [System.IO.Path]::GetFullPath($OutDir)
if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
New-Item -ItemType Directory -Force $OutDir | Out-Null
Copy-Item $exe $OutDir

# Qt runtime, plugins and the QML modules the app imports.
& $windeploy --verbose 1 --release --no-translations --no-system-d3d-compiler --qmldir ([System.IO.Path]::GetFullPath($QmlDir)) (Join-Path $OutDir "moga_video_edit.exe")
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed ($LASTEXITCODE)" }

# Headless platform (QT_QPA_PLATFORM=offscreen, used by --selftest/--screenshot and CI); without it Qt pops a fatal dialog.
Copy-Item (Join-Path $QtDir "plugins\platforms\qoffscreen.dll") (Join-Path $OutDir "platforms") -Force
# QML debugger/profiler plugins are not needed in a release package.
Remove-Item -Recurse -Force (Join-Path $OutDir "qmltooling") -ErrorAction SilentlyContinue

# FFmpeg shared libraries (LGPL build).
Copy-Item (Join-Path $FfmpegBin "*.dll") $OutDir -Force

# MSVC runtime: windeployqt already copies it unless the redist is missing; fall back to the VS redist folder.
if (-not (Test-Path (Join-Path $OutDir "vcruntime140.dll"))) {
    if (-not $VcRedistDir) {
        $VcRedistDir = Get-ChildItem "C:\Program Files*\Microsoft Visual Studio\2022\*\VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT" -Directory -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
    if ($VcRedistDir -and (Test-Path $VcRedistDir)) { Copy-Item (Join-Path $VcRedistDir "*.dll") $OutDir -Force }
    else { Write-Warning "MSVC runtime not bundled: install the VC++ 2015-2022 x64 redistributable on the target PC." }
}

# Sample project for a first run.
$data = Join-Path $root "..\tests\data"
if (Test-Path $data) {
    New-Item -ItemType Directory -Force (Join-Path $OutDir "samples") | Out-Null
    Copy-Item (Join-Path $data "*") (Join-Path $OutDir "samples") -Recurse -Force -Exclude "._*"
}
Copy-Item (Join-Path $root "..\RUNNING.md") $OutDir -ErrorAction SilentlyContinue
Copy-Item (Join-Path $root "..\LICENSE") $OutDir -ErrorAction SilentlyContinue

# Licenses and notices: AGPL (LICENSE), third-party notices (FFmpeg, Qt, runtimes) and the LGPL v3 text that FFmpeg ships.
$notices = Join-Path $root "..\THIRD-PARTY-NOTICES.txt"
if (-not (Test-Path $notices)) { throw "THIRD-PARTY-NOTICES.txt not found: $notices" }
Copy-Item $notices $OutDir
$licenses = Join-Path $OutDir "licenses"
New-Item -ItemType Directory -Force $licenses | Out-Null
$ffLicense = Join-Path (Split-Path -Parent $FfmpegBin) "LICENSE.txt"
if (Test-Path $ffLicense) { Copy-Item $ffLicense (Join-Path $licenses "LGPL-3.0.txt") }
else { Write-Warning "FFmpeg LICENSE.txt not found next to $FfmpegBin; licenses\LGPL-3.0.txt not written." }

# Smoke test of the packaged exe: the end-to-end selftest, offscreen, with a clean PATH (no Qt/FFmpeg from the build).
if (-not $SkipSmoke) {
    $work = Join-Path $env:TEMP "moga-package-smoke"
    if (Test-Path $work) { Remove-Item -Recurse -Force $work }
    New-Item -ItemType Directory -Force $work | Out-Null
    $env:QT_QPA_PLATFORM = "offscreen"; $env:QT_QUICK_BACKEND = "software"
    $env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
    $p = Start-Process -FilePath (Join-Path $OutDir "moga_video_edit.exe") -ArgumentList ('--selftest "{0}" "{1}"' -f $work, (Join-Path $OutDir "samples")) -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "Packaged selftest failed (exit $($p.ExitCode))" }
    Write-Host "Packaged selftest OK"
}
$size = (Get-ChildItem $OutDir -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("Package ready: {0} ({1:N0} MB)" -f $OutDir, $size)
