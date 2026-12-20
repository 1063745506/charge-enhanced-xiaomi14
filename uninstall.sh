#!/system/bin/sh
# 充电增强 v3.6.4 卸载: 完整还原
M=/data/adb/modules/charge-enhanced
VEND=/data/vendor/thermal/config

# 1. 停守护 + 恢复 sysfs 默认
for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
  c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
  case "$c" in "sh $M/enhanced.sh"*) kill $p 2>/dev/null;; esac
done
i=0
while [ $i -lt 3 ]; do
  alive=0
  for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
    c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
    case "$c" in "sh $M/enhanced.sh"*) alive=1;; esac
  done
  [ "$alive" = "0" ] && break
  sleep 1; i=$((i+1))
done
if [ "$alive" = "1" ]; then
  for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
    c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
    case "$c" in "sh $M/enhanced.sh"*) kill -9 $p 2>/dev/null;; esac
  done
fi
B=/sys/class/power_supply/battery
echo 5350000 > $B/constant_charge_current 2>/dev/null
echo 0 > $B/charge_control_limit 2>/dev/null
echo 0 > /sys/class/qcom-battery/sport_mode 2>/dev/null

# 2. 还原原厂温控表
#    运行时目录必须是加密格式, 从系统分区的原厂位置拷回(按优先级):
#    /odm/etc -> /vendor/etc -> /system/vendor/etc
#    注意: 明文备份引擎读不了, 故不再保留 tables-orig。
chattr -R -i $VEND 2>/dev/null
chmod -R u+rwX,go-w $VEND 2>/dev/null
for SRC in /odm/etc /vendor/etc /system/vendor/etc; do
  [ -d "$SRC" ] || continue
  n=0
  for f in $SRC/thermal-*.conf; do
    [ -f "$f" ] && cp -f "$f" $VEND/ 2>/dev/null && n=$((n+1))
  done
  [ "$n" -gt 0 ] && break
done

# 3. 清运行数据
rm -f $M/data/.sess_cur 2>/dev/null
exit 0
