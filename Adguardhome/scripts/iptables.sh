#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/box_bll/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"

AGH_DIR="/data/adb/agh"
MAIN_LOG="$AGH_DIR/agh.log"
DISABLE_FILE="/data/adb/modules/AdGuardHome/disable"

# 防止重复启动
for p in /proc/[0-9]*; do
    [ "$p" = "/proc/$$" ] && continue
    c=
    IFS= read -r c < "$p/cmdline" 2>/dev/null
    case "$c" in *"$0"*) exit ;; esac
done

agh_running() {
    for p in /proc/[0-9]*; do
        c=
        IFS= read -r c < "$p/cmdline" 2>/dev/null
        case "$c" in "$AGH_DIR/bin/AdGuardHome"*) return 0 ;; esac
    done
    return 1
}

clash_dns_hijack_active() {
    pidof -s clash >/dev/null 2>&1 || pidof -s mihomo >/dev/null 2>&1 || return 1
    iptables -w 2 -t nat -C OUTPUT -j CLASH_DNS_LOCAL >/dev/null 2>&1 && return 0
    return 1
}

start_agh() {
    echo "$(date '+%F %T') AdGuardHome 进程丢失，正在自动拉起..." >> "$MAIN_LOG"
    export SSL_CERT_DIR="/system/etc/security/cacerts/"
    if [ -x "/data/adb/ksu/bin/busybox" ]; then
        /data/adb/ksu/bin/busybox nsenter -G 9000 -t 1 "$AGH_DIR/bin/AdGuardHome" -c "$AGH_DIR/bin/AdGuardHome.yaml" -w "$AGH_DIR/bin" --no-check-update --crash-log "$AGH_DIR/crash.log" --logfile discard >/dev/null 2>&1 &
    elif [ -x "/data/adb/box_bll/bin/busybox" ]; then
        /data/adb/box_bll/bin/busybox setuidgid 0:9000 "$AGH_DIR/bin/AdGuardHome" -c "$AGH_DIR/bin/AdGuardHome.yaml" -w "$AGH_DIR/bin" --no-check-update --crash-log "$AGH_DIR/crash.log" --logfile discard >/dev/null 2>&1 &
    else
        busybox setuidgid 0:9000 "$AGH_DIR/bin/AdGuardHome" -c "$AGH_DIR/bin/AdGuardHome.yaml" -w "$AGH_DIR/bin" --no-check-update --crash-log "$AGH_DIR/crash.log" --logfile discard >/dev/null 2>&1 &
    fi
}

clean_legacy_rules() {
    while iptables -w 2 -t filter -D OUTPUT -j AGH_SNI 2>/dev/null; do :; done
    iptables -w 2 -t filter -F AGH_SNI 2>/dev/null
    iptables -w 2 -t filter -X AGH_SNI 2>/dev/null
    while ip6tables -w 2 -t filter -D OUTPUT -j AGH_SNI 2>/dev/null; do :; done
    ip6tables -w 2 -t filter -F AGH_SNI 2>/dev/null
    ip6tables -w 2 -t filter -X AGH_SNI 2>/dev/null
    while iptables -w 2 -D OUTPUT -p udp --dport 443 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null; do :; done
    while iptables -w 2 -D OUTPUT -p tcp --dport 853 -j REJECT 2>/dev/null; do :; done
    while iptables -w 2 -D OUTPUT -p udp --dport 853 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null; do :; done
}

remove_all_agh_rules() {
    while iptables -w 2 -t nat -D OUTPUT -j ADGUARD 2>/dev/null; do :; done
    iptables -w 2 -t nat -F ADGUARD 2>/dev/null
    iptables -w 2 -t nat -X ADGUARD 2>/dev/null
    while iptables -w 2 -t filter -D OUTPUT -j ADGUARD_PROTECT 2>/dev/null; do :; done
    iptables -w 2 -t filter -F ADGUARD_PROTECT 2>/dev/null
    iptables -w 2 -t filter -X ADGUARD_PROTECT 2>/dev/null
    while ip6tables -w 2 -t filter -D OUTPUT -j ADGUARD6 2>/dev/null; do :; done
    ip6tables -w 2 -t filter -F ADGUARD6 2>/dev/null
    ip6tables -w 2 -t filter -X ADGUARD6 2>/dev/null
}

LAST_ADGUARD6_SIG=""

ensure_protect_rules() {
    # IPv4 防 DoT (853) 绕过，豁免 AdGuardHome (gid 9000) 与 Mihomo (gid 3005 net_admin)
    iptables -w 2 -t filter -N ADGUARD_PROTECT 2>/dev/null
    if ! iptables -w 2 -t filter -C ADGUARD_PROTECT -p tcp --dport 853 -j REJECT 2>/dev/null; then
        iptables -w 2 -t filter -F ADGUARD_PROTECT
        iptables -w 2 -t filter -A ADGUARD_PROTECT -m owner --uid-owner 0 --gid-owner 9000 -j RETURN
        iptables -w 2 -t filter -A ADGUARD_PROTECT -m owner --uid-owner 0 --gid-owner 3005 -j RETURN
        iptables -w 2 -t filter -A ADGUARD_PROTECT -p tcp --dport 853 -j REJECT
        iptables -w 2 -t filter -A ADGUARD_PROTECT -p udp --dport 853 -j REJECT --reject-with icmp-port-unreachable
    fi
    iptables -w 2 -t filter -C OUTPUT -j ADGUARD_PROTECT 2>/dev/null || \
        iptables -w 2 -t filter -A OUTPUT -j ADGUARD_PROTECT

    # IPv6 防 DNS (53/853) 泄漏以及阻断普通应用直连外网 IPv6（豁免 VoLTE/VoNR IMS 进程与纯 IPv6 rmnet_data* 接口）
    local ims_uid=""
    if [ -r /data/system/packages.list ]; then
        ims_uid=$(awk '$1=="org.codeaurora.ims"{print $2; exit}' /data/system/packages.list 2>/dev/null)
    fi
    local ims_ifaces=""
    for iface_path in /sys/class/net/rmnet_data*; do
        [ -e "$iface_path" ] || continue
        local iface="${iface_path##*/}"
        if ip -6 addr show "$iface" 2>/dev/null | grep -q "scope global"; then
            if ! ip -4 addr show "$iface" 2>/dev/null | grep -q "inet "; then
                ims_ifaces="${ims_ifaces:+$ims_ifaces }$iface"
            fi
        fi
    done
    local sig="${ims_uid}|${ims_ifaces}"

    ip6tables -w 2 -t filter -N ADGUARD6 2>/dev/null
    if [ "$sig" != "$LAST_ADGUARD6_SIG" ] || ! ip6tables -w 2 -t filter -C ADGUARD6 -p udp --dport 53 -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null; then
        ip6tables -w 2 -t filter -F ADGUARD6
        ip6tables -w 2 -t filter -A ADGUARD6 -o lo -j RETURN
        ip6tables -w 2 -t filter -A ADGUARD6 -d fe80::/10 -j RETURN
        ip6tables -w 2 -t filter -A ADGUARD6 -p ipv6-icmp -j RETURN
        ip6tables -w 2 -t filter -A ADGUARD6 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN
        ip6tables -w 2 -t filter -A ADGUARD6 -m owner --uid-owner 0 --gid-owner 3005 -j RETURN
        ip6tables -w 2 -t filter -A ADGUARD6 -m owner --uid-owner 1001 -j RETURN
        [ -n "$ims_uid" ] && ip6tables -w 2 -t filter -A ADGUARD6 -m owner --uid-owner "$ims_uid" -j RETURN
        for iface in $ims_ifaces; do
            ip6tables -w 2 -t filter -A ADGUARD6 -o "$iface" -j RETURN
        done
        ip6tables -w 2 -t filter -A ADGUARD6 -p tcp --dport 53 -j REJECT --reject-with tcp-reset
        ip6tables -w 2 -t filter -A ADGUARD6 -p udp --dport 53 -j REJECT --reject-with icmp6-port-unreachable
        ip6tables -w 2 -t filter -A ADGUARD6 -p tcp --dport 853 -j REJECT --reject-with tcp-reset
        ip6tables -w 2 -t filter -A ADGUARD6 -p udp --dport 853 -j REJECT --reject-with icmp6-port-unreachable
        ip6tables -w 2 -t filter -A ADGUARD6 -p tcp -j REJECT --reject-with tcp-reset
        ip6tables -w 2 -t filter -A ADGUARD6 -p udp -j REJECT --reject-with icmp6-adm-prohibited
        LAST_ADGUARD6_SIG="$sig"
    fi
    ip6tables -w 2 -t filter -C OUTPUT -j ADGUARD6 2>/dev/null || \
        ip6tables -w 2 -t filter -I OUTPUT 1 -j ADGUARD6
}

sync_nat_dns() {
    local rport="$1"
    if clash_dns_hijack_active; then
        if iptables -w 2 -t nat -C OUTPUT -j ADGUARD 2>/dev/null; then
            while iptables -w 2 -t nat -D OUTPUT -j ADGUARD 2>/dev/null; do :; done
            iptables -w 2 -t nat -F ADGUARD 2>/dev/null
        fi
    else
        if [ "${fallback_hijack:-true}" = "true" ]; then
            iptables -w 2 -t nat -N ADGUARD 2>/dev/null
            if ! iptables -w 2 -t nat -C ADGUARD -p udp --dport 53 -j REDIRECT --to-ports "$rport" 2>/dev/null; then
                iptables -w 2 -t nat -F ADGUARD
                iptables -w 2 -t nat -A ADGUARD -m owner --uid-owner 0 --gid-owner 9000 -j RETURN
                iptables -w 2 -t nat -A ADGUARD -m owner --uid-owner 0 --gid-owner 3005 -j RETURN
                iptables -w 2 -t nat -A ADGUARD -p udp --dport 53 -j REDIRECT --to-ports "$rport"
                iptables -w 2 -t nat -A ADGUARD -p tcp --dport 53 -j REDIRECT --to-ports "$rport"
            fi
            iptables -w 2 -t nat -C OUTPUT -j ADGUARD 2>/dev/null || \
                iptables -w 2 -t nat -I OUTPUT 1 -j ADGUARD
        fi
    fi
}

LAST_PATCH_STAMP=""

ensure_surfing_coop_rules() {
    local clash_dns_port="1053"
    if [ -r /data/adb/box_bll/scripts/box.config ]; then
        local p
        p=$(awk -F'"' '/^clash_dns_port=/{print $2; exit}' /data/adb/box_bll/scripts/box.config 2>/dev/null)
        [ -n "$p" ] && clash_dns_port="$p"
    fi

    # 1. BOX_LOCAL (mangle / nat) 强制豁免 AdGuardHome (uid 0, gid 9000) 防回环
    if iptables -w 2 -t mangle -nL BOX_LOCAL >/dev/null 2>&1; then
        iptables -w 2 -t mangle -C BOX_LOCAL -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null || \
            iptables -w 2 -t mangle -I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null
    fi
    if iptables -w 2 -t nat -nL BOX_LOCAL >/dev/null 2>&1; then
        iptables -w 2 -t nat -C BOX_LOCAL -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null || \
            iptables -w 2 -t nat -I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null
    fi

    # 2. CLASH_DNS_LOCAL (nat) 强制豁免 GID 9000 并补全 TCP 53 劫持
    if iptables -w 2 -t nat -nL CLASH_DNS_LOCAL >/dev/null 2>&1; then
        iptables -w 2 -t nat -C CLASH_DNS_LOCAL -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null || \
            iptables -w 2 -t nat -I CLASH_DNS_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null
        iptables -w 2 -t nat -C CLASH_DNS_LOCAL -p tcp --dport 53 -j REDIRECT --to-ports "$clash_dns_port" 2>/dev/null || \
            iptables -w 2 -t nat -A CLASH_DNS_LOCAL -p tcp --dport 53 -j REDIRECT --to-ports "$clash_dns_port" 2>/dev/null
    fi

    # 3. CLASH_DNS_EXTERNAL (nat) 补全 TCP 53 劫持
    if iptables -w 2 -t nat -nL CLASH_DNS_EXTERNAL >/dev/null 2>&1; then
        iptables -w 2 -t nat -C CLASH_DNS_EXTERNAL -p tcp --dport 53 -j REDIRECT --to-ports "$clash_dns_port" 2>/dev/null || \
            iptables -w 2 -t nat -A CLASH_DNS_EXTERNAL -p tcp --dport 53 -j REDIRECT --to-ports "$clash_dns_port" 2>/dev/null
    fi
}

check_surfing_update() {
    local surf_ipt="/data/adb/box_bll/scripts/box.iptables"
    local surf_cfg="/data/adb/box_bll/clash/config.yaml"
    local need=0
    [ -f "$surf_ipt" ] && ! grep -q "AGH_IMS_GUARD" "$surf_ipt" 2>/dev/null && need=1
    [ -f "$surf_cfg" ] && ! grep -q "AGH_Ads_域" "$surf_cfg" 2>/dev/null && need=1
    [ "$need" -eq 0 ] && return 0

    local ts_ipt ts_cfg stamp
    ts_ipt=$(stat -c '%Y' "$surf_ipt" 2>/dev/null || echo 0)
    ts_cfg=$(stat -c '%Y' "$surf_cfg" 2>/dev/null || echo 0)
    stamp="${ts_ipt}:${ts_cfg}"
    [ "$stamp" = "$LAST_PATCH_STAMP" ] && return 0
    LAST_PATCH_STAMP="$stamp"

    [ -x "$AGH_DIR/scripts/patch_surfing.sh" ] && "$AGH_DIR/scripts/patch_surfing.sh" >/dev/null 2>&1
}

clean_legacy_rules

while true; do
    if [ -f "$DISABLE_FILE" ]; then
        remove_all_agh_rules
        for p in /proc/[0-9]*; do
            c=
            IFS= read -r c < "$p/cmdline" 2>/dev/null
            case "$c" in "$AGH_DIR/bin/AdGuardHome"*) kill "${p#/proc/}" 2>/dev/null ;; esac
        done
        sleep 5
        continue
    fi

    . "$AGH_DIR/scripts/config.prop"
    redir_port="${redir_port:-5391}"

    agh_running || start_agh
    ensure_protect_rules
    check_surfing_update
    ensure_surfing_coop_rules
    sync_nat_dns "$redir_port"

    sleep 5
done
