param(
    [string]$Iscc = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    [string]$Version = "0.2.0"
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path $Iscc)) { throw "ISCC.exe not found: $Iscc (use -Iscc <path>)" }
if (-not (Test-Path (Join-Path $root 'dist\MogaVideoEdit\moga_video_edit.exe'))) {
    throw "Portable package missing; run tools\package.ps1 first."
}
& $Iscc "/DAppVersion=$Version" (Join-Path $root 'installer\MogaVideoEdit.iss')
if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)" }
$out = Join-Path $root "dist\installer\MogaVideoEdit-$Version-Setup.exe"
Get-Item $out | Select-Object FullName, Length
(Get-FileHash $out -Algorithm SHA256).Hash
