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
  [ -f "$MODDIR/files/state/web.pid" ] || return 1
  kill -0 "$(cat "$MODDIR/files/state/web.pid")" 2>/dev/null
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
