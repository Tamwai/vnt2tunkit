#!/system/bin/sh
# ============================================================
# Web 管理后端（busybox httpd CGI 入口）
# 全部走 GET：/cgi-bin/api.sh?a=<动作>&token=<令牌>&...
# 动作：status|start|stop|restart|profiles|setprofile|auto
#       getpolicy|setpolicy|getsplit|setsplit|apps|logs|weburl|conflicts
# ============================================================
MODDIR=${MODDIR:-/data/adb/modules/vnt2tunkit}
export MODDIR
export PATH=/system/bin:/system/xbin:$PATH

. "$MODDIR/files/bin/profile.sh"
. "$MODDIR/files/bin/netdetect.sh"

TOKFILE="$MODDIR/files/conf/web_token"
QUERY_STRING="${QUERY_STRING:-}"
REQUEST_METHOD="${REQUEST_METHOD:-GET}"

# 支持 GET 与 POST：表单体与查询串合并解析（POST 用于长配置文本，避免 URL 长度限制）
BODY=""
if [ "$REQUEST_METHOD" = "POST" ]; then
  BODY=$(cat 2>/dev/null)
fi
ALLP="$QUERY_STRING&$BODY"

printf 'Content-Type: application/json; charset=utf-8\r\n'
printf 'Cache-Control: no-store\r\n'
# 不发 CORS 头：面板与 API 同源，外部网页无需读取响应；
# 原先的 Access-Control-Allow-Origin:* 会放大 token 泄露后的风险面
printf '\r\n'

# ---------- 工具 ----------
getparam() {
  echo "$ALLP" | tr '&' '\n' | sed -n "s/^$1=//p" | head -1
}

# 方案名白名单：所有涉及文件路径的动作统一校验，防止 ../ 穿越
valid_name() {
  case "$1" in
    ''|*[!a-zA-Z0-9_-]*) return 1 ;;
  esac
  return 0
}

# 策略字段规范化：布尔/方案名只接受白名单值，防止换行注入污染 policy.conf
norm_bool() { case "$1" in true|on|1|yes|YES) echo true ;; *) echo false ;; esac; }
norm_prof() { if valid_name "$1"; then echo "$1"; else echo "$2"; fi; }

urldecode() {
  _in="$1"; _out=""
  while [ -n "$_in" ]; do
    _c=${_in%"${_in#?}"}
    _in=${_in#?}
    case "$_c" in
      '+' ) _out="$_out " ;;
      '%' )
        _h=${_in%"${_in#??}"}
        _in=${_in#??}
        case "$_h" in
          [0-9a-fA-F][0-9a-fA-F])
            case "$_h" in
              0A|0a) _out="$_out
" ;;
              09) _out="$_out	" ;;
              0D|0d) : ;;
              *) _out="$_out$(printf "\\$(printf '%03o' $((0x$_h)))")" ;;
            esac
            ;;
          * ) _out="$_out%$_h" ;;
        esac
        ;;
      * ) _out="$_out$_c" ;;
    esac
  done
  printf '%s' "$_out"
}

jesc() {
  printf '%s' "$1" \
    | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g' \
    | awk '{ if (NR>1) printf "\\n"; printf "%s", $0 }'
}

fail() {
  printf '{"ok":false,"err":"%s"}' "$(jesc "$1")"
  exit 0
}

# ---------- 鉴权 ----------
AUTH_TOKEN=$(cat "$TOKFILE" 2>/dev/null)
REQ_TOKEN=$(getparam token)
# token 文件缺失/为空时一律拒绝，避免服务运行中 token 被删后裸奔
if [ -z "$AUTH_TOKEN" ] || [ "$REQ_TOKEN" != "$AUTH_TOKEN" ]; then
  fail "auth"
fi

# ---------- 取当前网络 / 进程 / 方案 ----------
parse_policy

cur_vnt()      { cat "$STATE_DIR/current_vnt" 2>/dev/null || echo off; }
cur_profile()  { cat "$STATE_DIR/current_profile" 2>/dev/null || echo ""; }
cur_override() { cat "$STATE_DIR/override" 2>/dev/null || echo auto; }

monitor_running() {
  [ -f "$STATE_DIR/monitor.pid" ] && kill -0 "$(cat "$STATE_DIR/monitor.pid")" 2>/dev/null
}

vnt_web_listen() {
  # v2.0：原生面板地址由 web.conf 的 native_addr 统一指定（不再读方案里的 web_listen）
  grep -E '^[[:space:]]*native_addr[[:space:]]*=' "$MODDIR/files/conf/web.conf" 2>/dev/null \
    | head -1 | cut -d= -f2 | xargs
}

read_split() {
  SP_ENABLE=false; SP_MODE=lan; SP_APPS=""; SP_DEST=""; SP_EXCLUDE=""
  SP_PEER=""; SP_PEERLAN=""; SP_TABLE=1001; SP_RULEBASE=10000; SP_EXCBASE=9000
  [ -f "$MODDIR/files/conf/split.conf" ] || return
  while IFS= read -r l; do
    l=$(echo "$l" | sed 's/#.*//' | sed 's/[[:space:]]*=[[:space:]]*/=/' | xargs)
    [ -z "$l" ] && continue
    case "$l" in
      enable=*)       SP_ENABLE="${l#*=}" ;;
      mode=*)         SP_MODE="${l#*=}" ;;
      app=*)          SP_APPS="$SP_APPS ${l#*=}" ;;
      dest=*)         SP_DEST="$SP_DEST ${l#*=}" ;;
      exclude_dest=*) SP_EXCLUDE="$SP_EXCLUDE ${l#*=}" ;;
      peer_tun=*)     SP_PEER="${l#*=}" ;;
      peer_lan=*)     SP_PEERLAN="${l#*=}" ;;
      table_id=*)     SP_TABLE="${l#*=}" ;;
      rule_base=*)    SP_RULEBASE="${l#*=}" ;;
      exc_base=*)     SP_EXCBASE="${l#*=}" ;;
    esac
  done < "$MODDIR/files/conf/split.conf"
}

# ---------- 动作分发 ----------
ACTION=$(getparam a)

case "$ACTION" in

status)
  detect_network
  read_split
  WEBL=$(vnt_web_listen)
  TUNIP=$(ip -4 addr show tun-vnt2 2>/dev/null | grep -oE 'inet [0-9.]+/[0-9]+' | head -1 | cut -d' ' -f2)
  cat <<EOF
{"ok":true
,"net":"$(jesc "$NET_STATE")"
,"iface":"$(jesc "$NET_IFACE")"
,"ssid":"$(jesc "$NET_SSID")"
,"monitor":$(monitor_running && echo true || echo false)
,"vnt":"$(jesc "$(cur_vnt)")"
,"profile":"$(jesc "$(cur_profile)")"
 ,"tun_ip":"$(jesc "$TUNIP")"
,"override":"$(jesc "$(cur_override)")"
,"vntweb":"$(jesc "$WEBL")"
,"split":{"enable":$( [ "$SP_ENABLE" = "true" ] && echo true || echo false ),"mode":"$(jesc "$SP_MODE")"}
}
EOF
  ;;

start)
  if ! monitor_running; then
    setsid sh "$MODDIR/files/bin/monitor.sh" >/dev/null 2>&1 &
    sleep 1
  fi
  printf '{"ok":true,"msg":"已启动监控"}'
  ;;

stop)
  if monitor_running; then kill "$(cat "$STATE_DIR/monitor.pid")" 2>/dev/null; fi
  pkill -f "files/bin/monitor.sh" 2>/dev/null
  stop_vnt
  printf '{"ok":true,"msg":"已停止"}'
  ;;

restart)
  if monitor_running; then kill "$(cat "$STATE_DIR/monitor.pid")" 2>/dev/null; fi
  pkill -f "files/bin/monitor.sh" 2>/dev/null
  stop_vnt
  sleep 1
  setsid sh "$MODDIR/files/bin/monitor.sh" >/dev/null 2>&1 &
  printf '{"ok":true,"msg":"已重启"}'
  ;;

profiles)
  LIST=""
  for f in "$PROFILE_DIR"/*.conf; do
    [ -f "$f" ] || continue
    n=$(basename "$f" .conf)
    LIST="$LIST${LIST:+,}\"$(jesc "$n")\""
  done
  printf '{"ok":true,"list":[%s]}' "$LIST"
  ;;

profile_get)
  NAME=$(urldecode "$(getparam name)")
  valid_name "$NAME" || fail "方案名只能用字母数字下划线中划线"
  CONF_TXT=""; ROUTE_TXT=""
  [ -f "$PROFILE_DIR/$NAME.conf" ]  && CONF_TXT=$(cat "$PROFILE_DIR/$NAME.conf")
  [ -f "$PROFILE_DIR/$NAME.route" ] && ROUTE_TXT=$(cat "$PROFILE_DIR/$NAME.route")
  printf '{"ok":true,"name":"%s","conf":"%s","route":"%s"}' \
    "$(jesc "$NAME")" "$(jesc "$CONF_TXT")" "$(jesc "$ROUTE_TXT")"
  ;;

profile_save)
  NAME=$(urldecode "$(getparam name)")
  TXT=$(urldecode "$(getparam conf)")
  RTXT=$(urldecode "$(getparam route)")
  valid_name "$NAME" || fail "方案名只能用字母数字下划线中划线"
  [ -z "$TXT" ] && fail "配置内容为空"
  case "$TXT" in *'你的服务器地址'*|*'你的网络编号'*) fail "配置还是模板占位符，未保存" ;; esac
  echo "$TXT" | grep -qE '^[[:space:]]*server[[:space:]]*=' || fail "配置缺 server，未保存"
  echo "$TXT" | grep -qE '^[[:space:]]*ip[[:space:]]*=' || fail "配置缺 ip（虚拟 IP），未保存"
  TXT=$(echo "$TXT" | sed -E 's/^[[:space:]]*tun_name[[:space:]]*=.*/tun_name = "tun-vnt2"/; s/^[[:space:]]*device_mode[[:space:]]*=.*/device_mode = "tun"/')
  echo "$TXT" | grep -qE '^[[:space:]]*tun_name[[:space:]]*=' || TXT="$TXT
tun_name = \"tun-vnt2\""
  echo "$TXT" | grep -qE '^[[:space:]]*device_mode[[:space:]]*=' || TXT="$TXT
device_mode = \"tun\""
  [ -f "$PROFILE_DIR/$NAME.conf" ] && cp "$PROFILE_DIR/$NAME.conf" "$PROFILE_DIR/$NAME.conf.bak"
  printf '%s\n' "$TXT" > "$PROFILE_DIR/$NAME.conf"
  if [ -n "$RTXT" ]; then
    printf '%s\n' "$RTXT" > "$PROFILE_DIR/$NAME.route"
  elif [ ! -f "$PROFILE_DIR/$NAME.route" ]; then
    printf 'TUN_DEV=tun-vnt2\nVNT_LAN=10.14.0.0/24\n' > "$PROFILE_DIR/$NAME.route"
  fi
  log "Web：保存方案 $NAME"
  printf '{"ok":true,"msg":"方案 %s 已保存"}' "$(jesc "$NAME")"
  ;;

profile_new)
  NAME=$(urldecode "$(getparam name)")
  valid_name "$NAME" || fail "方案名只能用字母数字下划线中划线"
  [ -f "$PROFILE_DIR/$NAME.conf" ] && fail "方案已存在"
  cat > "$PROFILE_DIR/$NAME.conf" <<'TPL'
# 新建方案（VNT2 v2.0 TOML 格式，把下面的值改成你自己的）
# 字段含义见 vnt2_cli --conf-example
network_code = "你的网络编号"
server = ["quic://你的服务器地址:29872"]
password = "你的组网密码"

device_name = "Android-Root"
tun_name = "tun-vnt2"
device_mode = "tun"
TPL
  printf 'TUN_DEV=tun-vnt2\nVNT_LAN=10.14.0.0/24\n' > "$PROFILE_DIR/$NAME.route"
  log "Web：新建方案 $NAME"
  printf '{"ok":true,"msg":"已新建方案 %s，请修改内容"}' "$(jesc "$NAME")"
  ;;

profile_del)
  NAME=$(urldecode "$(getparam name)")
  valid_name "$NAME" || fail "方案名只能用字母数字下划线中划线"
  [ "$NAME" = "$(cur_profile)" ] && fail "该方案正在使用中，先切换再删"
  [ -f "$PROFILE_DIR/$NAME.conf" ] || fail "方案不存在"
  rm -f "$PROFILE_DIR/$NAME.conf" "$PROFILE_DIR/$NAME.route"
  log "Web：删除方案 $NAME"
  printf '{"ok":true,"msg":"已删除方案 %s"}' "$(jesc "$NAME")"
  ;;

setprofile)
  NAME=$(urldecode "$(getparam name)")
  valid_name "$NAME" || fail "方案名只能用字母数字下划线中划线"
  if [ ! -f "$PROFILE_DIR/$NAME.conf" ]; then fail "方案不存在"; fi
  echo "$NAME" > "$STATE_DIR/override"
  decide
  apply_profile
  printf '{"ok":true,"msg":"已锁定方案 %s"}' "$(jesc "$NAME")"
  ;;

auto)
  echo "auto" > "$STATE_DIR/override"
  decide
  apply_profile
  printf '{"ok":true,"msg":"已恢复自动策略"}'
  ;;

getpolicy)
  detect_network
  printf '{"ok":true,"net":"%s","ssid":"%s"' "$(jesc "$NET_STATE")" "$(jesc "$NET_SSID")"
  printf ',"poll":%s,"stable":%s' "${POLL_INTERVAL:-5}" "${STABLE_SECONDS:-10}"
  printf ',"sync_back":"%s"' "$(jesc "$SYNC_BACK")"
  printf ',"wifi":{"vnt":"%s","profile":"%s"}' \
    "$(jesc "$POL_WIFI_VNT_ENABLED")" "$(jesc "$POL_WIFI_PROFILE")"
  printf ',"mobile":{"vnt":"%s","profile":"%s"}' \
    "$(jesc "$POL_MOBILE_VNT_ENABLED")" "$(jesc "$POL_MOBILE_PROFILE")"
  printf ',"offline":{"vnt":"%s","profile":"%s"}' \
    "$(jesc "$POL_OFFLINE_VNT_ENABLED")" "$(jesc "$POL_OFFLINE_PROFILE")"
  printf ',"ssid_rules":"%s"}' "$(jesc "$SSID_RULES")"
  ;;

setpolicy)
  W_V=$(getparam wifi_vnt);     W_P=$(urldecode "$(getparam wifi_profile)")
  M_V=$(getparam mobile_vnt);   M_P=$(urldecode "$(getparam mobile_profile)")
  O_V=$(getparam offline_vnt);  O_P=$(urldecode "$(getparam offline_profile)")
  PI=$(getparam poll);          SS=$(getparam stable)
  SB=$(getparam sync_back)
  RULES=$(urldecode "$(getparam ssid_rules)")

  # 所有写入 policy.conf 的值先白名单化，杜绝换行注入额外配置行
  W_V=$(norm_bool "$W_V"); M_V=$(norm_bool "$M_V"); O_V=$(norm_bool "$O_V")
  W_P=$(norm_prof "$W_P" wifi); M_P=$(norm_prof "$M_P" mobile); O_P=$(norm_prof "$O_P" offline)

  [ -z "$PI" ] && PI=5
  [ -z "$SS" ] && SS=10
  # 简单数值校验
  case "$PI" in ''|*[!0-9]*) PI=5 ;; esac
  case "$SS" in ''|*[!0-9]*) SS=10 ;; esac
  case "$SB" in true|false) ;; *) SB=true ;; esac

  {
    echo "# 由 Web 管理界面生成，手改亦可"
    echo "poll_interval = $PI"
    echo "stable_seconds = $SS"
    echo "sync_back = $SB"
    echo ""
    echo "[wifi]"
    echo "vnt_enabled = ${W_V:-false}"
    echo "profile = ${W_P:-wifi}"
    echo ""
    echo "[mobile]"
    echo "vnt_enabled = ${M_V:-false}"
    echo "profile = ${M_P:-mobile}"
    echo ""
    echo "[offline]"
    echo "vnt_enabled = ${O_V:-false}"
    echo "profile = ${O_P:-offline}"
    echo ""
    echo "# SSID 规则：SSID模式:方案名:true|false"
    printf '%s\n' "$RULES" | tr ',' '\n' | while IFS= read -r r; do
      r=$(printf '%s\n' "$r" | tr -d '\r\n' | xargs)
      [ -z "$r" ] && continue
      # 格式：SSID模式:方案名:true|false；校验开关与方案名，去掉内嵌换行
      case "$r" in
        *:*:*)
          _rest=${r#*:}; _prof=${_rest%%:*}; _en=${_rest##*:}
          case "$_en" in true|false) ;; *) continue ;; esac
          valid_name "$_prof" || continue
          echo "ssid_rule = $r"
          ;;
      esac
    done
  } > "$POLICY"

  printf '{"ok":true,"msg":"策略已保存"}'
  ;;

getsplit)
  read_split
  printf '{"ok":true,"enable":%s,"mode":"%s","apps":"%s","dest":"%s","exclude":"%s","peer_tun":"%s","peer_lan":"%s","table_id":"%s"}' \
    "$( [ "$SP_ENABLE" = "true" ] && echo true || echo false )" \
    "$(jesc "$SP_MODE")" "$(jesc "$(echo $SP_APPS | xargs)")" \
    "$(jesc "$(echo $SP_DEST | xargs)")" "$(jesc "$(echo $SP_EXCLUDE | xargs)")" \
    "$(jesc "$SP_PEER")" "$(jesc "$SP_PEERLAN")" "$(jesc "$SP_TABLE")"
  ;;

setsplit)
  EN=$(getparam enable)
  MD=$(getparam mode)
  APPS=$(urldecode "$(getparam apps)")
  DEST=$(urldecode "$(getparam dest)")
  EXC=$(urldecode "$(getparam exclude)")
  PT=$(urldecode "$(getparam peer_tun)")
  PL=$(urldecode "$(getparam peer_lan)")
  TBL=$(getparam table_id)
  RB=$(getparam rule_base)
  EB=$(getparam exc_base)
  case "$TBL" in ''|*[!0-9]*) TBL=1001 ;; esac
  case "$RB" in ''|*[!0-9]*) RB=10000 ;; esac
  case "$EB" in ''|*[!0-9]*) EB=9000 ;; esac
  # 与 setpolicy 一致的白名单化：杜绝换行注入任意 split.conf 配置行
  EN=$(norm_bool "$EN")
  case "$MD" in lan|full) ;; *) MD=lan ;; esac
  valid_name "$PT" || PT=""
  case "$PL" in ''|*[!0-9./]*) PL="" ;; esac

  {
    echo "# 由 Web 管理界面生成"
    echo "# mode=lan 仅让勾选的流量可达 VNT 内网；mode=full 全隧道(需 VNT 端支持转发)"
    echo "enable = ${EN:-false}"
    echo "mode = ${MD:-lan}"
    [ -n "$PT" ] && echo "peer_tun = $PT"
    [ -n "$PL" ] && echo "peer_lan = $PL"
    echo "table_id = $TBL"
    echo "rule_base = $RB"
    echo "rule_max = 99"
    echo "exc_base = $EB"
    echo "exc_max = 19"
    echo "$APPS" | tr ',' '\n' | while IFS= read -r a; do
      a=$(echo "$a" | xargs); [ -z "$a" ] && continue
      case "$a" in *[!0-9]*) continue ;; esac
      echo "app = $a"
    done
    echo "$DEST" | tr ',' '\n' | while IFS= read -r d; do
      d=$(echo "$d" | xargs); [ -z "$d" ] && continue
      case "$d" in *[!0-9./]*) continue ;; esac
      echo "dest = $d"
    done
    echo "$EXC" | tr ',' '\n' | while IFS= read -r e; do
      e=$(echo "$e" | xargs); [ -z "$e" ] && continue
      case "$e" in *[!0-9./]*) continue ;; esac
      echo "exclude_dest = $e"
    done
  } > "$MODDIR/files/conf/split.conf"

  sh "$MODDIR/files/bin/split.sh" apply >/dev/null 2>&1
  printf '{"ok":true,"msg":"分流规则已保存并应用"}'
  ;;

apps)
  RAW=$(pm list packages -U 2>/dev/null)
  if [ -z "$RAW" ]; then
    printf '{"ok":true,"list":[]}'
    exit 0
  fi
  OUT=""
  echo "$RAW" | sed 's/package:/ /; s/ uid:/ /' | while read -r _pkg _uid; do
    [ -z "$_uid" ] && continue
    printf '%s\t%s\n' "$_uid" "$_pkg"
  done | sort -n -k1 | awk '
    BEGIN{printf "{\"ok\":true,\"list\":["}
    {if(NR>1)printf ",";printf "{\"uid\":\"%s\",\"pkg\":\"%s\"}",$1,$2}
    END{printf "]}"}'
  ;;

logs)
  printf '{"ok":true,"text":"%s"}' "$(jesc "$(tail -40 "$LOG" 2>/dev/null)")"
  ;;

conflicts)
  sh "$MODDIR/files/bin/precheck.sh" --json 2>/dev/null
  ;;

weburl)
  WEBL=$(vnt_web_listen)
  TUNIP=$(ip -4 addr show tun-vnt2 2>/dev/null | grep -oE 'inet [0-9.]+/[0-9]+' | head -1 | cut -d' ' -f2)
  # 原生面板令牌与模块共用，拼到 URL 里实现免输入跳转
  if [ -n "$WEBL" ]; then
    printf '{"ok":true,"url":"%s"}' "$(jesc "http://$WEBL/?token=$AUTH_TOKEN")"
  else
    printf '{"ok":true,"url":""}'
  fi
  ;;

firstrun)
  _ph=0
  for _f in "$MODDIR"/files/conf/profiles/*.conf; do
    grep -q '你的服务器地址\|你的网络编号' "$_f" 2>/dev/null && _ph=1
  done
  printf '{"ok":true,"placeholder":%s}' "$_ph"
  ;;

about)
  _mv=$(grep '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)
  _vc=$(grep '^versionCode=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)
  _vv=$("$MODDIR/files/vnt2" --version 2>/dev/null | head -1)
  printf '{"ok":true,"module_version":"%s","version_code":"%s","vnt_version":"%s"}' "$(jesc "$_mv")" "$(jesc "$_vc")" "$(jesc "$_vv")"
  ;;

peers)
  # 转发原生面板的在线设备接口
  _na=$(grep -E '^[[:space:]]*native_addr[[:space:]]*=' "$MODDIR/files/conf/web.conf" 2>/dev/null | head -1 | cut -d= -f2 | xargs)
  [ -z "$_na" ] && _na="127.0.0.1:18999"
  curl -s --compressed -H "Authorization: Bearer $AUTH_TOKEN" "http://$_na/api/peers?file_name=active.run.conf&token=$AUTH_TOKEN" 2>/dev/null || printf '{"code":1,"msg":"native panel unreachable"}'
  ;;

client_list)
  _x=/data/data/com.rustvnt.vntapp/shared_prefs/vnt_profiles.xml
  [ -f "$_x" ] || fail "本机未装 VNT 客户端"
  _cnt=$(sed 's/&quot;/"/g' "$_x" | grep -o '"name":"[^"]*"' | wc -l)
  _out=""; _i=0
  while [ $_i -lt $_cnt ]; do
    _i=$((_i+1))
    _n=$(sed 's/&quot;/"/g' "$_x" | grep -o '"name":"[^"]*"' | sed -n "${_i}p" | sed 's/"name":"//;s/"$//')
    [ -z "$_n" ] && _n="client-$_i"
    [ $_i -gt 1 ] && _out="$_out,"
    _out="$_out\"$_n\""
  done
  printf '{"ok":true,"names":[%s]}' "$_out"
  ;;

client_import)
  _want=$(urldecode "$(getparam name)")
  _idx=$(urldecode "$(getparam idx)")
  case "$_idx" in ''|*[!0-9]*) _idx=1;; esac
  _x=/data/data/com.rustvnt.vntapp/shared_prefs/vnt_profiles.xml
  [ -f "$_x" ] || fail "本机未装 VNT 客户端"
  _tmp="$MODDIR/files/state/.client_import.tmp"
  # 取第 idx 份配置的 json 对象并转 TOML
  _seg="$MODDIR/files/state/.client_seg.tmp"
  sed 's/&quot;/"/g; s/\\"/"/g; s/&amp;/\&/g' "$_x" | awk -v idx="$_idx" 'BEGIN{RS="\"json\":"} NR==idx+1{seg=$0; sub(/},"name".*/,"",seg); print seg}' > "$_seg"
  : > "$_tmp"
  for _k in network_code password device_name ip device_id cert_mode punch_model; do
    _v=$(sed -n "s/.*\"$_k\":\"\([^\"]*\)\".*/\1/p" "$_seg" | head -1)
    [ -n "$_v" ] && printf '%s = "%s"\n' "$_k" "$_v" >> "$_tmp"
  done
  for _k in server input output peer_address turn subnet_mapping port_mapping udp_stun tcp_stun; do
    _v=$(sed -n "s/.*\"$_k\":\(\[[^]]*\]\).*/\1/p" "$_seg" | head -1)
    [ -n "$_v" ] && [ "$_v" != "[]" ] && printf '%s = %s\n' "$_k" "$_v" >> "$_tmp"
  done
  for _k in mtu compress no_punch allow_mapping auto_sync_subnet rtx fec no_broadcast no_nat allow_ikev2; do
    _v=$(sed -n "s/.*\"$_k\":\(true\|false\|[0-9][0-9]*\).*/\1/p" "$_seg" | head -1)
    [ -n "$_v" ] && printf '%s = %s\n' "$_k" "$_v" >> "$_tmp"
  done
  rm -f "$_seg"
  grep -q '^server'  "$_tmp" || { rm -f "$_tmp"; fail "导入内容不是有效配置"; }
  echo 'tun_name = "tun-vnt2"' >> "$_tmp"
  echo 'device_mode = "tun"' >> "$_tmp"
  _safe=$(printf '%s' "$_want" | tr -cd 'A-Za-z0-9_-')
  [ -n "$_safe" ] || _safe="client-$_idx"
  cp "$_tmp" "$MODDIR/files/conf/profiles/$_safe.conf"
  printf 'TUN_DEV=tun-vnt2\nVNT_LAN=10.26.0.0/24\n' > "$MODDIR/files/conf/profiles/$_safe.route"
  rm -f "$_tmp"
  printf '{"ok":true,"msg":"已导入为方案 %s，去方案页检查后切换"}' "$_safe"
  ;;

device_get)
  # 当前方案里已填的设备码（没有则为空）
  CUR_DEV=$(sed -n 's/^[[:space:]]*device_id[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$MODDIR/files/conf/active.conf" 2>/dev/null | head -1)
  # 本机 VNT 客户端的设备码（装过客户端才有）
  LOCAL_DEV=$(sed -n 's/.*name="device_id">\([^<]*\)<.*/\1/p' /data/data/com.rustvnt.vntapp/shared_prefs/vnt_profiles.xml 2>/dev/null | head -1)
  printf '{"ok":true,"current":"%s","local":"%s"}' "$(jesc "$CUR_DEV")" "$(jesc "$LOCAL_DEV")"
  ;;

device_set)
  DEV=$(urldecode "$(getparam device_id)")
  case "$DEV" in
    [0-9a-fA-F]*-[0-9a-fA-F]*-[0-9a-fA-F]*-[0-9a-fA-F]*-[0-9a-fA-F]*) ;;
    *) fail "设备码格式不对，应为 UUID" ;;
  esac
  case "$DEV" in *[!0-9a-fA-F-]*) fail "设备码只能含十六进制和连字符" ;; esac
  for f in "$PROFILE_DIR"/*.conf "$MODDIR/files/conf/active.conf"; do
    [ -f "$f" ] || continue
    if grep -q '^[[:space:]]*device_id[[:space:]]*=' "$f"; then
      sed -i "s|^[[:space:]]*device_id[[:space:]]*=.*|device_id = \"$DEV\"|" "$f"
    else
      printf 'device_id = "%s"\n' "$DEV" >> "$f"
    fi
  done
  log "Web：设备码已更新"
  printf '{"ok":true,"msg":"设备码已保存到全部方案，重启隧道生效"}'
  ;;

*)
  printf '{"ok":false,"err":"unknown action"}'
  ;;
esac
