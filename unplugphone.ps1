<#
.SYNOPSIS
    UnplugPhone - use your Android phone from your laptop.

.DESCRIPTION
    A small, zero-config launcher for scrcpy.

    It finds scrcpy and adb, reuses a connected phone, discovers a phone
    over Wi-Fi (mDNS), remembers the last endpoint, pairs once, and falls
    back to USB. No root, no accounts, no background service.

    PowerShell flag names are used here. On macOS/Linux use unplugphone.sh
    with --kebab-case flags.

.PARAMETER Usb
    Use a USB-connected phone only.

.PARAMETER Wireless
    Convert a USB connection to Wi-Fi (adb tcpip 5555), then start.

.PARAMETER ScreenOff
    Keep the phone's display off while mirroring. The phone stays awake
    and unlocked for the session; the display stays off after closing.

.PARAMETER DryRun
    Print the phone and the scrcpy command, then exit.

.PARAMETER Serial
    Use a specific adb serial (USB serial or IP:port).

.PARAMETER Options
    Extra scrcpy arguments in one string.
    Default: "--max-size=1600 --max-fps=60"

.PARAMETER Version
    Print the version and exit.

.PARAMETER Help
    Print help and exit.

.EXAMPLE
    .\unplugphone.ps1
    .\unplugphone.ps1 -ScreenOff
    .\unplugphone.ps1 -Wireless
    .\unplugphone.ps1 -Usb -DryRun
#>

[CmdletBinding()]
param(
    [switch]$Usb,
    [switch]$Wireless,
    [switch]$ScreenOff,
    [switch]$DryRun,
    [string]$Serial = "",
    [string]$Options = "--max-size=1600 --max-fps=60",
    [switch]$Version,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
$script:AppName = "UnplugPhone"
$script:AppVersion = "1.0.1"
$script:Scrcpy = $null
$script:Adb = $null

if ($env:LOCALAPPDATA) {
    $script:CacheDir = Join-Path $env:LOCALAPPDATA "UnplugPhone"
} else {
    $script:CacheDir = Join-Path $env:USERPROFILE ".unplugphone"
}
$script:CacheFile = Join-Path $script:CacheDir "last-endpoint"

# --------------------------------------------------------------- output
function Say  { param([string]$Text, [string]$Color = "Gray") Write-Host $Text -ForegroundColor $Color }
function Step { param([string]$Text) Write-Host ""; Write-Host "[*] $Text" -ForegroundColor Cyan }
function Ok   { param([string]$Text) Write-Host "    [+] $Text" -ForegroundColor Green }
function Warn { param([string]$Text) Write-Host "    [!] $Text" -ForegroundColor Yellow }
function Die  { param([string]$Text) Write-Host "    [x] $Text" -ForegroundColor Red; exit 1 }

function Show-Help {
    Say @"
$script:AppName $script:AppVersion - use your Android phone from your laptop

USAGE
  .\unplugphone.ps1 [options]

OPTIONS
  -Usb               Only use a USB-connected phone.
  -Wireless          Switch a USB phone to Wi-Fi (adb tcpip 5555), then start.
  -ScreenOff         Phone display off, laptop keeps working. If the lock
                     screen appears, unlock it in the window and press Alt+O.
  -Serial <id>       Use a specific adb serial (e.g. R58NA4JSGNH or 1.2.3.4:5555).
  -Options "<args>"  Extra scrcpy arguments.
                     Default: --max-size=1600 --max-fps=60
  -DryRun            Show the phone and command, do not launch.
  -Version           Print the version.
  -Help              Show this help.

EXAMPLES
  .\unplugphone.ps1
  .\unplugphone.ps1 -ScreenOff
  .\unplugphone.ps1 -Wireless
  .\unplugphone.ps1 -Usb -DryRun

PHONE SETUP
  Settings > About phone > tap "Build number" 7 times
  Developer options > USB debugging (and Wireless debugging for Wi-Fi)

DOCS
  https://github.com/johirxofficial/unplugphone
"@
}

if ($Help) { Show-Help; exit 0 }
if ($Version) { Say "$script:AppName $script:AppVersion"; exit 0 }

# --------------------------------------------------------------- tools
function Get-WinGetExe {
    param([string]$PackageFilter, [string]$ExeName)
    if (-not $env:LOCALAPPDATA) { return $null }
    $root = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (-not (Test-Path $root)) { return $null }
    $dirs = Get-ChildItem $root -Directory -Filter $PackageFilter -ErrorAction SilentlyContinue
    foreach ($d in $dirs) {
        $hit = Get-ChildItem $d.FullName -Recurse -Filter $ExeName -ErrorAction SilentlyContinue |
               Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

function Resolve-Scrcpy {
    # The winget package directory is the real install; the Links shim can
    # confuse scrcpy when it looks for scrcpy-server next to itself.
    $p = Get-WinGetExe -PackageFilter "Genymobile.scrcpy*" -ExeName "scrcpy.exe"
    if ($p) { return $p }
    $cmd = Get-Command scrcpy.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links\scrcpy.exe",
        "$env:ProgramFiles\scrcpy\scrcpy.exe",
        "C:\scrcpy\scrcpy.exe"
    )
    foreach ($c in $candidates) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

function Resolve-Adb {
    if ($script:Scrcpy) {
        $bundled = Join-Path (Split-Path $script:Scrcpy -Parent) "adb.exe"
        if (Test-Path $bundled) { return $bundled }
    }
    $cmd = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links\adb.exe",
        "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe",
        "C:\platform-tools\adb.exe",
        "$env:ProgramFiles\platform-tools\adb.exe"
    )
    foreach ($c in $candidates) { if ($c -and (Test-Path $c)) { return $c } }
    $p = Get-WinGetExe -PackageFilter "Google.PlatformTools*" -ExeName "adb.exe"
    if ($p) { return $p }
    return $null
}

function Adb {
    param([string[]]$AdbArgs)
    # adb writes normal status text (and its own errors) to stderr. Windows
    # PowerShell 5.1 turns redirected stderr into ErrorRecord objects, and
    # Out-String would expand those into multi-line PowerShell error blocks.
    # Convert every line to plain text instead, so callers get exactly what
    # adb printed.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { $out = @(& $script:Adb @AdbArgs 2>&1) }
    finally { $ErrorActionPreference = $prev }
    return ((@($out) | ForEach-Object { "$_" }) -join "`n").Trim()
}

# --------------------------------------------------------------- adb state
function Get-Devices {
    $list = @()
    foreach ($line in ((Adb @("devices")) -split "`r?`n")) {
        if ($line -match "^\s*(\S+)\s+(device|unauthorized|offline)\s*$") {
            $list += [pscustomobject]@{ Serial = $matches[1]; State = $matches[2] }
        }
    }
    return $list
}

function Test-WirelessSerial {
    param([string]$S)
    # Either the classic ip:port serial or the mDNS name Android advertises
    # for an already-connected wireless device.
    return ($S -match ":\d+$" -or $S -like "*._adb-tls-connect._tcp")
}

function Test-TcpPort {
    # adb connect can sit for ~20 s on an unreachable endpoint (phone asleep,
    # Wi-Fi off). A quick TCP probe keeps the scan responsive.
    param([string]$Endpoint, [int]$TimeoutMs = 1200)
    if ($Endpoint -notmatch "^(.+):(\d+)$") { return $true }
    $ip = $matches[1]
    $port = [int]$matches[2]
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($ip, $port)
        if (-not $task.Wait($TimeoutMs)) { return $false }
        return $client.Connected
    } catch { return $false }
    finally { $client.Dispose() }
}

function Connect-Endpoint {
    param([string]$Endpoint)
    if (-not $Endpoint) { return $null }
    if (-not (Test-TcpPort $Endpoint)) {
        Say "    no answer on $Endpoint" "DarkGray"
        return $null
    }
    $r = Adb @("connect", $Endpoint)
    if ($r) { Say "    $r" "DarkGray" }
    for ($i = 0; $i -lt 3; $i++) {
        $dev = Get-Devices | Where-Object { $_.Serial -eq $Endpoint } | Select-Object -First 1
        if ($dev -and $dev.State -eq "device") { return $Endpoint }
        if ($dev -and $dev.State -eq "unauthorized") {
            Warn "The phone is unauthorized - unlock it and tap 'Allow'."
            return $null
        }
        Start-Sleep -Milliseconds 700
    }
    Adb @("disconnect", $Endpoint) | Out-Null
    return $null
}

function Get-MdnsEndpoints {
    # One query. Callers retry while they wait for a service to appear, so
    # this must not loop on its own - that multiplies the wait badly.
    $res = [pscustomobject]@{ Connect = @(); Pair = @() }
    $mdns = Adb @("mdns", "services")
    foreach ($line in ($mdns -split "`r?`n")) {
        if ($line -notmatch "(\d{1,3}(?:\.\d{1,3}){3}):(\d+)") { continue }
        $ep = "$($matches[1]):$($matches[2])"
        if ($line -match "_adb-tls-connect\._tcp") {
            if ($res.Connect -notcontains $ep) { $res.Connect += $ep }
        }
        elseif ($line -match "_adb-tls-pairing\._tcp") {
            if ($res.Pair -notcontains $ep) { $res.Pair += $ep }
        }
    }
    return $res
}

function Get-CachedEndpoint {
    if (Test-Path $script:CacheFile) {
        $v = Get-Content $script:CacheFile -Raw -ErrorAction SilentlyContinue
        if ($v) { return $v.Trim() }
    }
    return $null
}

function Set-CachedEndpoint {
    param([string]$Endpoint)
    try {
        if (-not (Test-Path $script:CacheDir)) {
            New-Item -ItemType Directory -Path $script:CacheDir -Force | Out-Null
        }
        Set-Content -Path $script:CacheFile -Value $Endpoint -NoNewline -ErrorAction Stop
    } catch { }
}

function Get-LanIPv4 {
    try {
        $ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
               Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
               Select-Object -ExpandProperty IPAddress
        return ($ips -join ", ")
    } catch { return "" }
}

function Get-PhoneWifiIp {
    param([string]$DeviceSerial)
    $out = Adb @("-s", $DeviceSerial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0")
    if ($out -match "inet\s+(\d{1,3}(?:\.\d{1,3}){3})") { return $matches[1] }
    $route = Adb @("-s", $DeviceSerial, "shell", "ip", "route")
    if ($route -match "dev wlan0 .*src (\d{1,3}(?:\.\d{1,3}){3})") { return $matches[1] }
    return $null
}

function Test-PhoneLocked {
    param([string]$DeviceSerial)
    $w = Adb @("-s", $DeviceSerial, "shell", "dumpsys", "window")
    return ($w -match "isKeyguardShowing=true")
}

# --------------------------------------------------------------- discovery
function Try-Pair {
    param([string]$Endpoint, [string]$Code)
    Say "    pairing with $Endpoint" "DarkGray"
    $r = Adb @("pair", $Endpoint, $Code)
    if ($r -match "Successfully paired") {
        Ok "Paired with $Endpoint"
        return $true
    }
    if ($r) { Say "    $r" "DarkGray" }
    return $false
}

function Pair-Phone {
    param([string]$Code = "")
    # The pairing service has its own short-lived port: it exists only while
    # "Pair device with pairing code" is open, and it is not the port used to
    # connect afterwards. mDNS can still hold a record from an older dialog,
    # so try what was advertised, then ask for the address printed inside the
    # dialog itself. That address is always the right one.
    Warn "The phone is in pairing mode, but this PC is not paired yet."
    if ($DryRun) {
        Warn "Dry run: re-run without -DryRun to enter the pairing code."
        return $false
    }
    Say  "    Keep the 'Pair device with pairing code' dialog open while pairing;"
    Say  "    it closes if you leave Developer options or the screen locks."
    if ($Code) {
        $code = ($Code -replace "\s", "")
    } else {
        $code = Read-Host "    Enter the 6-digit code shown on the phone"
        if (-not $code) { return $false }
        $code = ($code -replace "\s", "")
    }

    # The pairing service may need a moment to be advertised after the dialog
    # opens, so give it a few short tries before asking for an address.
    $eps = @()
    for ($i = 0; $i -lt 5; $i++) {
        $eps = @((Get-MdnsEndpoints).Pair)
        if ($eps.Count -gt 0) { break }
        Start-Sleep -Milliseconds 700
    }
    foreach ($ep in $eps) {
        if (Try-Pair $ep $code) { return $true }
    }

    if ($eps.Count -gt 0) {
        # The address was fine, so the code was not - they are single use.
        $again = Read-Host "    That did not pair. New code from the dialog (empty = skip)"
        if ($again) {
            foreach ($ep in $eps) {
                if (Try-Pair $ep $again.Trim()) { return $true }
            }
        }
    }

    Say  "    Type the IP:port shown inside the pairing dialog"
    Say  "    (not the one at the top of the screen)."
    $manual = Read-Host "    Pairing address (e.g. 192.168.1.110:37123)"
    if (-not $manual) { return $false }
    $manual = $manual.Trim()
    if ($manual -notmatch ":\d+$") {
        Warn "That address has no port - it should look like 192.168.1.110:37123."
        return $false
    }
    if (Try-Pair $manual $code) { return $true }

    $again = Read-Host "    New code from the dialog (empty = stop)"
    if (-not $again) { return $false }
    return (Try-Pair $manual $again.Trim())
}

function Connect-AfterPair {
    Step "Connecting to the paired phone"
    for ($i = 0; $i -lt 8; $i++) {
        Start-Sleep -Milliseconds 900
        foreach ($c in (Get-MdnsEndpoints).Connect) {
            $s = Connect-Endpoint $c
            if ($s) { return $s }
        }
    }
    Warn "Could not detect the connect address automatically."
    Say  "    Type the IP:port at the top of the Wireless debugging screen"
    $manual = ""
    if (-not $DryRun) { $manual = Read-Host "    Connect address" }
    if (-not $manual) { return $null }
    return (Connect-Endpoint $manual.Trim())
}

function Find-Phone {
    $devs = @(Get-Devices | Where-Object { $_.State -eq "device" })

    if ($Serial) {
        $hit = $devs | Where-Object { $_.Serial -eq $Serial } | Select-Object -First 1
        if ($hit) { Ok "Using $($hit.Serial)"; return $hit.Serial }
        if (Test-WirelessSerial $Serial) {
            Say "    Trying the endpoint you gave me"
            $s = Connect-Endpoint $Serial
            if ($s) { Ok "Connected: $s"; return $s }
        }
        Die "No connected device with serial '$Serial'. Run: adb devices"
    }

    if ($Usb) {
        $usbDev = $devs | Where-Object { -not (Test-WirelessSerial $_.Serial) } | Select-Object -First 1
        if ($usbDev) { Ok "USB: $($usbDev.Serial)"; return $usbDev.Serial }
        Warn "No USB device found. Plug in a data cable and enable USB debugging."
        return $null
    }

    # 1. a phone that is already connected over Wi-Fi
    $w = $devs | Where-Object { Test-WirelessSerial $_.Serial } | Select-Object -First 1
    if ($w) { Ok "Already connected: $($w.Serial)"; return $w.Serial }

    # 2. mDNS (wireless debugging advertises the current port)
    Step "Looking for the phone on this network (mDNS)"
    $eps = $null
    for ($i = 0; $i -lt 5; $i++) {
        $eps = Get-MdnsEndpoints
        if ($eps.Connect.Count -gt 0 -or $eps.Pair.Count -gt 0) { break }
        Start-Sleep -Milliseconds 800
    }
    foreach ($ep in $eps.Connect) {
        Ok "Found: $ep"
        $s = Connect-Endpoint $ep
        if ($s) { return $s }
    }
    if ($eps.Pair.Count -gt 0) {
        if (Pair-Phone) {
            $s = Connect-AfterPair
            if ($s) { return $s }
        }
    }

    # 3. the last endpoint that worked
    $cached = Get-CachedEndpoint
    if ($cached) {
        Step "Trying the last known endpoint"
        $s = Connect-Endpoint $cached
        if ($s) { return $s }
        $cachedIp = ($cached -split ":")[0]
        if ($cachedIp -match "^\d{1,3}(\.\d{1,3}){3}$") {
            $s = Connect-Endpoint "${cachedIp}:5555"
            if ($s) { return $s }
        }
    }

    # 4. USB fallback
    $devs = @(Get-Devices | Where-Object { $_.State -eq "device" })
    $usbDev = $devs | Where-Object { -not (Test-WirelessSerial $_.Serial) } | Select-Object -First 1
    if ($usbDev) { Ok "Falling back to USB: $($usbDev.Serial)"; return $usbDev.Serial }

    # 5. adb may have cached a wrong mDNS answer; reset once and rescan
    Step "Nothing yet - restarting the adb server and scanning again"
    Adb @("kill-server") | Out-Null
    Adb @("start-server") | Out-Null
    Start-Sleep -Milliseconds 1200
    for ($i = 0; $i -lt 5; $i++) {
        $eps = Get-MdnsEndpoints
        foreach ($ep in $eps.Connect) {
            Ok "Found: $ep"
            $s = Connect-Endpoint $ep
            if ($s) { return $s }
        }
        if ($eps.Connect.Count -gt 0) { break }
        Start-Sleep -Milliseconds 800
    }

    $devs = @(Get-Devices | Where-Object { $_.State -eq "device" })
    $usbDev = $devs | Where-Object { -not (Test-WirelessSerial $_.Serial) } | Select-Object -First 1
    if ($usbDev) { Ok "Falling back to USB: $($usbDev.Serial)"; return $usbDev.Serial }

    # The phone can be on the network and still refuse this PC - that is what
    # happens after "Forget" on the phone. Android only accepts a new pairing,
    # and its pairing service exists only while the dialog is open. Wait for
    # the user instead of exiting and making them guess.
    if (-not $DryRun) {
        Warn "Nothing connected yet. If you removed this PC on the phone ('Forget'),"
        Say  "    open Wireless debugging > Pair device with pairing code and keep"
        Say  "    that dialog open. Press Enter to scan, or paste the 6-digit code"
        Say  "    straight away (q = quit)."
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            $answer = Read-Host "    Rescan / code"
            $answer = $answer.Trim()
            if ($answer -eq "q") { break }
            $preCode = ""
            if ($answer -match "^\d{6}$") { $preCode = $answer }
            $eps = Get-MdnsEndpoints
            foreach ($ep in $eps.Connect) {
                $s = Connect-Endpoint $ep
                if ($s) { return $s }
            }
            if ($eps.Pair.Count -gt 0 -and (Pair-Phone -Code $preCode)) {
                $s = Connect-AfterPair
                if ($s) { return $s }
            }
            if ($attempt -lt 3) { Warn "Still nothing. Is the pairing dialog open?" }
        }
    }

    return $null
}

# --------------------------------------------------------------- main
Step "Looking for scrcpy and adb"
$script:Scrcpy = Resolve-Scrcpy
$script:Adb = Resolve-Adb

if (-not $script:Scrcpy) {
    Warn "scrcpy was not found."
    Say "    Install it with:  winget install Genymobile.scrcpy" "Yellow"
    Say "    Or download:      https://github.com/Genymobile/scrcpy/releases" "Yellow"
    exit 1
}
if (-not $script:Adb) {
    Warn "adb was not found."
    Say "    Install it with:  winget install Genymobile.scrcpy" "Yellow"
    Say "    (scrcpy bundles adb)  or:  winget install Google.PlatformTools" "Yellow"
    exit 1
}
Ok "scrcpy : $script:Scrcpy"
Ok "adb    : $script:Adb"

Step "Starting the adb server"
Adb @("start-server") | Out-Null

$device = Find-Phone

if (-not $device) {
    if ($Usb) {
        Die "No USB device found. Check the cable (it must carry data) and USB debugging."
    }
    Warn "No phone found over Wi-Fi or USB."
    Warn "  - Enable Developer options > USB debugging / Wireless debugging"
    Warn "  - Phone and laptop must be on the same Wi-Fi (router AP isolation OFF)"
    $lan = Get-LanIPv4
    if ($lan) { Warn "  - This laptop right now: $lan" }
    if ($DryRun) { Warn "Dry run: no phone to show."; exit 0 }
    Say ""
    $manual = Read-Host "    Type IP:port from the top of the Wireless debugging screen (empty = quit)"
    if (-not $manual) { exit 1 }
    $device = Connect-Endpoint $manual.Trim()
    if (-not $device) { Die "Could not connect to $manual" }
}

# USB -> Wi-Fi, on request
if ($Wireless -and -not (Test-WirelessSerial $device)) {
    Step "Switching the phone to Wi-Fi"
    $wifiIp = Get-PhoneWifiIp $device
    if (-not $wifiIp) {
        Warn "The phone has no Wi-Fi address (is Wi-Fi on?) - staying on USB."
    } else {
        Ok "Phone Wi-Fi address: $wifiIp"
        Adb @("-s", $device, "tcpip", "5555") | Out-Null
        Start-Sleep -Milliseconds 2000
        $s = Connect-Endpoint "${wifiIp}:5555"
        if ($s) {
            $device = $s
            Ok "Now running over Wi-Fi - you can unplug the cable."
        } else {
            Warn "Wi-Fi connect failed - keeping the USB link."
            Adb @("-s", $device, "usb") | Out-Null
        }
    }
}

if ($device -match ":\d+$") { Set-CachedEndpoint $device }

if ($ScreenOff -and (Test-PhoneLocked $device)) {
    Warn "The phone is locked right now - scrcpy will show its lock screen."
    Say  "    Unlock it in the window (PIN/pattern), then press Alt+O to"
    Say  "    turn the phone display off again; it stays unlocked."
}

$argList = @("-s", $device)
foreach ($a in ($Options -split "\s+")) { if ($a) { $argList += $a } }

if ($ScreenOff) {
    # Older scrcpy builds lack some of these flags, so only add what this
    # build understands instead of failing with "unknown option".
    $helpText = ""
    try { $helpText = (& $script:Scrcpy --help 2>&1 | Out-String) } catch { }
    $argList += "--turn-screen-off"
    if ($helpText -match "--power-off-on-close") { $argList += "--power-off-on-close" }
}

$cmdLine = "$script:Scrcpy $($argList -join ' ')"

if ($DryRun) {
    Step "Dry run (nothing launched)"
    Ok "would open scrcpy on: $device"
    Say "    $cmdLine" "DarkGray"
    exit 0
}

Step "Starting scrcpy on $device"
Say "    $cmdLine" "DarkGray"
Say "    (close the phone window to stop)"
Say ""

# Android's own screen timeout (often 5 minutes) would put the phone to sleep
# and show the lock screen mid-session - even when the display is off. Raise it
# here so it works no matter when the phone is unlocked, then put it back.
$origTimeout = $null
if ($ScreenOff) {
    $origTimeout = Adb @("-s", $device, "shell", "settings", "get", "system", "screen_off_timeout")
    if ($origTimeout -match "^\d+$" -and [int64]$origTimeout -lt 86400000) {
        Adb @("-s", $device, "shell", "settings", "put", "system", "screen_off_timeout", "86400000") | Out-Null
        Say "    screen timeout raised for this session (was $origTimeout ms)" "DarkGray"
    } else {
        $origTimeout = $null
    }
}

$prev = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try { & $script:Scrcpy @argList }
finally {
    $ErrorActionPreference = $prev
    if ($origTimeout) {
        Adb @("-s", $device, "shell", "settings", "put", "system", "screen_off_timeout", $origTimeout) | Out-Null
    }
}

if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
    Die "scrcpy exited with code $LASTEXITCODE"
}
