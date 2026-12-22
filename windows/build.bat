@echo off
where pwsh >nul 2>nul || (
  echo PowerShell 7 is required. Install it and retry.
  exit /b 1
)
pwsh -NoProfile -File "%~dp0build.ps1" %*
exit /b %errorlevel%
