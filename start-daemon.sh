#!/system/bin/sh
# 充电增强: 停止旧守护并等待退出(超时强杀), 再按 CORE 拉起新实例
M=/data/adb/modules/charge-enhanced
D=$M/data
CORE=sh
[ -f "$D/config" ] && { C=$(sed -n 's/^CORE=//p' "$D/config" 2>/dev/null | head -1); [ "$C" = "rust" ] && CORE=rust; }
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
  umask 077; setsid $M/bin/ce-daemon >/dev/null 2>$M/data/rust_err.log </dev/null &
else
  setsid sh $M/enhanced.sh >/dev/null 2>&1 </dev/null &
fi
sleep 1
if [ -n "$(ce_pids)" ]; then
  echo "守护已启动 ($CORE)"
else
  echo "启动失败, 查看 $M/data/log"
  exit 1
fi
exit 0
