#!/system/bin/sh
# 充电增强 v3.5 卸载: 完整还原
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

# 2. 还原原厂温控表(备份于 tables-orig)
if [ -d $M/tables-orig ]; then
  chattr -R -i $VEND 2>/dev/null
  chmod -R u+rwX,go-w $VEND 2>/dev/null
  for f in $M/tables-orig/*.conf; do
    b=$(basename $f)
    [ -f "$VEND/$b" ] && cp -f $f $VEND/$b 2>/dev/null
  done
fi

# 3. 清运行数据
rm -f $M/data/.sess_cur 2>/dev/null
exit 0
