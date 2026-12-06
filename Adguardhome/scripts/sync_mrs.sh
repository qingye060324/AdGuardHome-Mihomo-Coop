#!/system/bin/sh
# 将 AdGuardHome 的全部规则（内置远程规则 + 本地 userfilters + user_rules）合并编译为 Mihomo 高速二进制规则集 (.mrs)
export PATH="/data/adb/box_bll/bin:/data/adb/ksu/bin:$PATH"

AGH_DIR="/data/adb/agh"
CLASH_BIN="/data/adb/box_bll/bin/clash"
RULES_DIR="/data/adb/box_bll/clash/rules"
TMP_DIR="/data/local/tmp/agh_mrs_sync"

rm -rf "$TMP_DIR"
mkdir -p "$TMP_DIR" "$RULES_DIR"

YAML_AD="$TMP_DIR/agh_ads.yaml"
YAML_WHITE="$TMP_DIR/agh_white.yaml"

# 1. 提取白名单域名 (仅接受纯域名级 @@||domain^ 或 @@||domain^$important，拒绝带路径 / 或其他修饰符的规则)
{
  cat "$AGH_DIR/bin/data/filters/1721861844.txt" 2>/dev/null
  sed -n '/^user_rules:/,/^[a-z_]*:/p' "$AGH_DIR/bin/AdGuardHome.yaml" 2>/dev/null | sed "s/^[[:space:]]*- *['\"]*//; s/['\"]*$//"
} | awk '
  { sub(/\r$/, "") }
  /^@@\|\|[A-Za-z0-9._*-]+\^?(\$important)?[[:space:]]*$/ {
    s = substr($0, 5)
    sub(/[\^\$].*$/, "", s)
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
    s = tolower(s)
    sub(/\.$/, "", s)
    if (s == "" || s ~ /[^a-z0-9._*-]/) next
    if (s ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) next
    if (index(s, "*") > 0) {
      if (substr(s, 1, 2) == "*." && index(substr(s, 3), "*") == 0) {
        print "+." substr(s, 3)
      }
      next
    }
    print "+." s
  }
' | sort -u > "$TMP_DIR/white.raw"

# 2. 提取黑名单域名 (仅接受纯域名级 ||domain^/$important 及 hosts 0.0.0.0/127.0.0.1 domain)
{
  cat "$AGH_DIR/bin/data/filters/1721861846.txt" \
      "$AGH_DIR/bin/data/filters/1735560833.txt" \
      "$AGH_DIR/bin/data/userfilters/"*.txt 2>/dev/null
  sed -n '/^user_rules:/,/^[a-z_]*:/p' "$AGH_DIR/bin/AdGuardHome.yaml" 2>/dev/null | sed "s/^[[:space:]]*- *['\"]*//; s/['\"]*$//"
} | awk '
  { sub(/\r$/, "") }
  /^\|\|[A-Za-z0-9._*-]+\^?(\$important)?[[:space:]]*$/ {
    s = substr($0, 3)
    sub(/[\^\$].*$/, "", s)
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
    s = tolower(s)
    sub(/\.$/, "", s)
    if (s == "" || s ~ /[^a-z0-9._*-]/) next
    if (s ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) next
    if (index(s, "*") > 0) {
      if (substr(s, 1, 2) == "*." && index(substr(s, 3), "*") == 0) {
        print "+." substr(s, 3)
      }
      next
    }
    print "+." s
    next
  }
  /^(0\.0\.0\.0|127\.0\.0\.1)[[:space:]]+/ {
    s = $2
    sub(/#.*$/, "", s)
    s = tolower(s)
    sub(/\.$/, "", s)
    if (s == "" || s == "localhost" || s == "ip6-localhost" || s == "ip6-loopback" || s == "hostname" || s == "broadcasthost" || s == "local") next
    if (s ~ /[^a-z0-9._-]/) next
    if (s ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) next
    print "+." s
  }
' | sort -u > "$TMP_DIR/ads.raw"

# 3. 用 awk 哈希表极速剔除白名单及其子域名
awk '
  NR==FNR {
    if (substr($0, 1, 2) == "+.") w[substr($0, 3)] = 1
    next
  }
  {
    d = (substr($0, 1, 2) == "+.") ? substr($0, 3) : $0
    if (d in w) next
    blocked = 0
    while ((idx = index(d, ".")) > 0) {
      d = substr(d, idx + 1)
      if (d in w) { blocked = 1; break }
    }
    if (!blocked) print $0
  }
' "$TMP_DIR/white.raw" "$TMP_DIR/ads.raw" > "$TMP_DIR/ads.clean"

echo "payload:" > "$YAML_AD"
awk '{ print "  - '\''" $0 "'\''" }' "$TMP_DIR/ads.clean" >> "$YAML_AD"

echo "payload:" > "$YAML_WHITE"
if [ -s "$TMP_DIR/white.raw" ]; then
  awk '{ print "  - '\''" $0 "'\''" }' "$TMP_DIR/white.raw" >> "$YAML_WHITE"
else
  echo "  - '+.invalid.agh-white'" >> "$YAML_WHITE"
fi

"$CLASH_BIN" convert-ruleset domain yaml "$YAML_AD" "$RULES_DIR/AGH_Ads.mrs"
"$CLASH_BIN" convert-ruleset domain yaml "$YAML_WHITE" "$RULES_DIR/AGH_White.mrs"
chown root:net_admin "$RULES_DIR/AGH_Ads.mrs" "$RULES_DIR/AGH_White.mrs" 2>/dev/null
chmod 644 "$RULES_DIR/AGH_Ads.mrs" "$RULES_DIR/AGH_White.mrs"

AD_COUNT=$(wc -l < "$TMP_DIR/ads.clean" | tr -d ' ')
WHITE_COUNT=$(wc -l < "$TMP_DIR/white.raw" | tr -d ' ')
rm -rf "$TMP_DIR"
echo "Synced AGH -> Mihomo MRS: ads=${AD_COUNT}, whitelist=${WHITE_COUNT}"
