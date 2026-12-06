#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/box_bll/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"

AGH_DIR="/data/adb/agh"
MAIN_LOG="$AGH_DIR/agh.log"
BACKUP_DIR="$AGH_DIR/backup"
CLASH_BIN="/data/adb/box_bll/bin/clash"
CLASH_DIR="/data/adb/box_bll/clash"
RULES_DIR="$CLASH_DIR/rules"

SURF_IPTABLES="${SURF_IPTABLES:-/data/adb/box_bll/scripts/box.iptables}"
SURF_CONFIG="${SURF_CONFIG:-/data/adb/box_bll/clash/config.yaml}"
DRY_RUN="${DRY_RUN:-0}"

log_msg() {
    echo "$(date '+%F %T') [AutoGuard] $1" >> "$MAIN_LOG"
}

restore_ims_ipv6() {
    for iface_path in /sys/class/net/rmnet_data*; do
        [ -e "$iface_path" ] || continue
        iface="${iface_path##*/}"
        ip link show "$iface" 2>/dev/null | grep -q "UP" || continue
        if ! ip -4 addr show "$iface" 2>/dev/null | grep -q "inet "; then
            dis_file="/proc/sys/net/ipv6/conf/$iface/disable_ipv6"
            if [ -r "$dis_file" ] && [ "$(cat "$dis_file" 2>/dev/null)" = "1" ]; then
                echo 0 > "$dis_file" 2>/dev/null
                echo 2 > "/proc/sys/net/ipv6/conf/$iface/accept_ra" 2>/dev/null
                ndc interface ipv6 "$iface" enable >/dev/null 2>&1
                log_msg "已恢复纯 IPv6 IMS 网卡 $iface 的 IPv6 状态"
            fi
        fi
    done
}

patch_box_iptables() {
    [ -f "$SURF_IPTABLES" ] || return 0
    if grep -q "AGH_IMS_GUARD" "$SURF_IPTABLES" 2>/dev/null; then
        return 0
    fi

    tmp_ipt="/data/local/tmp/agh_patch_box_iptables.$$"
    has_mkdir_tmp=0
    grep -q 'mkdir -p "/dev/tmp"' "$SURF_IPTABLES" 2>/dev/null && has_mkdir_tmp=1

    awk -v has_mkdir_tmp="$has_mkdir_tmp" '
    BEGIN { in_dis6 = 0; brace = 0; skip_gid9000 = 0 }
    /^disable_ipv6\(\)/ {
        in_dis6 = 1
        brace = 0
    }
    {
        if (in_dis6) {
            for (i = 1; i <= length($0); i++) {
                c = substr($0, i, 1)
                if (c == "{") brace++
                else if (c == "}") brace--
            }
        }

        if (!has_mkdir_tmp && /^case "\$1" in/) {
            print "mkdir -p \"/dev/tmp\" 2>/dev/null"
            has_mkdir_tmp = 1
        }

        print $0

        if (in_dis6 && index($0, "if echo \"$name\" | grep -qE \"${pattern}\"; then") > 0) {
            print "        # AGH_IMS_GUARD: 仅在双栈蜂窝网卡上关闭 IPv6；纯 IPv6 网卡（如 VoLTE/VoNR IMS rmnet_data*）保留 IPv6"
            print "        if echo \"$name\" | grep -qE \"^rmnet\"; then"
            print "            if ! ip -4 addr show \"$name\" 2>/dev/null | grep -q \"inet \"; then"
            print "                continue"
            print "            fi"
            print "        fi"
        }

        if (index($0, "-t nat -I BOX_LOCAL 1 -m owner --uid-owner \"${box_user}\" --gid-owner \"${box_group}\" -j RETURN") > 0) {
            print "  ${iptables} -t nat -I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN"
        }
        if (index($0, "-t mangle -I BOX_LOCAL 1 -m owner --uid-owner \"${box_user}\" --gid-owner \"${box_group}\" -j RETURN") > 0) {
            print "  ${iptables} -t mangle -I BOX_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN"
        }
        if (index($0, "-t nat -I CLASH_DNS_LOCAL 1 -m owner --uid-owner \"${box_user}\" --gid-owner \"${box_group}\" -j RETURN") > 0) {
            print "    ${iptables} -t nat -I CLASH_DNS_LOCAL 1 -m owner --uid-owner 0 --gid-owner 9000 -j RETURN"
        }
        if (index($0, "-t nat -A CLASH_DNS_EXTERNAL -p udp --dport 53 -j REDIRECT --to-ports \"${clash_dns_port}\"") > 0) {
            line_tcp = $0
            sub(/-p udp/, "-p tcp", line_tcp)
            print line_tcp
        }
        if (index($0, "-t nat -A CLASH_DNS_LOCAL -p udp --dport 53 -j REDIRECT --to-ports \"${clash_dns_port}\"") > 0) {
            line_tcp = $0
            sub(/-p udp/, "-p tcp", line_tcp)
            print line_tcp
        }

        if (in_dis6 && brace <= 0 && $0 ~ /\}/) {
            in_dis6 = 0
        }
    }' "$SURF_IPTABLES" > "$tmp_ipt"

    if ! grep -q "AGH_IMS_GUARD" "$tmp_ipt" || ! grep -q -- "--gid-owner 9000 -j RETURN" "$tmp_ipt"; then
        echo "[patch_surfing] box.iptables patch verification failed (markers missing)"
        rm -f "$tmp_ipt"
        return 1
    fi
    if ! /system/bin/sh -n "$tmp_ipt" >/dev/null 2>&1; then
        echo "[patch_surfing] box.iptables syntax check (/system/bin/sh -n) failed"
        rm -f "$tmp_ipt"
        return 1
    fi

    if [ "$DRY_RUN" = "1" ]; then
        echo "[DRY_RUN] box.iptables patched & sh -n passed: $tmp_ipt"
        return 0
    fi

    mkdir -p "$BACKUP_DIR"
    cp -af "$SURF_IPTABLES" "$BACKUP_DIR/box.iptables.pre_patch" 2>/dev/null
    mv -f "$tmp_ipt" "$SURF_IPTABLES"
    chown root:net_admin "$SURF_IPTABLES" 2>/dev/null
    chmod 711 "$SURF_IPTABLES" 2>/dev/null
    restore_ims_ipv6
    log_msg "检测到 Surfing box.iptables 已更新，已自动重打协同补丁（GID 9000 豁免 + TCP 53 + IMS 保护）"
    return 0
}

patch_config_yaml() {
    [ -f "$SURF_CONFIG" ] || return 0
    if grep -q "AGH_Ads_域" "$SURF_CONFIG" 2>/dev/null; then
        return 0
    fi

    if [ ! -f "$RULES_DIR/AGH_Ads.mrs" ] || [ ! -f "$RULES_DIR/AGH_White.mrs" ]; then
        [ -x "$AGH_DIR/scripts/sync_mrs.sh" ] && "$AGH_DIR/scripts/sync_mrs.sh" >/dev/null 2>&1
    fi

    tmp_cfg="/data/local/tmp/agh_patch_config.$$.yaml"
    has_noads=0
    has_reject_group=0
    has_custom=0
    grep -q "^[[:space:]]*No-ads-all_域:" "$SURF_CONFIG" 2>/dev/null && has_noads=1
    grep -q "⛔️ 禁止·拒绝连接" "$SURF_CONFIG" 2>/dev/null && has_reject_group=1
    grep -q "RULE-SET,自定义规则," "$SURF_CONFIG" 2>/dev/null && has_custom=1

    awk -v has_noads="$has_noads" -v has_reject="$has_reject_group" -v has_custom="$has_custom" '
    BEGIN {
        in_dns = 0
        in_rules = 0
        inserted_rp = 0
        inserted_rules = 0
    }
    /^ipv6:[[:space:]]*true/ {
        print "ipv6: false"
        next
    }
    /^dns:[[:space:]]*$/ {
        in_dns = 1
        in_rules = 0
        print "dns:"
        print "  enable: true"
        print "  ipv6: false"
        print "  use-system-hosts: false"
        print "  listen: 0.0.0.0:1053"
        print "  fake-ip-range: 198.18.0.0/16"
        print "  enhanced-mode: fake-ip"
        print "  fake-ip-filter:"
        print "    - \"RULE-SET:CN_域\""
        print "    - \"RULE-SET:Private_域\""
        print "    - \"RULE-SET:GoogleFCM_域\""
        print "    - \"RULE-SET:自定义规则\""
        if (has_noads) print "    - \"RULE-SET:No-ads-all_域\""
        print "    - \"RULE-SET:AGH_Ads_域\""
        print "    - \"+.msftconnecttest.com\""
        print "    - \"+.msftncsi.com\""
        print "    - \"+.lan\""
        print "    - \"+.local\""
        print "    - \"localhost.ptlogin2.qq.com\""
        print "    - \"+.ntp.org\""
        print "    - \"time.*.com\""
        print "    - \"time.*.gov\""
        print "  proxy-server-nameserver:"
        print "    - https://223.5.5.5:443/dns-query#🌐 本机·本地直连&h3=false"
        print "    - https://1.12.12.12:443/dns-query#🌐 本机·本地直连&h3=false"
        print "    - 127.0.0.1:5391"
        print "  nameserver-policy:"
        print "    \"RULE-SET:AGH_Ads_域\": rcode://name_error"
        if (has_noads) print "    \"RULE-SET:No-ads-all_域\": rcode://name_error"
        print "    \"RULE-SET:自定义规则\":"
        print "      - 127.0.0.1:5391"
        print "    \"RULE-SET:CN_域\":"
        print "      - 127.0.0.1:5391"
        print "    \"RULE-SET:Private_域\":"
        print "      - 127.0.0.1:5391"
        print "    \"RULE-SET:Microsoft_域\":"
        print "      - 127.0.0.1:5391"
        print "    \"RULE-SET:Apple_域\":"
        print "      - 127.0.0.1:5391"
        print "  nameserver:"
        print "    - https://8.8.8.8:443/dns-query#DNS连接&h3=false"
        print "    - https://94.140.14.140:443/dns-query#DNS连接&h3=false"
        print "    - https://1.1.1.1:443/dns-query#DNS连接&h3=false"
        print "  direct-nameserver:"
        print "    - 127.0.0.1:5391"
        next
    }
    {
        if (in_dns) {
            if ($0 ~ /^[A-Za-z0-9_-]+:/) {
                in_dns = 0
            } else {
                next
            }
        }

        if ($0 ~ /^rule-providers:[[:space:]]*$/) {
            in_rules = 0
            print $0
            if (!inserted_rp) {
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
                inserted_rp = 1
            }
            next
        }

        if ($0 ~ /^rules:[[:space:]]*$/) {
            in_rules = 1
            print $0
            next
        }

        if (in_rules && $0 ~ /^[A-Za-z0-9_-]+:/) {
            in_rules = 0
        }

        if (in_rules) {
            if (has_reject && $0 ~ /^[[:space:]]*-[[:space:]]*DST-PORT,853,DNS连接[[:space:]]*$/) {
                print "  - DST-PORT,853,⛔️ 禁止·拒绝连接"
                if (!has_custom && !inserted_rules) {
                    print "  - RULE-SET,AGH_White_域,PASS"
                    if (has_noads) print "  - RULE-SET,No-ads-all_域,广告拦截"
                    print "  - RULE-SET,AGH_Ads_域,广告拦截"
                    inserted_rules = 1
                }
                next
            }
            if (inserted_rules && has_noads && $0 ~ /^[[:space:]]*-[[:space:]]*RULE-SET,No-ads-all_域,/) {
                next
            }
            print $0
            if (!inserted_rules && has_custom && $0 ~ /^[[:space:]]*-[[:space:]]*RULE-SET,自定义规则,/) {
                print "  - RULE-SET,AGH_White_域,PASS"
                if (has_noads) print "  - RULE-SET,No-ads-all_域,广告拦截"
                print "  - RULE-SET,AGH_Ads_域,广告拦截"
                inserted_rules = 1
            } else if (!inserted_rules && !has_custom && $0 ~ /^[[:space:]]*-[[:space:]]*DST-PORT,853,/) {
                print "  - RULE-SET,AGH_White_域,PASS"
                if (has_noads) print "  - RULE-SET,No-ads-all_域,广告拦截"
                print "  - RULE-SET,AGH_Ads_域,广告拦截"
                inserted_rules = 1
            }
            next
        }

        print $0
    }' "$SURF_CONFIG" > "$tmp_cfg"

    if ! "$CLASH_BIN" -t -f "$tmp_cfg" -d "$CLASH_DIR" >/dev/null 2>&1; then
        echo "[patch_surfing] clash -t validation failed for patched config"
        "$CLASH_BIN" -t -f "$tmp_cfg" -d "$CLASH_DIR" 2>&1 | tail -n 10
        rm -f "$tmp_cfg"
        return 1
    fi

    if [ "$DRY_RUN" = "1" ]; then
        echo "[DRY_RUN] config.yaml patched & clash -t passed: $tmp_cfg"
        return 0
    fi

    mkdir -p "$BACKUP_DIR"
    cp -af "$SURF_CONFIG" "$BACKUP_DIR/config.yaml.pre_patch" 2>/dev/null
    mv -f "$tmp_cfg" "$SURF_CONFIG"
    chown root:net_admin "$SURF_CONFIG" 2>/dev/null
    chmod 644 "$SURF_CONFIG" 2>/dev/null
    log_msg "检测到 Surfing config.yaml 被重置，已自动重打 DNS/去广告/纯IPv4 协同配置并通过 clash -t 校验"

    if pidof -s clash >/dev/null 2>&1 || pidof -s mihomo >/dev/null 2>&1; then
        if command -v curl >/dev/null 2>&1 && curl -sf -X PUT "http://127.0.0.1:9090/configs?force=true" -d "{\"path\":\"$SURF_CONFIG\"}" >/dev/null 2>&1; then
            log_msg "已通过 Mihomo API 热重载配置"
        else
            /data/adb/box_bll/scripts/box.service restart >/dev/null 2>&1
            /data/adb/box_bll/scripts/box.iptables enable >/dev/null 2>&1
            log_msg "已重启 Surfing 服务使新配置生效"
        fi
    fi
    return 0
}

patch_box_iptables
rc1=$?
patch_config_yaml
rc2=$?
[ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ]
