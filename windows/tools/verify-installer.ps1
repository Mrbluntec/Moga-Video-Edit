param(
    [string]$Setup = "E:\antigravity\Moga Video Edit\windows\dist\installer\MogaVideoEdit-1.0.0-Setup.exe",
    [string]$Dir = "C:\Users\migue\moga-install-test",
    [string]$Log = "C:\Users\migue\moga-install-test.log"
)
$ErrorActionPreference = 'Continue'
"== install" | Out-File $Log
$p = Start-Process $Setup -ArgumentList "/VERYSILENT","/SUPPRESSMSGBOXES","/DIR=$Dir","/CURRENTUSER","/NOICONS" -Wait -PassThru
"install exit: $($p.ExitCode)" | Out-File $Log -Append
"exe exists: $(Test-Path (Join-Path $Dir 'moga_video_edit.exe'))" | Out-File $Log -Append
New-Item -ItemType Directory -Force "C:\Users\migue\moga-selftest-work" | Out-Null
$env:QT_QPA_PLATFORM = 'offscreen'
$env:QT_QUICK_BACKEND = 'software'
$s = Start-Process (Join-Path $Dir 'moga_video_edit.exe') -ArgumentList "--selftest","C:\Users\migue\moga-selftest-work",(Join-Path $Dir 'samples') -Wait -PassThru -RedirectStandardOutput "$Log.selftest.out" -RedirectStandardError "$Log.selftest.err"
"selftest exit: $($s.ExitCode)" | Out-File $Log -Append
foreach ($f in 'LICENSE', 'THIRD-PARTY-NOTICES.txt', 'licenses\LGPL-3.0.txt') {
    "installed ${f}: $(Test-Path (Join-Path $Dir $f))" | Out-File $Log -Append
}
$u = Start-Process (Join-Path $Dir 'unins000.exe') -ArgumentList "/VERYSILENT","/SUPPRESSMSGBOXES" -Wait -PassThru
"uninstall exit: $($u.ExitCode)" | Out-File $Log -Append
Start-Sleep -Seconds 3
"dir exists after uninstall: $(Test-Path $Dir)" | Out-File $Log -Append
