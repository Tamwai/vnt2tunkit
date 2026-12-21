#!/system/bin/sh
# ============================================================
# 方案决策与执行核心（被 monitor.sh / ctl.sh source）
# 职责：解析策略 -> 按网络状态/SSID/手动覆盖决定目标方案 -> 启停 VNT2
# ============================================================

# MODDIR 由入口脚本(monitor/ctl)计算并 export；此处兜底
[ -z "$MODDIR" ] && MODDIR=$(cd "$(dirname "$0")/../.." && pwd)
VNT_BIN="$MODDIR/files/vnt2"
POLICY="$MODDIR/files/conf/policy.conf"
# v2.0：files/vnt2 是 vnt2_web（隧道 + 原生面板同进程）。
# 面板监听地址从 web.conf 的 native_addr 读取，令牌复用模块 web_token。
WEB_CONF="$MODDIR/files/conf/web.conf"
NATIVE_ADDR="127.0.0.1:18999"
if [ -f "$WEB_CONF" ]; then
  _na=$(grep -E '^[[:space:]]*native_addr[[:space:]]*=' "$WEB_CONF" 2>/dev/null | head -1 | cut -d= -f2 | xargs)
  [ -n "$_na" ] && NATIVE_ADDR="$_na"
fi
NATIVE_TOKEN=""
[ -f "$MODDIR/files/conf/web_token" ] && NATIVE_TOKEN=$(cat "$MODDIR/files/conf/web_token" 2>/dev/null)
PROFILE_DIR="$MODDIR/files/conf/profiles"
ACTIVE_CONF="$MODDIR/files/conf/active.conf"
ACTIVE_ROUTE="$MODDIR/files/conf/active.route"
STATE_DIR="$MODDIR/files/state"
LOG="$MODDIR/files/log/monitor.log"

mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

is_on() {
  case "$1" in true|on|1|yes|YES) return 0 ;; *) return 1 ;; esac
}

# ---------- 解析 policy.conf ----------
parse_policy() {
  SSID_RULES=""
  POLL_INTERVAL=5; STABLE_SECONDS=10; SYNC_BACK="true"

  SECTION=""
  while IFS= read -r line; do
    line=$(echo "$line" | sed 's/#.*//' | xargs)
    [ -z "$line" ] && continue
    case "$line" in
      \[*\])
        SECTION=$(echo "$line" | sed 's/^\[//;s/\]$//' | tr 'a-z' 'A-Z')
        ;;
      *=*)
        k=$(echo "${line%%=*}" | xargs | tr 'a-z' 'A-Z')
        v=$(echo "${line#*=}" | xargs)
        case "$k" in
          POLL_INTERVAL) POLL_INTERVAL="$v" ;;
          STABLE_SECONDS) STABLE_SECONDS="$v" ;;
          SYNC_BACK) SYNC_BACK="$v" ;;
          SSID_RULE) SSID_RULES="$SSID_RULES $v" ;;
          # 不用 eval：配置值可能含引号/$( )等，eval 会把值当命令执行
          VNT_ENABLED|PROFILE)
            case "$SECTION:$k" in
              WIFI:VNT_ENABLED)    POL_WIFI_VNT_ENABLED="$v" ;;
              WIFI:PROFILE)        POL_WIFI_PROFILE="$v" ;;
              MOBILE:VNT_ENABLED)  POL_MOBILE_VNT_ENABLED="$v" ;;
              MOBILE:PROFILE)      POL_MOBILE_PROFILE="$v" ;;
              OFFLINE:VNT_ENABLED) POL_OFFLINE_VNT_ENABLED="$v" ;;
              OFFLINE:PROFILE)     POL_OFFLINE_PROFILE="$v" ;;
            esac
            ;;
        esac
        ;;
    esac
  done < "$POLICY"
}

# ---------- 决策：输出 TARGET_PROFILE / TARGET_VNT ----------
decide() {
  . "$MODDIR/files/bin/netdetect.sh"
  detect_network

  OVERRIDE=$(cat "$STATE_DIR/override" 2>/dev/null || echo "auto")

  if [ "$OVERRIDE" != "auto" ] && [ -n "$OVERRIDE" ]; then
    # 手动指定方案：直接启用该方案
    TARGET_PROFILE="$OVERRIDE"
    TARGET_VNT="true"
    DECISION_BY="manual"
    return
  fi

  TARGET_PROFILE=""
  TARGET_VNT=""

  # 1) SSID 规则优先（支持 * 通配）
  for rule in $SSID_RULES; do
    pat=${rule%%:*}; rest=${rule#*:}
    prof=${rest%%:*}; en=${rest##*:}
    case "$NET_SSID" in
      $pat)
        TARGET_PROFILE="$prof"; TARGET_VNT="$en"
        DECISION_BY="ssid:$NET_SSID"
        return
        ;;
    esac
  done

  # 2) 回退到网络状态段
  case "$NET_STATE" in
    wifi)
      TARGET_PROFILE="$POL_WIFI_PROFILE"; TARGET_VNT="$POL_WIFI_VNT_ENABLED"
      ;;
    mobile)
      TARGET_PROFILE="$POL_MOBILE_PROFILE"; TARGET_VNT="$POL_MOBILE_VNT_ENABLED"
      ;;
    *)
      TARGET_PROFILE="$POL_OFFLINE_PROFILE"; TARGET_VNT="$POL_OFFLINE_VNT_ENABLED"
      ;;
  esac
  DECISION_BY="state:$NET_STATE"

  # 兜底：字段缺失时给默认值
  [ -z "$TARGET_PROFILE" ] && TARGET_PROFILE="wifi"
  [ -z "$TARGET_VNT" ] && TARGET_VNT="false"
}

# ---------- VNT2 进程控制 ----------
vnt_running() {
  # selfheal-v1: 不能只 kill -0，pid 文件过期/被别的进程复用时会误判在运行
  [ -f "$STATE_DIR/vnt.pid" ] || return 1
  _VP=$(cat "$STATE_DIR/vnt.pid" 2>/dev/null)
  case "$_VP" in ''|*[!0-9]*) rm -f "$STATE_DIR/vnt.pid"; return 1 ;; esac
  kill -0 "$_VP" 2>/dev/null || { rm -f "$STATE_DIR/vnt.pid"; return 1; }
  if [ -r "/proc/$_VP/cmdline" ]; then
    _VC=$(tr '\0' ' ' < "/proc/$_VP/cmdline" 2>/dev/null)
    case "$_VC" in
      *"$VNT_BIN"*) : ;;
      *) rm -f "$STATE_DIR/vnt.pid"; return 1 ;;
    esac
  fi
  return 0
}

vnt_alive() {
  # selfheal-v1: 进程在 + tun 接口在，才算隧道真活着
  vnt_running || return 1
  _ATUN=$(grep -E '^[[:space:]]*TUN_DEV[[:space:]]*=' "$ACTIVE_ROUTE" 2>/dev/null | head -1 | cut -d= -f2 | xargs)
  [ -z "$_ATUN" ] && _ATUN="tun-vnt2"
  ip link show dev "$_ATUN" >/dev/null 2>&1
}

# 原生面板端口自动避让：被占就 +100 换空闲端口并写回 web.conf
pick_free_port() {
  _host=${NATIVE_ADDR%:*}; _port=${NATIVE_ADDR##*:}
  _try=0
  while [ "$_try" -lt 10 ]; do
    if ss -tln 2>/dev/null | grep -qE "[:.]${_port}[[:space:]]"; then
      _port=$((_port + 100)); _try=$((_try + 1))
    else
      break
    fi
  done
  if [ "$_host:$_port" != "$NATIVE_ADDR" ]; then
    log "原生面板端口 $NATIVE_ADDR 被占，自动避让到 $_host:$_port"
    NATIVE_ADDR="$_host:$_port"
    sed -i "s|^[[:space:]]*native_addr[[:space:]]*=.*|native_addr = $NATIVE_ADDR|" "$WEB_CONF" 2>/dev/null
  fi
}

# DNS 兜底：root 进程系统 DNS 可能被透明代理拦截，启动前用 DoH 把
# active.conf 里 server 的域名解析成 IP（配置里仍填域名，IP 变自动跟上）
resolve_servers() {
  CONF="$STATE_DIR/active.run.conf"
  cp "$MODDIR/files/conf/active.conf" "$CONF" 2>/dev/null || return 0
  DOMAINS=$(grep -E '^[[:space:]]*server[[:space:]]*=' "$CONF" | grep -oE '[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}' | sort -u)
  for D in $DOMAINS; do
    case "$D" in *[!0-9.]*) ;; *) continue ;; esac
    IP=$(curl -s -m 5 "https://223.5.5.5/resolve?name=$D&type=A" 2>/dev/null | grep -oE '"data":"[0-9.]+' | head -1 | grep -oE '[0-9.]+$')
    if [ -n "$IP" ]; then
      sed -i "s|$D|$IP|g" "$CONF"
      log "DNS 兜底：$D -> $IP"
    else
      log "DNS 兜底失败：$D 解析不到，保留域名"
    fi
  done
}

start_vnt() {
  if [ ! -x "$VNT_BIN" ]; then
    log "错误：vnt2 二进制缺失或无执行权限 -> $VNT_BIN"
    return 1
  fi
  # 若旧进程残留先清掉（必须在冲突检查之前，否则会误判自己的残留为他人占用）
  stop_vnt
  resolve_servers
  # 启动前冲突检查：E 级冲突直接拒绝启动，W 级写入日志继续
  PC=$(sh "$MODDIR/files/bin/precheck.sh" 2>/dev/null)
  if echo "$PC" | grep -q '^\[冲突\]'; then
    echo "$PC" > "$STATE_DIR/conflicts"
    log "拒绝启动：检测到冲突 -> $(echo "$PC" | grep '^\[冲突\]' | head -2 | tr '\n' ' ')"
    return 2
  fi
  echo "$PC" > "$STATE_DIR/conflicts"
  [ -n "$PC" ] && log "启动前检查：$(echo "$PC" | tr '\n' ' ')"
  pick_free_port
  # 以独立会话后台启动 vnt2_web（v2.0）：--conf 加载 TOML 并自动拉起隧道，
  # --addr 指定原生面板监听地址，--token 复用模块令牌（前端一处登录）。
  if [ -n "$NATIVE_TOKEN" ]; then
  cd "$STATE_DIR" 2>/dev/null
    setsid "$VNT_BIN" --addr "$NATIVE_ADDR" --conf "$STATE_DIR/active.run.conf" --token "$NATIVE_TOKEN" >>"$LOG" 2>&1 &
  else
    setsid "$VNT_BIN" --addr "$NATIVE_ADDR" --conf "$STATE_DIR/active.run.conf" >>"$LOG" 2>&1 &
  fi
  echo $! > "$STATE_DIR/vnt.pid"
  log "VNT2 启动 profile=$TARGET_PROFILE pid=$(cat "$STATE_DIR/vnt.pid") 面板=http://$NATIVE_ADDR"
  # 等 tun 设备真正就绪后再注入路由。原先固定 sleep 2，内核慢一点时
  # route.sh 的 ip route add 会失败且被 2>/dev/null 吞掉，之后再也不重试。
  _RTUN=$(grep -E '^[[:space:]]*TUN_DEV[[:space:]]*=' "$ACTIVE_ROUTE" 2>/dev/null | head -1 | cut -d= -f2 | xargs)
  [ -z "$_RTUN" ] && _RTUN="tun-vnt2"
  _wait=0
  while [ "$_wait" -lt 15 ]; do
    ip link show dev "$_RTUN" >/dev/null 2>&1 && break
    sleep 1
    _wait=$((_wait + 1))
  done
  if ip link show dev "$_RTUN" >/dev/null 2>&1; then
    sh "$MODDIR/files/bin/route.sh"
  else
    log "警告：等待 ${_wait}s 仍未发现 tun 设备 $_RTUN，跳过路由注入"
  fi
  sh "$MODDIR/files/bin/split.sh" apply >/dev/null 2>&1
  # split.sh 最后一条 ip rule 可能返回非零，不能让它被当成启动失败
  return 0
}

stop_vnt() {
  # 只精确杀 pid 文件记录的进程。原先用 basename 做 pkill -f vnt2，
  # 而 monitor.sh / httpd 的命令行路径里都含 vnt2tunkit，会把调用方自己杀掉。
  if [ -f "$STATE_DIR/vnt.pid" ]; then
    _VPID=$(cat "$STATE_DIR/vnt.pid" 2>/dev/null)
    case "$_VPID" in
      ''|*[!0-9]*) : ;;
      *)
        [ "$_VPID" != "$$" ] && [ "$_VPID" != "$PPID" ] && kill "$_VPID" 2>/dev/null
        ;;
    esac
  fi
  # 兜底：按二进制绝对路径前缀匹配，排除自身与父进程，绝不模糊匹配 "vnt2"
  pgrep -f "^$VNT_BIN " 2>/dev/null | while IFS= read -r _p; do
    case "$_p" in ''|*[!0-9]*) continue ;; esac
    [ "$_p" = "$$" ] && continue
    [ "$_p" = "$PPID" ] && continue
    kill "$_p" 2>/dev/null
  done
  rm -f "$STATE_DIR/vnt.pid"
  # 隧道停掉后清理分流规则，避免残留规则导致断网
  sh "$MODDIR/files/bin/split.sh" clean >/dev/null 2>&1
  log "VNT2 已停止"
}

# ---------- 对比当前状态并执行切换 ----------
apply_profile() {
  CURRENT_PROFILE=$(cat "$STATE_DIR/current_profile" 2>/dev/null || echo "")
  CURRENT_VNT=$(cat "$STATE_DIR/current_vnt" 2>/dev/null || echo "off")

  if ! is_on "$TARGET_VNT"; then
    # 目标：关闭 VNT2
    if [ "$CURRENT_VNT" = "on" ]; then
      stop_vnt
      echo "off" > "$STATE_DIR/current_vnt"
      echo "" > "$STATE_DIR/current_profile"
      log "策略($DECISION_BY)：关闭 VNT2"
    fi
    return
  fi

  # 目标：启用 VNT2
  # 校验方案文件存在，缺失则回退 wifi
  if [ ! -f "$PROFILE_DIR/$TARGET_PROFILE.conf" ]; then
    log "警告：方案 $TARGET_PROFILE.conf 不存在，回退 wifi"
    TARGET_PROFILE="wifi"
  fi

  NEED_SWITCH="no"
  if [ "$CURRENT_VNT" != "on" ]; then
    NEED_SWITCH="yes"
  elif [ "$CURRENT_PROFILE" != "$TARGET_PROFILE" ]; then
    NEED_SWITCH="yes"
  elif ! vnt_alive; then
    # selfheal-v1: state 写着 on 但进程/tun 已死 -> 重新拉起，
    # 否则 monitor 永远以为隧道开着（假死不自愈的根因）
    log "自愈：state=on/$TARGET_PROFILE 但 vnt2 进程或 tun 接口不在，重新启动"
    NEED_SWITCH="yes"
  fi

  if [ "$NEED_SWITCH" = "yes" ]; then
    # 回写：切换前把 active.conf 的变化存回上一个方案，
    # 避免在 VNT 原生 Web 里的修改被模块覆盖丢失
    if [ "$SYNC_BACK" != "false" ] && [ -n "$CURRENT_PROFILE" ] && [ -f "$PROFILE_DIR/$CURRENT_PROFILE.conf" ] \
       && [ -f "$ACTIVE_CONF" ] && ! cmp -s "$ACTIVE_CONF" "$PROFILE_DIR/$CURRENT_PROFILE.conf"; then
      cp "$ACTIVE_CONF" "$PROFILE_DIR/$CURRENT_PROFILE.conf" 2>/dev/null
      log "回写：激活配置已同步回方案 $CURRENT_PROFILE"
    fi
    cp "$PROFILE_DIR/$TARGET_PROFILE.conf" "$ACTIVE_CONF"
    [ -f "$PROFILE_DIR/$TARGET_PROFILE.route" ] && \
      cp "$PROFILE_DIR/$TARGET_PROFILE.route" "$ACTIVE_ROUTE"
    start_vnt
    RC=$?
    if [ "$RC" != "0" ]; then
      # 1=二进制缺失/启动异常，2=冲突拒绝：状态保持 off，下次轮询自动重试
      if [ "$RC" = "2" ]; then
        log "策略($DECISION_BY)：方案 $TARGET_PROFILE 因冲突未启动"
      else
        log "策略($DECISION_BY)：方案 $TARGET_PROFILE 启动失败(rc=$RC)"
      fi
      echo "off" > "$STATE_DIR/current_vnt"
      echo "" > "$STATE_DIR/current_profile"
      return 1
    fi
    echo "on" > "$STATE_DIR/current_vnt"
    echo "$TARGET_PROFILE" > "$STATE_DIR/current_profile"
    log "策略($DECISION_BY)：启用 VNT2 方案=$TARGET_PROFILE"
  fi
}
