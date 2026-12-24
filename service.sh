#!/system/bin/sh
# 充电增强 v4.0.7 开机启动: 按 CORE 拉起守护 + 引擎温控表自愈
MODDIR=${0%/*}
M=/data/adb/modules/charge-enhanced
D=$M/data
CORE=sh
[ -f "$D/config" ] && { C=$(sed -n 's/^CORE=//p' "$D/config" 2>/dev/null | head -1); [ "$C" = "rust" ] && CORE=rust; }
umask 077
mkdir -p $D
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
if [ "$CORE" = "rust" ] && [ -x "$M/bin/ce-daemon" ]; then
  setsid $M/bin/ce-daemon >/dev/null 2>$D/rust_err.log </dev/null &
else
  setsid sh $MODDIR/enhanced.sh >/dev/null 2>&1 </dev/null &
fi
(
  i=0
  while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
  sleep 20
  TS=$(cat $MODDIR/data/thermal_set 2>/dev/null)
  case "$TS" in stock|soft55|nolimit) ;; *) exit 0 ;; esac
  C=/data/vendor/thermal/config
  [ -d "$C" ] || exit 0
  ini=$(cat $C/files.ini 2>/dev/null | tr -d ' \t\r\n')
  [ "$ini" = "chg-$TS" ] || need=1
  [ "$need" = "1" ] && { sh $MODDIR/thermal.sh apply "$TS" >/dev/null 2>&1; exit 0; }
  [ "$(ls $C/thermal-*.conf 2>/dev/null | wc -l)" -ge 100 ] || need=1
  if [ "$need" != "1" ]; then
    diffcnt=0
    for f in $MODDIR/tables/$TS/*.conf; do
      n=$(basename $f)
      cmp -s "$f" "$C/$n" 2>/dev/null || { diffcnt=1; break; }
    done
    [ "$diffcnt" = "1" ] && need=1
  fi
  [ "$need" = "1" ] && { chattr -i /data/vendor/thermal $C $C/* 2>/dev/null; sh $MODDIR/thermal.sh apply "$TS" >/dev/null 2>&1; }
) &
exit 0
