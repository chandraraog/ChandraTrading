$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
Set-Location -LiteralPath $projectRoot
$logDirectory = Join-Path $projectRoot 'logs'
New-Item -ItemType Directory -Force -Path $logDirectory | Out-Null
& "$projectRoot\.venv\Scripts\python.exe" "$PSScriptRoot\daily_stc_start.py" *>> "$logDirectory\daily-stc.log"
exit $LASTEXITCODE
