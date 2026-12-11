@echo off
REM Runs once, at the end of the automatic Windows install (dockur/windows /oem).
REM Registers agent.ps1 to run at every logon of any user, so the smoke test
REM runs inside the interactive desktop session (Studio is a GUI app).

copy /Y C:\OEM\agent.ps1 C:\ProgramData\smoke-agent.ps1

> "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp\smoke-agent.cmd" (
  echo @echo off
  echo powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File C:\ProgramData\smoke-agent.ps1
)

REM Keep the VM quiet and predictable during tests.
powershell -NoProfile -Command "Set-MpPreference -DisableRealtimeMonitoring $true" 2>nul
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" /v NoAutoUpdate /t REG_DWORD /d 1 /f
