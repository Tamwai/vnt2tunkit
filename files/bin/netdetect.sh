#!/system/bin/sh
# ============================================================
# 网络状态检测函数库（被其他脚本 source，不直接执行）
# 输出变量：
#   NET_STATE   wifi | mobile | offline
#   NET_IFACE   默认路由出口接口名
#   NET_SSID    当前 Wi-Fi SSID（取不到为空）
# ============================================================

detect_network() {
  NET_STATE="offline"
  NET_IFACE=""
  NET_SSID=""

  # 1. 取默认路由出口接口（最稳健，不依赖 dumpsys 权限）
  NET_IFACE=$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')
  [ -z "$NET_IFACE" ] && NET_IFACE=$(ip route get 223.5.5.5 2>/dev/null | sed -n "s/.* dev \([^ ]*\).*/\1/p" | head -1)

  if [ -z "$NET_IFACE" ]; then
    NET_STATE="offline"
    return
  fi

  # 2. 按接口名分类
  case "$NET_IFACE" in
    wlan*|wifi*|ap*|eth*)
      NET_STATE="wifi"
      ;;
    rmnet*|ccmni*|ccmi*|usb*|4g*|pdp*|wwan*)
      NET_STATE="mobile"
      ;;
    *)
      # 未知接口默认按移动数据处理，可在此补充你机型的接口名
      NET_STATE="mobile"
      ;;
  esac

  # 3. 尝试取 SSID（不同 ROM 格式有差异，取不到就留空，不影响主流程）
  if [ "$NET_STATE" = "wifi" ]; then
    _DW=$(dumpsys wifi 2>/dev/null | head -400)
    # 整段删掉 BSSID 字段，避免把 BSSID 误当 SSID
    _DW=$(echo "$_DW" | sed 's/BSSID: *[^,}]*[,}]*//g; s/BSSID= *[^,}]*[,}]*//g')
    NET_SSID=$(echo "$_DW" | sed -n 's/.*SSID: *\([^,}]*\).*/\1/p' | head -1)
    [ -z "$NET_SSID" ] && \
      NET_SSID=$(echo "$_DW" | sed -n 's/.*SSID= *\([^,}]*\).*/\1/p' | head -1)
    # 去掉引号与首尾空白；`<unknown>` 这类占位值视为无效
    NET_SSID=$(echo "$NET_SSID" | tr -d '"' | tr -d "'" | xargs 2>/dev/null)
    case "$NET_SSID" in "<unknown>"|unknown|\<none\>*|"") NET_SSID="" ;; esac
  fi
}
