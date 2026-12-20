#!/system/bin/sh
# 充电增强 v3.6.4 开机启动: 应用引擎级温控表 + 拉起守护
# 表应用失败不 abort —— 守护层(ccc 档位)仍独立工作, 下次开机重试
MODDIR=${0%/*}
T=$MODDIR/tables-enc
VEND=/data/vendor/thermal/config

umask 077
mkdir -p $MODDIR/data

# 停旧实例并等退出(超时强杀), 避免旧实例 trap 延迟覆盖新实例写入
for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
  c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
  case "$c" in "sh $MODDIR/enhanced.sh"*) kill $p 2>/dev/null;; esac
done
i=0
while [ $i -lt 3 ]; do
  alive=0
  for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
    c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
    case "$c" in "sh $MODDIR/enhanced.sh"*) alive=1;; esac
  done
  [ "$alive" = "0" ] && break
  sleep 1; i=$((i+1))
done
if [ "$alive" = "1" ]; then
  for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
    c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
    case "$c" in "sh $MODDIR/enhanced.sh"*) kill -9 $p 2>/dev/null;; esac
  done
fi

# 应用引擎级温控表: 引擎开机常把 runtime 目录清空, 故全量灌入(同名覆盖+缺失补齐)
n=0; total=0
for f in $T/*.conf; do [ -f "$f" ] && total=$((total+1)); done
[ -f /odm/etc/thermal-chg-only.conf ] && total=$((total+1))
if [ -d "$T" ] && [ -d "$VEND" ]; then
  chattr -R -i $VEND 2>/dev/null
  chmod -R u+rwX,go-w $VEND 2>/dev/null
  if [ -w $VEND ]; then
    for f in $T/*.conf; do
      cp -f $f $VEND/ 2>/dev/null && n=$((n+1))
    done
    # 明文的充电专用表(odm 同名)一并补齐
    if [ -f /odm/etc/thermal-chg-only.conf ]; then
      cp -f /odm/etc/thermal-chg-only.conf $VEND/ 2>/dev/null && n=$((n+1))
    fi
  fi
fi
echo "$(date '+%m-%d %H:%M:%S') tables applied: $n/$total" >> $MODDIR/data/apply.log 2>/dev/null
# apply.log 只保留最近 30 条, 避免开机次数多了无限增长
[ "$(wc -l < $MODDIR/data/apply.log 2>/dev/null)" -gt 30 ] 2>/dev/null && tail -20 $MODDIR/data/apply.log > $MODDIR/data/apply.log.t && mv -f $MODDIR/data/apply.log.t $MODDIR/data/apply.log

# 拉起守护(setsid 脱离会话, 标准输入输出全部脱离 —— 避免 KSU 环境下 nohup 管道挂起)
setsid sh $MODDIR/enhanced.sh >/dev/null 2>&1 </dev/null &
exit 0
