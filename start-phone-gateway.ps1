# start-phone-gateway.ps1
# Starts the local Node.js biometric passkey gateway (127.0.0.1:8766)
# and the dedicated Cloudflare Tunnel (kryptex-sleep) for https://sleep.protutech.vip.
# Never touches unrelated cloudflared tunnels.

$baseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $baseDir) { $baseDir = "E:\AI\KryptexAutoSleep" }
$gwDir = Join-Path $baseDir "phone-gateway"
$serverPath = Join-Path $gwDir "server.mjs"
$tunnelCfgPath = Join-Path $baseDir "tunnel-config.json"
$gwPidFile = Join-Path $gwDir "gateway.pid"
$cfPidFile = Join-Path $gwDir "cloudflared.pid"

# Stop prior gateway node instance owned by this project
if (Test-Path $gwPidFile) {
    try {
        $oldPid = [int](Get-Content $gwPidFile -Raw).Trim()
        if ($oldPid -gt 0) { Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue }
    } catch {}
    Remove-Item $gwPidFile -Force -ErrorAction SilentlyContinue
}
Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*phone-gateway*server.mjs*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

# Stop prior cloudflared instance ONLY if tracked in our own pid file
if (Test-Path $cfPidFile) {
    try {
        $oldCfPid = [int](Get-Content $cfPidFile -Raw).Trim()
        if ($oldCfPid -gt 0) {
            $proc = Get-CimInstance Win32_Process -Filter "ProcessId = $oldCfPid" -ErrorAction SilentlyContinue
            if ($proc -and $proc.Name -eq 'cloudflared.exe') {
                Stop-Process -Id $oldCfPid -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {}
    Remove-Item $cfPidFile -Force -ErrorAction SilentlyContinue
}

# Start Node.js biometric gateway
$nodePath = (Get-Command node.exe -ErrorAction SilentlyContinue).Source
if (-not $nodePath) { $nodePath = "C:\Program Files\nodejs\node.exe" }
if ((Test-Path $nodePath) -and (Test-Path $serverPath)) {
    $gwProc = Start-Process -FilePath $nodePath -ArgumentList "`"$serverPath`"" -WorkingDirectory $gwDir -WindowStyle Hidden -PassThru
    Set-Content -Path $gwPidFile -Value $gwProc.Id -Force
}

# Start dedicated Cloudflare Tunnel
if (Test-Path $tunnelCfgPath) {
    $tcfg = Get-Content $tunnelCfgPath -Raw | ConvertFrom-Json
    $cfPath = "C:\Program Files (x86)\cloudflared\cloudflared.exe"
    if (-not (Test-Path $cfPath)) {
        $cfCmd = Get-Command cloudflared.exe -ErrorAction SilentlyContinue
        if ($cfCmd) { $cfPath = $cfCmd.Source }
    }
    if ((Test-Path $cfPath) -and $tcfg.token) {
        $cfProc = Start-Process -FilePath $cfPath -ArgumentList "tunnel", "--no-autoupdate", "run", "--token", "$($tcfg.token)" -WorkingDirectory $baseDir -WindowStyle Hidden -PassThru
        Set-Content -Path $cfPidFile -Value $cfProc.Id -Force
    }
}
