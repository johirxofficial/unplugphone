#!/usr/bin/env bash
# UnplugPhone - use your Android phone from your laptop.
#
# A small, zero-config launcher for scrcpy. macOS / Linux version.
# On Windows use unplugphone.ps1 or unplugphone.bat.
#
# Requires: bash 3.2+, scrcpy, adb.

set -u

APP="unplugphone"
VERSION="1.0.1"

CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/unplugphone"
CACHE_FILE="$CACHE_DIR/last-endpoint"

SCRCPY=""
ADB=""

USB=0
WIRELESS=0
SCREEN_OFF=0
DRY_RUN=0
SERIAL=""
EXTRA_OPTS="--max-size=1600 --max-fps=60"
DEVICE=""

# ---------------------------------------------------------------- colours
if [ -t 1 ]; then
    C_RESET=$'\033[0m'
    C_DIM=$'\033[2m'
    C_CYAN=$'\033[36m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m'
else
    C_RESET=""; C_DIM=""; C_CYAN=""; C_GREEN=""; C_YELLOW=""; C_RED=""
fi

say()  { printf '%s\n' "$*"; }
dim()  { printf '    %s%s%s\n' "$C_DIM" "$*" "$C_RESET"; }
step() { printf '\n%s[*] %s%s\n' "$C_CYAN" "$*" "$C_RESET"; }
ok()   { printf '    %s[+] %s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
warn() { printf '    %s[!] %s%s\n' "$C_YELLOW" "$*" "$C_RESET"; }
die()  { printf '    %s[x] %s%s\n' "$C_RED" "$*" "$C_RESET" >&2; exit 1; }

show_help() {
    cat <<EOF
$APP $VERSION - use your Android phone from your laptop

USAGE
  ./unplugphone.sh [options]

OPTIONS
  --usb                Only use a USB-connected phone.
  --wireless           Switch a USB phone to Wi-Fi (adb tcpip 5555), then start.
  --screen-off         Phone display off, laptop keeps working. If the lock
                       screen appears, unlock it in the window and press Alt+O.
  --serial <id>        Use a specific adb serial (e.g. R58NA4JSGNH or 1.2.3.4:5555).
  --options "<args>"   Extra scrcpy arguments.
                       Default: --max-size=1600 --max-fps=60
  --dry-run            Show the phone and command, do not launch.
  --version            Print the version.
  --help               Show this help.

EXAMPLES
  ./unplugphone.sh
  ./unplugphone.sh --screen-off
  ./unplugphone.sh --wireless
  ./unplugphone.sh --usb --dry-run

PHONE SETUP
  Settings > About phone > tap "Build number" 7 times
  Developer options > USB debugging (and Wireless debugging for Wi-Fi)

DOCS
  https://github.com/johirxofficial/unplugphone
EOF
}

# ------------------------------------------------------------------ tools
resolve_scrcpy() {
    if [ -n "${SCRCPY_BIN:-}" ] && [ -x "$SCRCPY_BIN" ]; then
        printf '%s\n' "$SCRCPY_BIN"; return 0
    fi
    if command -v scrcpy >/dev/null 2>&1; then
        command -v scrcpy; return 0
    fi
    local p
    for p in /opt/homebrew/bin/scrcpy /usr/local/bin/scrcpy /usr/bin/scrcpy "$HOME/scrcpy/scrcpy"; do
        if [ -x "$p" ]; then printf '%s\n' "$p"; return 0; fi
    done
    return 1
}

resolve_adb() {
    local p
    if [ -n "$SCRCPY" ]; then
        p="$(dirname "$SCRCPY")/adb"
        if [ -x "$p" ]; then printf '%s\n' "$p"; return 0; fi
    fi
    if command -v adb >/dev/null 2>&1; then
        command -v adb; return 0
    fi
    for p in \
        "$HOME/Library/Android/sdk/platform-tools/adb" \
        "$HOME/Android/Sdk/platform-tools/adb" \
        "/usr/lib/android-sdk/platform-tools/adb" \
        "/usr/local/bin/adb" \
        "/opt/homebrew/bin/adb"; do
        if [ -x "$p" ]; then printf '%s\n' "$p"; return 0; fi
    done
    return 1
}

adbq() { "$ADB" "$@" 2>&1 | tr -d '\r'; }

# -------------------------------------------------------------- adb state
list_devices() {
    adbq devices | awk 'NR > 1 && NF >= 2 && ($2 == "device" || $2 == "unauthorized" || $2 == "offline") { print $1 "\t" $2 }'
}

is_wireless() {
    case "$1" in
        *:[0-9]*|*._adb-tls-connect._tcp) return 0 ;;
    esac
    return 1
}

device_state() {
    list_devices | awk -v s="$1" '$1 == s { print $2; exit }'
}

tcp_open() {
    # adb connect can sit for ~20 s on an unreachable endpoint (phone asleep,
    # Wi-Fi off). A quick TCP probe keeps the scan responsive.
    local ep="$1" host port pid killer rc
    case "$ep" in
        *:[0-9]*) ;;
        *) return 0 ;;
    esac
    host="${ep%:*}"
    port="${ep##*:}"
    if command -v nc >/dev/null 2>&1; then
        nc -z -w 1 "$host" "$port" >/dev/null 2>&1
        return $?
    fi
    # No nc: use bash's /dev/tcp with a one-second killer as the timeout.
    ( exec 3<>"/dev/tcp/$host/$port" ) >/dev/null 2>&1 &
    pid=$!
    ( sleep 1; kill -9 "$pid" 2>/dev/null ) >/dev/null 2>&1 &
    killer=$!
    wait "$pid" 2>/dev/null
    rc=$?
    kill -9 "$killer" 2>/dev/null
    wait "$killer" 2>/dev/null
    return $rc
}

connect_endpoint() {
    local ep="$1" state
    [ -z "$ep" ] && return 1
    if ! tcp_open "$ep"; then
        dim "no answer on $ep"
        return 1
    fi
    local out
    out="$(adbq connect "$ep")"
    [ -n "$out" ] && dim "$out"
    local i=0
    while [ $i -lt 3 ]; do
        state="$(device_state "$ep")"
        case "$state" in
            device) return 0 ;;
            unauthorized)
                warn "The phone is unauthorized - unlock it and tap 'Allow'."
                return 1 ;;
        esac
        sleep 0.7
        i=$((i + 1))
    done
    adbq disconnect "$ep" >/dev/null
    return 1
}

collect_mdns() {
    # One query. Callers retry while they wait for a service to appear, so
    # this must not loop on its own - that multiplies the wait badly.
    MDNS_CONNECT=""
    MDNS_PAIR=""
    local out line ep
    out="$(adbq mdns services)"
    while IFS= read -r line; do
        ep="$(printf '%s' "$line" | grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}:[0-9]+' | head -n 1)"
        [ -z "$ep" ] && continue
        case "$line" in
            *_adb-tls-connect*)
                case " $MDNS_CONNECT " in
                    *" $ep "*) ;;
                    *) MDNS_CONNECT="$MDNS_CONNECT $ep" ;;
                esac ;;
            *_adb-tls-pairing*)
                case " $MDNS_PAIR " in
                    *" $ep "*) ;;
                    *) MDNS_PAIR="$MDNS_PAIR $ep" ;;
                esac ;;
        esac
    done <<EOF
$out
EOF
}

try_pair() {
    local ep="$1" code="$2" r
    dim "pairing with $ep"
    r="$(adbq pair "$ep" "$code")"
    case "$r" in
        *"Successfully paired"*) ok "Paired with $ep"; return 0 ;;
    esac
    [ -n "$r" ] && dim "$r"
    return 1
}

pair_phone() {
    # The pairing service has its own short-lived port: it exists only while
    # "Pair device with pairing code" is open, and it is not the port used to
    # connect afterwards. mDNS can still hold a record from an older dialog,
    # so try what was advertised, then ask for the address printed inside the
    # dialog itself.
    local code="${1:-}" ep manual="" again=""
    warn "The phone is in pairing mode, but this machine is not paired yet."
    if [ "$DRY_RUN" -eq 1 ]; then
        warn "Dry run: re-run without --dry-run to enter the pairing code."
        return 1
    fi
    say  "    Keep the 'Pair device with pairing code' dialog open while pairing;"
    say  "    it closes if you leave Developer options or the screen locks."
    if [ -z "$code" ]; then
        printf '    Enter the 6-digit code shown on the phone: '
        read -r code || true
        [ -z "$code" ] && return 1
    fi
    code="$(printf '%s' "$code" | tr -d ' ')"

    # The pairing service may need a moment to be advertised after the dialog
    # opens, so give it a few short tries before asking for an address.
    if [ -z "$MDNS_PAIR" ]; then
        local w=0
        while [ $w -lt 5 ]; do
            collect_mdns
            [ -n "$MDNS_PAIR" ] && break
            sleep 0.7
            w=$((w + 1))
        done
    fi
    for ep in $MDNS_PAIR; do
        try_pair "$ep" "$code" && return 0
    done

    if [ -n "$MDNS_PAIR" ]; then
        # The address was fine, so the code was not - they are single use.
        printf '    That did not pair. New code from the dialog (empty = skip): '
        read -r again || true
        if [ -n "$again" ]; then
            for ep in $MDNS_PAIR; do
                try_pair "$ep" "$(printf '%s' "$again" | tr -d ' ')" && return 0
            done
        fi
    fi

    say  "    Type the IP:port shown inside the pairing dialog"
    say  "    (not the one at the top of the screen)."
    printf '    Pairing address (e.g. 192.168.1.110:37123): '
    read -r manual || true
    [ -z "$manual" ] && return 1
    case "$manual" in
        *:[0-9]*) ;;
        *) warn "That address has no port."; return 1 ;;
    esac
    try_pair "$manual" "$code" && return 0

    printf '    New code from the dialog (empty = stop): '
    read -r again || true
    [ -z "$again" ] && return 1
    try_pair "$manual" "$(printf '%s' "$again" | tr -d ' ')"
}

connect_after_pair() {
    local i=0 manual="" ep
    step "Connecting to the paired phone"
    while [ $i -lt 8 ]; do
        sleep 0.9
        collect_mdns
        for ep in $MDNS_CONNECT; do
            if connect_endpoint "$ep"; then
                DEVICE="$ep"
                return 0
            fi
        done
        i=$((i + 1))
    done
    warn "Could not detect the connect address automatically."
    say  "    Type the IP:port at the top of the Wireless debugging screen"
    printf '    Connect address: '
    [ "$DRY_RUN" -eq 1 ] && return 1
    read -r manual || true
    [ -z "$manual" ] && return 1
    if connect_endpoint "$manual"; then
        DEVICE="$manual"
        return 0
    fi
    return 1
}

cached_endpoint() {
    if [ -f "$CACHE_FILE" ]; then
        local v
        v="$(tr -d ' \r\n' < "$CACHE_FILE")"
        [ -n "$v" ] && printf '%s\n' "$v"
    fi
}

cache_endpoint() {
    mkdir -p "$CACHE_DIR" 2>/dev/null || return 0
    printf '%s' "$1" > "$CACHE_FILE" 2>/dev/null || true
}

lan_ip() {
    if command -v ip >/dev/null 2>&1; then
        ip -4 addr show 2>/dev/null | awk '/inet / && $2 !~ /^127\./ { sub(/\/.*/, "", $2); printf "%s ", $2 }'
    elif command -v ifconfig >/dev/null 2>&1; then
        ifconfig 2>/dev/null | awk '/inet / && $2 != "127.0.0.1" { printf "%s ", $2 }'
    fi
}

phone_wifi_ip() {
    local out
    out="$(adbq -s "$1" shell ip -f inet addr show wlan0 2>/dev/null)"
    printf '%s' "$out" | grep -oE 'inet [0-9]{1,3}(\.[0-9]{1,3}){3}' | head -n 1 | awk '{ print $2 }'
}

phone_locked() {
    adbq -s "$1" shell dumpsys window 2>/dev/null | grep -q 'isKeyguardShowing=true'
}

# ------------------------------------------------------------- discovery
find_phone() {
    local devs w hit ep cached ip usbdev
    devs="$(list_devices | awk '$2 == "device" { print $1 }')"

    if [ -n "$SERIAL" ]; then
        if printf '%s\n' "$devs" | grep -qxF "$SERIAL"; then
            ok "Using $SERIAL"
            DEVICE="$SERIAL"
            return 0
        fi
        if is_wireless "$SERIAL"; then
            say "    Trying the endpoint you gave me"
            if connect_endpoint "$SERIAL"; then
                ok "Connected: $SERIAL"
                DEVICE="$SERIAL"
                return 0
            fi
        fi
        die "No connected device with serial '$SERIAL'. Run: adb devices"
    fi

    if [ "$USB" -eq 1 ]; then
        for w in $devs; do
            if ! is_wireless "$w"; then
                ok "USB: $w"
                DEVICE="$w"
                return 0
            fi
        done
        warn "No USB device found. Plug in a data cable and enable USB debugging."
        return 1
    fi

    # 1. a phone that is already connected over Wi-Fi
    for w in $devs; do
        if is_wireless "$w"; then
            ok "Already connected: $w"
            DEVICE="$w"
            return 0
        fi
    done

    # 2. mDNS (wireless debugging advertises the current port)
    step "Looking for the phone on this network (mDNS)"
    local scan=0
    while [ $scan -lt 5 ]; do
        collect_mdns
        if [ -n "$MDNS_CONNECT" ] || [ -n "$MDNS_PAIR" ]; then break; fi
        sleep 0.8
        scan=$((scan + 1))
    done
    for ep in $MDNS_CONNECT; do
        ok "Found: $ep"
        if connect_endpoint "$ep"; then
            DEVICE="$ep"
            return 0
        fi
    done
    if [ -n "$MDNS_PAIR" ] && pair_phone; then
        connect_after_pair && return 0
    fi

    # 3. the last endpoint that worked
    cached="$(cached_endpoint)"
    if [ -n "$cached" ]; then
        step "Trying the last known endpoint"
        if connect_endpoint "$cached"; then
            DEVICE="$cached"
            return 0
        fi
        ip="${cached%%:*}"
        case "$ip" in
            *[!0-9.]*|"") ;;
            *)
                if connect_endpoint "${ip}:5555"; then
                    DEVICE="${ip}:5555"
                    return 0
                fi ;;
        esac
    fi

    # 4. USB fallback
    for w in $devs; do
        if ! is_wireless "$w"; then
            ok "Falling back to USB: $w"
            DEVICE="$w"
            return 0
        fi
    done

    # 5. adb may have cached a wrong mDNS answer; reset once and rescan
    step "Nothing yet - restarting the adb server and scanning again"
    adbq kill-server >/dev/null
    adbq start-server >/dev/null
    sleep 1.2
    local i=0
    while [ $i -lt 5 ]; do
        collect_mdns
        for ep in $MDNS_CONNECT; do
            ok "Found: $ep"
            if connect_endpoint "$ep"; then
                DEVICE="$ep"
                return 0
            fi
        done
        [ -n "$MDNS_CONNECT" ] && break
        sleep 0.8
        i=$((i + 1))
    done

    devs="$(list_devices | awk '$2 == "device" { print $1 }')"
    for w in $devs; do
        if ! is_wireless "$w"; then
            ok "Falling back to USB: $w"
            DEVICE="$w"
            return 0
        fi
    done

    # The phone can be on the network and still refuse this machine - that is
    # what happens after "Forget" on the phone. Android only accepts a new
    # pairing, and its pairing service exists only while the dialog is open.
    if [ "$DRY_RUN" -eq 0 ]; then
        warn "Nothing connected yet. If you removed this machine on the phone ('Forget'),"
        say  "    open Wireless debugging > Pair device with pairing code and keep"
        say  "    that dialog open. Press Enter to scan, or paste the 6-digit code"
        say  "    straight away (q = quit)."
        local attempt=1 answer="" ep pre=""
        while [ $attempt -le 3 ]; do
            printf '    Rescan / code: '
            read -r answer || true
            [ "$answer" = "q" ] && break
            pre=""
            if printf '%s' "$answer" | grep -qE '^[0-9]{6}$'; then pre="$answer"; fi
            collect_mdns
            for ep in $MDNS_CONNECT; do
                if connect_endpoint "$ep"; then
                    DEVICE="$ep"
                    return 0
                fi
            done
            if [ -n "$MDNS_PAIR" ] && pair_phone "$pre"; then
                connect_after_pair && return 0
            fi
            [ $attempt -lt 3 ] && warn "Still nothing. Is the pairing dialog open?"
            attempt=$((attempt + 1))
        done
    fi

    return 1
}

# ------------------------------------------------------------------- main
while [ $# -gt 0 ]; do
    case "$1" in
        --usb)          USB=1 ;;
        --wireless)     WIRELESS=1 ;;
        --screen-off)   SCREEN_OFF=1 ;;
        --dry-run)      DRY_RUN=1 ;;
        --serial)       SERIAL="${2:-}"; shift ;;
        --serial=*)     SERIAL="${1#*=}" ;;
        --options)      EXTRA_OPTS="${2:-}"; shift ;;
        --options=*)    EXTRA_OPTS="${1#*=}" ;;
        -h|--help)      show_help; exit 0 ;;
        -v|--version)   printf '%s %s\n' "$APP" "$VERSION"; exit 0 ;;
        *)              die "Unknown option: $1 (try --help)" ;;
    esac
    shift
done

step "Looking for scrcpy and adb"
SCRCPY="$(resolve_scrcpy || true)"
ADB="$(resolve_adb || true)"

if [ -z "$SCRCPY" ]; then
    warn "scrcpy was not found."
    say "    Install it with:  brew install scrcpy        (macOS)"
    say "                      sudo apt install scrcpy     (Debian/Ubuntu)"
    say "                      sudo pacman -S scrcpy       (Arch)"
    say "    Or download:      https://github.com/Genymobile/scrcpy/releases"
    exit 1
fi
if [ -z "$ADB" ]; then
    warn "adb was not found."
    say "    Install it with:  sudo apt install android-tools-adb   (Debian/Ubuntu)"
    say "                      brew install android-platform-tools  (macOS)"
    exit 1
fi
ok "scrcpy : $SCRCPY"
ok "adb    : $ADB"

step "Starting the adb server"
adbq start-server >/dev/null

if ! find_phone; then
    if [ "$USB" -eq 1 ]; then
        die "No USB device found. Check the cable (it must carry data) and USB debugging."
    fi
    warn "No phone found over Wi-Fi or USB."
    warn "  - Enable Developer options > USB debugging / Wireless debugging"
    warn "  - Phone and laptop must be on the same Wi-Fi (router AP isolation OFF)"
    local_lan="$(lan_ip)"
    [ -n "$local_lan" ] && warn "  - This laptop right now: $local_lan"
    if [ "$DRY_RUN" -eq 1 ]; then
        warn "Dry run: no phone to show."
        exit 0
    fi
    say ""
    printf '    Type IP:port from the top of the Wireless debugging screen (empty = quit): '
    manual=""
    read -r manual || true
    [ -z "$manual" ] && exit 1
    connect_endpoint "$manual" || die "Could not connect to $manual"
    DEVICE="$manual"
fi

# USB -> Wi-Fi, on request
if [ "$WIRELESS" -eq 1 ] && ! is_wireless "$DEVICE"; then
    step "Switching the phone to Wi-Fi"
    wifi_ip="$(phone_wifi_ip "$DEVICE")"
    if [ -z "$wifi_ip" ]; then
        warn "The phone has no Wi-Fi address (is Wi-Fi on?) - staying on USB."
    else
        ok "Phone Wi-Fi address: $wifi_ip"
        adbq -s "$DEVICE" tcpip 5555 >/dev/null
        sleep 2
        if connect_endpoint "${wifi_ip}:5555"; then
            DEVICE="${wifi_ip}:5555"
            ok "Now running over Wi-Fi - you can unplug the cable."
        else
            warn "Wi-Fi connect failed - keeping the USB link."
            adbq -s "$DEVICE" usb >/dev/null
        fi
    fi
fi

if is_wireless "$DEVICE"; then
    case "$DEVICE" in
        *:[0-9]*) cache_endpoint "$DEVICE" ;;
    esac
fi

if [ "$SCREEN_OFF" -eq 1 ] && phone_locked "$DEVICE"; then
    warn "The phone is locked right now - scrcpy will show its lock screen."
    say  "    Unlock it in the window (PIN/pattern), then press Alt+O to"
    say  "    turn the phone display off again; it stays unlocked."
fi

HELP_TEXT="$("$SCRCPY" --help 2>&1 || true)"
supports() { printf '%s' "$HELP_TEXT" | grep -q -- "$1"; }

ARGS=(-s "$DEVICE")
for a in $EXTRA_OPTS; do ARGS+=("$a"); done
if [ "$SCREEN_OFF" -eq 1 ]; then
    ARGS+=(--turn-screen-off)
    supports "--power-off-on-close" && ARGS+=(--power-off-on-close)
fi

if [ "$DRY_RUN" -eq 1 ]; then
    step "Dry run (nothing launched)"
    ok "would open scrcpy on: $DEVICE"
    dim "$SCRCPY ${ARGS[*]}"
    exit 0
fi

step "Starting scrcpy on $DEVICE"
dim "$SCRCPY ${ARGS[*]}"
say "    (close the phone window to stop)"
say ""

# Android's own screen timeout (often 5 minutes) would put the phone to sleep
# and show the lock screen mid-session - even when the display is off. Raise it
# here so it works no matter when the phone is unlocked, then put it back.
ORIG_TIMEOUT=""
restore_timeout() {
    if [ -n "$ORIG_TIMEOUT" ]; then
        "$ADB" -s "$DEVICE" shell settings put system screen_off_timeout "$ORIG_TIMEOUT" >/dev/null 2>&1 || true
        ORIG_TIMEOUT=""
    fi
}
trap restore_timeout EXIT

if [ "$SCREEN_OFF" -eq 1 ]; then
    ORIG_TIMEOUT="$(adbq -s "$DEVICE" shell settings get system screen_off_timeout | tr -d ' \r\n')"
    case "$ORIG_TIMEOUT" in
        ''|*[!0-9]*)
            ORIG_TIMEOUT="" ;;
        *)
            if [ "$ORIG_TIMEOUT" -lt 86400000 ]; then
                adbq -s "$DEVICE" shell settings put system screen_off_timeout 86400000 >/dev/null
                dim "screen timeout raised for this session (was $ORIG_TIMEOUT ms)"
            else
                ORIG_TIMEOUT=""
            fi ;;
    esac
fi

"$SCRCPY" "${ARGS[@]}"
rc=$?
restore_timeout
if [ "$rc" -ne 0 ]; then
    die "scrcpy exited with code $rc"
fi
