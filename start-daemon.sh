#!/system/bin/sh
# 充电增强: 停止旧守护并等待退出(超时强杀), 再拉起新实例
M=/data/adb/modules/charge-enhanced
stop_old() {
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
    [ "$alive" = "0" ] && return 0
    sleep 1; i=$((i+1))
  done
  # 可能卡在 sleep 里, 强杀避免旧实例 trap 延迟执行覆盖新实例写入
  for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
    c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
    case "$c" in "sh $M/enhanced.sh"*) kill -9 $p 2>/dev/null;; esac
  done
  sleep 0.2 2>/dev/null
  return 0
}
stop_old
setsid sh $M/enhanced.sh >/dev/null 2>&1 </dev/null &
sleep 1
if pgrep -f "charge-enhanced/enhanced.sh" >/dev/null 2>&1; then
  echo "守护已启动"
else
  echo "启动失败, 查看 $M/data/log"
  exit 1
fi
exit 0
