#!/system/bin/sh
# 卸载清理：停进程、删状态与临时配置（不删用户自定义的 profiles/policy.conf）
MODDIR=/data/adb/modules/vnt2tunkit

# 先按 pid 文件精确停进程。切不可用 pkill -f vnt2：
# 本脚本自身路径含 vnt2tunkit，裸匹配会把执行卸载的 shell 一起杀掉，
# 后面的分流规则清理与状态删除就都不会执行。
for PF in "$MODDIR/files/state/vnt.pid" "$MODDIR/files/state/monitor.pid" "$MODDIR/files/state/web.pid"; do
  [ -f "$PF" ] || continue
  _P=$(cat "$PF" 2>/dev/null)
  case "$_P" in ''|*[!0-9]*) continue ;; esac
  [ "$_P" = "$$" ] && continue
  kill "$_P" 2>/dev/null
done

# 兜底按完整命令匹配，不会命中 uninstall.sh 自身
pkill -f "^$MODDIR/files/vnt2 --conf" 2>/dev/null
pkill -f "sh $MODDIR/files/bin/monitor.sh" 2>/dev/null
pkill -f "httpd -f -p 127.0.0.1" 2>/dev/null

# 清理分流规则与路由表
sh "$MODDIR/files/bin/split.sh" clean 2>/dev/null
rm -f "$MODDIR/files/conf/active.conf" 2>/dev/null
rm -rf "$MODDIR/files/state" 2>/dev/null
exit 0
