#!/system/bin/sh
# ============================================================
# Web 管理服务（busybox httpd + CGI）
# 仅监听 127.0.0.1，配 token 鉴权；用法：webd.sh start|stop|restart|status
# ============================================================
MODDIR=${MODDIR:-$(cd "$(dirname "$0")/../.." && pwd)}
export MODDIR
export PATH=/system/bin:/system/xbin:$PATH

CONF="$MODDIR/files/conf/web.conf"
ROOT="$MODDIR/files/web"
TOKFILE="$MODDIR/files/conf/web_token"
LOG="$MODDIR/files/log/webd.log"

# 默认配置
WEB_PORT=8900

# 读配置
if [ -f "$CONF" ]; then
  while IFS= read -r l; do
    l=$(echo "$l" | sed 's/#.*//' | xargs)
    [ -z "$l" ] && continue
    case "$l" in
      port=*) WEB_PORT="${l#*=}" ;;
    esac
  done < "$CONF"
fi

# 找 busybox
find_bb() {
  for p in /data/adb/magisk/busybox /data/adb/ksu/bin/busybox /system/xbin/busybox /system/bin/busybox; do
    [ -x "$p" ] && echo "$p" && return
  done
  command -v busybox 2>/dev/null
}

BB=$(find_bb)

pid_running() {
  # selfheal-v1: 校验 pid 真在跑且是本模块的 httpd；
  # 过期/被复用的 pid 清掉，避免误判"已在运行"导致面板起不来
  _WF="$MODDIR/files/state/web.pid"
  [ -f "$_WF" ] || return 1
  _WP=$(cat "$_WF" 2>/dev/null)
  case "$_WP" in ''|*[!0-9]*) rm -f "$_WF"; return 1 ;; esac
  kill -0 "$_WP" 2>/dev/null || { rm -f "$_WF"; return 1; }
  if [ -r "/proc/$_WP/cmdline" ]; then
    _WC=$(tr '\0' ' ' < "/proc/$_WP/cmdline" 2>/dev/null)
    case "$_WC" in
      *httpd*"$ROOT"*) : ;;
      *httpd*"127.0.0.1:$WEB_PORT"*) : ;;
      *) rm -f "$_WF"; return 1 ;;
    esac
  fi
  return 0
}

do_start() {
  [ -z "$BB" ] && { echo "未找到 busybox，无法启动 Web 服务"; return 1; }
  pid_running && { echo "Web 服务已在运行 pid=$(cat "$MODDIR/files/state/web.pid")"; return 0; }

  # 生成/复用访问令牌：优先用 /dev/urandom，避免时间戳+PID 被猜出
  if [ ! -f "$TOKFILE" ]; then
    R=""
    if [ -r /dev/urandom ]; then
      R=$(head -c 16 /dev/urandom 2>/dev/null | md5sum 2>/dev/null | cut -c1-16)
    fi
    [ -z "$R" ] && R="$(date +%s)$$-$(date +%N 2>/dev/null)"
    echo "$R" | md5sum 2>/dev/null | cut -c1-16 > "$TOKFILE" || echo "$R" > "$TOKFILE"
    chmod 600 "$TOKFILE" 2>/dev/null
  fi

  chmod 755 "$ROOT/cgi-bin/api.sh" 2>/dev/null
  chmod -R 755 "$ROOT" 2>/dev/null

  setsid "$BB" httpd -f -p "127.0.0.1:$WEB_PORT" -h "$ROOT" >>"$LOG" 2>&1 &
  echo $! > "$MODDIR/files/state/web.pid"
  # selfheal-v1: httpd 秒退（如端口被占）时清掉假 pid 并报错，
  # 不留过期 pid 让下次 start 误判已在运行
  sleep 1
  if ! pid_running; then
    echo "Web 服务启动失败（httpd 已退出，查 $LOG）"
    return 1
  fi
  echo "Web 服务已启动：http://127.0.0.1:$WEB_PORT"
  echo "访问令牌：$(cat "$TOKFILE" 2>/dev/null)"
}

do_stop() {
  pid_running && kill "$(cat "$MODDIR/files/state/web.pid")" 2>/dev/null
  pkill -f "httpd -f -p 127.0.0.1:$WEB_PORT" 2>/dev/null
  rm -f "$MODDIR/files/state/web.pid"
  echo "Web 服务已停止"
}

do_status() {
  if pid_running; then
    echo "运行中：http://127.0.0.1:$WEB_PORT  pid=$(cat "$MODDIR/files/state/web.pid")"
    echo "令牌：$(cat "$TOKFILE" 2>/dev/null)"
  else
    echo "未运行"
  fi
}

case "$1" in
  start)   do_start ;;
  stop)    do_stop ;;
  restart) do_stop; sleep 1; do_start ;;
  status)  do_status ;;
  *)
    echo "用法: webd.sh start|stop|restart|status"
    ;;
esac
