#!/system/bin/sh
AGH_DIR="/data/adb/agh"
ADGPATH="/data/adb/modules/AdGuardHome"

# 1. 停止运行中的进程
while true; do
  found=0
  for p in /proc/[0-9]*; do
    IFS= read -r cmd < "$p/cmdline" 2>/dev/null
    case "$cmd" in
      "$AGH_DIR/bin/AdGuardHome"*|*"$AGH_DIR/scripts/"*)
        kill -9 "${p#/proc/}" 2>/dev/null
        found=1
        ;;
    esac
  done
  [ "$found" -eq 0 ] && break
  sleep 1
done

# 2. 清理本模块与旧版遗留的 iptables / ip6tables 规则
while iptables -w 2 -t nat -D OUTPUT -j ADGUARD 2>/dev/null; do :; done
iptables -w 2 -t nat -F ADGUARD 2>/dev/null
iptables -w 2 -t nat -X ADGUARD 2>/dev/null

while iptables -w 2 -t filter -D OUTPUT -j ADGUARD_PROTECT 2>/dev/null; do :; done
iptables -w 2 -t filter -F ADGUARD_PROTECT 2>/dev/null
iptables -w 2 -t filter -X ADGUARD_PROTECT 2>/dev/null

while ip6tables -w 2 -t filter -D OUTPUT -j ADGUARD6 2>/dev/null; do :; done
ip6tables -w 2 -t filter -F ADGUARD6 2>/dev/null
ip6tables -w 2 -t filter -X ADGUARD6 2>/dev/null

# 兼容清理原版遗留规则
while iptables -w 2 -t filter -D OUTPUT -j AGH_SNI 2>/dev/null; do :; done
iptables -w 2 -t filter -F AGH_SNI 2>/dev/null
iptables -w 2 -t filter -X AGH_SNI 2>/dev/null
while ip6tables -w 2 -t filter -D OUTPUT -j AGH_SNI 2>/dev/null; do :; done
ip6tables -w 2 -t filter -F AGH_SNI 2>/dev/null
ip6tables -w 2 -t filter -X AGH_SNI 2>/dev/null
while iptables -w 2 -D OUTPUT -p tcp --dport 853 -j REJECT 2>/dev/null; do :; done
while iptables -w 2 -D OUTPUT -p udp --dport 853 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null; do :; done
while iptables -w 2 -D OUTPUT -p udp --dport 443 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null; do :; done
while ip6tables -w 2 -D OUTPUT -p tcp --dport 853 -j REJECT 2>/dev/null; do :; done
while ip6tables -w 2 -D OUTPUT -p udp --dport 853 -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null; do :; done
while ip6tables -w 2 -D OUTPUT -p tcp --dport 53 -j REJECT 2>/dev/null; do :; done
while ip6tables -w 2 -D OUTPUT -p udp --dport 53 -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null; do :; done
while ip6tables -w 2 -D OUTPUT -p udp --dport 443 -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null; do :; done

# 3. 解除 NoAdsService.sh 锁定并删除残留
if [ -f "$AGH_DIR/scripts/NoAdsService.sh" ]; then
  _traverse() {
    if [ -f "$1" ]; then
      chattr -i "$1" 2>/dev/null
      rm -f "$1"
    elif [ -d "$1" ]; then
      for f in "$1"/*; do [ -e "$f" ] && _traverse "$f"; done
      chattr -i "$1" 2>/dev/null
      rmdir "$1" 2>/dev/null
    fi
  }
  while IFS= read -r line; do
    case "$line" in
      *block_ad*)
        path="${line#*\"}"; path="${path%%\"*}"
        [ -n "$path" ] && [ -e "$path" ] && _traverse "$path"
        ;;
    esac
  done < "$AGH_DIR/scripts/NoAdsService.sh"
fi

# 4. 解锁并删除模块目录
find "$AGH_DIR/scripts" "$ADGPATH" -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null
[ -d "$AGH_DIR" ] && rm -rf "$AGH_DIR"
[ -d "$ADGPATH" ] && rm -rf "$ADGPATH"
