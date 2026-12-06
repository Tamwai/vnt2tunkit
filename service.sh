#!/system/bin/sh
# ============================================================
# VNT2 Root TUN 模块 - 开机自启入口
# 只负责拉起网络监控守护进程；具体启停/切方案由 monitor.sh 决策
# ============================================================
MODDIR=${0%/*}
export MODDIR
BIN="$MODDIR/files/bin"

# 刷入后 zip 里的执行位可能丢失，这里统一修权限
chmod 755 "$BIN"/*.sh 2>/dev/null
chmod 755 "$MODDIR"/files/web/cgi-bin/*.sh 2>/dev/null
chmod 755 "$MODDIR/files/vnt2" "$MODDIR/files/vnt2_cli" "$MODDIR/files/vnt2_ctrl" 2>/dev/null
mkdir -p "$MODDIR/files/state" "$MODDIR/files/log" 2>/dev/null

# 等待系统网络栈起来（按需调整）
sleep 8

# 防止 monitor 重复拉起：用实际进程命令行（形如 sh .../files/bin/monitor.sh），
# 原先的 "vnt2_monitor" 字符串根本不在命令行里，等于没杀
pkill -f "files/bin/monitor.sh" 2>/dev/null
sleep 1

# 后台常驻监控：检测网络状态 -> 按策略启停 VNT2 / 切换方案
setsid sh "$BIN/monitor.sh" >/dev/null 2>&1 &

# 启动 Web 管理界面（127.0.0.1:8900，token 鉴权）
sh "$BIN/webd.sh" start >/dev/null 2>&1

exit 0
