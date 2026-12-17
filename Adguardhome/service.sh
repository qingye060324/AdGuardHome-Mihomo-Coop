#!/system/bin/sh
CTL="/data/adb/agh/scripts/agh.sh"
find /data/adb/modules/AdGuardHome /data/adb/agh/scripts -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null
(
    w=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$w" -lt 60 ]; do
        sleep 1
        w=$((w + 1))
    done
    "$CTL" start
    "$CTL" apply
    "$CTL" watch </dev/null >/dev/null 2>&1 &
) </dev/null >/dev/null 2>&1 &
