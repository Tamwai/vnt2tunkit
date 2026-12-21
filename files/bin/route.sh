#!/system/bin/sh
# 路由注入：添加 VNT 内网网段路由（VNT_LAN 可逗号分隔多网段），不动默认路由
MODDIR=$(cd "$(dirname "$0")/../.." && pwd)
ACTIVE_ROUTE="$MODDIR/files/conf/active.route"
[ -f "$ACTIVE_ROUTE" ] || exit 0
. "$ACTIVE_ROUTE"
[ -z "$TUN_DEV" ] && exit 0
[ -z "$VNT_LAN" ] && exit 0
OLDIFS=$IFS; IFS=,
for LAN in $VNT_LAN; do
  LAN=$(echo "$LAN" | xargs)
  [ -z "$LAN" ] && continue
  ip route del "$LAN" dev "$TUN_DEV" 2>/dev/null
  ip route add "$LAN" dev "$TUN_DEV" 2>/dev/null
  ip rule del priority 8990 to "$LAN" lookup main 2>/dev/null
  ip rule add priority 8990 to "$LAN" lookup main 2>/dev/null
done
IFS=$OLDIFS
