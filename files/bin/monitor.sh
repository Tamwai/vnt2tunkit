#!/system/bin/sh
# ============================================================
# 网络自适应守护进程（常驻）
# 周期检测网络状态 -> 防抖确认 -> 按策略启停 VNT2 / 切换方案
# ============================================================
MODDIR=$(cd "$(dirname "$0")/../.." && pwd)
export MODDIR
. "$MODDIR/files/bin/profile.sh"
. "$MODDIR/files/bin/netdetect.sh"

parse_policy
echo $$ > "$STATE_DIR/monitor.pid"

# 策略热更新：Web 保存 policy.conf 后，下一轮轮询自动重载，无需重启 monitor
POLICY_MTIME=$(stat -c %Y "$POLICY" 2>/dev/null || echo 0)

LAST_KEY=""
STABLE_SINCE=$(date +%s)
FIRST_RUN=1

log "===== monitor 启动 (interval=${POLL_INTERVAL}s stable=${STABLE_SECONDS}s) ====="

while true; do
  # 策略文件被 Web 改动 -> 重新解析，轮询间隔/防抖/方案映射立即生效
  _MT=$(stat -c %Y "$POLICY" 2>/dev/null || echo 0)
  if [ "$_MT" != "$POLICY_MTIME" ]; then
    POLICY_MTIME="$_MT"
    parse_policy
    log "策略已更新，重新加载 interval=${POLL_INTERVAL}s stable=${STABLE_SECONDS}s"
  fi

  detect_network
  CUR_KEY="$NET_STATE|$NET_SSID|iface=$NET_IFACE"

  # 状态变化 -> 重置稳定计时（防抖）
  if [ "$CUR_KEY" != "$LAST_KEY" ]; then
    LAST_KEY="$CUR_KEY"
    STABLE_SINCE=$(date +%s)
    log "网络变化：$CUR_KEY，等待 ${STABLE_SECONDS}s 稳定…"
  fi

  NOW=$(date +%s)
  ELAPSED=$((NOW - STABLE_SINCE))

  # 首次启动立即应用一次；之后需稳定达到阈值才切换
  if [ "$FIRST_RUN" = "1" ] || [ "$ELAPSED" -ge "$STABLE_SECONDS" ]; then
    decide
    apply_profile
    FIRST_RUN=0
  fi

  sleep "$POLL_INTERVAL"
done
