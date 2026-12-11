# Logon agent inside the Windows VM. Reads a job from the shared folder
# (\\host.lan\Data, also mapped as Z:), does it, writes the result back, then
# shuts the VM down so the host knows it is finished.
#
#   job\prepare            -> golden image preparation: just report ready
#   job\run + job\*.exe    -> run scripts\smoke-windows.ps1 on that installer

$share = $null
foreach ($i in 1..60) {
  foreach ($c in 'Z:\', '\\host.lan\Data\') { if (Test-Path (Join-Path $c 'job')) { $share = $c; break } }
  if ($share) { break }
  Start-Sleep -Seconds 5
}
if (-not $share) { exit 0 }   # no host job: behave like a normal desktop

$job = Join-Path $share 'job'
$results = Join-Path $share 'results'
New-Item -ItemType Directory -Force -Path $results | Out-Null
Start-Transcript -Path (Join-Path $results 'agent.log') -Force | Out-Null

if (Test-Path (Join-Path $job 'prepare')) {
  Write-Host 'golden image ready'
  Set-Content (Join-Path $results 'ready') (Get-Date -Format o)
} elseif (Test-Path (Join-Path $job 'run')) {
  $installer = Get-ChildItem $job -Filter '*.exe' | Select-Object -First 1
  & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $share 'scripts\smoke-windows.ps1') `
      -Installer $installer.FullName -Out $results
  Set-Content (Join-Path $results 'exit-code') $LASTEXITCODE
}

Stop-Transcript | Out-Null
Stop-Computer -Force
