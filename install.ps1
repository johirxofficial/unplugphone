# UnplugPhone - optional one-time setup for Windows.
# Installs scrcpy if missing and creates desktop shortcuts.
# Nothing is written outside your user profile.

$ErrorActionPreference = "Stop"

function Say  { param([string]$T) Write-Host $T }
function Ok   { param([string]$T) Write-Host "    [+] $T" -ForegroundColor Green }
function Warn { param([string]$T) Write-Host "    [!] $T" -ForegroundColor Yellow }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$bat  = Join-Path $here "unplugphone.bat"

Say ""
Say "UnplugPhone setup"
Say "-----------------"

# 1. scrcpy
$scrcpy = $null
$cmd = Get-Command scrcpy.exe -ErrorAction SilentlyContinue
if ($cmd) { $scrcpy = $cmd.Source }
if (-not $scrcpy -and $env:LOCALAPPDATA) {
    $root = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path $root) {
        $hit = Get-ChildItem $root -Directory -Filter "Genymobile.scrcpy*" -ErrorAction SilentlyContinue |
               ForEach-Object { Get-ChildItem $_.FullName -Recurse -Filter "scrcpy.exe" -ErrorAction SilentlyContinue } |
               Select-Object -First 1
        if ($hit) { $scrcpy = $hit.FullName }
    }
}

if ($scrcpy) {
    Ok "scrcpy already installed"
} else {
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        Warn "winget not found. Install scrcpy manually from:"
        Warn "  https://github.com/Genymobile/scrcpy/releases"
        exit 1
    }
    Say "    Installing scrcpy with winget ..."
    & winget install --id Genymobile.scrcpy -e --accept-source-agreements --accept-package-agreements
    if ($LASTEXITCODE -ne 0) { Warn "winget failed. Install scrcpy manually."; exit 1 }
    Ok "scrcpy installed"
}

# 2. desktop shortcuts
$ws = New-Object -ComObject WScript.Shell
$desktop = [Environment]::GetFolderPath("Desktop")

$shortcuts = @(
    @{ Name = "UnplugPhone.lnk";           Args = "" },
    @{ Name = "UnplugPhone (Screen Off).lnk"; Args = "-ScreenOff" },
    @{ Name = "UnplugPhone (USB).lnk";     Args = "-Usb" }
)

foreach ($s in $shortcuts) {
    $path = Join-Path $desktop $s.Name
    $lnk = $ws.CreateShortcut($path)
    $lnk.TargetPath = $bat
    $lnk.Arguments = $s.Args
    $lnk.WorkingDirectory = $here
    $lnk.IconLocation = "$env:SystemRoot\System32\shell32.dll,17"
    $lnk.Description = "Use your Android phone from this laptop"
    $lnk.Save()
    Ok "Shortcut: $($s.Name)"
}

Say ""
Say "Done. Double-click 'UnplugPhone' on your desktop."
Say ""
