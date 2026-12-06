#!/system/bin/sh
# ============================================================
# 路由注入：只添加 VNT2 内网网段路由，不动默认外网路由
# 读取 active.route（由当前方案复制生成）
# ============================================================
MODDIR=$(cd "$(dirname "$0")/../.." && pwd)
ACTIVE_ROUTE="$MODDIR/files/conf/active.route"

[ -f "$ACTIVE_ROUTE" ] || exit 0
. "$ACTIVE_ROUTE"

[ -z "$TUN_DEV" ] && exit 0
[ -z "$VNT_LAN" ] && exit 0

# 清掉陈旧/重复的本网段路由后再添加
ip route del "$VNT_LAN" dev "$TUN_DEV" 2>/dev/null
ip route add "$VNT_LAN" dev "$TUN_DEV" 2>/dev/null
