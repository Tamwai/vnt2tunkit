#!/system/bin/sh
# ============================================================
# 分流规则：按「应用(uid)」或「目的地址」决定流量是否进入 VNT2 的 tun
# 原理：建独立路由表，用 ip rule 把命中的流量指向该表
#   mode=lan  表里只有 VNT 内网网段 -> 命中的流量只能访问内网
#   mode=full 表里加 default dev tun -> 命中流量全走隧道(需 VNT 端支持转发)
# 用法：split.sh apply | clean | show
# ============================================================
MODDIR=${MODDIR:-$(cd "$(dirname "$0")/../.." && pwd)}
export MODDIR

TABLE=1001
SPLIT="$MODDIR/files/conf/split.conf"
ACTIVE_ROUTE="$MODDIR/files/conf/active.route"

# 规则优先级区间（可在 split.conf 用 table_id / rule_base / exc_base 覆盖）
EXC_BASE=9000
EXC_MAX=19
SP_BASE=10000
SP_MAX=99
PEER_TUN=""

# 数值校验：非数字或越界时回退默认值，避免误填超大值导致 clean_rules 循环卡死
num_or() {
  case "$1" in
    ''|*[!0-9]*) echo "$2" ;;
    *) if [ "$1" -ge "$3" ] 2>/dev/null && [ "$1" -le "$4" ] 2>/dev/null; then echo "$1"; else echo "$2"; fi ;;
  esac
}

# 先读配置里的可调项（其余项在 apply_rules 里读）
read_tunables() {
  [ -f "$SPLIT" ] || return 0
  while IFS= read -r l; do
    l=$(echo "$l" | sed 's/#.*//' | sed 's/[[:space:]]*=[[:space:]]*/=/' | xargs)
    [ -z "$l" ] && continue
    case "$l" in
      table_id=*)  TABLE=$(num_or "${l#*=}" 1001 1 65535) ;;
      rule_base=*) SP_BASE=$(num_or "${l#*=}" 10000 1 32766) ;;
      rule_max=*)  SP_MAX=$(num_or "${l#*=}" 99 0 999) ;;
      exc_base=*)  EXC_BASE=$(num_or "${l#*=}" 9000 1 32766) ;;
      exc_max=*)   EXC_MAX=$(num_or "${l#*=}" 19 0 999) ;;
      peer_tun=*)  PEER_TUN="${l#*=}" ;;
    esac
  done < "$SPLIT"
  # 两段优先级区间不许重叠，否则 clean 会互相清掉
  _EE=$((EXC_BASE + EXC_MAX))
  if [ "$_EE" -ge "$SP_BASE" ]; then
    EXC_MAX=$((SP_BASE - EXC_BASE - 1))
    [ "$EXC_MAX" -lt 0 ] && EXC_MAX=0
  fi
}

[ -f "$ACTIVE_ROUTE" ] && . "$ACTIVE_ROUTE"
TUN_DEV=${TUN_DEV:-tun-vnt2}
VNT_LAN=${VNT_LAN:-10.14.0.0/24}

read_tunables

clean_rules() {
  i=0
  while [ "$i" -le "$EXC_MAX" ]; do
    ip rule del priority $((EXC_BASE + i)) 2>/dev/null
    i=$((i + 1))
  done
  i=0
  while [ "$i" -le "$SP_MAX" ]; do
    ip rule del priority $((SP_BASE + i)) 2>/dev/null
    i=$((i + 1))
  done
  ip route flush table "$TABLE" 2>/dev/null
}

apply_rules() {
  [ -f "$SPLIT" ] || exit 0

  ENABLE=false; MODE=lan; APPS=""; DESTS=""; EXCS=""
  while IFS= read -r l; do
    l=$(echo "$l" | sed 's/#.*//' | sed 's/[[:space:]]*=[[:space:]]*/=/' | xargs)
    [ -z "$l" ] && continue
    case "$l" in
      enable=*)       ENABLE="${l#*=}" ;;
      mode=*)         MODE="${l#*=}" ;;
      app=*)          APPS="$APPS ${l#*=}" ;;
      dest=*)         DESTS="$DESTS ${l#*=}" ;;
      exclude_dest=*) EXCS="$EXCS ${l#*=}" ;;
    esac
  done < "$SPLIT"

  clean_rules
  [ "$ENABLE" = "true" ] || exit 0

  # 1) 建表：内网可达 + 可选全隧道
  ip route add "$VNT_LAN" dev "$TUN_DEV" table "$TABLE" 2>/dev/null
  if [ "$MODE" = "full" ]; then
    ip route add default dev "$TUN_DEV" table "$TABLE" 2>/dev/null
  fi

  # 2) 排除规则（数字更小 = 先匹配，防止隧道自身流量以及指定地址被绕进去）
  prio=$EXC_BASE
  # v2.0：server = ["quic://host:29872", "tcp://..."]，逐个提取主机加直连规则
  SRVS=$(grep -E '^[[:space:]]*server[[:space:]]*=' "$MODDIR/files/conf/active.conf" 2>/dev/null \
    | tr -d '[]"' | sed 's/^[^=]*=//' | tr ',' ' ')
  for _srv in $SRVS; do
    [ "$prio" -gt $((EXC_BASE + EXC_MAX)) ] && break
    _host=$(echo "$_srv" | sed 's#^[a-z][a-z0-9]*://##' | sed 's/:.*$//')
    case "$_host" in
      ''|0.0.0.0|your.server*|你的服务器*) continue ;;
    esac
    ip rule add to "$_host" lookup main priority "$prio" 2>/dev/null
    prio=$((prio + 1))
  done
  for e in $EXCS; do
    [ "$prio" -gt $((EXC_BASE + EXC_MAX)) ] && break
    ip rule add to "$e" lookup main priority "$prio" 2>/dev/null
    prio=$((prio + 1))
  done

  # 3) 分流规则
  prio=$SP_BASE
  for a in $APPS; do
    uid=${a%%:*}
    case "$uid" in ''|*[!0-9]*) continue ;; esac
    [ "$prio" -gt $((SP_BASE + SP_MAX)) ] && break
    ip rule add from all uidrange "$uid-$uid" lookup "$TABLE" priority "$prio" 2>/dev/null
    prio=$((prio + 1))
  done
  for d in $DESTS; do
    [ "$prio" -gt $((SP_BASE + SP_MAX)) ] && break
    ip rule add to "$d" lookup "$TABLE" priority "$prio" 2>/dev/null
    prio=$((prio + 1))
  done
}

case "$1" in
  apply) apply_rules ;;
  clean) clean_rules ;;
  show)
    echo "== ip rule =="
    ip rule show 2>/dev/null | grep -E "lookup $TABLE|uidrange"
    echo "== table $TABLE =="
    ip route show table "$TABLE" 2>/dev/null
    ;;
  *) echo "用法: split.sh apply|clean|show" ;;
esac
