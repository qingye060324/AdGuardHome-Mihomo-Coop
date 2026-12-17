#!/system/bin/sh
AGH_DIR="/data/adb/agh"
MOD_DIR="/data/adb/modules/AdGuardHome"
SURF_IPT="/data/adb/box_bll/scripts/box.iptables"

del_chain() {
  local cmd="$1" tbl="$2" hook="$3" ch="$4"
  while "$cmd" -w 2 -t "$tbl" -D "$hook" -j "$ch" 2>/dev/null; do :; done
  "$cmd" -w 2 -t "$tbl" -F "$ch" 2>/dev/null
  "$cmd" -w 2 -t "$tbl" -X "$ch" 2>/dev/null
}

for p in /proc/[0-9]*; do
  [ -r "$p/cmdline" ] || continue
  c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
  case "$c" in "$AGH_DIR/bin/AdGuardHome"*|*"$AGH_DIR/scripts/"*|*inotifyd*agh.sh*) kill -9 "${p#/proc/}" 2>/dev/null ;; esac
done

del_chain iptables  nat    OUTPUT ADGUARD
del_chain iptables  filter OUTPUT ADGUARD_PROTECT
del_chain ip6tables filter INPUT  AGH_V6_IN
del_chain ip6tables filter OUTPUT AGH_V6_OUT
del_chain ip6tables filter OUTPUT ADGUARD6
del_chain iptables  filter OUTPUT AGH_SNI
del_chain ip6tables filter OUTPUT AGH_SNI

if [ -f "$AGH_DIR/backup/box.iptables.pre_patch" ] && grep -q "AGH_COOP_V" "$SURF_IPT" 2>/dev/null; then
  cp -af "$AGH_DIR/backup/box.iptables.pre_patch" "$SURF_IPT" 2>/dev/null
  chown root:net_admin "$SURF_IPT" 2>/dev/null
  chmod 0711 "$SURF_IPT" 2>/dev/null
fi

find "$AGH_DIR/scripts" "$MOD_DIR" -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null
rm -rf "$AGH_DIR" "$MOD_DIR"
