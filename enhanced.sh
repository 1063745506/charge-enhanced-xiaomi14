#!/system/bin/sh
# 充电增强 v3.9 — ccc 档位守护 (小米14/houji)
#
# 架构 = 实时档位守护 + 本模块 thermal.sh 管理的三套引擎温控表, 基于真机实测:
#   1. 温度每轮实时直读电池 temp 节点, 不冻结在开机值(充电口/外壳温度由引擎级温控表接管)
#   2. 全档位保持涓流不断充, 只有过热才走 ccl=16 强限流 + 通知
#   3. 降温自动回升, 未充电/温度失据自动交还系统默认
# 含: 心跳 / 历史 / 统计 / WebUI / 锚定杀进程
#
# 引擎限流(SIC 段 thermal_fcc_override)之上的第二层实时保护由本守护承担;
# 充电口/外壳温度降档由本模块 thermal.sh 的三套表管理, 电池温度档位由本守护 ccc 实时控制。
M=/data/adb/modules/charge-enhanced
D=$M/data
# 配置放 data/config: 模块目录里的 config 会被 OTA 安装整包覆盖, data 目录不会
mkdir -p "$D" 2>/dev/null
CFG=$D/config
[ -f "$CFG" ] || { [ -f "$M/config" ] && cp -f "$M/config" "$CFG" 2>/dev/null; }
[ -f "$CFG" ] || CFG=$M/config
LOG=$D/log; HIST=$D/history.log; STATS=$D/stats; HB=$D/heartbeat; SESS=$D/sessions.log
FLAG_HOT=$D/.hot; FLAG_EXT=$D/.ext; FLAG_COLD=$D/.cold; GEARF=$D/.gear; SF=$D/.state; HYST=2
B=/sys/class/power_supply/battery
Q=/sys/class/qcom-battery
CC=$B/charge_control_limit
CCC=$B/constant_charge_current
CCC_SYS=5350000
DIS=$M/disable
UP=/sys/class/power_supply/usb
SESSCUR=$D/.sess_cur
QB=/sys/class/qcom-battery
FAKE=$QB/fake_temp

umask 077
mkdir -p $D
# 收紧运行数据权限: 原版 data 目录 777 / 日志 666, 任意应用可篡改统计与档位文件
chmod 700 $D 2>/dev/null
chmod 600 $D/* 2>/dev/null
chmod 600 $D/.gear $D/.hot $D/.ext $D/.sess_cur 2>/dev/null
touch $LOG $HIST $STATS 2>/dev/null
# 日志/历史行数用计数器跟踪(启动时数一次), 不再每次写都 wc -l 起进程
LOGN=$(wc -l < $LOG 2>/dev/null); [ -n "$LOGN" ] || LOGN=0
HISTL=$(wc -l < $HIST 2>/dev/null); [ -n "$HISTL" ] || HISTL=0

log() {
  LOGN=$((LOGN+1))
  echo "$(date '+%m-%d %H:%M:%S') $*" >> $LOG
  if [ "$LOGN" -gt 300 ]; then
    tail -150 $LOG > $LOG.t && mv -f $LOG.t $LOG
    LOGN=150
  fi
}

# 电池温度(0.1K 原始值 → 摄氏度)。只认纯数字, 不可读返回失败 → 触发失据保护
# 结果放 TEMP_C(全局), 不再 echo 让调用方 $( ) 起子进程
gettemp() {
  r=; read -r r < $B/temp 2>/dev/null
  case "$r" in ''|*[!0-9-]*) return 1;; esac
  TEMP_C=$((r/10))
  [ "$TEMP_C" -lt 0 ] && TEMP_C=0
  [ "$TEMP_C" -gt 100 ] && TEMP_C=100
  return 0
}

# 引擎体感温度 VIRTUAL-SENSOR0(毫度): 与温控表同款加权公式
# (权重 pa119/quiet799/charger48/cpu115/batt306/wifi-457, 补偿+1779)
# 引擎所有硬线(含原厂 boost_limit 断充)以它为判据, 电池温度只是六分之一权重
readvs0() {
  VS0M=
  r=; read -r r < $ZPA 2>/dev/null; case "$r" in ''|*[!0-9]*) return 1;; esac; pa=$r
  r=; read -r r < $ZQT 2>/dev/null; case "$r" in ''|*[!0-9]*) return 1;; esac; qt=$r
  r=; read -r r < $ZCH 2>/dev/null; case "$r" in ''|*[!0-9]*) return 1;; esac; chg=$r
  r=; read -r r < $ZCP 2>/dev/null; case "$r" in ''|*[!0-9]*) return 1;; esac; ctp=$r
  r=; read -r r < $ZW 2>/dev/null;  case "$r" in ''|*[!0-9]*) return 1;; esac; wf=$r
  r=; read -r r < $B/temp 2>/dev/null; case "$r" in ''|*[!0-9-]*) return 1;; esac
  VS0M=$(( (119*pa + 799*qt + 48*chg + 115*ctp + 306*r*100 - 457*wf) / 1000 + 1779 ))
  return 0
}

isnum() { case "$1" in ''|*[!0-9]*) return 1;; esac; return 0; }

setccc() {
  cv=; read -r cv < $CCC 2>/dev/null
  [ "$cv" = "$1" ] && return 0
  echo "$1" > $CCC 2>/dev/null
}
setccl() {
  cv=; read -r cv < $CC 2>/dev/null
  [ "$cv" = "$1" ] && return 0
  echo "$1" > $CC 2>/dev/null
}
setsport() {
  cv=; read -r cv < $Q/sport_mode 2>/dev/null
  [ "$cv" = "$1" ] && return 0
  echo "$1" > $Q/sport_mode 2>/dev/null
}

notify() {
  case "${2:-hot}" in
    hot)   [ "$NOTIFY" = "1" ] || return 0 ;;
    cold)  [ "$NOTIFY" = "1" ] || return 0 ;;
    taper) [ "$NOTIFY_TAPER" = "1" ] || return 0 ;;
    full)  [ "$NOTIFY_FULL" = "1" ] || return 0 ;;
  esac
  cmd notification post -S bigtext -t "充电增强" Tag_enhanced "$1" >/dev/null 2>&1
  return 0
}

addstat() {
  local k inc cval TODAY f
  k=$1; inc=${2:-1}
  # 按日分文件: stats.YYYYMMDD(当日) + stats(累计); 跨天自动滚动, 保留最近7天
  TODAY=$(date +%Y%m%d)
  # 开机瞬间系统时间可能未同步(1970), 此时落盘会污染按日统计; 等时间正常再记
  case "$TODAY" in 1970*) return 0;; esac
  if [ "$STAT_DAY" != "$TODAY" ]; then
    STAT_DAY=$TODAY
    ls -t $STATS.2* 2>/dev/null | tail -n +8 | xargs rm -f 2>/dev/null
  fi
  for f in $STATS.$TODAY $STATS; do
    cval=$(grep "^$k=" $f 2>/dev/null | cut -d= -f2)
    case "${cval:-0}" in ''|*[!0-9]*) cval=0;; esac
    grep -v "^$k=" $f 2>/dev/null > $f.t
    echo "$k=$((cval+inc))" >> $f.t
    mv -f $f.t $f
  done
}

# 历史 8 列: 时间|温度|功率W|电流mA|状态|ccc(uA)|电量|亮屏 —— 与 v2 图表格式兼容
writehist() {
  HISTL=$((HISTL+1))
  echo "$(date '+%H:%M:%S')|$1|$2|$3|$4|$5|$6|$7" >> $HIST
  if [ "$HISTL" -gt 1000 ]; then
    tail -500 $HIST > $HIST.t && mv -f $HIST.t $HIST
    HISTL=500
  fi
}

# 停掉旧的充电守护循环: 本模块启用期间由我们接管 ccc, 避免旧循环抢节点
kill_chargesa() {
  local p c
  for p in $(pgrep -f "ChargeSA/service.sh" 2>/dev/null); do
    c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
    case "$c" in *"/data/adb/modules/ChargeSA/service.sh"*)
      kill $p 2>/dev/null; log "已停用 ChargeSA 守护(pid=$p)";; esac
  done
  return 0
}

# 杀自己的旧实例(锚定 cmdline 前缀, 防误杀)
# 必须等旧实例 trap(restore_sys) 执行完再返回, 否则旧实例的 trap 会在本实例写完档位后
# 把 ccc 覆盖回 5350000 -> 守护在跑但 ccc 一直是默认值。
kill_self_old() {
  local p c i alive
  for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
    [ "$p" = "$$" ] && continue
    c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
    case "$c" in "sh $M/enhanced.sh"*|"sh ${0}"*) kill $p 2>/dev/null;; esac
  done
  i=0
  while [ $i -lt 3 ]; do
    alive=0
    for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
      [ "$p" = "$$" ] && continue
      c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
      case "$c" in "sh $M/enhanced.sh"*|"sh ${0}"*) alive=1;; esac
    done
    [ "$alive" = "0" ] && break
    sleep 1; i=$((i+1))
  done
  # 仍在(卡在 sleep 里)则强杀, 避免 trap 延迟覆盖
  if [ "$alive" = "1" ]; then
    for p in $(pgrep -f "charge-enhanced/enhanced.sh" 2>/dev/null); do
      [ "$p" = "$$" ] && continue
      c=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
      case "$c" in "sh $M/enhanced.sh"*|"sh ${0}"*) kill -9 $p 2>/dev/null;; esac
    done
  fi
  return 0
}

restore_sys() {
  setccc $CCC_SYS
  setccl 0
  setsport 0
  # fake 状态机一并复位: 否则拔线重插/暂停/失据恢复后 FAKE_ON 仍=1,
  # 下一充电轮会拿几分钟前的过期真值当当前温度, PROBE 窗口也错乱
  FAKE_ON=0; PROBE=0; FAKE_WT=0; FAKE_COOL=0; FAKE_REAL=
  # 固件断充抢救的两个节点必须随手清: 假温度残留会骗住 ADSP, thermal_remove 残留会裸奔
  [ "$(cat $QB/thermal_remove 2>/dev/null)" = "0" ] || echo 0 > $QB/thermal_remove 2>/dev/null
  [ "$(cat $FAKE 2>/dev/null)" = "0" ] || echo 0 > $FAKE 2>/dev/null
}

kill_self_old
# 节点写权限: 解除 chattr 只读即可; 仅 root 可写, 不再 chmod 777(避免任意应用改充电电流)
chattr -i $CCC 2>/dev/null
chmod 644 $CCC 2>/dev/null
chattr -i $B/constant_charge_current_max 2>/dev/null
chmod 644 $B/constant_charge_current_max 2>/dev/null
chattr -i $B/fast_charge_current 2>/dev/null
chmod 644 $B/fast_charge_current 2>/dev/null

DPMS=
for dd in /sys/class/drm/card0-DSI-1 /sys/class/drm/card0-*; do
  [ -r "$dd/dpms" ] && DPMS="$dd/dpms" && break
done

# VS0 六个温度源发现(热区按 type 匹配; battery 用 psy 节点, 与引擎 dump 数值一致)
ZPA=; ZQT=; ZCH=; ZCP=; ZW=
for z in /sys/class/thermal/thermal_zone*; do
  zt=; read -r zt < $z/type 2>/dev/null
  case "$zt" in
    pa_therm0)      ZPA=$z/temp;;
    quiet_therm)    ZQT=$z/temp;;
    charger_therm0) ZCH=$z/temp;;
    cpu_therm)     ZCP=$z/temp;;
    wifi_therm)     ZW=$z/temp;;
    battery)        ZBT=$z;;
  esac
done

# 统计落盘: 状态切换或累计满 60 秒才写一次(旧版每轮重写 stats 与 stats.日期 两个文件)
STAT_T=0
flushstat() {
  [ -n "$LAST" ] && [ "$LAST" != "INIT" ] && [ "$STAT_T" -gt 0 ] && addstat "$LAST" "$STAT_T"
  STAT_T=0
}

trap 'flushstat; restore_sys; log "daemon exited, 已交还系统默认"; exit 0' INT TERM HUP QUIT
restore_sys
VER=$(sed -n "s/^version=//p" $M/module.prop 2>/dev/null)
log "enhanced ${VER:-?} started pid=$$"
kill_chargesa

LAST=INIT
SLEEP_NOW=3
HIST_N=0; HIST_IDLE=0; LAST_CHG=0; VS0_LAST=0
KILL_N=0
FAKE_ON=0
FAKE_WT=0
FAKE_COOL=0
PROBE=0
FAKE_REAL=
# 会话续接: 守护重启时若正插着线且 .sess_cur 还在(说明会话没结束), 保留续用
# (v3.6.5: 旧版无条件 rm .sess_cur, 重启守护会把进行中的会话拆成两段)
SESS_ON=0
read -r chk < $B/status 2>/dev/null
if [ "$chk" = "Charging" ] && [ -f $SESSCUR ]; then
  SESS_ON=1; SESS_REJOIN=1
  log "会话续接: 重启时正在充电, 保留进行中的会话"
else
  rm -f $SESSCUR
fi

while true; do
  touch $HB 2>/dev/null
  # 周期性清理旧守护循环: 其开机后 1 分钟才起, 启动时杀一次会漏
  KILL_N=$((KILL_N+1))
  [ $((KILL_N % 20)) -eq 0 ] && kill_chargesa
  # 每轮重读配置(带合法性兜底)
  L0_T=5; L1_T=38; L2_T=41; L3_T=43; L4_T=45; L5_T=46; LEX_T=55
  C1=15600000; C2=12500000; C3=8000000; C4=5000000; C5=3000000; CEX=1000000; CEXT=300000; COLD_C=2000000
  SPORT_MODE=1; SOC_TAPER=90; SOC_TAPER_CCC=3500000; NOTIFY=1; NOTIFY_TAPER=1; NOTIFY_FULL=1
  LOOP_ACTIVE=3; LOOP_IDLE=10; UI_REFRESH=3
  VS0_EN=1; VS0_T=55
  TSET=0
  [ -f $CFG ] && . $CFG 2>/dev/null
  [ "$L1_T" -ge 25 ] 2>/dev/null && [ "$L1_T" -le 50 ] || L1_T=42
  # 每档既要递增, 也要有上限(防配置写坏时阈值失控->过热保护永不触发)
  [ "$L2_T" -gt "$L1_T" ] 2>/dev/null && [ "$L2_T" -le $((L1_T+20)) ] 2>/dev/null || L2_T=$((L1_T+2))
  [ "$L3_T" -gt "$L2_T" ] 2>/dev/null && [ "$L3_T" -le $((L2_T+20)) ] 2>/dev/null || L3_T=$((L2_T+2))
  [ "$L4_T" -gt "$L3_T" ] 2>/dev/null && [ "$L4_T" -le $((L3_T+20)) ] 2>/dev/null || L4_T=$((L3_T+2))
  [ "$L5_T" -gt "$L4_T" ] 2>/dev/null && [ "$L5_T" -le $((L4_T+20)) ] 2>/dev/null || L5_T=$((L4_T+2))
  [ "$LEX_T" -gt "$L5_T" ] 2>/dev/null && [ "$LEX_T" -le $((L5_T+15)) ] 2>/dev/null && [ "$LEX_T" -le 80 ] 2>/dev/null || LEX_T=$((L5_T+5))
  # 低温保护线: 低于此温度降小电流, 防止锂电低温大电流充电析锂
  isnum "$L0_T" && [ "$L0_T" -ge 0 ] 2>/dev/null && [ "$L0_T" -le 20 ] 2>/dev/null || L0_T=5
  # 电流值必须有下限(>0): 写0会导致 setccc 0 = 完全断充, 违背"任何档位不断充"原则
  for v in C1 C2 C3 C4 C5 CEX CEXT COLD_C; do
    eval "vv=\$$v"
    if ! isnum "$vv" || [ "$vv" -lt 100000 ] 2>/dev/null || [ "$vv" -gt 21000000 ] 2>/dev/null; then
      eval "$v=3000000"
    fi
  done
  isnum "$SOC_TAPER" && [ "$SOC_TAPER" -ge 0 ] && [ "$SOC_TAPER" -le 100 ] || SOC_TAPER=90
  isnum "$SOC_TAPER_CCC" && [ "$SOC_TAPER_CCC" -ge 100000 ] && [ "$SOC_TAPER_CCC" -le 21000000 ] || SOC_TAPER_CCC=3500000
  [ "$VS0_EN" = "0" ] || VS0_EN=1
  isnum "$VS0_T" && [ "$VS0_T" -ge 40 ] && [ "$VS0_T" -le 80 ] || VS0_T=55
  # 当前表以 data/thermal_set(thermal.sh apply 写入)为准: nolimit=1 soft55=2 stock=3
  ts=; read -r ts < $D/thermal_set 2>/dev/null
  case "$ts" in
    nolimit) TSET=1 ;;
    soft55)  TSET=2 ;;
    stock)   TSET=3 ;;
    *)       case "$TSET" in 1|2|3) ;; *) TSET=0 ;; esac ;;
  esac
  # nolimit(不管温度)下引擎已无断充线, VS0 预限自动失效; stock/soft55 保持预限护住 48/55 线
  if [ "$TSET" = "1" ] && [ "$VS0_EN" != "0" ]; then
    VS0_EN=0
    if grep -q '^VS0_EN=' $CFG 2>/dev/null; then
      sed -i "s/^VS0_EN=.*/VS0_EN=0/" $CFG 2>/dev/null
    else
      echo 'VS0_EN=0' >> $CFG 2>/dev/null
    fi
  fi
  [ "$SPORT_MODE" = "0" ] || SPORT_MODE=1
  [ "$NOTIFY" = "0" ] || NOTIFY=1
  [ "$NOTIFY_TAPER" = "0" ] || NOTIFY_TAPER=1
  [ "$NOTIFY_FULL" = "0" ] || NOTIFY_FULL=1
  isnum "$LOOP_ACTIVE" && [ "$LOOP_ACTIVE" -ge 1 ] && [ "$LOOP_ACTIVE" -le 60 ] || LOOP_ACTIVE=3
  isnum "$LOOP_IDLE" && [ "$LOOP_IDLE" -ge 1 ] && [ "$LOOP_IDLE" -le 60 ] || LOOP_IDLE=10
  # UI_REFRESH 是 WebUI 专用的界面刷新间隔, 守护只做兜底不使用
  isnum "$UI_REFRESH" && [ "$UI_REFRESH" -ge 1 ] && [ "$UI_REFRESH" -le 60 ] || UI_REFRESH=3

  if [ -f "$DIS" ]; then
    if [ "$LAST" != "paused" ]; then
      flushstat
      log "模块停用 → 暂停待命"
      LAST=paused; STAT_T=0
    fi
    restore_sys
    SLEEP_NOW=$LOOP_IDLE
    # 暂停时长按 60s 粒度内存累加后落盘(旧版每 10s 重写两个统计文件)
    STAT_T=$((STAT_T + SLEEP_NOW))
    [ "$STAT_T" -ge 60 ] && flushstat
    sleep $SLEEP_NOW
    continue
  fi

  sleep $SLEEP_NOW
  STATE=
  # 采样一律用 shell 内建 read(0 进程), 替代 $(cat ...) 的 2 进程
  soc=; charging=; cur=; vin=; vcur=; uvin=; ucur=
  read -r soc < $B/capacity 2>/dev/null
  read -r charging < $B/status 2>/dev/null
  read -r cur < $B/current_now 2>/dev/null
  read -r vin < $Q/bq2597x_bus_voltage 2>/dev/null
  read -r vcur < $Q/bq2597x_bus_current 2>/dev/null
  read -r uvin < $UP/voltage_now 2>/dev/null
  read -r ucur < $UP/current_now 2>/dev/null
  case "$vcur" in ''|*[!0-9-]*) vcur=;; esac
  case "$uvin" in ''|*[!0-9]*) uvin=;; esac
  case "$ucur" in ''|*[!0-9-]*) ucur=;; esac
  power=0
  case "$vin" in ''|*[!0-9]*) vin=0;; esac
  if [ "$charging" = "Charging" ]; then
    # 充电: 母线电压(mV)×母线电流(mA)=真实输入功率(W)。
    # 母线节点在慢充(SDP)下会退化成恒为 1 的坏值 —— 此时用 usb 节点估算,
    # 而不是像旧版一样直接记 0W。两者都不可用时保持 0(history 中可见)。
    # bus_current 单位 mA(实测371~428mA); 阈值>=5mA 即可(慢充/涓流也认), 不用1000
    if [ "$vin" -gt 1000 ] 2>/dev/null && [ -n "$vcur" ] && { [ "$vcur" -ge 5 ] || [ "$vcur" -le -5 ]; } 2>/dev/null; then
      [ "$vcur" -lt 0 ] && vcur=$((0 - vcur))
      power=$(( (vin * vcur + 500000) / 1000000 ))
    elif [ -n "$uvin" ] && [ -n "$ucur" ] && [ "$uvin" -gt 1000 ] 2>/dev/null; then
      [ "$ucur" -lt 0 ] && ucur=$((0 - ucur))
      if [ "$ucur" -ge 1000 ] 2>/dev/null; then
        power=$(( ((uvin / 1000) * (ucur / 1000) + 500000) / 1000000 ))
      fi
    fi
  else
    # 未充电: 电池电压×电池电流 = 手机真实耗电(母线电流节点此时恒为1不可用)
    bv=; read -r bv < $B/voltage_now 2>/dev/null
    case "$bv" in ''|*[!0-9]*) bv=;; esac
    case "$cur" in ''|*[!0-9-]*) curp=;; *) curp=$cur;; esac
    if [ -n "$bv" ] && [ -n "$curp" ]; then
      [ "$curp" -lt 0 ] && curp=$((0 - curp))
      curmA=$((curp / 1000))
      bvmV=$((bv / 1000))
      power=$(( (bvmV * curmA + 500000) / 1000000 ))
    fi
  fi
  scr=
  if [ -n "$DPMS" ]; then
    d=; read -r d < $DPMS 2>/dev/null
    # dpms 节点实测返回 "On"(大写), 不能只比 "on" —— 否则永远判成熄屏
    case "$d" in [Oo][Nn]) scr=1;; *) scr=0;; esac
  fi
  curm=0
  case "$cur" in ''|*[!0-9-]*) ;; *) curm=$((cur/1000));; esac
  # current_now 在部分充电场景返回负数(实测 -6563mA), history 里统一记绝对值
  [ "$curm" -lt 0 ] 2>/dev/null && curm=$((0 - curm))

  if [ "$charging" != "Charging" ]; then
    # 未充电: 只在刚拔线(或刚启动)那一次交还系统默认并清标志, 之后待命不再重复读写
    if [ "$LAST" != "idle" ]; then
      restore_sys
      rm -f $FLAG_HOT $FLAG_EXT $FLAG_COLD $GEARF
      log "停止充电 → 交还系统默认"
    fi
    PREV_SOC=; FULL_NOTIFIED=0; TAPER_NOTIFIED=0
    t=0; gettemp && t=$TEMP_C
    rm -f $D/.real_temp 2>/dev/null   # 未充电无假温度, 清掉上次的真实温度快照
    STATE=idle; SLEEP_NOW=$LOOP_IDLE
  else
    t=; gettemp && t=$TEMP_C
    # ===== fake_temp 管理: 极限快充全程开, 均衡档 47.2C 抢救 =====
    # ADSP 按 fg 上报温度做 ccc 渐降(38.5C 起)和 47.5-48.3C 硬停充 —— 这就是
    # 真实电池 40C+ 后功率上不去的原因。fake_temp=33 同时骗过这两层(09:45 实测
    # 真实 47.7-58C 仍维持 10-14.5A)。
    # fake 只骗 fg($B/temp); 引擎电池热区(type=battery)仍读真实温度 —— 用它做
    # 记录与失据判断。极限快充(TSET=1)不设任何软线, 温度完全交给硬件物理闸;
    # 均衡(TSET=2)的真实断充线是 55C —— 到线撤 fake, 固件闸立即接管断充;
    # 护电池(TSET=3)从不武装 fake, 引擎原厂表 48C 断充原样生效。
    RT=; [ -n "$ZBT" ] && read -r RT < $ZBT/temp 2>/dev/null
    case "$RT" in ''|*[!0-9-]*) RT=;; esac
    if [ -n "$RT" ] && [ "$RT" -ge 15000 ] && [ "$RT" -le 60000 ]; then rtc=$((RT/1000)); else rtc=; fi
    # 真实温度: fake 生效时 fg/引擎热区都被骗, 真值只在 fake=0 时可得。
    # 探针制(仅 TSET=1): fake 常驻每 90s 撤 20s, 撤下后前 6 轮(≈18s) fg/热区回真值,
    # 第 6 轮把真值写 .real_temp 供 UI 显示, 然后恢复 fake。撤窗内固件闸来不及挂起。
    if [ "$FAKE_ON" = "1" ]; then
      FAKE_WT=$((FAKE_WT+1))
      if [ "$PROBE" = "1" ]; then
        # 探针窗口中: fake 已撤, 本轮 fg 即真值; 只记录, 档位/通知仍按武装值(33),
        # 否则均衡档每 10 分钟探针都会让阶梯从 cool 跳 veryhot 再跳回(两条通知+电流抖动)
        [ -n "$rtc" ] && { FAKE_REAL=$rtc; echo "$rtc" > $D/.real_temp 2>/dev/null; }
        t=33
        if [ "$FAKE_WT" -ge 6 ]; then
          echo 33 > $FAKE 2>/dev/null && FAKE_ON=1
          PROBE=0; FAKE_WT=0
          log "探针: 真实${FAKE_REAL:-?}C → 恢复 fake=33"
        fi
      else
        t=${FAKE_REAL:-33}
        if [ "$FAKE_WT" -ge 30 ]; then
          echo 0 > $FAKE 2>/dev/null
          PROBE=1; FAKE_WT=0
        fi
      fi
      want_off=0
      [ -z "$rtc" ] && want_off=1
      [ "$TSET" = "2" ] && [ "$FAKE_WT" -ge 200 ] && want_off=1
      # 均衡档 55℃ 线: 用引擎热区实时真值判断(旧版只在 10 分钟窗口到时才查, 55-56C 之间会漏)
      [ "$TSET" = "2" ] && [ -n "$rtc" ] && [ "$rtc" -ge 55 ] && want_off=1
      # 表切换残留: 切到护电池/官方表(设计上从不武装 fake)时把残留的收掉, 与三档设计一致
      if [ "$FAKE_ON" = "1" ]; then
        case "$TSET" in 1|2) ;; *) want_off=1;; esac
      fi
      if [ "$want_off" = "1" ]; then
        echo 0 > $FAKE 2>/dev/null; FAKE_ON=0; FAKE_COOL=20
        log "fake收: 真实${rtc:-${FAKE_REAL:-?}}C (失据/55线/窗口到/表切换)"
        [ "$TSET" = "2" ] && [ -n "$rtc" ] && [ "$rtc" -ge 55 ] && notify "电池真实温度 ${rtc}C，已撤假温度交还断充保护（均衡 55℃ 线）" hot
      fi
    else
      [ "$FAKE_COOL" -gt 0 ] && FAKE_COOL=$((FAKE_COOL-1))
      # fake 未武装: fg 就是真值, 直接落盘
      [ -n "$rtc" ] && { echo "$rtc" > $D/.real_temp 2>/dev/null; FAKE_REAL=$rtc; }
      # 极限快充: 无上限; 均衡: 47-55C 之间武装(护住固件 48C 闸, 到 55C 撤)
      arm_ok=0
      [ "$TSET" = "1" ] && arm_ok=1
      [ "$TSET" = "2" ] && [ "$rtc" -lt 55 ] && arm_ok=1
      if [ "$FAKE_COOL" = "0" ] && [ -n "$rtc" ] && [ "$rtc" -ge 15 ] && [ "$arm_ok" = "1" ]; then
        if [ "$TSET" = "1" ]; then
          echo 33 > $FAKE 2>/dev/null && { FAKE_ON=1; FAKE_WT=0; log "fake全程开: 真实${rtc}C → fake_temp=33"; }
        elif [ "$TSET" = "2" ] && [ "$rtc" -ge 47 ]; then
          echo 33 > $FAKE 2>/dev/null && { FAKE_ON=1; FAKE_WT=0; log "fake抢救开: 真实${rtc}C ≥47C → fake_temp=33"; }
        fi
      fi
    fi
    # 充满通知: 仅当本轮确实从 <100 跨到 100 时提醒一次(启动时已 100% 不打扰)
    if isnum "$soc"; then
      if [ "$soc" -ge 100 ] && [ -n "$PREV_SOC" ] && [ "$PREV_SOC" -lt 100 ] && [ "$FULL_NOTIFIED" != "1" ]; then
        FULL_NOTIFIED=1
        notify "电量已充满 100%，已转入涓流保养" full
      fi
      [ "$soc" -lt 98 ] && { FULL_NOTIFIED=0; }
      PREV_SOC=$soc
    fi
    if [ -z "$t" ]; then
      # 失据保护: 读不到温度立即交还系统默认(CCC_SYS 是 MIUI 自身的保守授权)
      restore_sys
      STATE=nodata; SLEEP_NOW=$LOOP_IDLE
      [ "$LAST" != "nodata" ] && log "温度读取失败 → 已交还系统默认"
    else
      # 低温保护: 低于 L0_T 时降到 COLD_C, 回温 L0_T+2 才恢复(带2℃滞回, 防边界横跳)
      if [ "$t" -lt "$L0_T" ]; then
        STATE=cold; SLEEP_NOW=$LOOP_ACTIVE
        setccc $COLD_C; setccl 0; setsport 0
        if [ ! -f $FLAG_COLD ]; then
          touch $FLAG_COLD
          notify "电池 ${t}℃ 偏低, 已降到低温档, 回温到 $((L0_T+2))℃ 自动恢复" cold
          log "cold: ${t}C < ${L0_T}C → ccc=$COLD_C"
        fi
      elif [ -f $FLAG_COLD ]; then
        if [ "$t" -ge $((L0_T+2)) ]; then
          rm -f $FLAG_COLD; log "cold 解除: ${t}C, 恢复档位控制"
        else
          # 滞回区: 保持低温限流, 不立即恢复满血
          STATE=cold; SLEEP_NOW=$LOOP_ACTIVE
          setccc $COLD_C; setccl 0; setsport 0
        fi
      fi
      if [ "$t" -gt "$LEX_T" ]; then
        # 过热保护: ccl=16(引擎级强限流) + ccc 锁底 + 通知; 降温 3C 自动恢复
        # 注意: fake 武装时 t=33, 本判断只对"没开 fake 的档"(护电池/官方表/均衡撤线后)生效;
        # 极限档按设计不设任何软线, 极端温度只交给硬件
        STATE=extreme; SLEEP_NOW=$LOOP_ACTIVE
        setccl 16; setccc $CEXT; setsport 0
        if [ ! -f $FLAG_EXT ]; then
          touch $FLAG_EXT; notify "电池 ${t}℃, 已强限流保护, 降至 $((LEX_T-3))C 自动恢复"
          log "extreme: ${t}C > ${LEX_T}C → ccl=16"
        fi
      elif [ -f $FLAG_EXT ]; then
        if [ "$t" -le $((LEX_T-3)) ]; then
          rm -f $FLAG_EXT $GEARF; setccl 0; log "extreme 解除: ${t}C, 恢复档位控制"
          # STATE 保持空 → 落入下方正常档位阶梯, 当轮即恢复正确 ccc
        else
          STATE=extreme; SLEEP_NOW=$LOOP_ACTIVE
          setccl 16; setccc $CEXT
        fi
      fi
      # ===== chg-only SIC 旁路(nolimit 档) =====
      # /odm/etc/thermal-chg-only.conf 的 SIC 在 VS0≥38.5C 就把充电钳到 8A(12:13 实测 7.9A/45W 的元凶),
      # 场景表删不掉它; nolimit 档充电时用 thermal_remove=1 绕过驱动侧热投票(tt48 实测 55-68W)。
      # 过热保护态(extreme)或非 nolimit 档立即交还热投票。
      tr=; read -r tr < $QB/thermal_remove 2>/dev/null
      case "$tr" in ''|*[!0-9]*) tr=-1;; esac
      if [ "$TSET" = "1" ] && [ "$STATE" != "extreme" ]; then
        [ "$tr" = "1" ] || { echo 1 > $QB/thermal_remove 2>/dev/null && log "thermal_remove=1 (nolimit: 绕过chg-only钳流)"; }
      else
        [ "$tr" = "0" ] || echo 0 > $QB/thermal_remove 2>/dev/null
      fi
      if [ -z "$STATE" ]; then
      # 正常档位阶梯(带滞回): 升温按阈值升档(及时保护), 降温要低 HYST℃ 才降档(防边界横跳)
      # 温度→档位号: 0=满血 1..4=温档 5=强限; 档位号越大越保守
      if [ "$TSET" = "1" ]; then
        ng=0   # 极限快充: 无温度阶梯, 一律满血; 温度交给硬件(fake 撤销时 ADSP 自己会收)
      elif [ "$t" -le "$L1_T" ]; then ng=0
      elif [ "$t" -le "$L2_T" ]; then ng=1
      elif [ "$t" -le "$L3_T" ]; then ng=2
      elif [ "$t" -le "$L4_T" ]; then ng=3
      elif [ "$t" -le "$L5_T" ]; then ng=4
      else ng=5; fi
      pg=$(cat $GEARF 2>/dev/null)
      # 注意: 必须用 $pg 而不是 ${pg:-0} —— 否则空值时 "" 分支永远匹配不到, pg 仍是空, 后面比较会报错
      case "$pg" in ''|*[!0-9]*) pg=0;; esac
      if [ "$TSET" = "1" ]; then
        gg=0
      elif [ "$ng" -gt "$pg" ]; then
        # 升档: 立即跟进(保守方向)
        gg=$ng
      elif [ "$ng" -lt "$pg" ]; then
        # 降档: 需实际温度低于目标档阈值-HYST, 否则维持原档
        gg=$pg
        case "$pg" in
          5) [ "$t" -le $((L5_T-HYST)) ] && gg=$ng;;
          4) [ "$t" -le $((L4_T-HYST)) ] && gg=$ng;;
          3) [ "$t" -le $((L3_T-HYST)) ] && gg=$ng;;
          2) [ "$t" -le $((L2_T-HYST)) ] && gg=$ng;;
          1) [ "$t" -le $((L1_T-HYST)) ] && gg=$ng;;
        esac
      else
        gg=$ng
      fi
      echo $gg > $GEARF
      case "$gg" in
        0) cccv=$C1; STATE=cool;;
        1) cccv=$C2; STATE=warm;;
        2) cccv=$C3; STATE=warm;;
        3) cccv=$C4; STATE=hot;;
        4) cccv=$C5; STATE=hot;;
        5) cccv=$CEX; STATE=veryhot;;
      esac
      SLEEP_NOW=$LOOP_ACTIVE
      # (固件断充抢救已上移到温度采样处: fake 全程/抢救统一管理, 见 fake_temp 管理块)
      # veryhot 通知/FLAG 处理移到 VS0 预限之后 —— 旧版在 VS0 改 STATE 之前执行,
      # VS0 触发的限流(机身热、电池温度不高)永远不会发通知也永远不置 FLAG
      # 高电量缓冲: 在写节点之前就把 cccv 定好, 避免"先写档位大电流再写缓冲小电流"造成节点抖动
      IS_TAPER=0
      if [ "$SOC_TAPER" -gt 0 ] 2>/dev/null && isnum "$soc" && [ "$soc" -ge "$SOC_TAPER" ] && [ "$cccv" -gt "$SOC_TAPER_CCC" ]; then
        cccv=$SOC_TAPER_CCC; STATE=taper; IS_TAPER=1
      fi
      # VS0 体感预限: 引擎硬断充线在 VS0_T℃(原厂表 48, mod58 表起 55), 提前 2℃ 逐级收流防断充
      # 收流档 5A/3A/1.5A/0.3A —— 只压电流, 永不让引擎 boost_limit 硬线触发, 全档不断充
      if [ "$VS0_EN" = "1" ] && readvs0; then
        VT=$((VS0_T*1000))
        VS0CAP=0; VS0LV=0
        if   [ "$VS0M" -ge $((VT-500)) ];  then VS0CAP=$CEXT; VS0LV=4
        elif [ "$VS0M" -ge $((VT-1000)) ]; then VS0CAP=$CEX; VS0LV=3
        elif [ "$VS0M" -ge $((VT-1500)) ]; then VS0CAP=$C5; VS0LV=2
        elif [ "$VS0M" -ge $((VT-2000)) ]; then VS0CAP=$C4; VS0LV=1
        fi
        if [ "$VS0CAP" -gt 0 ]; then
          [ "$cccv" -gt "$VS0CAP" ] && cccv=$VS0CAP
          [ "$VS0LV" -ge 2 ] && STATE=veryhot
        fi
        if [ "$VS0CAP" != "$VS0_LAST" ]; then
          if [ "$VS0CAP" -gt 0 ]; then
            log "vs0 预限: vs0=$((VS0M/1000)).$(( (VS0M%1000)/100 ))C 逼近 ${VS0_T}C 断充线 → ccc=$VS0CAP"
          else
            log "vs0 预限解除: vs0=$((VS0M/1000)).$(( (VS0M%1000)/100 ))C"
          fi
          VS0_LAST=$VS0CAP
        fi
      elif [ "$VS0_LAST" != "0" ]; then
        VS0_LAST=0
      fi
      # veryhot 通知/FLAG(在 VS0 覆盖 STATE 之后判定, 电池 veryhot 与 vs0 限流都覆盖)
      if [ -f $FLAG_HOT ] && [ "$STATE" != "veryhot" ]; then
        rm -f $FLAG_HOT; notify "温度回落 ${t}℃, 充电功率已回升"
        log "hot 解除: ${t}C"
      fi
      if [ "$STATE" = "veryhot" ] && [ ! -f $FLAG_HOT ]; then
        touch $FLAG_HOT; notify "电池 ${t}℃ / 机身逼近断充线, 已限流保护"
        log "veryhot: ${t}C → ccc=$CEX"
      fi
      setccc $cccv
      setccl 0
      # 高电量缓冲=护电池, 运动快充必须关(否则低温时sport仍开与缓冲语义矛盾)
      if [ "$SPORT_MODE" = "1" ] && [ "$IS_TAPER" != "1" ]; then
        [ "$t" -le "$L2_T" ] && setsport 1 || setsport 0
      else
        setsport 0
      fi
    fi
    fi
  fi

  # 统计: 内存累加, 状态切换或累计满 60 秒才落盘
  if [ -n "$STATE" ]; then
    if [ "$STATE" = "$LAST" ]; then
      STAT_T=$((STAT_T + SLEEP_NOW))
    else
      flushstat; STAT_T=$SLEEP_NOW
    fi
    [ "$STAT_T" -ge 60 ] && flushstat
  fi
  # 历史 8 列, 充电时约每 9 秒记一条(3 轮), 空闲每 3 轮记一条
  # (v3.6.5: 充电轮询从 3s 提到 9s 间隔, 120 点上限即可覆盖约 18 分钟曲线)
  cccnow=; read -r cccnow < $CCC 2>/dev/null
  if [ "$charging" = "Charging" ]; then
    HIST_N=$((HIST_N+1)); HIST_IDLE=0
    if [ "$LAST_CHG" != "1" ] || [ "$HIST_N" -ge 3 ]; then
      writehist "${t:-0}" "$power" "$curm" "${STATE:-x}" "$cccnow" "${soc:-0}" "${scr:--}"
      HIST_N=0
    fi
    LAST_CHG=1
  else
    HIST_N=0; HIST_IDLE=$((HIST_IDLE+1))
    if [ "$HIST_IDLE" -ge 3 ]; then
      writehist "${t:-0}" "$power" "$curm" "${STATE:-x}" "$cccnow" "${soc:-0}" "${scr:--}"
      HIST_IDLE=0
    fi
    LAST_CHG=0
  fi

  # 状态切换日志(纯记录) + 进入涓流保养提醒
  if [ -n "$STATE" ] && [ "$STATE" != "$LAST" ]; then
    log "state: $LAST -> $STATE (soc=${soc}% temp=${t:-?}C ccc=$cccnow power=${power}W)"
    if [ "$STATE" = "taper" ] && [ "$TAPER_NOTIFIED" != "1" ]; then
      TAPER_NOTIFIED=1
      case "$LAST" in idle|paused|nodata|INIT|"") ;; *)
        notify "电量 ${soc:-?}%，已进入高电量涓流保养（${SOC_TAPER}%）" taper
      ;; esac
    fi
  fi

  # ===== 会话追踪: 基于"是否正在充电"(charging), 不依赖 STATE 是否切换 =====
  # 旧逻辑靠 idle->非idle 的状态切换开会话, 温度稳定时状态一直 cool/warm 不切换,
  # 会话就永远没开始 -> 峰值恒为0。改用 charging 边沿检测。
  if [ "$charging" = "Charging" ]; then
    if [ "$SESS_ON" != "1" ]; then
      # 本轮刚开始充电 -> 开新会话
      SESS_ON=1; SESS_T0=$(date '+%m-%d %H:%M:%S'); SESS_H0=$(date '+%H:%M')
      SESS_SOC0=${soc:-0}; SESS_PK=0
      printf '%s|%s|%s|0\n' "$SESS_T0" "$SESS_H0" "$SESS_SOC0" > $SESSCUR 2>/dev/null
    elif [ "$SESS_REJOIN" = "1" ]; then
      # 重启续接: 把内存峰值变量对齐到已存的会话文件, 后续峰值才能正确累加
      SESS_REJOIN=0
      OLDLINE=$(cat $SESSCUR 2>/dev/null)
      case "$OLDLINE" in
        *\|*\|*\|*) ;;
        *) OLDLINE=;;
      esac
      if [ -n "$OLDLINE" ]; then
        OIFS=$IFS; IFS='|'
        set -- $OLDLINE
        IFS=$OIFS
        SESS_T0=$1; SESS_H0=$2; SESS_SOC0=$3; SESS_PK=$4
        case "$SESS_PK" in ''|*[!0-9]*) SESS_PK=0;; esac
        case "$SESS_SOC0" in ''|*[!0-9]*) SESS_SOC0=${soc:-0};; esac
      else
        SESS_T0=$(date '+%m-%d %H:%M:%S'); SESS_H0=$(date '+%H:%M')
        SESS_SOC0=${soc:-0}; SESS_PK=0
      fi
    fi
    # 每轮累积峰值; 峰值变化时更新进行中会话文件(供 WebUI 显示实时会话/本次峰值)
    case "${power:-0}" in ''|*[!0-9]*) ;; *)
      if [ "$power" -gt "${SESS_PK:-0}" ]; then
        SESS_PK=$power
        printf '%s|%s|%s|%s\n' "$SESS_T0" "$SESS_H0" "$SESS_SOC0" "$SESS_PK" > $SESSCUR 2>/dev/null
      fi;;
    esac
  else
    if [ "$SESS_ON" = "1" ]; then
      # 本轮停止充电 -> 存档并结束会话
      echo "${SESS_T0}|$(date '+%m-%d %H:%M:%S')|${SESS_H0}|$(date '+%H:%M')|${SESS_SOC0}|${soc:-0}|${SESS_PK}" >> $SESS
      rm -f $SESSCUR
      SESS_ON=0
      # 会话日志滚动(最多保留 500 条)
      [ "$(wc -l < $SESS 2>/dev/null)" -gt 1000 ] 2>/dev/null && tail -500 $SESS > $SESS.t && mv -f $SESS.t $SESS
    fi
  fi
  [ -n "$STATE" ] && { echo "$STATE" > $SF 2>/dev/null; LAST=$STATE; }
done
