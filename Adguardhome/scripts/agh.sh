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

clash_dns_active() {
    clash_running && iptables -w 2 -t nat -C OUTPUT -j CLASH_DNS_LOCAL >/dev/null 2>&1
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

start_agh() {
    load_cfg
    [ -f "$DISABLE_FILE" ] && return 0
    [ -n "$(agh_pid)" ] && return 0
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
    if [ -n "$(agh_pid)" ]; then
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

    if [ "$ipv6_mode" = "on" ]; then
        del_chain ip6tables filter INPUT AGH_V6_IN
        del_chain ip6tables filter OUTPUT AGH_V6_OUT
        local d name
        for d in /proc/sys/net/ipv6/conf/*; do
            name="${d##*/}"
            case "$name" in wlan*|ap*|swlan*|softap*|p2p*|rmnet*)
                echo 0 > "$d/disable_ipv6" 2>/dev/null
                echo 2 > "$d/accept_ra" 2>/dev/null
                ndc interface ipv6 "$name" enable >/dev/null 2>&1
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

        local d name
        for d in /proc/sys/net/ipv6/conf/*; do
            name="${d##*/}"
            case "$name" in
                wlan*|ap*|swlan*|softap*|p2p*)
                    if ip -6 addr show "$name" scope global 2>/dev/null | grep -q "inet6"; then
                        echo 0 > "$d/accept_ra" 2>/dev/null
                        ip -6 addr flush dev "$name" scope global 2>/dev/null
                        ndc interface ipv6 "$name" disable >/dev/null 2>&1
                        echo 1 > "$d/disable_ipv6" 2>/dev/null
                    fi
                    ;;
                rmnet*)
                    if ip -4 addr show "$name" 2>/dev/null | grep -q "inet " && \
                       ip -6 addr show "$name" scope global 2>/dev/null | grep -q "inet6"; then
                        echo 0 > "$d/accept_ra" 2>/dev/null
                        ip -6 addr flush dev "$name" scope global 2>/dev/null
                        ndc interface ipv6 "$name" disable >/dev/null 2>&1
                        echo 1 > "$d/disable_ipv6" 2>/dev/null
                    fi
                    ;;
            esac
        done
    else
        del_chain ip6tables filter INPUT AGH_V6_IN
    fi

    # 阻断非 IMS 的 IPv6 出站（53/853/TCP/UDP）
    local ims_uid="" ims_ifaces="" iface_path iface sig
    [ -r /data/system/packages.list ] && ims_uid=$(awk '$1=="org.codeaurora.ims"{print $2; exit}' /data/system/packages.list 2>/dev/null)
    for iface_path in /sys/class/net/rmnet_data*; do
        [ -e "$iface_path" ] || continue
        iface="${iface_path##*/}"
        if ip -6 addr show "$iface" 2>/dev/null | grep -q "scope global"; then
            ip -4 addr show "$iface" 2>/dev/null | grep -q "inet " || ims_ifaces="${ims_ifaces:+$ims_ifaces }$iface"
        fi
    done
    sig="${ims_uid}|${ims_ifaces}"
    local prev_sig=""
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

    # 兼容 Surfing v7.10+ IPV6_DISABLE：补充 VoLTE/VoNR IMS 免死金牌
    if ip6tables -w 2 -t filter -S IPV6_DISABLE >/dev/null 2>&1; then
        for iface in $ims_ifaces; do
            ip6tables -w 2 -t filter -C IPV6_DISABLE -o "$iface" -j RETURN 2>/dev/null || \
                ip6tables -w 2 -t filter -I IPV6_DISABLE 1 -o "$iface" -j RETURN 2>/dev/null
        done
        [ -n "$ims_uid" ] && {
            ip6tables -w 2 -t filter -C IPV6_DISABLE -m owner --uid-owner "$ims_uid" -j RETURN 2>/dev/null || \
                ip6tables -w 2 -t filter -I IPV6_DISABLE 1 -m owner --uid-owner "$ims_uid" -j RETURN 2>/dev/null
        }
        ip6tables -w 2 -t filter -C IPV6_DISABLE -p ipv6-icmp -j RETURN 2>/dev/null || \
            ip6tables -w 2 -t filter -I IPV6_DISABLE 1 -p ipv6-icmp -j RETURN 2>/dev/null
        ip6tables -w 2 -t filter -C IPV6_DISABLE -d fe80::/10 -j RETURN 2>/dev/null || \
            ip6tables -w 2 -t filter -I IPV6_DISABLE 1 -d fe80::/10 -j RETURN 2>/dev/null
        ip6tables -w 2 -t filter -C IPV6_DISABLE -o lo -j RETURN 2>/dev/null || \
            ip6tables -w 2 -t filter -I IPV6_DISABLE 1 -o lo -j RETURN 2>/dev/null
    fi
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

    if clash_dns_active; then
        # Surfing 开启：撤掉 ADGUARD NAT，确保 Surfing 链豁免 GID 9000 并含 TCP 53
        if iptables -w 2 -t nat -C OUTPUT -j ADGUARD 2>/dev/null; then
            while iptables -w 2 -t nat -D OUTPUT -j ADGUARD 2>/dev/null; do :; done
            iptables -w 2 -t nat -F ADGUARD 2>/dev/null
        fi
        local cport="1053" p pos
        [ -r "$SURF_BOX_CFG" ] && p=$(awk -F'"' '/^clash_dns_port=/{print $2; exit}' "$SURF_BOX_CFG" 2>/dev/null) && [ -n "$p" ] && cport="$p"
        for tbl in mangle nat; do
            iptables -w 2 -t "$tbl" -nL BOX_LOCAL >/dev/null 2>&1 && {
                if ! iptables -w 2 -t "$tbl" -C BOX_LOCAL -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null; then
                    pos=1; iptables -w 2 -t "$tbl" -S BOX_LOCAL 2>/dev/null | sed -n '2p' | grep -q 'SURF_GATE_' && pos=2
                    iptables -w 2 -t "$tbl" -I BOX_LOCAL "$pos" -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null
                fi
            }
        done
        iptables -w 2 -t nat -nL CLASH_DNS_LOCAL >/dev/null 2>&1 && {
            if ! iptables -w 2 -t nat -C CLASH_DNS_LOCAL -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null; then
                pos=1; iptables -w 2 -t nat -S CLASH_DNS_LOCAL 2>/dev/null | sed -n '2p' | grep -q 'SURF_GATE_' && pos=2
                iptables -w 2 -t nat -I CLASH_DNS_LOCAL "$pos" -m owner --uid-owner 0 --gid-owner 9000 -j RETURN 2>/dev/null
            fi
            iptables -w 2 -t nat -C CLASH_DNS_LOCAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null || \
                iptables -w 2 -t nat -A CLASH_DNS_LOCAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null
        }
        iptables -w 2 -t nat -nL CLASH_DNS_EXTERNAL >/dev/null 2>&1 && {
            iptables -w 2 -t nat -C CLASH_DNS_EXTERNAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null || \
                iptables -w 2 -t nat -A CLASH_DNS_EXTERNAL -p tcp --dport 53 -j REDIRECT --to-ports "$cport" 2>/dev/null
        }
    elif [ "$fallback_hijack" = "true" ]; then
        # Surfing 关闭：AGH 接管 53 兜底
        iptables -w 2 -t nat -N ADGUARD 2>/dev/null
        if ! iptables -w 2 -t nat -C ADGUARD -p udp --dport 53 -j REDIRECT --to-ports "$dns_port" 2>/dev/null; then
            iptables -w 2 -t nat -F ADGUARD
            iptables -w 2 -t nat -A ADGUARD -m owner --uid-owner 0 --gid-owner 9000 -j RETURN
            iptables -w 2 -t nat -A ADGUARD -m owner --uid-owner 0 --gid-owner 3005 -j RETURN
            iptables -w 2 -t nat -A ADGUARD -p udp --dport 53 -j REDIRECT --to-ports "$dns_port"
            iptables -w 2 -t nat -A ADGUARD -p tcp --dport 53 -j REDIRECT --to-ports "$dns_port"
        fi
        iptables -w 2 -t nat -C OUTPUT -j ADGUARD 2>/dev/null || iptables -w 2 -t nat -I OUTPUT 1 -j ADGUARD
    fi
}

compile_mrs() {
    [ -x "$CLASH_BIN" ] || return 0
    local tmp="/data/local/tmp/agh_mrs.$$"
    mkdir -p "$tmp" "$CLASH_DIR/rules"
    {
        cat "$AGH_DIR/bin/data/filters/"*.txt "$AGH_DIR/bin/data/userfilters/"*.txt 2>/dev/null
        sed -n '/^user_rules:/,/^[a-z_]*:/p' "$YAML" 2>/dev/null | sed "s/^[[:space:]]*- *['\"]*//; s/['\"]*$//"
    } | awk -v yad="$tmp/ads.yaml" -v ywh="$tmp/white.yaml" '
    { sub(/\r$/, "") }
    /^@@\|\|[A-Za-z0-9._*-]+\^?(\$important)?[[:space:]]*$/ {
        s = tolower(substr($0, 5)); sub(/[\^\$].*$/, "", s); sub(/\.$/, "", s)
        if (s != "" && s !~ /[^a-z0-9._*-]/ && s !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
            if (index(s, "*") == 0) w[s] = 1
            else if (substr(s, 1, 2) == "*." && index(substr(s, 3), "*") == 0) w[substr(s, 3)] = 1
        }
        next
    }
    /^\|\|[A-Za-z0-9._*-]+\^?(\$important)?[[:space:]]*$/ {
        s = tolower(substr($0, 3)); sub(/[\^\$].*$/, "", s); sub(/\.$/, "", s)
        if (s != "" && s !~ /[^a-z0-9._*-]/ && s !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
            if (index(s, "*") == 0) a[s] = 1
            else if (substr(s, 1, 2) == "*." && index(substr(s, 3), "*") == 0) a[substr(s, 3)] = 1
        }
        next
    }
    /^(0\.0\.0\.0|127\.0\.0\.1)[[:space:]]+/ {
        s = tolower($2); sub(/#.*$/, "", s); sub(/\.$/, "", s)
        if (s != "" && s !~ /^(localhost|ip6-localhost|ip6-loopback|hostname|broadcasthost|local)$/ && s !~ /[^a-z0-9._-]/ && s !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) a[s] = 1
    }
    END {
        print "payload:" > ywh
        wc = 0
        for (d in w) { print "  - '\''+." d "'\''" > ywh; wc++ }
        if (wc == 0) print "  - '\''+.invalid.agh-white'\''" > ywh
        close(ywh)

        print "payload:" > yad
        ac = 0
        for (d in a) {
            if (d in w) continue
            p = d; skip = 0
            while ((idx = index(p, ".")) > 0) { p = substr(p, idx + 1); if (p in w) { skip = 1; break } }
            if (!skip) { print "  - '\''+." d "'\''" > yad; ac++ }
        }
        if (ac == 0) print "  - '\''+.invalid.agh-ads'\''" > yad
        close(yad)
        printf "ads=%d whitelist=%d\n", ac, wc
    }' > "$tmp/counts"

    "$CLASH_BIN" convert-ruleset domain yaml "$tmp/ads.yaml" "$CLASH_DIR/rules/AGH_Ads.mrs" >/dev/null 2>&1
    "$CLASH_BIN" convert-ruleset domain yaml "$tmp/white.yaml" "$CLASH_DIR/rules/AGH_White.mrs" >/dev/null 2>&1
    chown root:net_admin "$CLASH_DIR/rules/AGH_Ads.mrs" "$CLASH_DIR/rules/AGH_White.mrs" 2>/dev/null
    chmod 644 "$CLASH_DIR/rules/AGH_Ads.mrs" "$CLASH_DIR/rules/AGH_White.mrs" 2>/dev/null
    log_msg "MRS 同步完成 ($(cat "$tmp/counts" 2>/dev/null))"
    rm -rf "$tmp"
    if clash_running && command -v curl >/dev/null 2>&1; then
        curl -sf -X PUT "http://127.0.0.1:9090/providers/rules/AGH_Ads_%E5%9F%9F" >/dev/null 2>&1
        curl -sf -X PUT "http://127.0.0.1:9090/providers/rules/AGH_White_%E5%9F%9F" >/dev/null 2>&1
    fi
}

patch_surfing() {
    load_cfg
    # 1. 修补 box.iptables（幂等，自动移除旧版并植入 AGH_COOP_V3）
    if [ -f "$SURF_IPT" ] && ! grep -q "AGH_COOP_V3" "$SURF_IPT" 2>/dev/null; then
        local tmp_ipt="/data/local/tmp/agh_ipt.$$"
        local has_tmp=0
        grep -q 'mkdir -p "/dev/tmp"' "$SURF_IPT" 2>/dev/null && has_tmp=1
        awk -v has_tmp="$has_tmp" '
        BEGIN { in_dis6=0; br=0; skip_wifi=0; skip_ims=0 }
        /^[[:space:]]*# AGH_WIFI_IPV6_GUARD:/ { skip_wifi=1; next }
        skip_wifi { if ($0 ~ /^[[:space:]]*esac[[:space:]]*$/) skip_wifi=0; next }
        /^[[:space:]]*# AGH_IMS_GUARD:/ { skip_ims=4; next }
        /^[[:space:]]*# AGH_COOP_V[23]:/ { skip_ims=3; next }
        skip_ims > 0 { skip_ims--; next }
        /--gid-owner 9000 -j RETURN/ || /-A CLASH_DNS_(EXTERNAL|LOCAL) -p tcp --dport 53/ { next }
        /^disable_ipv6\(\)/ { in_dis6=1; br=0 }
        {
            if (in_dis6) { for (i=1; i<=length($0); i++) { c=substr($0,i,1); if(c=="{") br++; else if(c=="}") br-- } }
            if (!has_tmp && /^case "\$1" in/) { print "mkdir -p \"/dev/tmp\" 2>/dev/null"; has_tmp=1 }
            if (index($0, "printf \x27%s\\n\x27 \"-I OUTPUT -j BOX_LOCAL\" >> \"$mfile\"") > 0)
                print "  printf \x27%s\\n\x27 \"-I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN\" >> \"$mfile\""
            print $0
            if (in_dis6 && index($0, "if echo \"$name\" | grep -qE \"${pattern}\"; then") > 0) {
                print "        # AGH_COOP_V3: 纯 IPv6 网卡（如 VoLTE/VoNR IMS rmnet_data*）保留 IPv6"
                print "        if echo \"$name\" | grep -qE \"^rmnet\"; then"
                print "            ip -4 addr show \"$name\" 2>/dev/null | grep -q \"inet \" || continue"
                print "        fi"
            }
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
            if (in_dis6 && br <= 0 && /\}/) in_dis6=0
        }' "$SURF_IPT" > "$tmp_ipt"
        if grep -q "AGH_COOP_V3" "$tmp_ipt" && /system/bin/sh -n "$tmp_ipt" >/dev/null 2>&1; then
            mkdir -p "$AGH_DIR/backup"
            cp -af "$SURF_IPT" "$AGH_DIR/backup/box.iptables.pre_patch" 2>/dev/null
            mv -f "$tmp_ipt" "$SURF_IPT"
            chown root:net_admin "$SURF_IPT" 2>/dev/null; chmod 711 "$SURF_IPT" 2>/dev/null
            log_msg "已自动修补 box.iptables (AGH_COOP_V3)"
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

    # 3. 修补 config.yaml（仅在缺少 AGH_Ads_域 或 ipv6/enhanced-mode 不一致时触发）
    [ -f "$SURF_CFG" ] || return 0
    local v6_bool="false"
    [ "$ipv6_mode" = "on" ] && v6_bool="true"
    local need_cfg=0
    grep -q "AGH_Ads_域" "$SURF_CFG" 2>/dev/null || need_cfg=1
    grep -q "^ipv6:[[:space:]]*${v6_bool}[[:space:]]*$" "$SURF_CFG" 2>/dev/null || need_cfg=1
    grep -q "^  ipv6:[[:space:]]*${v6_bool}[[:space:]]*$" "$SURF_CFG" 2>/dev/null || need_cfg=1
    grep -q "^  enhanced-mode:[[:space:]]*${dns_mode}[[:space:]]*$" "$SURF_CFG" 2>/dev/null || need_cfg=1
    [ "$need_cfg" -eq 0 ] && return 0

    [ -f "$CLASH_DIR/rules/AGH_Ads.mrs" ] && [ -f "$CLASH_DIR/rules/AGH_White.mrs" ] || compile_mrs

    local tmp_cfg="/data/local/tmp/agh_cfg.$$.yaml"
    local has_noads=0 has_rej=0 has_custom=0 has_bili=0 has_dy=0 has_xhs=0
    grep -q "^[[:space:]]*No-ads-all_域:" "$SURF_CFG" 2>/dev/null && has_noads=1
    grep -q "⛔️ 禁止·拒绝连接" "$SURF_CFG" 2>/dev/null && has_rej=1
    grep -q "RULE-SET,自定义规则," "$SURF_CFG" 2>/dev/null && has_custom=1
    grep -q "^[[:space:]]*BiliBili_域:" "$SURF_CFG" 2>/dev/null && has_bili=1
    grep -q "^[[:space:]]*DouYin_域:" "$SURF_CFG" 2>/dev/null && has_dy=1
    grep -q "^[[:space:]]*XiaoHongShu_域:" "$SURF_CFG" 2>/dev/null && has_xhs=1

    awk -v v6="$v6_bool" -v dmode="$dns_mode" -v dport="$dns_port" \
        -v noads="$has_noads" -v rej="$has_rej" -v cust="$has_custom" \
        -v bili="$has_bili" -v dy="$has_dy" -v xhs="$has_xhs" \
        -v has_agh_rp="$(grep -c '^[[:space:]]*AGH_Ads_域:' "$SURF_CFG" 2>/dev/null)" \
        -v has_agh_rl="$(grep -c 'RULE-SET,AGH_Ads_域,' "$SURF_CFG" 2>/dev/null)" '
    BEGIN { in_dns=0; in_rules=0; ins_rp=0; ins_rl=0 }
    /^ipv6:/ { print "ipv6: " v6; next }
    /^dns:[[:space:]]*$/ {
        in_dns=1; in_rules=0
        print "dns:"
        print "  enable: true"
        print "  ipv6: " v6
        print "  use-system-hosts: false"
        print "  listen: 0.0.0.0:1053"
        print "  fake-ip-range: 198.18.0.0/16"
        print "  enhanced-mode: " dmode
        print "  fake-ip-filter:"
        print "    - \"RULE-SET:CN_域\""
        print "    - \"RULE-SET:Private_域\""
        print "    - \"RULE-SET:GoogleFCM_域\""
        print "    - \"RULE-SET:自定义规则\""
        if (noads) print "    - \"RULE-SET:No-ads-all_域\""
        print "    - \"RULE-SET:AGH_Ads_域\""
        print "    - \"+.msftconnecttest.com\""
        print "    - \"+.msftncsi.com\""
        print "    - \"+.lan\""
        print "    - \"+.local\""
        print "    - \"localhost.ptlogin2.qq.com\""
        print "    - \"+.ntp.org\""
        print "  proxy-server-nameserver:"
        print "    - https://223.5.5.5:443/dns-query#🌐 本机·本地直连&h3=false"
        print "    - https://1.12.12.12:443/dns-query#🌐 本机·本地直连&h3=false"
        print "    - 127.0.0.1:" dport
        print "  nameserver-policy:"
        print "    \"RULE-SET:AGH_Ads_域\": rcode://name_error"
        if (noads) print "    \"RULE-SET:No-ads-all_域\": rcode://name_error"
        print "    \"RULE-SET:自定义规则\": [127.0.0.1:" dport "]"
        print "    \"RULE-SET:CN_域\": [127.0.0.1:" dport "]"
        print "    \"RULE-SET:Private_域\": [127.0.0.1:" dport "]"
        if (bili) print "    \"RULE-SET:BiliBili_域\": [127.0.0.1:" dport "]"
        if (dy) print "    \"RULE-SET:DouYin_域\": [127.0.0.1:" dport "]"
        if (xhs) print "    \"RULE-SET:XiaoHongShu_域\": [127.0.0.1:" dport "]"
        print "    \"RULE-SET:Microsoft_域\": [127.0.0.1:" dport "]"
        print "    \"RULE-SET:Apple_域\": [127.0.0.1:" dport "]"
        print "  nameserver:"
        print "    - https://8.8.8.8:443/dns-query#DNS连接&h3=false"
        print "    - https://94.140.14.140:443/dns-query#DNS连接&h3=false"
        print "    - https://1.1.1.1:443/dns-query#DNS连接&h3=false"
        print "  direct-nameserver:"
        print "    - 127.0.0.1:" dport
        next
    }
    {
        if (in_dns) { if ($0 ~ /^[A-Za-z0-9_-]+:/) in_dns=0; else next }
        if (/^rule-providers:[[:space:]]*$/) {
            in_rules=0; print $0
            if (has_agh_rp == 0 && !ins_rp) {
                print "  AGH_White_域:"
                print "    type: file"
                print "    behavior: domain"
                print "    format: mrs"
                print "    path: ./rules/AGH_White.mrs"
                print "  AGH_Ads_域:"
                print "    type: file"
                print "    behavior: domain"
                print "    format: mrs"
                print "    path: ./rules/AGH_Ads.mrs"
                ins_rp=1
            }
            next
        }
        if (/^rules:[[:space:]]*$/) { in_rules=1; print $0; next }
        if (in_rules && /^[A-Za-z0-9_-]+:/) in_rules=0
        if (in_rules) {
            if (rej && /^[[:space:]]*-[[:space:]]*DST-PORT,853,DNS连接[[:space:]]*$/) {
                print "  - DST-PORT,853,⛔️ 禁止·拒绝连接"
                if (has_agh_rl == 0 && !cust && !ins_rl) {
                    print "  - RULE-SET,AGH_White_域,PASS"
                    if (noads) print "  - RULE-SET,No-ads-all_域,广告拦截"
                    print "  - RULE-SET,AGH_Ads_域,广告拦截"
                    ins_rl=1
                }
                next
            }
            if (has_agh_rl == 0 && ins_rl && noads && /^[[:space:]]*-[[:space:]]*RULE-SET,No-ads-all_域,/) next
            print $0
            if (has_agh_rl == 0 && !ins_rl && ((cust && /^[[:space:]]*-[[:space:]]*RULE-SET,自定义规则,/) || (!cust && /^[[:space:]]*-[[:space:]]*DST-PORT,853,/))) {
                print "  - RULE-SET,AGH_White_域,PASS"
                if (noads) print "  - RULE-SET,No-ads-all_域,广告拦截"
                print "  - RULE-SET,AGH_Ads_域,广告拦截"
                ins_rl=1
            }
            next
        }
        print $0
    }' "$SURF_CFG" > "$tmp_cfg"

    if "$CLASH_BIN" -t -f "$tmp_cfg" -d "$CLASH_DIR" >/dev/null 2>&1; then
        mkdir -p "$AGH_DIR/backup"
        cp -af "$SURF_CFG" "$AGH_DIR/backup/config.yaml.pre_patch" 2>/dev/null
        mv -f "$tmp_cfg" "$SURF_CFG"
        chown root:net_admin "$SURF_CFG" 2>/dev/null; chmod 644 "$SURF_CFG" 2>/dev/null
        log_msg "已同步 Surfing config.yaml (ipv6=$v6_bool, dns_mode=$dns_mode)"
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
    local aaaa="true" old_pid w=0
    [ "$mode" = "on" ] && aaaa="false"
    if [ -f "$YAML" ] && grep -q "aaaa_disabled:" "$YAML"; then
        sed -i "s/^\([[:space:]]*aaaa_disabled:\).*/\1 $aaaa/" "$YAML"
        old_pid=$(agh_pid || true)
        if [ -n "$old_pid" ]; then
            kill "$old_pid" 2>/dev/null
            while [ -n "$(agh_pid || true)" ] && [ "$w" -lt 15 ]; do
                sleep 0.2
                w=$((w + 1))
            done
            start_agh
        fi
    fi
    lock_release
    apply_all
    log_msg "IPv6 模式已切换为: $mode (aaaa_disabled=$aaaa)"
    echo "ipv6_mode=$mode"
}

set_dns_mode() {
    local mode="$1"
    case "$mode" in
        redir-host|fake-ip) ;;
        status|"") load_cfg; echo "dns_mode=$dns_mode"; return 0 ;;
        *) echo "Usage: $0 dnsmode [redir-host|fake-ip|status]"; return 1 ;;
    esac
    set_prop "dns_mode" "$mode"
    apply_all
    echo "dns_mode=$mode"
}

print_status() {
    load_cfg
    local apid="" cpid="" wv6=0 fb=false ims="" mrs_n=0
    apid=$(agh_pid || true)
    cpid=$(pidof -s clash || pidof -s mihomo || true)
    wv6=$(ip -6 addr show wlan0 scope global 2>/dev/null | grep -c "inet6" || true)
    iptables -w 2 -t nat -C OUTPUT -j ADGUARD 2>/dev/null && fb=true
    for p in /sys/class/net/rmnet_data*; do
        [ -e "$p" ] || continue
        local n="${p##*/}"
        ip -6 addr show "$n" 2>/dev/null | grep -q "scope global" && ! ip -4 addr show "$n" 2>/dev/null | grep -q "inet " && ims="${ims:+$ims }$n"
    done
    [ -f "$CLASH_DIR/rules/AGH_Ads.mrs" ] && mrs_n=$(wc -c < "$CLASH_DIR/rules/AGH_Ads.mrs" 2>/dev/null || echo 0)
    cat <<EOF
agh_running=$([ -n "$apid" ] && echo true || echo false)
agh_pid=${apid:-0}
surfing_running=$([ -n "$cpid" ] && echo true || echo false)
surfing_pid=${cpid:-0}
fallback_active=$fb
ipv6_mode=$ipv6_mode
dns_mode=$dns_mode
dns_port=$dns_port
web_port=$web_port
wlan0_global_v6=${wv6:-0}
ims_ifaces=${ims:-none}
mrs_ads_bytes=$mrs_n
EOF
}

watch_loop() {
    local p c
    for p in /proc/[0-9]*; do
        [ "$p" = "/proc/$$" ] && continue
        [ -r "$p/cmdline" ] || continue
        c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
        case "$c" in *"$SELF watch"*) exit 0 ;; *inotifyd*"$SELF"*) kill "${p#/proc/}" 2>/dev/null ;; esac
    done

    local targets=""
    [ -e /data/misc/net/rt_tables ] && targets="$targets /data/misc/net/rt_tables:w"
    [ -d /data/adb/box_bll/run ] && targets="$targets /data/adb/box_bll/run:dn"
    [ -d /data/adb/box_bll/scripts ] && targets="$targets /data/adb/box_bll/scripts:wn"
    [ -d "$CLASH_DIR" ] && targets="$targets $CLASH_DIR:wn"
    [ -n "$targets" ] && /system/bin/inotifyd "$SELF" $targets </dev/null >/dev/null 2>&1 &

    while true; do
        [ -f "$DISABLE_FILE" ] && { stop_agh; sleep 10; continue; }
        [ -z "$(agh_pid)" ] && start_agh
        apply_all
        sleep 60
    done
}

case "$1" in
    start) start_agh ;;
    stop) stop_agh ;;
    restart) stop_agh; sleep 1; start_agh; apply_all ;;
    apply) apply_all ;;
    mrs) compile_mrs ;;
    ipv6) set_ipv6_mode "$2" ;;
    dnsmode) set_dns_mode "$2" ;;
    status) print_status ;;
    watch) watch_loop ;;
    *[wdncmyae0DM]*)
        # inotifyd event callback: $1=events $2=target [$3=file]
        case "$2:$3" in
            */run:clash.pid)
                case "$1" in
                    *n*) (sleep 4; apply_all) </dev/null >/dev/null 2>&1 & ;;
                    *) sleep 0.5; apply_all; (sleep 3.5; apply_all) </dev/null >/dev/null 2>&1 & ;;
                esac
                ;;
            *rt_tables:|*/scripts:box.iptables|*/clash:config.yaml)
                sleep 0.5
                apply_all
                ;;
        esac
        ;;
    *) echo "Usage: $0 {start|stop|restart|apply|mrs|ipv6 [off|block|on|status]|dnsmode [redir-host|fake-ip|status]|status|watch}"; exit 1 ;;
esac
