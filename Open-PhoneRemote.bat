@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$cfgPath = Join-Path '%~dp0' 'config.json'; $port = 8765; if (Test-Path $cfgPath) { try { $c = Get-Content $cfgPath -Raw | ConvertFrom-Json; if ($c.PSObject.Properties['remotePort'] -and [int]$c.remotePort -gt 0) { $port = [int]$c.remotePort } } catch {} }; Start-Process \"http://127.0.0.1:$port/pair\""
