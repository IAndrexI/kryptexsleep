# Fix-HardwareWakeAndKeyboard.ps1
# Self-elevating Administrator script:
# 1. Enforces keyboard-only hardware wake (disables mouse, receiver macro, and NIC wake + Wake Timers)
# 2. Disables USB Selective Suspend, USB Root Hub / Hub power-off, and keyboard D3/Selective Suspend
#    (fixes USB keyboards such as Magnetic Wired Keyboard VID_36B5&PID_2F8F stopping until restart)
# 3. Disables Windows Fast Startup so xHCI USB controllers reset cleanly on shutdown/boot

$ErrorActionPreference = "Continue"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Requesting Administrator privileges..." -ForegroundColor Yellow
    Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "  Kryptex Auto-Sleep: Hardware Wake & USB Keyboard Stability Fix  " -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[Before] Currently armed wake devices:" -ForegroundColor DarkGray
& powercfg /devicequery wake_armed
Write-Host ""

function Get-ParentBusDesc {
    param([string]$InstanceId)
    $cur = $InstanceId
    for ($i = 0; $i -lt 3; $i++) {
        $p = (Get-PnpDeviceProperty -InstanceId $cur -KeyName 'DEVPKEY_Device_Parent' -ErrorAction SilentlyContinue).Data
        if (-not $p) { break }
        $desc = (Get-PnpDeviceProperty -InstanceId $p -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc' -ErrorAction SilentlyContinue).Data
        if ($desc) { return [string]$desc }
        $cur = $p
    }
    return ""
}

# 1. Identify real Keyboard devices (excluding mouse/receiver/dongle/yubikey HID keyboard endpoints)
$allPresentKeyboards = Get-PnpDevice -Class Keyboard -PresentOnly -ErrorAction SilentlyContinue
$realKeyboardIds = @()
$keyboardUsbVidPids = New-Object System.Collections.Generic.HashSet[string]

foreach ($kbd in $allPresentKeyboards) {
    $busDesc = Get-ParentBusDesc -InstanceId $kbd.InstanceId
    if ($busDesc -and ($busDesc -match 'mouse|receiver|dongle|yubikey')) {
        continue
    }
    $realKeyboardIds += $kbd.InstanceId
    if ($kbd.InstanceId -match '(VID_[0-9A-Fa-f]{4}&PID_[0-9A-Fa-f]{4})') {
        $keyboardUsbVidPids.Add($matches[1].ToUpper()) | Out-Null
    }
}

# Fallback: if no keyboard passed the exclusion filter, keep all Keyboard class devices
if ($realKeyboardIds.Count -eq 0 -and $allPresentKeyboards) {
    foreach ($kbd in $allPresentKeyboards) {
        $realKeyboardIds += $kbd.InstanceId
        if ($kbd.InstanceId -match '(VID_[0-9A-Fa-f]{4}&PID_[0-9A-Fa-f]{4})') {
            $keyboardUsbVidPids.Add($matches[1].ToUpper()) | Out-Null
        }
    }
}

Write-Host "[1/4] Enforcing keyboard-only hardware wake..." -ForegroundColor Yellow
$wakeInstances = Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceWakeEnable -ErrorAction SilentlyContinue
$enabledWakeCount = 0
$disabledWakeCount = 0

foreach ($w in $wakeInstances) {
    $devId = $w.InstanceName -replace '_\d+$', ''
    $isRealKbd = $false
    foreach ($rk in $realKeyboardIds) {
        if ([string]::Equals($devId, $rk, [StringComparison]::OrdinalIgnoreCase)) {
            $isRealKbd = $true
            break
        }
    }
    try {
        if ($isRealKbd) {
            if (-not $w.Enable) {
                $w | Set-CimInstance -Property @{ Enable = $true } -ErrorAction Stop
            }
            $enabledWakeCount++
        } else {
            if ($w.Enable) {
                $w | Set-CimInstance -Property @{ Enable = $false } -ErrorAction Stop
                $disabledWakeCount++
            }
        }
    } catch {}
}

# Belt-and-suspenders pass using powercfg /devicedisablewake on any remaining non-keyboard armed device
$armedList = & powercfg /devicequery wake_armed 2>$null
foreach ($line in $armedList) {
    $name = $line.Trim()
    if (-not $name -or $name -eq 'NONE') { continue }
    if ($name -notmatch 'Keyboard') {
        & powercfg /devicedisablewake "$name" 2>$null | Out-Null
    }
}

# Disable Wake Timers (RTCWAKE) and set Console Lock Display Off Timeout to 30s
& powercfg /setacvalueindex SCHEME_CURRENT SUB_SLEEP RTCWAKE 0 2>$null
& powercfg /setdcvalueindex SCHEME_CURRENT SUB_SLEEP RTCWAKE 0 2>$null
& powercfg /setacvalueindex SCHEME_CURRENT SUB_VIDEO 8ec4b3a5-6868-48c2-be75-4f3044be88a7 30 2>$null
Write-Host "      Keyboard wake enabled: $enabledWakeCount | Non-keyboard wake disabled: $disabledWakeCount" -ForegroundColor Green

Write-Host "[2/4] Disabling USB Selective Suspend and USB Hub power-off..." -ForegroundColor Yellow
& powercfg /setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 2>$null
& powercfg /setdcvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 2>$null
& powercfg /setactive SCHEME_CURRENT 2>$null

$hubDevices = Get-PnpDevice -Class USB -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
    $_.InstanceId -like 'USB\ROOT_HUB*' -or $_.FriendlyName -match 'Hub'
}
$hubIds = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
foreach ($h in $hubDevices) { $hubIds.Add($h.InstanceId) | Out-Null }

$powerEnables = Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceEnable -ErrorAction SilentlyContinue
$disabledPowerMgmtCount = 0
foreach ($pe in $powerEnables) {
    $devId = $pe.InstanceName -replace '_\d+$', ''
    $shouldDisable = $hubIds.Contains($devId)
    if (-not $shouldDisable) {
        foreach ($vp in $keyboardUsbVidPids) {
            if ($devId.ToUpper().Contains($vp)) {
                $shouldDisable = $true
                break
            }
        }
    }
    if ($shouldDisable -and $pe.Enable) {
        try {
            $pe | Set-CimInstance -Property @{ Enable = $false } -ErrorAction Stop
            $disabledPowerMgmtCount++
        } catch {}
    }
}
Write-Host "      Disabled 'Allow computer to turn off this device' on $disabledPowerMgmtCount USB hub/keyboard entries." -ForegroundColor Green

Write-Host "[3/4] Disabling USB keyboard D3 / Selective Suspend in Registry..." -ForegroundColor Yellow
$regUpdatedCount = 0
foreach ($vp in $keyboardUsbVidPids) {
    $usbBase = "HKLM:\SYSTEM\CurrentControlSet\Enum\USB"
    $matchingKeys = Get-ChildItem $usbBase -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName.ToUpper().StartsWith($vp) }
    foreach ($mk in $matchingKeys) {
        $instances = Get-ChildItem $mk.PSPath -ErrorAction SilentlyContinue
        foreach ($inst in $instances) {
            $dpPath = Join-Path $inst.PSPath "Device Parameters"
            if (Test-Path $dpPath) {
                try {
                    Set-ItemProperty -Path $dpPath -Name "EnhancedPowerManagementEnabled" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                    Set-ItemProperty -Path $dpPath -Name "AllowIdleIrpInD3" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                    Set-ItemProperty -Path $dpPath -Name "DeviceSelectiveSuspended" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                    $existingSS = Get-ItemProperty -Path $dpPath -Name "SelectiveSuspendEnabled" -ErrorAction SilentlyContinue
                    if ($null -ne $existingSS) {
                        if ($existingSS.SelectiveSuspendEnabled -is [byte[]]) {
                            Set-ItemProperty -Path $dpPath -Name "SelectiveSuspendEnabled" -Value ([byte[]](0)) -Type Binary -Force -ErrorAction SilentlyContinue
                        } else {
                            Set-ItemProperty -Path $dpPath -Name "SelectiveSuspendEnabled" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
                        }
                    }
                    $regUpdatedCount++
                } catch {}
            }
        }
    }
}
Write-Host "      Updated $regUpdatedCount keyboard USB Device Parameters registry keys (VID/PIDs: $($keyboardUsbVidPids -join ', '))." -ForegroundColor Green

Write-Host "[4/4] Disabling Windows Fast Startup (clean xHCI USB reset on boot)..." -ForegroundColor Yellow
$fastStartupPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"
if (Test-Path $fastStartupPath) {
    Set-ItemProperty -Path $fastStartupPath -Name "HiberbootEnabled" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
}
$hiberVal = (Get-ItemProperty -Path $fastStartupPath -Name "HiberbootEnabled" -ErrorAction SilentlyContinue).HiberbootEnabled
Write-Host "      HiberbootEnabled = $hiberVal" -ForegroundColor Green

Write-Host ""
Write-Host "[After] Currently armed wake devices:" -ForegroundColor Cyan
& powercfg /devicequery wake_armed
Write-Host ""
Write-Host "Done! Please reboot your PC once so the USB controller and registry changes take full effect." -ForegroundColor Green
Read-Host "Press Enter to close..."
