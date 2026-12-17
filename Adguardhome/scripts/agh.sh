#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/box_bll/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"

AGH_DIR="/data/adb/agh"
BIN="$AGH_DIR/bin/AdGuardHome"
YAML="$AGH_DIR/bin/AdGuardHome.yaml"
CFG="$AGH_DIR/scripts/config.prop"
LOG="$AGH_DIR/agh.log"
CRASH_LOG="$AGH_DIR/crash.log"
DISABLE_FILE="/data/adb/modules/AdGuardHome/disable"
SELF="$AGH_DIR/scripts/agh.sh"

CLASH_BIN="/data/adb/box_bll/bin/clash"
CLASH_DIR="/data/adb/box_bll/clash"
SURF_CFG="$CLASH_DIR/config.yaml"
SURF_IPT="/data/adb/box_bll/scripts/box.iptables"
SURF_BOX_CFG="/data/adb/box_bll/scripts/box.config"

load_cfg() {
    dns_port=5391; web_port=3000; fallback_hijack=true; ipv6_mode=off; dns_mode=redir-host
    [ -r "$CFG" ] && . "$CFG"
    dns_port="${dns_port:-5391}"
    web_port="${web_port:-3000}"
    fallback_hijack="${fallback_hijack:-true}"
    ipv6_mode="${ipv6_mode:-off}"
    dns_mode="${dns_mode:-redir-host}"
}

log_msg() {
    [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -ge 65536 ] && : > "$LOG"
    echo "$(date '+%F %T') $1" >> "$LOG"
}

agh_pid() {
    local p c
    for p in /proc/[0-9]*; do
        [ -r "$p/cmdline" ] || continue
        c=
        IFS= read -r c < "$p/cmdline" 2>/dev/null
        case "$c" in "$BIN"*) echo "${p#/proc/}"; return 0 ;; esac
    done
    return 1
}

clash_running() {
    pidof -s clash >/dev/null 2>&1 || pidof -s mihomo >/dev/null 2>&1
}

clash_dns_port() {
    local p=""
    [ -r "$SURF_BOX_CFG" ] && p=$(awk -F'"' '/^clash_dns_port=/{print $2; exit}' "$SURF_BOX_CFG" 2>/dev/null)
    echo "${p:-1053}"
}

lock_acquire() {
    local i=0
    while ! mkdir /dev/.agh_ctl.lock 2>/dev/null; do
        i=$((i + 1))
        [ "$i" -ge 30 ] && { rm -rf /dev/.agh_ctl.lock; mkdir /dev/.agh_ctl.lock 2>/dev/null || return 1; break; }
        sleep 0.2
    done
    return 0
}

lock_release() {
    rmdir /dev/.agh_ctl.lock 2>/dev/null || rm -rf /dev/.agh_ctl.lock 2>/dev/null
}

del_chain() {
    local cmd="$1" tbl="$2" hook="$3" ch="$4"
    while "$cmd" -w 2 -t "$tbl" -D "$hook" -j "$ch" 2>/dev/null; do :; done
    "$cmd" -w 2 -t "$tbl" -F "$ch" 2>/dev/null
    "$cmd" -w 2 -t "$tbl" -X "$ch" 2>/dev/null
}

kill_agh_proc() {
    local old_pid w=0
    old_pid=$(agh_pid || true)
    [ -n "$old_pid" ] || return 0
    kill "$old_pid" 2>/dev/null
    while [ -n "$(agh_pid || true)" ] && [ "$w" -lt 15 ]; do
        sleep 0.2
        w=$((w + 1))
    done
}

sync_agh_yaml() {
    [ -f "$YAML" ] || return 0
    load_cfg
    local cport aaaa="true" cache_en="true" tmp_yaml="/data/local/tmp/agh_yaml.$$"
    cport=$(clash_dns_port)
    [ "$ipv6_mode" = "on" ] && aaaa="false"
    [ "$dns_mode" = "fake-ip" ] && cache_en="false"

    awk -v cport="$cport" -v aaaa="$aaaa" -v cache_en="$cache_en" '
    BEGIN { in_dns=0; skip=0 }
    /^dns:[[:space:]]*$/ { in_dns=1; skip=0; print; next }
    /^[A-Za-z0-9_-]+:/ { in_dns=0; skip=0 }
    in_dns && /^  upstream_dns:/ {
        print "  upstream_dns:"
        print "    - 127.0.0.1:" cport
        skip=1; next
    }
    in_dns && /^  fallback_dns:/ {
        print "  fallback_dns:"
        print "    - https://223.5.5.5/dns-query"
        print "    - https://1.12.12.12/dns-query"
        skip=1; next
    }
    in_dns && skip {
        if (/^    -/ || /^[[:space:]]*$/) next
        skip=0
    }
    in_dns && /^  aaaa_disabled:/ { print "  aaaa_disabled: " aaaa; next }
    in_dns && /^  cache_enabled:/ { print "  cache_enabled: " cache_en; next }
    in_dns && /^  cache_ttl_min:/ { print "  cache_ttl_min: 30"; next }
    in_dns && /^  cache_ttl_max:/ { print "  cache_ttl_max: 300"; next }
    in_dns && /^  cache_optimistic:/ { print "  cache_optimistic: false"; next }
    { print }
    ' "$YAML" > "$tmp_yaml"

    if [ -s "$tmp_yaml" ] && ! cmp -s "$YAML" "$tmp_yaml" 2>/dev/null; then
        mv -f "$tmp_yaml" "$YAML"
        chown root:9000 "$YAML" 2>/dev/null
        chmod 0600 "$YAML" 2>/dev/null
        if [ "$1" != "no_restart" ] && [ -n "$(agh_pid || true)" ]; then
            kill_agh_proc
            start_agh no_sync
        fi
    else
        rm -f "$tmp_yaml"
    fi
}

start_agh() {
    load_cfg
    [ -f "$DISABLE_FILE" ] && return 0
    [ "$1" != "no_sync" ] && sync_agh_yaml no_restart
    [ -n "$(agh_pid || true)" ] && return 0
    [ -f "$CRASH_LOG" ] && [ "$(wc -c < "$CRASH_LOG" 2>/dev/null || echo 0)" -ge 262144 ] && : > "$CRASH_LOG"
    export SSL_CERT_DIR="/system/etc/security/cacerts/"
    TZ_VAL="$(getprop persist.sys.timezone)"
    [ -n "$TZ_VAL" ] && export TZ="$TZ_VAL"
    if [ -x "/data/adb/ksu/bin/busybox" ]; then
        /data/adb/ksu/bin/busybox nsenter -G 9000 -t 1 "$BIN" -c "$YAML" -w "$AGH_DIR/bin" --no-check-update --crash-log "$CRASH_LOG" --logfile discard </dev/null >/dev/null 2>&1 &
    else
        busybox setuidgid 0:9000 "$BIN" -c "$YAML" -w "$AGH_DIR/bin" --no-check-update --crash-log "$CRASH_LOG" --logfile discard </dev/null >/dev/null 2>&1 &
    fi
    sleep 1
    [ "$(settings get global private_dns_mode 2>/dev/null)" != "off" ] && settings put global private_dns_mode off 2>/dev/null
    if [ -n "$(agh_pid || true)" ]; then
        log_msg "AdGuardHome 启动成功 (DNS: 127.0.0.1:$dns_port, WebUI: 127.0.0.1:$web_port)"
    else
        log_msg "AdGuardHome 启动失败"
    fi
}

stop_agh() {
    local p c
    for p in /proc/[0-9]*; do
        [ "$p" = "/proc/$$" ] && continue
        [ -r "$p/cmdline" ] || continue
        c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
        case "$c" in
            "$BIN"*|*inotifyd*"$SELF"*|*"$SELF watch"*) kill "${p#/proc/}" 2>/dev/null ;;
        esac
    done
    del_chain iptables nat OUTPUT ADGUARD
    del_chain iptables filter OUTPUT ADGUARD_PROTECT
    del_chain ip6tables filter INPUT AGH_V6_IN
    del_chain ip6tables filter OUTPUT AGH_V6_OUT
    del_chain ip6tables filter OUTPUT ADGUARD6
}

sync_ipv6_rules() {
    load_cfg
    del_chain ip6tables filter OUTPUT ADGUARD6
    del_chain ip6tables filter OUTPUT IPV6_DISABLE
    if ip6tables -w 2 -t filter -S IPV6_DISABLE_FWD >/dev/null 2>&1; then
        ip6tables -w 2 -t filter -S FORWARD 2>/dev/null | grep "IPV6_DISABLE_FWD" | while IFS= read -r rule; do
            ip6tables -w 2 -t filter -D ${rule#-A } 2>/dev/null
        done
        ip6tables -w 2 -t filter -F IPV6_DISABLE_FWD 2>/dev/null
        ip6tables -w 2 -t filter -X IPV6_DISABLE_FWD 2>/dev/null
    fi

    if [ "$ipv6_mode" = "on" ]; then
        del_chain ip6tables filter INPUT AGH_V6_IN
        del_chain ip6tables filter OUTPUT AGH_V6_OUT
        local d name
        for d in /proc/sys/net/ipv6/conf/*; do
            name="${d##*/}"
            case "$name" in wlan*|ap*|swlan*|softap*|p2p*|rmnet*)
                [ "$(cat "$d/disable_ipv6" 2>/dev/null)" = "1" ] && {
                    echo 0 > "$d/disable_ipv6" 2>/dev/null
                    echo 2 > "$d/accept_ra" 2>/dev/null
                    ndc interface ipv6 "$name" enable >/dev/null 2>&1
                }
            ;; esac
        done
        return 0
    fi

    if [ "$ipv6_mode" = "off" ]; then
        ip6tables -w 2 -t filter -N AGH_V6_IN 2>/dev/null
        if ! ip6tables -w 2 -t filter -C AGH_V6_IN -i wlan+ -p ipv6-icmp -m icmp6 --icmpv6-type 134 -j DROP 2>/dev/null; then
            ip6tables -w 2 -t filter -F AGH_V6_IN
            ip6tables -w 2 -t filter -A AGH_V6_IN -i wlan+ -p ipv6-icmp -m icmp6 --icmpv6-type 134 -j DROP
            ip6tables -w 2 -t filter -A AGH_V6_IN -i wlan+ -p udp --dport 546 -j DROP
        fi
        ip6tables -w 2 -t filter -C INPUT -j AGH_V6_IN 2>/dev/null || ip6tables -w 2 -t filter -I INPUT 1 -j AGH_V6_IN

        # 只冲刷 Wi-Fi 残留的全局 IPv6（不动 sysctl/fe80，不碰 rmnet）
        local d name
        for d in /proc/sys/net/ipv6/conf/*; do
            name="${d##*/}"
            case "$name" in wlan*|ap*|swlan*|softap*|p2p*)
                ip -6 addr show "$name" scope global 2>/dev/null | grep -q "inet6" && \
                    ip -6 addr flush dev "$name" scope global 2>/dev/null
            ;; esac
        done
    else
        del_chain ip6tables filter INPUT AGH_V6_IN
    fi

    # 单一出站防护链 AGH_V6_OUT：放行 lo / fe80 / ICMPv6 / AGH / Mihomo / VoLTE IMS，阻断其余非 IMS IPv6
    local ims_uid="" ims_ifaces="" iface_path iface sig prev_sig=""
    [ -r /data/system/packages.list ] && ims_uid=$(awk '$1=="org.codeaurora.ims"{print $2; exit}' /data/system/packages.list 2>/dev/null)
    for iface_path in /sys/class/net/rmnet_data*; do
        [ -e "$iface_path" ] || continue
        iface="${iface_path##*/}"
        if ip -6 addr show "$iface" 2>/dev/null | grep -q "scope global"; then
            ip -4 addr show "$iface" 2>/dev/null | grep -q "inet " || ims_ifaces="${ims_ifaces:+$ims_ifaces }$iface"
        fi
    done
    sig="${ims_uid}|${ims_ifaces}"
    [ -r /dev/.agh_v6_sig ] && IFS= read -r prev_sig < /dev/.agh_v6_sig

    ip6tables -w 2 -t filter -N AGH_V6_OUT 2>/dev/null
    if [ "$sig" != "$prev_sig" ] || ! ip6tables -w 2 -t filter -C AGH_V6_OUT -p udp --dport 53 -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null; then
        ip6tables -w 2 -t filter -F AGH_V6_OUT
        ip6tables -w 2 -t filter -A AGH_V6_OUT -o lo -j RETURN
        ip6tables -w 2 -t filter -A AGH_V6_OUT -d fe80::/10 -j RETURN
        ip6tables -w 2 -t filter -A AGH_V6_OUT -p ipv6-icmp -j RETURN
        ip6tables -w 2 -t filter -A AGH_V6_OUT -m owner --uid-owner 0 --gid-owner 9000 -j RETURN
        ip6tables -w 2 -t filter -A AGH_V6_OUT -m owner --uid-owner 0 --gid-owner 3005 -j RETURN
        ip6tables -w 2 -t filter -A AGH_V6_OUT -m owner --uid-owner 1001 -j RETURN
        [ -n "$ims_uid" ] && ip6tables -w 2 -t filter -A AGH_V6_OUT -m owner --uid-owner "$ims_uid" -j RETURN
        for iface in $ims_ifaces; do
            ip6tables -w 2 -t filter -A AGH_V6_OUT -o "$iface" -j RETURN
        done
        ip6tables -w 2 -t filter -A AGH_V6_OUT -p tcp --dport 53 -j REJECT --reject-with tcp-reset
        ip6tables -w 2 -t filter -A AGH_V6_OUT -p udp --dport 53 -j REJECT --reject-with icmp6-port-unreachable
        ip6tables -w 2 -t filter -A AGH_V6_OUT -p tcp --dport 853 -j REJECT --reject-with tcp-reset
        ip6tables -w 2 -t filter -A AGH_V6_OUT -p udp --dport 853 -j REJECT --reject-with icmp6-port-unreachable
        ip6tables -w 2 -t filter -A AGH_V6_OUT -p tcp -j REJECT --reject-with tcp-reset
        ip6tables -w 2 -t filter -A AGH_V6_OUT -p udp -j REJECT --reject-with icmp6-adm-prohibited
        printf '%s' "$sig" > /dev/.agh_v6_sig
    fi
    ip6tables -w 2 -t filter -C OUTPUT -j AGH_V6_OUT 2>/dev/null || ip6tables -w 2 -t filter -I OUTPUT 1 -j AGH_V6_OUT
}

ensure_gid9000_bypass() {
    local tbl="$1" ch="$2" pos=1
    iptables -w 2 -t "$tbl" -nL "$ch" >/dev/null 2>&1 || return 0
    iptables -w 2 -t "$tbl" -C "$ch" -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null && return 0
    iptables -w 2 -t "$tbl" -S "$ch" 2>/dev/null | sed -n '2p' | grep -q 'SURF_GATE_' && pos=2
    iptables -w 2 -t "$tbl" -I "$ch" "$pos" -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null
}

sync_v4_rules() {
    load_cfg
    # 防 DoT 853 绕过
    iptables -w 2 -t filter -N ADGUARD_PROTECT 2>/dev/null
    if ! iptables -w 2 -t filter -C ADGUARD_PROTECT -p tcp --dport 853 -j REJECT 2>/dev/null; then
        iptables -w 2 -t filter -F ADGUARD_PROTECT
        iptables -w 2 -t filter -A ADGUARD_PROTECT -m owner --uid-owner 0 --gid-owner 9000 -j RETURN
        iptables -w 2 -t filter -A ADGUARD_PROTECT -m owner --uid-owner 0 --gid-owner 3005 -j RETURN
        iptables -w 2 -t filter -A ADGUARD_PROTECT -p tcp --dport 853 -j REJECT
        iptables -w 2 -t filter -A ADGUARD_PROTECT -p udp --dport 853 -j REJECT --reject-with icmp-port-unreachable
    fi
    iptables -w 2 -t filter -C OUTPUT -j ADGUARD_PROTECT 2>/dev/null || iptables -w 2 -t filter -A OUTPUT -j ADGUARD_PROTECT

    # V3 AGH 在前：AGH 在线则永远抢占 nat OUTPUT 首位 -> :5391；离线则撤出让渡
    if [ -n "$(agh_pid || true)" ]; then
        iptables -w 2 -t nat -N ADGUARD 2>/dev/null
        if ! iptables -w 2 -t nat -C ADGUARD -p udp --dport 53 -j REDIRECT --to-ports "$dns_port" 2>/dev/null; then
            iptables -w 2 -t nat -F ADGUARD
            iptables -w 2 -t nat -A ADGUARD -m owner --uid-owner 0 --gid-owner 9000 -j RETURN
            iptables -w 2 -t nat -A ADGUARD -m owner --uid-owner 0 --gid-owner 3005 -j RETURN
            iptables -w 2 -t nat -A ADGUARD -p udp --dport 53 -j REDIRECT --to-ports "$dns_port"
            iptables -w 2 -t nat -A ADGUARD -p tcp --dport 53 -j REDIRECT --to-ports "$dns_port"
        fi
        if [ "$(iptables -w 2 -t nat -S OUTPUT 2>/dev/null | sed -n '2p')" != "-A OUTPUT -j ADGUARD" ]; then
            while iptables -w 2 -t nat -D OUTPUT -j ADGUARD 2>/dev/null; do :; done
            iptables -w 2 -t nat -I OUTPUT 1 -j ADGUARD
        fi
    else
        while iptables -w 2 -t nat -D OUTPUT -j ADGUARD 2>/dev/null; do :; done
    fi

    if clash_running; then
        local cport
        cport=$(clash_dns_port)
        ensure_gid9000_bypass mangle BOX_LOCAL
        ensure_gid9000_bypass nat BOX_LOCAL
        ensure_gid9000_bypass nat CLASH_DNS_LOCAL
        iptables -w 2 -t nat -nL CLASH_DNS_LOCAL >/dev/null 2>&1 && {
            iptables -w 2 -t nat -C CLASH_DNS_LOCAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null || \
                iptables -w 2 -t nat -A CLASH_DNS_LOCAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null
        }
        iptables -w 2 -t nat -nL CLASH_DNS_EXTERNAL >/dev/null 2>&1 && {
            iptables -w 2 -t nat -C CLASH_DNS_EXTERNAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null || \
                iptables -w 2 -t nat -A CLASH_DNS_EXTERNAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null
        }
    fi
}

patch_surfing() {
    load_cfg
    # 1. 修补 box.iptables（AGH_COOP_V4：防回环 + TCP 53 + 将 Surfing 自身 IPv6 管控置空，由 AGH 统一接管）
    if [ -f "$SURF_IPT" ] && ! grep -q "AGH_COOP_V4" "$SURF_IPT" 2>/dev/null; then
        local tmp_ipt="/data/local/tmp/agh_ipt.$$" has_tmp=0
        grep -q 'mkdir -p "/dev/tmp"' "$SURF_IPT" 2>/dev/null && has_tmp=1
        awk -v has_tmp="$has_tmp" '
        BEGIN { skip_wifi=0; skip_ims=0 }
        /^[[:space:]]*# AGH_WIFI_IPV6_GUARD:/ { skip_wifi=1; next }
        skip_wifi { if ($0 ~ /^[[:space:]]*esac[[:space:]]*$/) skip_wifi=0; next }
        /^[[:space:]]*# AGH_IMS_GUARD:/ { skip_ims=4; next }
        /^[[:space:]]*# AGH_COOP_V[23]:/ { skip_ims=3; next }
        skip_ims > 0 { skip_ims--; next }
        /return 0 # AGH_COOP_V/ || /--gid-owner 9000 -j RETURN/ || /-A CLASH_DNS_(EXTERNAL|LOCAL) -p tcp --dport 53/ { next }
        /^(disable_ipv6|enable_ipv6|restore_ipv6_ra|ipv6_filter_enable)\(\)/ {
            print $0
            print "  return 0 # AGH_COOP_V4"
            next
        }
        {
            if (!has_tmp && /^case "\$1" in/) { print "mkdir -p \"/dev/tmp\" 2>/dev/null"; has_tmp=1 }
            if (index($0, "printf \x27%s\\n\x27 \"-I OUTPUT -j BOX_LOCAL\" >> \"$mfile\"") > 0)
                print "  printf \x27%s\\n\x27 \"-I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN\" >> \"$mfile\""
            print $0
            if (index($0, "-t nat -I BOX_LOCAL 1 -m owner --uid-owner \"${box_user}\" --gid-owner \"${box_group}\" -j RETURN") > 0)
                print "  ${iptables} -t nat -I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN"
            if (index($0, "-t mangle -I BOX_LOCAL 1 -m owner --uid-owner \"${box_user}\" --gid-owner \"${box_group}\" -j RETURN") > 0)
                print "  ${iptables} -t mangle -I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN"
            if (index($0, "-t nat -I CLASH_DNS_LOCAL 1 -m owner --uid-owner \"${box_user}\" --gid-owner \"${box_group}\" -j RETURN") > 0)
                print "    ${iptables} -t nat -I CLASH_DNS_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN"
            if (index($0, "-t nat -A CLASH_DNS_EXTERNAL -p udp --dport 53 -j REDIRECT --to-ports \"${clash_dns_port}\"") > 0 || \
                index($0, "-t nat -A CLASH_DNS_LOCAL -p udp --dport 53 -j REDIRECT --to-ports \"${clash_dns_port}\"") > 0) {
                t=$0; sub(/-p udp/, "-p tcp", t); print t
            }
            if (index($0, "printf \x27%s\\n\x27 \"-I CLASH_DNS_LOCAL 1 -m owner --uid-owner ${box_user} --gid-owner ${box_group} -j RETURN\" >> \"$nfile\"") > 0)
                print "        printf \x27%s\\n\x27 \"-I CLASH_DNS_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN\" >> \"$nfile\""
            if (index($0, "printf \x27%s\\n\x27 \"-I CLASH_DNS_LOCAL 1 -m owner --uid-owner ${box_user} --gid-owner ${box_group} -j RETURN\" >> \"$mfile\"") > 0)
                print "        printf \x27%s\\n\x27 \"-I CLASH_DNS_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN\" >> \"$mfile\""
            if (index($0, "printf \x27%s\\n\x27 \"-A CLASH_DNS_EXTERNAL -p udp --dport 53 -j REDIRECT --to-ports ${clash_dns_port}\" >> \"$nfile\"") > 0 || \
                index($0, "printf \x27%s\\n\x27 \"-A CLASH_DNS_LOCAL -p udp --dport 53 -j REDIRECT --to-ports ${clash_dns_port}\" >> \"$nfile\"") > 0) {
                t=$0; sub(/-p udp/, "-p tcp", t); print t
            }
        }' "$SURF_IPT" > "$tmp_ipt"
        if grep -q "AGH_COOP_V4" "$tmp_ipt" && /system/bin/sh -n "$tmp_ipt" >/dev/null 2>&1; then
            mkdir -p "$AGH_DIR/backup"
            grep -q "AGH_COOP_V" "$SURF_IPT" 2>/dev/null || cp -af "$SURF_IPT" "$AGH_DIR/backup/box.iptables.pre_patch" 2>/dev/null
            mv -f "$tmp_ipt" "$SURF_IPT"
            chown root:net_admin "$SURF_IPT" 2>/dev/null; chmod 711 "$SURF_IPT" 2>/dev/null
            log_msg "已自动修补 box.iptables (AGH_COOP_V4)"
        else
            rm -f "$tmp_ipt"
            log_msg "box.iptables 修补校验失败，已跳过"
        fi
    fi

    # 2. 同步 box.config 的 ipv6 开关
    if [ -f "$SURF_BOX_CFG" ]; then
        local want_bcfg="disable"
        [ "$ipv6_mode" = "on" ] && want_bcfg="enable"
        if grep -q "^ipv6=" "$SURF_BOX_CFG" && ! grep -q "^ipv6=\"$want_bcfg\"" "$SURF_BOX_CFG"; then
            sed -i "s/^ipv6=.*/ipv6=\"$want_bcfg\"/" "$SURF_BOX_CFG"
        fi
    fi

    # 3. 修补 config.yaml（清理 V2 的 127.0.0.1:5391 与 AGH_*.mrs，同步 ipv6 / enhanced-mode）
    [ -f "$SURF_CFG" ] || return 0
    local v6_bool="false" need_cfg=0
    [ "$ipv6_mode" = "on" ] && v6_bool="true"
    grep -q "127.0.0.1:${dns_port}" "$SURF_CFG" 2>/dev/null && need_cfg=1
    grep -q "AGH_Ads_域" "$SURF_CFG" 2>/dev/null && need_cfg=1
    grep -q "^ipv6:[[:space:]]*${v6_bool}[[:space:]]*$" "$SURF_CFG" 2>/dev/null || need_cfg=1
    grep -q "^  ipv6:[[:space:]]*${v6_bool}[[:space:]]*$" "$SURF_CFG" 2>/dev/null || need_cfg=1
    grep -q "^  enhanced-mode:[[:space:]]*${dns_mode}[[:space:]]*$" "$SURF_CFG" 2>/dev/null || need_cfg=1
    [ "$need_cfg" -eq 0 ] && return 0

    local tmp_cfg="/data/local/tmp/agh_cfg.$$.yaml" cport has_noads=0 has_bili=0 has_dy=0 has_xhs=0
    cport=$(clash_dns_port)
    grep -q "^[[:space:]]*No-ads-all_域:" "$SURF_CFG" 2>/dev/null && has_noads=1
    grep -q "^[[:space:]]*BiliBili_域:" "$SURF_CFG" 2>/dev/null && has_bili=1
    grep -q "^[[:space:]]*DouYin_域:" "$SURF_CFG" 2>/dev/null && has_dy=1
    grep -q "^[[:space:]]*XiaoHongShu_域:" "$SURF_CFG" 2>/dev/null && has_xhs=1

    awk -v v6="$v6_bool" -v dmode="$dns_mode" -v cport="$cport" \
        -v noads="$has_noads" -v bili="$has_bili" -v dy="$has_dy" -v xhs="$has_xhs" '
    BEGIN { in_dns=0; in_rp=0; skip_agh_rp=0; in_rules=0 }
    /^ipv6:/ { print "ipv6: " v6; next }
    /^dns:[[:space:]]*$/ {
        in_dns=1; in_rp=0; in_rules=0; skip_agh_rp=0
        dom="[https://223.5.5.5:443/dns-query#🌐 本机·本地直连&h3=false, https://1.12.12.12:443/dns-query#🌐 本机·本地直连&h3=false]"
        print "dns:"
        print "  enable: true"
        print "  ipv6: " v6
        print "  use-system-hosts: false"
        print "  listen: 0.0.0.0:" cport
        print "  fake-ip-range: 198.18.0.0/16"
        print "  enhanced-mode: " dmode
        print "  fake-ip-filter:"
        print "    - \"RULE-SET:CN_域\""
        print "    - \"RULE-SET:Private_域\""
        print "    - \"RULE-SET:GoogleFCM_域\""
        print "    - \"RULE-SET:自定义规则\""
        if (noads) print "    - \"RULE-SET:No-ads-all_域\""
        print "    - \"+.msftconnecttest.com\""
        print "    - \"+.msftncsi.com\""
        print "    - \"+.lan\""
        print "    - \"+.local\""
        print "    - \"localhost.ptlogin2.qq.com\""
        print "    - \"+.ntp.org\""
        print "  proxy-server-nameserver:"
        print "    - https://223.5.5.5:443/dns-query#🌐 本机·本地直连&h3=false"
        print "    - https://1.12.12.12:443/dns-query#🌐 本机·本地直连&h3=false"
        print "  nameserver-policy:"
        if (noads) print "    \"RULE-SET:No-ads-all_域\": rcode://name_error"
        print "    \"RULE-SET:自定义规则\": " dom
        print "    \"RULE-SET:CN_域\": " dom
        print "    \"RULE-SET:Private_域\": " dom
        if (bili) print "    \"RULE-SET:BiliBili_域\": " dom
        if (dy) print "    \"RULE-SET:DouYin_域\": " dom
        if (xhs) print "    \"RULE-SET:XiaoHongShu_域\": " dom
        print "    \"RULE-SET:Microsoft_域\": " dom
        print "    \"RULE-SET:Apple_域\": " dom
        print "  nameserver:"
        print "    - https://8.8.8.8:443/dns-query#DNS连接&h3=false"
        print "    - https://94.140.14.140:443/dns-query#DNS连接&h3=false"
        print "    - https://1.1.1.1:443/dns-query#DNS连接&h3=false"
        print "  direct-nameserver:"
        print "    - https://223.5.5.5:443/dns-query#🌐 本机·本地直连&h3=false"
        print "    - https://1.12.12.12:443/dns-query#🌐 本机·本地直连&h3=false"
        next
    }
    in_dns { if ($0 ~ /^[A-Za-z0-9_-]+:/) in_dns=0; else next }
    /^rule-providers:[[:space:]]*$/ { in_rp=1; in_rules=0; skip_agh_rp=0; print; next }
    in_rp {
        if ($0 ~ /^[A-Za-z0-9_-]+:/) { in_rp=0; skip_agh_rp=0 }
        else if ($0 ~ /^  AGH_(White|Ads)_域:[[:space:]]*$/) { skip_agh_rp=1; next }
        else if (skip_agh_rp) {
            if ($0 ~ /^    /) next
            skip_agh_rp=0
        }
    }
    /^rules:[[:space:]]*$/ { in_rules=1; print; next }
    in_rules {
        if ($0 ~ /^[A-Za-z0-9_-]+:/) in_rules=0
        else if ($0 ~ /RULE-SET,AGH_(White|Ads)_域,/) next
    }
    { print }' "$SURF_CFG" > "$tmp_cfg"

    if "$CLASH_BIN" -t -f "$tmp_cfg" -d "$CLASH_DIR" >/dev/null 2>&1; then
        mkdir -p "$AGH_DIR/backup"
        cp -af "$SURF_CFG" "$AGH_DIR/backup/config.yaml.pre_patch" 2>/dev/null
        mv -f "$tmp_cfg" "$SURF_CFG"
        chown root:net_admin "$SURF_CFG" 2>/dev/null; chmod 644 "$SURF_CFG" 2>/dev/null
        log_msg "已同步 Surfing config.yaml (V3 AGH-First, ipv6=$v6_bool, dns_mode=$dns_mode)"
        if clash_running && command -v curl >/dev/null 2>&1; then
            curl -sf -X PUT "http://127.0.0.1:9090/configs?force=true" -d "{\"path\":\"$SURF_CFG\"}" >/dev/null 2>&1 || true
        fi
    else
        rm -f "$tmp_cfg"
        log_msg "Surfing config.yaml 校验失败，已跳过"
    fi
}

apply_all() {
    [ -f "$DISABLE_FILE" ] && { stop_agh; return 0; }
    lock_acquire || return 1
    patch_surfing
    sync_agh_yaml
    sync_ipv6_rules
    sync_v4_rules
    lock_release
}

set_prop() {
    local k="$1" v="$2"
    if grep -q "^${k}=" "$CFG" 2>/dev/null; then
        sed -i "s|^${k}=.*|${k}=${v}|" "$CFG"
    else
        echo "${k}=${v}" >> "$CFG"
    fi
}

set_ipv6_mode() {
    local mode="$1"
    case "$mode" in
        off|block|on) ;;
        status|"") load_cfg; echo "ipv6_mode=$ipv6_mode"; return 0 ;;
        *) echo "Usage: $0 ipv6 [off|block|on|status]"; return 1 ;;
    esac
    lock_acquire || return 1
    set_prop "ipv6_mode" "$mode"
    sync_agh_yaml
    lock_release
    apply_all
    log_msg "IPv6 模式已切换为: $mode"
    echo "ipv6_mode=$mode"
}

set_dns_mode() {
    local mode="$1"
    case "$mode" in
        redir-host|fake-ip) ;;
        status|"") load_cfg; echo "dns_mode=$dns_mode"; return 0 ;;
        *) echo "Usage: $0 dnsmode [redir-host|fake-ip|status]"; return 1 ;;
    esac
    lock_acquire || return 1
    set_prop "dns_mode" "$mode"
    sync_agh_yaml
    lock_release
    apply_all
    echo "dns_mode=$mode"
}

print_status() {
    load_cfg
    local apid="" cpid="" wv6=0 droute="agh->direct" ims=""
    apid=$(agh_pid || true)
    cpid=$(pidof -s clash || pidof -s mihomo || true)
    [ -n "$cpid" ] && droute="agh->mihomo"
    wv6=$(ip -6 addr show wlan0 scope global 2>/dev/null | grep -c "inet6" || true)
    for p in /sys/class/net/rmnet_data*; do
        [ -e "$p" ] || continue
        local n="${p##*/}"
        ip -6 addr show "$n" 2>/dev/null | grep -q "scope global" && ! ip -4 addr show "$n" 2>/dev/null | grep -q "inet " && ims="${ims:+$ims }$n"
    done
    cat <<EOF
agh_running=$([ -n "$apid" ] && echo true || echo false)
agh_pid=${apid:-0}
surfing_running=$([ -n "$cpid" ] && echo true || echo false)
surfing_pid=${cpid:-0}
dns_route=$droute
ipv6_mode=$ipv6_mode
dns_mode=$dns_mode
dns_port=$dns_port
web_port=$web_port
wlan0_global_v6=${wv6:-0}
ims_ifaces=${ims:-none}
EOF
}

watch_loop() {
    local p c targets=""
    for p in /proc/[0-9]*; do
        [ "$p" = "/proc/$$" ] && continue
        [ -r "$p/cmdline" ] || continue
        c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
        case "$c" in *"$SELF watch"*) exit 0 ;; *inotifyd*"$SELF"*) kill "${p#/proc/}" 2>/dev/null ;; esac
    done

    [ -e /data/misc/net/rt_tables ] && targets="$targets /data/misc/net/rt_tables:w"
    [ -d /data/adb/box_bll/run ] && targets="$targets /data/adb/box_bll/run:dn"
    [ -d /data/adb/box_bll/scripts ] && targets="$targets /data/adb/box_bll/scripts:wn"
    [ -d "$CLASH_DIR" ] && targets="$targets $CLASH_DIR:wn"
    [ -n "$targets" ] && /system/bin/inotifyd "$SELF" $targets </dev/null >/dev/null 2>&1 &

    while true; do
        [ -f "$DISABLE_FILE" ] && { stop_agh; sleep 10; continue; }
        [ -z "$(agh_pid || true)" ] && start_agh
        apply_all
        sleep 60
    done
}

case "$1" in
    start) start_agh ;;
    stop) stop_agh ;;
    restart) kill_agh_proc; start_agh; apply_all ;;
    apply) apply_all ;;
    ipv6) set_ipv6_mode "$2" ;;
    dnsmode) set_dns_mode "$2" ;;
    status) print_status ;;
    watch) watch_loop ;;
    *[wdncmyae0DM]*)
        case "$2:$3" in
            */run:clash.pid) sleep 1; apply_all ;;
            *rt_tables:|*/scripts:box.iptables|*/clash:config.yaml) sleep 0.5; apply_all ;;
        esac
        ;;
    *) echo "Usage: $0 {start|stop|restart|apply|ipv6 [off|block|on|status]|dnsmode [redir-host|fake-ip|status]|status|watch}"; exit 1 ;;
esac
