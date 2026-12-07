#!/system/bin/sh
CTL="/data/adb/agh/scripts/agh.sh"
find /data/adb/modules/AdGuardHome /data/adb/agh/scripts -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null
"$CTL" start
"$CTL" apply
"$CTL" watch </dev/null >/dev/null 2>&1 &
(sleep 15 && "$CTL" mrs >/dev/null 2>&1) &
