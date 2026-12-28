# Setup-PhoneRemote.ps1
# Self-elevating Administrator setup script for Kryptex Auto-Sleep Phone Remote
# Opens Windows Defender Firewall TCP port (default 8765) strictly for LocalSubnet and Tailscale (100.64.0.0/10)

$ErrorActionPreference = "Stop"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Requesting Administrator privileges to configure Windows Firewall..." -ForegroundColor Yellow
    Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

$baseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$configPath = Join-Path $baseDir "config.json"

$port = 8765
$token = ""
if (Test-Path $configPath) {
    try {
        $cfg = Get-Content $configPath -Raw | ConvertFrom-Json
        if ($cfg.PSObject.Properties['remotePort'] -and [int]$cfg.remotePort -gt 0) { $port = [int]$cfg.remotePort }
        if ($cfg.PSObject.Properties['remoteToken'] -and $cfg.remoteToken) { $token = [string]$cfg.remoteToken }
    } catch {}
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "     Kryptex Auto-Sleep: Phone Remote Firewall Setup      " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host ""

$ruleName = "Kryptex Auto-Sleep Phone Remote"
try {
    Remove-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
    New-NetFirewallRule `
        -DisplayName $ruleName `
        -Direction Inbound `
        -Action Allow `
        -Protocol TCP `
        -LocalPort $port `
        -Profile Any `
        -RemoteAddress @('LocalSubnet', '100.64.0.0/10') | Out-Null
    Write-Host "[OK] Firewall rule created for TCP port $port (LocalSubnet + Tailscale 100.64.0.0/10 only)." -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to create firewall rule: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host ""
$lanIp = ""
$tsIp = ""
try {
    $addrs = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -notlike '192.168.56.*'
    }
    foreach ($a in $addrs) {
        if ($a.InterfaceAlias -eq 'Tailscale' -or $a.IPAddress -match '^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.') {
            if (-not $tsIp) { $tsIp = $a.IPAddress }
        } elseif (-not $lanIp) {
            $lanIp = $a.IPAddress
        }
    }
} catch {}

if ($token) {
    if ($tsIp) {
        Write-Host "Tailscale URL (works anywhere):" -ForegroundColor Cyan
        Write-Host "  http://$($tsIp):$port/?token=$token" -ForegroundColor White
    }
    if ($lanIp) {
        Write-Host "Home Wi-Fi (LAN) URL:" -ForegroundColor Cyan
        Write-Host "  http://$($lanIp):$port/?token=$token" -ForegroundColor White
    }
    Write-Host ""
    Write-Host "Desktop pairing page (this PC only):" -ForegroundColor DarkGray
    Write-Host "  http://127.0.0.1:$port/pair" -ForegroundColor DarkGray
} else {
    Write-Host "Start the Kryptex Auto-Sleep companion once to generate your access token in config.json." -ForegroundColor Yellow
}

try {
    $tcp = New-Object System.Net.Sockets.TcpClient
    $tcp.Connect("127.0.0.1", $port)
    $tcp.Close()
    Start-Process "http://127.0.0.1:$port/pair"
} catch {}

Write-Host ""
Read-Host "Press Enter to close..."
