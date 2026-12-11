# Bonita Studio smoke test - Windows.
#
# Same checks as smoke-linux.sh: install silently, start Studio, wait for its
# health endpoint, check it stays up, check the workspace log has no errors.
# Must run in an interactive desktop session (Studio is a GUI app).
#
# Usage: powershell -ExecutionPolicy Bypass -File smoke-windows.ps1 -Installer <exe> -Out <dir>
# Exit:  0 = no check failed (KNOWN = known issue, doesn't fail), 1 = a check failed, 2 = bad usage

param(
  [Parameter(Mandatory = $true)][string]$Installer,
  [Parameter(Mandatory = $true)][string]$Out,
  [int]$StartupTimeout = 300,
  [int]$StabilityWait = 30
)

$ErrorActionPreference = 'Continue'
if (-not (Test-Path $Installer)) { Write-Error "installer not found: $Installer"; exit 2 }
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$Out    = (Resolve-Path $Out).ProviderPath   # plain path, also on network shares (.NET needs it)
# Short path on purpose: avoids long/8.3 TEMP paths (C:\Users\RUNNER~1\...) in the installer.
$Work   = Join-Path 'C:\smoke' ([guid]::NewGuid().ToString('N').Substring(0, 8))
$Prefix = Join-Path $Work 'studio'
$Log    = Join-Path $Prefix 'workspace\.metadata\.log'
New-Item -ItemType Directory -Force -Path $Work | Out-Null

$KnownIssue    = 'BPA-1106'   # remove once the installer returns 0 on success
$KnownExitCode = 1

$Checks = New-Object System.Collections.ArrayList
function Record($Name, $Result, $Detail, $Seconds = 0) {
  [void]$Checks.Add([ordered]@{ name = $Name; result = $Result; seconds = [int]$Seconds; detail = $Detail })
  Write-Host "[$Result] $Name - $Detail"
}

function Save-Screenshot($Path) {
  try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
  } catch { Write-Host "screenshot failed: $_" }
}

function Stop-Studio {
  Get-Process -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($Prefix, 'OrdinalIgnoreCase') } |
    Stop-Process -Force -ErrorAction SilentlyContinue
}

function Finish {
  Save-Screenshot (Join-Path $Out 'screenshot.png')
  if (Test-Path $Log) { Copy-Item $Log (Join-Path $Out 'workspace.log') }
  Stop-Studio
  # KNOWN = known issue with a ticket: reported, but does not fail the run.
  $failed = @($Checks | Where-Object { $_.result -eq 'FAIL' }).Count
  $known  = @($Checks | Where-Object { $_.result -eq 'KNOWN' }).Count
  [ordered]@{
    os = 'windows'; osVersion = [System.Environment]::OSVersion.VersionString
    installer = (Split-Path $Installer -Leaf); passed = ($failed -eq 0); checks = $Checks
  } | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $Out 'summary.json')

  $x = @('<?xml version="1.0" encoding="UTF-8"?>',
         "<testsuite name=`"studio-smoke-windows`" tests=`"$($Checks.Count)`" failures=`"$failed`" skipped=`"$known`">")
  foreach ($c in $Checks) {
    $x += "  <testcase classname=`"windows`" name=`"$($c.name)`" time=`"$($c.seconds)`">"
    $msg = [System.Security.SecurityElement]::Escape($c.detail)
    if ($c.result -eq 'FAIL')  { $x += "    <failure message=`"$msg`"/>" }
    if ($c.result -eq 'KNOWN') { $x += "    <skipped message=`"$msg`"/>" }
    $x += '  </testcase>'
  }
  $x += '</testsuite>'
  $x | Set-Content -Encoding UTF8 (Join-Path $Out 'junit.xml')

  Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
  if ($failed -eq 0) { Write-Host 'SMOKE TEST PASSED'; exit 0 } else { Write-Host 'SMOKE TEST FAILED'; exit 1 }
}

function Get-HealthStatus($Port) {
  # Windows PowerShell 5.1 returns byte[] when the server sends no Content-Type: decode it.
  try {
    $c = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "http://localhost:$Port/api/workspace/status/").Content
    if ($c -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($c) } else { "$c" }
  }
  catch { '' }
}

# --- 1. Install ----------------------------------------------------------------
$sw = [Diagnostics.Stopwatch]::StartNew()
$localInstaller = Join-Path $Work (Split-Path $Installer -Leaf)
Copy-Item $Installer $localInstaller   # don't execute from the network share
$installStart = Get-Date
$p = Start-Process -FilePath $localInstaller -Wait -PassThru `
       -ArgumentList '--mode', 'unattended', '--unattendedmodeui', 'none', '--prefix', "`"$Prefix`""
$diag = Join-Path $Out 'install.log'
"installer exit code: $($p.ExitCode)" | Set-Content $diag
# InstallBuilder writes a readable log (bitrock_installer*.log) to a temp folder; keep any.
$tempDirs = @($env:TEMP, "$env:SystemRoot\Temp") + @(Get-ChildItem 'C:\Users\*\AppData\Local\Temp' -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName)
Get-ChildItem $tempDirs -Filter 'bitrock_installer*.log' -ErrorAction SilentlyContinue |
  Where-Object { $_.LastWriteTime -ge $installStart } |
  ForEach-Object { "----- $($_.FullName)" | Add-Content $diag; Get-Content $_.FullName | Add-Content $diag }

$Launcher = Get-ChildItem $Prefix -Filter 'BonitaStudio*.exe' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch 'uninstall' } | Select-Object -First 1
$Where = $Prefix
if (-not $Launcher) {
  # The installer may not honour --prefix: look where a user install would land.
  $Launcher = Get-ChildItem 'C:\', $env:USERPROFILE, $env:ProgramFiles, $env:LOCALAPPDATA -Depth 2 `
                -Filter 'BonitaStudio*.exe' -ErrorAction SilentlyContinue |
              Where-Object { $_.CreationTime -ge $installStart -and $_.FullName -ne $localInstaller -and $_.Name -notmatch 'uninstall' } |
              Select-Object -First 1
  if ($Launcher) { $Prefix = $Launcher.DirectoryName; $Where = "$Prefix (installer ignored --prefix)" }
}
Get-ChildItem $Prefix -Filter '*.log' -ErrorAction SilentlyContinue |
  ForEach-Object { "----- $($_.FullName)" | Add-Content $diag; Get-Content $_.FullName | Add-Content $diag }
"----- files under $Work" | Add-Content $diag
Get-ChildItem $Work -Recurse -Depth 1 -ErrorAction SilentlyContinue | ForEach-Object FullName | Add-Content $diag
$Log = Join-Path $Prefix 'workspace\.metadata\.log'
if ($Launcher) {
  Record 'install' 'PASS' "installed to $Where" $sw.Elapsed.TotalSeconds
} else {
  Record 'install' 'FAIL' "installer exit code $($p.ExitCode), no Studio launcher found (see install.log)" $sw.Elapsed.TotalSeconds
  Finish
}
# The unattended installer returns 1 even when it succeeds (BPA-1106): report it as a
# known issue without failing the run. Any other non-zero code is a real failure.
if ($p.ExitCode -eq 0) {
  Record 'installer-exit-code' 'PASS' 'installer returned 0'
} elseif ($p.ExitCode -eq $KnownExitCode) {
  Record 'installer-exit-code' 'KNOWN' "installer returned $($p.ExitCode) although Studio was installed - known issue $KnownIssue"
} else {
  Record 'installer-exit-code' 'FAIL' "installer returned $($p.ExitCode) (see install.log)"
}

# --- 2. Start Studio and wait for the health endpoint ---------------------------
$sw = [Diagnostics.Stopwatch]::StartNew()
Start-Process -FilePath $Launcher.FullName -WorkingDirectory $Prefix `
  -RedirectStandardOutput (Join-Path $Out 'studio-console.log') -RedirectStandardError (Join-Path $Out 'studio-console.err.log')

$status = ''; $port = ''
while ($sw.Elapsed.TotalSeconds -lt $StartupTimeout) {
  $alive = Get-Process -ErrorAction SilentlyContinue |
           Where-Object { $_.Path -and $_.Path.StartsWith($Prefix, 'OrdinalIgnoreCase') }
  if (-not $alive -and $sw.Elapsed.TotalSeconds -gt 20) {
    Record 'startup' 'FAIL' 'Studio process exited during startup (see studio-console logs)' $sw.Elapsed.TotalSeconds
    Finish
  }
  if (Test-Path $Log) {
    $m = Select-String -Path $Log -Pattern 'Healthcheck server started on port (\d+)' | Select-Object -Last 1
    if ($m) { $port = $m.Matches[0].Groups[1].Value; $status = Get-HealthStatus $port }
  }
  if ($status -match 'alive') { break }
  Start-Sleep -Seconds 5
}
if ($status -match 'alive') {
  Record 'startup' 'PASS' "health endpoint on port $port answered '$status'" $sw.Elapsed.TotalSeconds
} else {
  Record 'startup' 'FAIL' "no healthy answer within ${StartupTimeout}s (port='$port', answer='$status')" $sw.Elapsed.TotalSeconds
  Finish
}

# --- 3. Still alive after a short wait ------------------------------------------
Start-Sleep -Seconds $StabilityWait
$status = Get-HealthStatus $port
if ($status -match 'alive') { Record 'stability' 'PASS' "still healthy after ${StabilityWait}s" $StabilityWait }
else { Record 'stability' 'FAIL' "health endpoint stopped answering after ${StabilityWait}s" $StabilityWait }

# --- 4. No errors in the workspace log (Eclipse severity 4 = ERROR) --------------
$errors = @(Select-String -Path $Log -Pattern '^!ENTRY \S+ 4 ' -ErrorAction SilentlyContinue).Count
if ($errors -eq 0) { Record 'no-log-errors' 'PASS' 'no ERROR entries in workspace log' }
else { Record 'no-log-errors' 'FAIL' "$errors ERROR entries in workspace log (see workspace.log)" }

Finish
