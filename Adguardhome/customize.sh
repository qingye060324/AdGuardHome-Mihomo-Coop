#!/system/bin/sh
SKIPUNZIP=1

# 多语言检测
locale=$(getprop persist.sys.locale | tr '[:upper:]' '[:lower:]')
[ -z "$locale" ] && locale="zh"
ui_print "- $locale"
case $locale in
  en*) language=en ;;
  *)   language=zh ;;
esac
i18n_print() {
  [ "$language" = "zh" ] && ui_print "$2" || ui_print "$1"
}

# 提示 Hosts 类模块冲突（不强行移除第三方模块）
for module in /data/adb/modules/*; do
  [ -f "$module/system/etc/hosts" ] && [ -f "$module/module.prop" ] && [ ! -f "$module/disable" ] && {
    i18n_print "- Warning: Hosts module detected ($(grep_prop name "$module/module.prop")), consider disabling it to avoid DNS/hosts conflicts." "- 提示: 检测到已启用的 Hosts 模块 ($(grep_prop name "$module/module.prop"))，建议按需禁用以免冲突。"
  }
done

AGH_DIR="/data/adb/agh"
BIN_DIR="$AGH_DIR/bin"
SCRIPT_DIR="$AGH_DIR/scripts"
BACKUP_DIR="$AGH_DIR/backup"
ADGPATH="/data/adb/modules/AdGuardHome"

i18n_print "- Extracting basic module files" "- 正在解压模块基本文件"
for file in uninstall.sh module.prop service.sh action.sh; do
  unzip -o "$ZIPFILE" "$file" -d "$MODPATH" >/dev/null
done

# 检查并停止运行中的进程
if [ -d "$AGH_DIR" ]; then
  i18n_print "- Stopping AdGuardHome and helper processes" "- 正在停止运行中的 AdGuardHome 及守护进程"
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
fi

# 清理 NoAdsService 锁定的残留文件
[ -f "$AGH_DIR/scripts/NoAdsService.sh" ] && {
  i18n_print "- Cleaning locked ad-cache placeholders" "- 正在清理旧版锁定的广告占位文件"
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
}

# 备份已有配置
if [ -d "$AGH_DIR" ]; then
  i18n_print "- Backing up existing configuration" "- 正在备份现有配置"
  mkdir -p "$BACKUP_DIR"
  [ -f "$BIN_DIR/AdGuardHome.yaml" ] && cp -f "$BIN_DIR/AdGuardHome.yaml" "$BACKUP_DIR/AdGuardHome.yaml.bak"
  [ -f "$SCRIPT_DIR/config.prop" ] && cp -f "$SCRIPT_DIR/config.prop" "$BACKUP_DIR/config.prop.bak"
fi

# 解锁旧版脚本可能存在的 chattr +i 保护
if [ -d "$SCRIPT_DIR" ] || [ -d "$ADGPATH" ]; then
  find "$SCRIPT_DIR" "$ADGPATH" -type f -name "*.sh" -exec chattr -i {} \; 2>/dev/null
fi

# 清理旧脚本及旧版临时残留（保留用户数据目录）
rm -rf "$AGH_DIR/ifw" "$AGH_DIR/scripts" "$BIN_DIR/agh_pid"

# 解压文件
mkdir -p "$AGH_DIR" "$BIN_DIR" "$SCRIPT_DIR" "$BACKUP_DIR"
i18n_print "- Extracting AdGuardHome binary & scripts" "- 正在解压 AdGuardHome 核心与协同脚本"
unzip -o "$ZIPFILE" "scripts/*" -d "$AGH_DIR" >/dev/null
unzip -o "$ZIPFILE" "bin/*" -d "$AGH_DIR" >/dev/null

# 设置权限（不加 chattr +i，方便用户自定义与热维护）
i18n_print "- Setting permissions" "- 正在设置文件权限"
find "$AGH_DIR" -type d -exec chmod 0700 {} \;
chmod 0755 "$MODPATH"/*.sh "$BIN_DIR/AdGuardHome" "$SCRIPT_DIR"/*.sh
chmod 0644 "$SCRIPT_DIR/config.prop"
chown root:net_raw "$BIN_DIR/AdGuardHome"
chown root:9000 "$BIN_DIR/AdGuardHome.yaml"
chmod 0600 "$BIN_DIR/AdGuardHome.yaml"

# 如已安装 Surfing，开机后将自动完成协同打补丁与 MRS 同步
if [ -d "/data/adb/box_bll" ]; then
  i18n_print "- Surfing detected: auto-coop patch & MRS sync will apply on boot." "- 检测到 Surfing(Mihomo)：重启后将自动完成协同补丁与规则集同步。"
fi

i18n_print "- Installation complete. Reboot device." "- 安装完成，请重启设备生效。"
