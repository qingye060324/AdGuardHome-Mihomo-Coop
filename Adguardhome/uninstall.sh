#!/system/bin/sh
AGH_DIR="/data/adb/agh"
MOD_DIR="/data/adb/modules/AdGuardHome"

for p in /proc/[0-9]*; do
  [ -r "$p/cmdline" ] || continue
  c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
  case "$c" in "$AGH_DIR/bin/AdGuardHome"*|*"$AGH_DIR/scripts/"*|*inotifyd*agh.sh*) kill -9 "${p#/proc/}" 2>/dev/null ;; esac
done

for spec in "iptables -t nat OUTPUT ADGUARD" "iptables -t filter OUTPUT ADGUARD_PROTECT" \
            "ip6tables -t filter INPUT AGH_V6_IN" "ip6tables -t filter OUTPUT AGH_V6_OUT" \
            "ip6tables -t filter OUTPUT ADGUARD6" "iptables -t filter OUTPUT AGH_SNI" \
            "ip6tables -t filter OUTPUT AGH_SNI"; do
  set -- $spec
  while "$1" -w 2 -t "$2" -D "$3" -j "$4" 2>/dev/null; do :; done
  "$1" -w 2 -t "$2" -F "$4" 2>/dev/null
  "$1" -w 2 -t "$2" -X "$4" 2>/dev/null
done

find "$AGH_DIR/scripts" "$MOD_DIR" -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null
rm -rf "$AGH_DIR" "$MOD_DIR"
