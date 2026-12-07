#!/system/bin/sh
SKIPUNZIP=1

locale=$(getprop persist.sys.locale | tr '[:upper:]' '[:lower:]')
[ -z "$locale" ] && locale="zh"
msg() { case "$locale" in en*) ui_print "$1" ;; *) ui_print "$2" ;; esac; }

for m in /data/adb/modules/*; do
  [ -f "$m/system/etc/hosts" ] && [ -f "$m/module.prop" ] && [ ! -f "$m/disable" ] && \
    msg "- Warning: Hosts module detected ($(grep_prop name "$m/module.prop"))" \
        "- 提示: 检测到已启用的 Hosts 模块 ($(grep_prop name "$m/module.prop"))，建议按需禁用以免冲突"
done

AGH_DIR="/data/adb/agh"
BIN_DIR="$AGH_DIR/bin"
SCRIPT_DIR="$AGH_DIR/scripts"

msg "- Extracting module files" "- 正在解压模块文件"
for f in uninstall.sh module.prop service.sh action.sh; do
  unzip -o "$ZIPFILE" "$f" -d "$MODPATH" >/dev/null
done
unzip -o "$ZIPFILE" "webroot/*" -d "$MODPATH" >/dev/null 2>&1 || true

# 停止旧进程并解锁旧脚本（含兼容清理 V1 NoAdsService 锁定的占位文件）
for p in /proc/[0-9]*; do
  [ -r "$p/cmdline" ] || continue
  c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
  case "$c" in "$BIN_DIR/AdGuardHome"*|*"$SCRIPT_DIR/"*|*inotifyd*agh.sh*) kill -9 "${p#/proc/}" 2>/dev/null ;; esac
done
if [ -f "$SCRIPT_DIR/NoAdsService.sh" ]; then
  while IFS= read -r line; do
    case "$line" in *block_ad*)
      path="${line#*\"}"; path="${path%%\"*}"
      [ -e "$path" ] && { chattr -R -i "$path" 2>/dev/null; rm -rf "$path"; } ;;
    esac
  done < "$SCRIPT_DIR/NoAdsService.sh"
fi
find "$SCRIPT_DIR" "/data/adb/modules/AdGuardHome" -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null

# 备份旧配置并解压新版
mkdir -p "$AGH_DIR/backup" "$BIN_DIR" "$SCRIPT_DIR"
[ -f "$BIN_DIR/AdGuardHome.yaml" ] && cp -f "$BIN_DIR/AdGuardHome.yaml" "$AGH_DIR/backup/AdGuardHome.yaml.bak"
[ -f "$SCRIPT_DIR/config.prop" ] && cp -f "$SCRIPT_DIR/config.prop" "$AGH_DIR/backup/config.prop.bak"
rm -rf "$AGH_DIR/ifw" "$SCRIPT_DIR" "$BIN_DIR/agh_pid"
mkdir -p "$SCRIPT_DIR"

unzip -o "$ZIPFILE" "scripts/*" -d "$AGH_DIR" >/dev/null
unzip -o "$ZIPFILE" "bin/*" -d "$AGH_DIR" >/dev/null

find "$AGH_DIR" -type d -exec chmod 0700 {} \;
chmod 0755 "$MODPATH"/*.sh "$BIN_DIR/AdGuardHome" "$SCRIPT_DIR"/*.sh
chmod 0644 "$SCRIPT_DIR/config.prop"
chown root:net_raw "$BIN_DIR/AdGuardHome"
chown root:9000 "$BIN_DIR/AdGuardHome.yaml"
chmod 0600 "$BIN_DIR/AdGuardHome.yaml"

[ -d "/data/adb/box_bll" ] && msg "- Surfing detected: auto-coop will apply on boot." "- 检测到 Surfing：重启后将自动完成协同配置。"
msg "- Done. Reboot device." "- 安装完成，请重启设备生效。"
