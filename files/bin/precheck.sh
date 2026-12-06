#!/system/bin/sh
# ============================================================
# 启动前冲突检查（只检测不改动），输出一行一条：级别|代码|说明
#   级别 E=冲突（建议阻止启动）  W=警告（可继续但可能异常）
# 用法：precheck.sh           走当前 active.route 的网卡与网段
#       precheck.sh --json    JSON 数组输出（给 Web 用）
# ============================================================
MODDIR=${MODDIR:-$(cd "$(dirname "$0")/../.." && pwd)}
export MODDIR
export PATH=/system/bin:/system/xbin:$PATH

ACTIVE_ROUTE="$MODDIR/files/conf/active.route"
SPLIT="$MODDIR/files/conf/split.conf"
TABLE=1001
EXC_BASE=9000;  EXC_MAX=19
SP_BASE=10000;  SP_MAX=99
PEER_TUN=""
PEER_LAN=""

# 数值校验（与 split.sh 保持一致）：非数字/越界回退默认
num_or() {
  case "$1" in
    ''|*[!0-9]*) echo "$2" ;;
    *) if [ "$1" -ge "$3" ] 2>/dev/null && [ "$1" -le "$4" ] 2>/dev/null; then echo "$1"; else echo "$2"; fi ;;
  esac
}

# 读 split.conf 的可调项（表号 / 优先级区间 / 对端隧道）
if [ -f "$SPLIT" ]; then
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
      peer_lan=*)  PEER_LAN="${l#*=}" ;;
    esac
  done < "$SPLIT"
fi

[ -f "$ACTIVE_ROUTE" ] && . "$ACTIVE_ROUTE"
TUN_DEV=${TUN_DEV:-tun-vnt2}
VNT_LAN=${VNT_LAN:-10.14.0.0/24}

R=""
emit() { R="$R$1|$2|$3
"; }

# 1) tun 设备是否已被别的程序占用
if ip link show "$TUN_DEV" >/dev/null 2>&1; then
  emit E tun_exists "网卡 $TUN_DEV 已存在（可能是其它工具仍占用）"
fi

# 2) 私网网段是否已被别的出口占用（主路由表）
_RL=$(ip route show "$VNT_LAN" 2>/dev/null)
if [ -n "$_RL" ]; then
  case "$_RL" in
    *"dev $TUN_DEV"*) : ;;  # 自己残留，重启会清
    *) emit E route_overlap "网段 $VNT_LAN 已被其它接口占用：$_RL" ;;
  esac
fi

# 3) 我们的规则优先级区间是否被其它工具插队
# 区间按 split.conf 的实际配置计算（rule_base/exc_base 可调，原先写死 9000-10099 会漏报）
_EXC_END=$((EXC_BASE + EXC_MAX))
_SP_END=$((SP_BASE + SP_MAX))
_used=$(ip rule show 2>/dev/null | awk -F: -v eb="$EXC_BASE" -v ee="$_EXC_END" -v sb="$SP_BASE" -v se="$_SP_END" '
  {p=$1+0}
  (p>=eb && p<=ee) || (p>=sb && p<=se) {print $0}' \
  | grep -v "lookup $TABLE")
if [ -n "$_used" ]; then
  _first=$(echo "$_used" | head -2 | tr '\n' ';')
  emit W rule_priority "优先级 ${EXC_BASE}-${_EXC_END}/${SP_BASE}-${_SP_END} 被其它规则占用（$_first），分流可能被覆盖"
fi

# 4) 路由表 1001 是否被别的程序写入了非本模块路由
if ip route show table "$TABLE" >/dev/null 2>&1; then
  _t=$(ip route show table "$TABLE" 2>/dev/null | grep -v "dev $TUN_DEV")
  [ -n "$_t" ] && emit W table_used "路由表 $TABLE 存在非本模块路由：$(echo "$_t" | head -1)"
fi

# 5) 是否已有另一个 vnt2 实例（精确匹配二进制 + --conf 参数，避免误匹配模块路径里的字眼）
_p=$(pgrep -f "$MODDIR/files/vnt2 --conf" 2>/dev/null | head -3 | tr '\n' ' ')
[ -n "$_p" ] && emit W vnt_running "已有 vnt2 实例在跑（pid: $_p），可能重复启动"

# 6) /dev/tun 是否可用
if [ ! -c /dev/tun ] && [ ! -e /dev/net/tun ]; then
  emit E no_tun "内核没有可用的 /dev/tun，设备可能不支持 TUN 或被 ROM 屏蔽"
fi

# 7) 对端隧道（共存场景）检查
if [ -n "$PEER_TUN" ]; then
  if [ "$PEER_TUN" = "$TUN_DEV" ]; then
    emit E tun_same "本模块网卡名 $TUN_DEV 与对端隧道同名，必须改成不同的名字"
  elif ip link show "$PEER_TUN" >/dev/null 2>&1; then
    emit I peer_on "对端隧道 $PEER_TUN 在线，两套 TUN 并行运行"
  else
    emit I peer_off "对端隧道 $PEER_TUN 当前未创建（对方未启动或名字不符）"
  fi

  # 对端是否已经占了默认路由（会抢走全部流量）
  _def=$(ip route show 2>/dev/null | awk '/^default/ {print $0}' | grep "dev $PEER_TUN")
  [ -n "$_def" ] && emit W peer_global "对端 $PEER_TUN 已接管默认路由，本模块的定向分流可能被覆盖"
fi

# 8) 网段与对端是否重叠
if [ -n "$PEER_LAN" ]; then
  case "$VNT_LAN" in
    "$PEER_LAN") emit E lan_same "本模块网段 $VNT_LAN 与对端网段 $PEER_LAN 完全相同，必然冲突" ;;
  esac
fi

# ---------- 输出 ----------
[ -z "$R" ] && R="OK||未发现冲突
"

if [ "$1" = "--json" ]; then
  printf '{"ok":true,"level":"%s","list":[' "$(echo "$R" | grep -q '^E|' && echo E || echo OK)"
  echo "$R" | while IFS= read -r line; do
    [ -z "$line" ] && continue
    lv=${line%%|*}; rest=${line#*|}; code=${rest%%|*}; msg=${rest#*|}
    msg=$(printf '%s' "$msg" | sed 's/\\/\\\\/g; s/"/\\"/g')
    printf '{"level":"%s","code":"%s","msg":"%s"},' "$lv" "$code" "$msg"
  done | sed 's/,$//'
  printf ']}\n'
else
  echo "$R" | while IFS= read -r line; do
    [ -z "$line" ] && continue
    lv=${line%%|*}; rest=${line#*|}; code=${rest%%|*}; msg=${rest#*|}
    case "$lv" in
      E) echo "[冲突] $msg" ;;
      W) echo "[警告] $msg" ;;
      I) echo "[共存] $msg" ;;
      *) echo "[正常] $msg" ;;
    esac
  done
fi
