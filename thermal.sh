#!/system/bin/sh
# 充电增强: 温控表管理入口(CORE=rust 走 Rust 实现, 否则走原版 thermal.sh.orig)
M=/data/adb/modules/charge-enhanced
C=$(sed -n 's/^CORE=//p' "$M/data/config" 2>/dev/null | head -1)
if [ "$C" = "rust" ] && [ -x "$M/bin/ce-daemon" ]; then
  exec $M/bin/ce-daemon thermal "$@"
fi
exec sh "$M/thermal.sh.orig" "$@"
