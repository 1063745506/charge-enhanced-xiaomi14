#!/system/bin/sh
M=/data/adb/modules/charge-enhanced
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
rm -f $M/data/.sess_cur 2>/dev/null
echo "已停止, ccc 已交还系统默认"
exit 0
