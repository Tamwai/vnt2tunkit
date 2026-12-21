#!/system/bin/sh
# ============================================================
# 终端控制面板（su 下执行）
# 用法:
#   ctl.sh start|stop|restart|status|logs
#   ctl.sh profile <方案名>   手动锁定方案（覆盖自动策略）
#   ctl.sh auto              恢复自动策略
# ============================================================
MODDIR=$(cd "$(dirname "$0")/../.." && pwd)
export MODDIR
. "$MODDIR/files/bin/profile.sh"
. "$MODDIR/files/bin/netdetect.sh"
parse_policy

cmd="$1"

monitor_running() {
  [ -f "$STATE_DIR/monitor.pid" ] && kill -0 "$(cat "$STATE_DIR/monitor.pid")" 2>/dev/null
}

case "$cmd" in
  start)
    if monitor_running; then
      echo "monitor 已在运行 pid=$(cat "$STATE_DIR/monitor.pid")"
    else
      setsid sh "$MODDIR/files/bin/monitor.sh" >/dev/null 2>&1 &
      echo "monitor 已启动"
    fi
    ;;

  stop)
    if monitor_running; then
      kill "$(cat "$STATE_DIR/monitor.pid")" 2>/dev/null
    fi
    pkill -f "files/bin/monitor.sh" 2>/dev/null
    stop_vnt
    echo "已停止 monitor 与 VNT2"
    ;;

  restart)
    if monitor_running; then kill "$(cat "$STATE_DIR/monitor.pid")" 2>/dev/null; fi
    pkill -f "files/bin/monitor.sh" 2>/dev/null
    sleep 1
    setsid sh "$MODDIR/files/bin/monitor.sh" >/dev/null 2>&1 &
    echo "monitor 已重启"
    ;;

  status)
    detect_network
    OVERRIDE=$(cat "$STATE_DIR/override" 2>/dev/null || echo "auto")
    CUR_PROFILE=$(cat "$STATE_DIR/current_profile" 2>/dev/null || echo "-")
    CUR_VNT=$(cat "$STATE_DIR/current_vnt" 2>/dev/null || echo "off")
    WEB=$(grep -E '^[[:space:]]*native_addr[[:space:]]*=' "$MODDIR/files/conf/web.conf" 2>/dev/null | cut -d= -f2 | xargs)

    echo "========== 网络状态 =========="
    echo "状态: $NET_STATE   接口: ${NET_IFACE:-无}   SSID: ${NET_SSID:-无}"
    echo "========== VNT2 =========="
    echo "运行: $CUR_VNT   当前方案: $CUR_PROFILE   策略: $OVERRIDE"
    vnt_running && echo "进程: 存活 pid=$(cat "$STATE_DIR/vnt.pid")" || echo "进程: 未运行"
    echo "========== 网卡 / 路由 =========="
    ip link 2>/dev/null | grep -E 'tun|vnt' || echo "(无 tun 设备)"
    ip route 2>/dev/null | grep -E 'vnt|tun' || echo "(无 VNT2 路由)"
    [ -n "$WEB" ] && echo "========== Web 管理 ==========" && echo "http://$WEB"
    ;;

  profile)
    name="$2"
    if [ -z "$name" ]; then
      echo "用法: ctl.sh profile <方案名>（可选: $(ls "$PROFILE_DIR" | sed 's/\.conf//' | tr '\n' ' ')）"
      exit 1
    fi
    if [ ! -f "$PROFILE_DIR/$name.conf" ]; then
      echo "方案不存在: $name"
      exit 1
    fi
    echo "$name" > "$STATE_DIR/override"
    decide
    apply_profile
    echo "已手动锁定方案: $name"
    ;;

  auto)
    echo "auto" > "$STATE_DIR/override"
    decide
    apply_profile
    echo "已恢复自动策略"
    ;;

  logs)
    tail -30 "$LOG"
    ;;

  web)
    case "$2" in
      start|stop|restart|status) sh "$MODDIR/files/bin/webd.sh" "$2" ;;
      *)
        sh "$MODDIR/files/bin/webd.sh" status
        echo ""
        echo "用法: ctl.sh web start|stop|restart|status"
        ;;
    esac
    ;;

  split)
    sh "$MODDIR/files/bin/split.sh" "${2:-show}"
    ;;

  check)
    sh "$MODDIR/files/bin/precheck.sh"
    ;;

  *)
    echo "用法: ctl.sh start|stop|restart|status|logs"
    echo "      ctl.sh profile <方案名> | auto"
    ;;
esac
