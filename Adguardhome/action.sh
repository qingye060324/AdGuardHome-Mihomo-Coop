#!/system/bin/sh
AGH_DIR="/data/adb/agh"
YAML_FILE="$AGH_DIR/bin/AdGuardHome.yaml"
PORT=$(sed -n 's/^[[:space:]]*address:[[:space:]]*127\.0\.0\.1:\([0-9]*\).*/\1/p' "$YAML_FILE" | head -n 1)
[ -z "$PORT" ] && PORT=3000
echo "正在打开 AdGuardHome 控制面板 (http://127.0.0.1:$PORT)..."
am start -a android.intent.action.VIEW -d "http://127.0.0.1:$PORT"
