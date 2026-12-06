#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/box_bll/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"

SCRIPT_DIR="/data/adb/agh/scripts"
ADGPATH="/data/adb/modules/AdGuardHome"
AGH_DIR="/data/adb/agh"
BIN_DIR="$AGH_DIR/bin"
MAIN_LOG="$AGH_DIR/agh.log"

AGH_TZ="$(getprop persist.sys.timezone)"
[ -n "$AGH_TZ" ] && export TZ="$AGH_TZ"

find "$ADGPATH" "$SCRIPT_DIR" -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null

agh_running() {
    for p in /proc/[0-9]*; do
        c=
        IFS= read -r c < "$p/cmdline" 2>/dev/null
        case "$c" in
            "$BIN_DIR/AdGuardHome"*) return 0 ;;
        esac
    done
    return 1
}

start_agh_proc() {
    export SSL_CERT_DIR="/system/etc/security/cacerts/"
    if [ -x "/data/adb/ksu/bin/busybox" ]; then
        /data/adb/ksu/bin/busybox nsenter -G 9000 -t 1 "$BIN_DIR/AdGuardHome" -c "$BIN_DIR/AdGuardHome.yaml" -w "$BIN_DIR" --no-check-update --crash-log "$AGH_DIR/crash.log" --logfile discard >/dev/null 2>&1 &
    elif [ -x "/data/adb/box_bll/bin/busybox" ]; then
        /data/adb/box_bll/bin/busybox setuidgid 0:9000 "$BIN_DIR/AdGuardHome" -c "$BIN_DIR/AdGuardHome.yaml" -w "$BIN_DIR" --no-check-update --crash-log "$AGH_DIR/crash.log" --logfile discard >/dev/null 2>&1 &
    else
        busybox setuidgid 0:9000 "$BIN_DIR/AdGuardHome" -c "$BIN_DIR/AdGuardHome.yaml" -w "$BIN_DIR" --no-check-update --crash-log "$AGH_DIR/crash.log" --logfile discard >/dev/null 2>&1 &
    fi
}

if ! agh_running; then
    start_agh_proc
    sleep 1
    if agh_running; then
        echo "$(date '+%F %T') AdGuardHome 启动成功 (DNS: 127.0.0.1:5391, WebUI: 127.0.0.1:3000)。" >> "$MAIN_LOG"
    else
        echo "$(date '+%F %T') AdGuardHome 启动失败。" >> "$MAIN_LOG"
    fi
fi

[ -x "$SCRIPT_DIR/patch_surfing.sh" ] && "$SCRIPT_DIR/patch_surfing.sh" >/dev/null 2>&1
"$SCRIPT_DIR/iptables.sh" >/dev/null 2>&1 &
"$SCRIPT_DIR/NoAdsService.sh" >/dev/null 2>&1 &
(sleep 15 && "$SCRIPT_DIR/sync_mrs.sh" >/dev/null 2>&1) &

[ -f "$MAIN_LOG" ] && [ "$(wc -c < "$MAIN_LOG")" -ge 102400 ] && : > "$MAIN_LOG"
