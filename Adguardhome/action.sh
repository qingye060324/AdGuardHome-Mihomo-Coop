#!/system/bin/sh
web_port=3000
[ -r /data/adb/agh/scripts/config.prop ] && . /data/adb/agh/scripts/config.prop
echo "正在打开 AdGuardHome 控制面板 (http://127.0.0.1:${web_port:-3000})..."
am start -a android.intent.action.VIEW -d "http://127.0.0.1:${web_port:-3000}"
