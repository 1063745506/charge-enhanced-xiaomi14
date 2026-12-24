#!/system/bin/sh
# 充电增强 v4.0.8 卸载: 还原守护层节点 + 清掉本模块写入的温控表(回官方)
M=/data/adb/modules/charge-enhanced
ce_pids() {
  pidof ce-daemon 2>/dev/null
  pgrep -f "sh $M/enhanced.sh" 2>/dev/null
}
stop_old() {
  i=0
  while [ $i -lt 3 ]; do
    q=$(ce_pids)
    [ -z "$q" ] && return 0
    for p in $q; do kill $p 2>/dev/null; done
    sleep 1; i=$((i+1))
  done
  for p in $(ce_pids); do kill -9 $p 2>/dev/null; done
  sleep 0.2
  return 0
}
stop_old
B=/sys/class/power_supply/battery
echo 5350000 > $B/constant_charge_current 2>/dev/null
echo 0 > $B/charge_control_limit 2>/dev/null
echo 0 > /sys/class/qcom-battery/sport_mode 2>/dev/null
echo 0 > /sys/class/qcom-battery/thermal_remove 2>/dev/null
echo 0 > /sys/class/qcom-battery/fake_temp 2>/dev/null
C=/data/vendor/thermal/config
ini=$(cat $C/files.ini 2>/dev/null | tr -d ' \t\r\n')
case "$ini" in
  chg-*)
    chattr -i /data/vendor/thermal $C $C/* 2>/dev/null
    rm -f $C/*.conf $C/files.ini 2>/dev/null
    setprop ctl.restart mi_thermald 2>/dev/null
    ;;
esac
rm -f $M/data/.sess_cur $M/data/thermal_set 2>/dev/null
exit 0
