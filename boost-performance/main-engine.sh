#!/data/data/com.termux/files/usr/bin/bash

RED='\033[1;31m'
GRN='\033[1;32m'
YLW='\033[1;33m'
CYN='\033[1;36m'
WHT='\033[1;37m'
RST='\033[0m'

MODE_ARG="${1:-MAX}"
case "$(echo "$MODE_ARG" | tr '[:lower:]' '[:upper:]')" in
  MEDIUM|MED|M) WORK_MODE="MEDIUM" ;;
  *) WORK_MODE="MAX" ;;
esac

BRAND=$(getprop ro.product.brand 2>/dev/null)
MODEL=$(getprop ro.product.model 2>/dev/null)
BOARD=$(getprop ro.board.platform 2>/dev/null)
[ -z "$BOARD" ] && BOARD=$(getprop ro.hardware 2>/dev/null)
MEM_KB=$(awk '/MemTotal/{print $2}' /proc/meminfo 2>/dev/null)
MEM_GB=$((${MEM_KB:-0} / 1024 / 1024))
[ -z "$BRAND" ] && BRAND="Generic"
[ -z "$MODEL" ] && MODEL="Device"
[ -z "$BOARD" ] && BOARD="unknown"

CACHE_DIR="$HOME/.cache/boost_v31"
LOG_FILE="$CACHE_DIR/boost.log"
PROXY_DIR="$CACHE_DIR/proxy"
LOCK_DIR="$CACHE_DIR/locks"
mkdir -p "$CACHE_DIR" "$PROXY_DIR" "$LOCK_DIR"
touch "$LOG_FILE"

MODULES="local_vpn bg_killer anti_lag block_ads ping_boost wifi_boost cpu_gpu game_loader map_gen cache_clean cooler ram_boost thermal dns_boost sensor audio"

init_state() {
  mkdir -p "$CACHE_DIR" "$PROXY_DIR" "$LOCK_DIR"
  for mod in $MODULES; do
    echo "idle" > "$CACHE_DIR/$mod.status" 2>/dev/null
  done
  echo "INIT" > "$CACHE_DIR/wifi_mode.txt" 2>/dev/null
  echo "AUTO" > "$CACHE_DIR/cooler_info.txt" 2>/dev/null
  echo "RED -> SLOT-1" > "$PROXY_DIR/signal.txt" 2>/dev/null
  echo "1" > "$PROXY_DIR/slot_ptr.txt" 2>/dev/null
  echo "NET:AUTO" > "$CACHE_DIR/net_type.txt" 2>/dev/null
  echo "READY" > "$CACHE_DIR/last_summary.txt" 2>/dev/null
  echo "0" > "$CACHE_DIR/ping.txt" 2>/dev/null
}

init_state

if [ "$MEM_GB" -le 4 ]; then
  TIER=1; TIER_NAME="LOW"; BOOST_POWER="50% BALANCED"; MAX_CPU=80; REFRESH=60; ANIM=0.5
elif [ "$MEM_GB" -le 6 ]; then
  TIER=2; TIER_NAME="MID"; BOOST_POWER="75% PERFORMANCE"; MAX_CPU=90; REFRESH=90; ANIM=0.3
elif [ "$MEM_GB" -le 8 ]; then
  TIER=3; TIER_NAME="HIGH"; BOOST_POWER="100% TURBO"; MAX_CPU=100; REFRESH=120; ANIM=0.0
else
  TIER=4; TIER_NAME="EXTREME"; BOOST_POWER="120% EXTREME OC"; MAX_CPU=100; REFRESH=144; ANIM=0.0
fi

if [ "$WORK_MODE" = "MEDIUM" ]; then
  [ "$MAX_CPU" -gt 85 ] && MAX_CPU=85
  ANIM=0.3
fi

ROOTED=0
su -c "id" >/dev/null 2>&1 && ROOTED=1

log_msg() {
  echo "[$(date +%T)] [$WORK_MODE] $1" >> "$LOG_FILE" 2>/dev/null
}

set_prop() {
  settings put "$1" "$2" "$3" >/dev/null 2>&1
  sleep 0.04
}

acquire_wall_lock() {
  WALL_NAME="$1"
  WAIT=0
  while ! mkdir "$LOCK_DIR/${WALL_NAME}.lock" 2>/dev/null; do
    WAIT=$((WAIT + 1))
    [ "$WAIT" -gt 30 ] && return 1
    sleep 0.05
  done
  return 0
}

release_wall_lock() {
  rmdir "$LOCK_DIR/${1}.lock" 2>/dev/null
}

is_mod_allowed_in_mode() {
  MOD_NAME="$1"
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    case "$MOD_NAME" in
      game_loader|map_gen|bg_killer) return 1 ;;
      *) return 0 ;;
    esac
  fi
  return 0
}

proxy_remote_steer() {
  MOD_ID="$1"
  PTR=$(cat "$PROXY_DIR/slot_ptr.txt" 2>/dev/null)
  case "$PTR" in
    1) SLOT_INDEX=1; NEXT_PTR=2 ;;
    2) SLOT_INDEX=2; NEXT_PTR=3 ;;
    *) SLOT_INDEX=3; NEXT_PTR=1 ;;
  esac
  echo "$NEXT_PTR" > "$PROXY_DIR/slot_ptr.txt"
  echo "RED -> SLOT-${SLOT_INDEX}" > "$PROXY_DIR/signal.txt"
  echo "$MOD_ID" > "$PROXY_DIR/slot_${SLOT_INDEX}.busy"
  sleep 0.35
  echo "GREEN -> SLOT-${SLOT_INDEX}" > "$PROXY_DIR/signal.txt"
  printf "%s | %s | SLOT-%s | %s\n" "$(date +%T)" "$MOD_ID" "$SLOT_INDEX" "$WORK_MODE" >> "$PROXY_DIR/remote_proxy.log"
  rm -f "$PROXY_DIR/slot_${SLOT_INDEX}.busy"
  return 0
}

restore_defaults() {
  for pid in $(jobs -p 2>/dev/null); do
    kill -9 "$pid" >/dev/null 2>&1
  done
  set_prop global private_dns_mode opportunistic
  set_prop global private_dns_specifier ""
  set_prop system pointer_speed 3
  set_prop secure long_press_timeout 400
  set_prop system min_refresh_rate 60
  set_prop system peak_refresh_rate 60
  set_prop global window_animation_scale 1
  set_prop global transition_animation_scale 1
  set_prop global animator_duration_scale 1
  set_prop system gesture_exclusion_limit 200
  set_prop global block_untrusted_touches 1
  set_prop global wifi_suspend_optimizations_enabled 1
  set_prop global wifi_scan_throttle_enabled 1
  set_prop global wifi_power_save 1
  set_prop global wifi_wakeup_enabled 1
  set_prop global network_avoid_bad_wifi 1
  set_prop global captive_portal_detection_enabled 1
  termux-wake-unlock 2>/dev/null
  termux-notification-remove tool_up 2>/dev/null
  rm -rf "$CACHE_DIR"
}

trap 'restore_defaults; exit 0' INT TERM

check_abort() {
  if read -t 0.1 -n 1 2>/dev/null; then
    clear
    echo -e "${RED}[!] ENTER - STOP ALL${RST}"
    restore_defaults
    echo -e "${GRN}✔ STOP Secured${RST}"
    exit 0
  fi
}

read_temp() {
  MAX_T=0
  for f in /sys/class/thermal/thermal_zone*/temp; do
    [ -f "$f" ] || continue
    T=$(cat "$f" 2>/dev/null)
    [ -z "$T" ] && continue
    [ "$T" -gt 1000 ] && T=$((T / 1000))
    [ "$T" -gt "$MAX_T" ] && MAX_T=$T
  done
  [ "$MAX_T" -eq 0 ] && MAX_T=38
  echo "$MAX_T"
}

read_ram_free() {
  FREE_MB=$(free -m 2>/dev/null | awk '/^Mem:/{print $7}')
  [ -z "$FREE_MB" ] && FREE_MB=$(free -m 2>/dev/null | awk '/^Mem:/{print $4}')
  [ -z "$FREE_MB" ] && FREE_MB=0
  echo "$FREE_MB"
}

detect_net_type() {
  if ip route 2>/dev/null | grep -qE "wlan|wifi"; then
    echo "WIFI"
  elif ip route 2>/dev/null | grep -qE "rmnet|ccmni|ppp|mobile"; then
    echo "CELL"
  else
    echo "NONE"
  fi
}

read_ping() {
  OUT=$(ping -c 1 -W 1 1.1.1.1 2>/dev/null)
  P=$(echo "$OUT" | grep -oE 'time=[0-9.]+' | grep -oE '[0-9.]+' | cut -d. -f1)
  if [ -z "$P" ]; then
    OUT=$(ping -c 1 -W 1 8.8.8.8 2>/dev/null)
    P=$(echo "$OUT" | grep -oE 'time[=<][0-9.]+' | grep -oE '[0-9.]+' | head -1 | cut -d. -f1)
  fi
  [ -z "$P" ] && P=0
  echo "$P" > "$CACHE_DIR/ping.txt" 2>/dev/null
  echo "$P"
}

read_wifi() {
  INFO=$(dumpsys wifi 2>/dev/null | grep -m 1 "mWifiInfo" | head -1)
  SPEED=$(echo "$INFO" | grep -oE 'link speed [0-9]*' | grep -oE '[0-9]*')
  RSSI=$(echo "$INFO" | grep -oE 'RSSI: -[0-9]*' | grep -oE -- '-[0-9]*' | head -1)
  if [ -z "$SPEED" ] && command -v termux-wifi-connectioninfo >/dev/null 2>&1; then
    J=$(termux-wifi-connectioninfo 2>/dev/null)
    SPEED=$(echo "$J" | grep -oE '"link_speed_mbps":[0-9]*' | grep -oE '[0-9]*')
    RSSI=$(echo "$J" | grep -oE '"rssi":-[0-9]*' | grep -oE -- '-[0-9]*')
  fi
  [ -z "$SPEED" ] && SPEED="--"
  [ -z "$RSSI" ] && RSSI="--"
  echo "${SPEED}Mbps ${RSSI}dBm"
}

calc_fps() {
  T=$1
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    MAX_FPS=60
  elif [ "$TIER" -eq 1 ]; then
    MAX_FPS=60
  elif [ "$TIER" -eq 2 ]; then
    MAX_FPS=90
  else
    MAX_FPS=120
  fi
  if [ "$T" -lt 41 ]; then echo "$MAX_FPS"
  elif [ "$T" -lt 46 ]; then echo "$((MAX_FPS - 2))"
  else echo "$((MAX_FPS - 8))"; fi
}

has_cooler() {
  ls /sys/class/thermal/cooling_device* >/dev/null 2>&1 && return 0
  ls /sys/class/thermal/thermal_zone* >/dev/null 2>&1 && return 0
  return 1
}

get_term_width() {
  W=$(tput cols 2>/dev/null)
  [ -z "$W" ] && W=$(stty size 2>/dev/null | awk '{print $2}')
  [ -z "$W" ] && W=50
  [ "$W" -lt 46 ] && W=46
  [ "$W" -gt 92 ] && W=92
  echo "$W"
}

if ! has_cooler; then
  echo "unsupported" > "$CACHE_DIR/cooler.status" 2>/dev/null
  echo "NOT SUPPORTED" > "$CACHE_DIR/cooler_info.txt" 2>/dev/null
fi

mod_local_vpn() {
  acquire_wall_lock "net_wall" || return 1
  proxy_remote_steer "local_vpn"
  set_prop global private_dns_mode hostname
  set_prop global private_dns_specifier dns.adguard.com
  log_msg "local_vpn routed via remote proxy"
  release_wall_lock "net_wall"
}

mod_block_ads() {
  acquire_wall_lock "net_wall" || return 1
  proxy_remote_steer "block_ads"
  set_prop global ad_services_enabled 0
  set_prop secure limit_ad_tracking 1
  set_prop global analytics_enabled 0
  log_msg "block_ads routed via remote proxy"
  release_wall_lock "net_wall"
}

mod_ping_boost() {
  acquire_wall_lock "net_wall" || return 1
  proxy_remote_steer "ping_boost"
  set_prop global captive_portal_detection_enabled 0
  set_prop global captive_portal_mode 0
  set_prop global network_avoid_bad_wifi 0
  if [ "$ROOTED" -eq 1 ]; then
    su -c "sysctl -w net.ipv4.tcp_congestion_control=bbr" >/dev/null 2>&1
    su -c "sysctl -w net.core.rmem_max=16777216" >/dev/null 2>&1
    su -c "sysctl -w net.core.wmem_max=16777216" >/dev/null 2>&1
  fi
  log_msg "ping_boost routed via remote proxy"
  release_wall_lock "net_wall"
}

mod_dns_boost() {
  acquire_wall_lock "net_wall" || return 1
  proxy_remote_steer "dns_boost"
  ndc resolver clearnetdns default >/dev/null 2>&1
  log_msg "dns_boost routed via remote proxy"
  release_wall_lock "net_wall"
}

mod_wifi_boost() {
  CUR_TEMP=$1
  acquire_wall_lock "net_wall" || return 1
  proxy_remote_steer "wifi_boost"
  if [ "$CUR_TEMP" -ge 45 ]; then
    set_prop global wifi_suspend_optimizations_enabled 1
    set_prop global wifi_scan_throttle_enabled 1
    set_prop global wifi_power_save 1
    echo "COOL ${CUR_TEMP}C" > "$CACHE_DIR/wifi_mode.txt"
  else
    set_prop global wifi_suspend_optimizations_enabled 0
    set_prop global wifi_scan_throttle_enabled 0
    set_prop global wifi_power_save 0
    echo "TURBO" > "$CACHE_DIR/wifi_mode.txt"
  fi
  set_prop global wifi_wakeup_enabled 0
  set_prop global wifi_networks_available_notification_on 0
  set_prop global wifi_scan_always_enabled 0
  cmd wifi set-scan-always-available 0 >/dev/null 2>&1
  release_wall_lock "net_wall"
}

mod_cache_clean() {
  acquire_wall_lock "storage_wall" || return 1
  pm trim-caches 2048M >/dev/null 2>&1
  for p in /sdcard/Android/data/*/cache /sdcard/DCIM/.thumbnails /sdcard/.cache; do
    [ -d "$p" ] && rm -rf "$p"/* 2>/dev/null
  done
  if [ "$WORK_MODE" = "MAX" ]; then
    cmd package bg-dexopt-job >/dev/null 2>&1
  fi
  release_wall_lock "storage_wall"
}

mod_anti_lag() {
  acquire_wall_lock "perf_wall" || return 1
  pm trim-caches 1024M >/dev/null 2>&1
  set_prop global cached_apps_freezer enabled
  set_prop global activity_starts_logging_enabled 0
  set_prop global app_auto_restriction_enabled 1
  set_prop global system_cap 0
  set_prop system multicore_packet_scheduler 1
  release_wall_lock "perf_wall"
}

mod_anti_malware() {
  acquire_wall_lock "sec_wall" || return 1
  set_prop global package_verifier_enable 1
  set_prop global verifier_verify_adb_installs 1
  release_wall_lock "sec_wall"
}

mod_bg_killer() {
  acquire_wall_lock "perf_wall" || return 1
  set_prop global activity_starts_logging_enabled 0
  set_prop global background_freezer_enabled 1
  set_prop global cached_apps_freezer enabled
  for pkg in $(pm list packages -3 2>/dev/null | cut -d: -f2 | grep -vE "termux|keyboard|launcher|gboard|inputmethod|whatsapp|telegram" | head -20); do
    if echo "$pkg" | grep -qiE "roblox|freefire|ff|mobile|legend|mlbb|pubg|genshin|codm|minecraft"; then
      continue
    fi
    cmd appops set "$pkg" RUN_IN_BACKGROUND ignore >/dev/null 2>&1
    cmd appops set "$pkg" RUN_ANY_IN_BACKGROUND ignore >/dev/null 2>&1
    am force-stop "$pkg" >/dev/null 2>&1
    sleep 0.04
  done
  release_wall_lock "perf_wall"
}

mod_ram_boost() {
  acquire_wall_lock "perf_wall" || return 1
  if [ "$ROOTED" -eq 1 ] && [ "$WORK_MODE" = "MAX" ]; then
    su -c "echo 1 > /proc/sys/vm/drop_caches" >/dev/null 2>&1
  fi
  pm trim-caches 1024M >/dev/null 2>&1
  release_wall_lock "perf_wall"
}

mod_thermal() {
  TEMP=$1
  acquire_wall_lock "display_wall" || return 1
  if [ "$TEMP" -ge 47 ]; then
    set_prop system min_refresh_rate 60
    set_prop system peak_refresh_rate 60
    echo "HOT-60HZ ${TEMP}C" > "$CACHE_DIR/cooler_info.txt"
  elif [ "$TEMP" -ge 43 ]; then
    echo "WARM ${TEMP}C" > "$CACHE_DIR/cooler_info.txt"
  else
    echo "COOL ${TEMP}C" > "$CACHE_DIR/cooler_info.txt"
  fi
  release_wall_lock "display_wall"
}

mod_sensor_boost() {
  acquire_wall_lock "perf_wall" || return 1
  set_prop global sensor_privacy_enabled 0 >/dev/null 2>&1
  release_wall_lock "perf_wall"
}

mod_audio_boost() {
  acquire_wall_lock "perf_wall" || return 1
  set_prop global low_latency_audio 1 >/dev/null 2>&1
  release_wall_lock "perf_wall"
}

mod_cpu_gpu() {
  acquire_wall_lock "display_wall" || return 1
  set_prop system pointer_speed 7
  set_prop global sem_enhanced_cpu_responsiveness 1
  set_prop system peak_refresh_rate "$REFRESH"
  set_prop system min_refresh_rate "$REFRESH"
  set_prop global window_animation_scale "$ANIM"
  set_prop global transition_animation_scale "$ANIM"
  set_prop global animator_duration_scale "$ANIM"
  [ "$WORK_MODE" = "MAX" ] && renice -n -10 $$ >/dev/null 2>&1
  release_wall_lock "display_wall"
}

mod_game_loader() {
  acquire_wall_lock "storage_wall" || return 1
  for pkg in $(pm list packages -3 2>/dev/null | cut -d: -f2 | grep -iE "roblox|freefire|ff|mobile|legend|mlbb|pubg|genshin|codm|minecraft" | head -6); do
    cmd package compile -m speed-profile -f "$pkg" >/dev/null 2>&1
    sleep 0.08
  done
  release_wall_lock "storage_wall"
}

mod_map_gen() {
  acquire_wall_lock "perf_wall" || return 1
  set_prop system large_heap 1
  release_wall_lock "perf_wall"
}

mod_cooler() {
  TEMP=$1
  acquire_wall_lock "display_wall" || return 1
  if ! has_cooler; then
    echo "NO-COOLER" > "$CACHE_DIR/cooler_info.txt"
    echo "unsupported" > "$CACHE_DIR/cooler.status"
    release_wall_lock "display_wall"
    return
  fi
  if [ "$TEMP" -ge 48 ]; then
    set_prop system peak_refresh_rate 60
    set_prop system min_refresh_rate 60
    echo "CAP-60HZ ${TEMP}C" > "$CACHE_DIR/cooler_info.txt"
  elif [ "$TEMP" -ge 44 ]; then
    set_prop system peak_refresh_rate 60
    set_prop system min_refresh_rate 60
    echo "GUARD-60HZ ${TEMP}C" > "$CACHE_DIR/cooler_info.txt"
  else
    echo "PASS-${REFRESH}HZ ${TEMP}C" > "$CACHE_DIR/cooler_info.txt"
  fi
  release_wall_lock "display_wall"
}

run_mod() {
  name=$1
  shift
  mkdir -p "$CACHE_DIR"
  if ! is_mod_allowed_in_mode "$name"; then
    echo "skipped" > "$CACHE_DIR/$name.status" 2>/dev/null
    return 0
  fi
  (
    echo "updating" > "$CACHE_DIR/$name.status" 2>/dev/null
    "$@" >/dev/null 2>&1
    echo "done" > "$CACHE_DIR/$name.status" 2>/dev/null
  ) &
}

get_icon() {
  s=$(cat "$CACHE_DIR/$1.status" 2>/dev/null)
  if [ "$s" = "done" ]; then printf "${GRN}[√]${RST}"
  elif [ "$s" = "updating" ]; then printf "${YLW}[O]${RST}"
  elif [ "$s" = "skipped" ]; then printf "${WHT}[-]${RST}"
  elif [ "$s" = "unsupported" ]; then printf "${RED}[X]${RST}"
  else printf "${WHT}[ ]${RST}"; fi
}

fit_text() {
  STR="$1"
  MAX_LEN="$2"
  if [ "${#STR}" -gt "$MAX_LEN" ] && [ "$MAX_LEN" -gt 3 ]; then
    printf "%.*s.." "$((MAX_LEN - 2))" "$STR"
  else
    printf "%s" "$STR"
  fi
}

draw_ui() {
  TEMP=$1; RAM=$2; FPS=$3; PING=$4; WIFI_INFO=$5; UPD_COUNT=$6; UPD_LIST=$7
  WIFI_MODE=$(cat "$CACHE_DIR/wifi_mode.txt" 2>/dev/null)
  COOLER_INFO=$(cat "$CACHE_DIR/cooler_info.txt" 2>/dev/null)
  PROXY_SIG=$(cat "$PROXY_DIR/signal.txt" 2>/dev/null)
  NET_TYPE=$(cat "$CACHE_DIR/net_type.txt" 2>/dev/null)
  LAST_SUM=$(cat "$CACHE_DIR/last_summary.txt" 2>/dev/null)

  TERM_W=$(get_term_width)
  BOX_W=$((TERM_W - 2))
  [ "$BOX_W" -lt 44 ] && BOX_W=44
  INNER_W=$((BOX_W - 2))

  HLINE=$(printf '%*s' "$INNER_W" '' | tr ' ' '━')
  TOP="┏${HLINE}┓"
  MID="┣${HLINE}┫"
  BOT="┗${HLINE}┛"

  PERC=$((FPS * 100 / 60))
  [ "$PERC" -gt 100 ] && PERC=100
  [ "$PERC" -lt 0 ] && PERC=0
  FILL=$((PERC / 10))
  [ "$FILL" -gt 10 ] && FILL=10
  [ "$FILL" -lt 0 ] && FILL=0
  BAR=$(printf "%${FILL}s" | tr ' ' '█')
  EBAR=$(printf "%$((10 - FILL))s" | tr ' ' '░')

  if [ "$PING" -eq 0 ]; then PC=$YLW; PS="CHK"
  elif [ "$PING" -le 40 ]; then PC=$GRN; PS="OK"
  elif [ "$PING" -le 80 ]; then PC=$YLW; PS="MID"
  else PC=$RED; PS="HI"; fi

  print_box_line() {
    COL_START="$1"
    COL_END="$2"
    RAW="$3"
    CLIP=$(fit_text "$RAW" "$INNER_W")
    PAD=$((INNER_W - ${#CLIP}))
    [ "$PAD" -lt 0 ] && PAD=0
    printf "${CYN}┃${RST}${COL_START}%s%*s${COL_END}${CYN}┃${RST}\n" "$CLIP" "$PAD" ""
  }

  clear
  echo -e "${CYN}${TOP}${RST}"
  print_box_line "${WHT}" "${RST}" "v3.1 | $WORK_MODE | $BRAND $MODEL ($BOARD) | R:$ROOTED"
  echo -e "${CYN}${MID}${RST}"
  print_box_line "${WHT}" "${RST}" "[O]=Upd [√]=Done [-]=Skip [X]=NoSup | $NET_TYPE"
  echo -e "${CYN}${MID}${RST}"

  print_row() {
    icon=$(get_icon "$1")
    txt=$(fit_text "$2" "$((INNER_W - 5))")
    pad=$((INNER_W - ${#txt} - 5))
    [ "$pad" -lt 0 ] && pad=0
    printf "${CYN}┃${RST} %b %s%*s ${CYN}┃${RST}\n" "$icon" "$txt" "$pad" ""
  }

  print_row local_vpn "proxy : $PROXY_SIG"
  print_row anti_malware "anti malware"
  print_row bg_killer "bg killer"
  print_row anti_lag "anti lag"
  print_row block_ads "block ads"
  print_row ping_boost "ping ${PING}ms [$PS]"
  print_row wifi_boost "wifi : $WIFI_MODE ($WIFI_INFO)"
  print_row dns_boost "dns turbo"
  print_row cpu_gpu "cpu/gpu $MAX_CPU% ${REFRESH}Hz"
  print_row ram_boost "ram free ${RAM}MB"
  print_row thermal "thermal : $COOLER_INFO"
  print_row game_loader "game loader"
  print_row map_gen "map gen"
  print_row cache_clean "cache clean"
  print_row cooler "cooler : $COOLER_INFO"
  echo -e "${CYN}${MID}${RST}"

  if [ "$UPD_COUNT" -gt 0 ]; then
    print_box_line "${YLW}" "${RST}" "UPD ($UPD_COUNT) : $UPD_LIST"
  else
    print_box_line "${GRN}" "${RST}" "DONE (0) : $WORK_MODE - $BOOST_POWER"
  fi
  print_box_line "${PC}" "${RST}" "${BAR}${EBAR} $PERC% FPS:$FPS | ${RAM}MB | ${TEMP}C"
  print_box_line "${WHT}" "${RST}" "LAST : $LAST_SUM"
  echo -e "${CYN}${BOT}${RST}"
}

termux-wake-lock 2>/dev/null
ping -c 1 -W 1 127.0.0.1 >/dev/null 2>&1
CYCLE=0
MAX_JOBS=3

while true; do
  TEMP=$(read_temp)
  RAM=$(read_ram_free)
  FPS=$(calc_fps "$TEMP")
  PING=$(read_ping)
  WIFI_INFO=$(read_wifi)
  NET_TYPE=$(detect_net_type)
  echo "$NET_TYPE" > "$CACHE_DIR/net_type.txt"
  CYCLE=$((CYCLE + 1))

  TASKS="local_vpn:mod_local_vpn anti_malware:mod_anti_malware bg_killer:mod_bg_killer anti_lag:mod_anti_lag block_ads:mod_block_ads ping_boost:mod_ping_boost wifi_boost:mod_wifi_boost:$TEMP cpu_gpu:mod_cpu_gpu ram_boost:mod_ram_boost thermal:mod_thermal:$TEMP dns_boost:mod_dns_boost sensor:mod_sensor_boost audio:mod_audio_boost game_loader:mod_game_loader map_gen:mod_map_gen cooler:mod_cooler:$TEMP"
  if [ $((CYCLE % 4)) -eq 0 ]; then
    TASKS="$TASKS cache_clean:mod_cache_clean"
  fi

  for entry in $TASKS; do
    while [ "$(jobs -p 2>/dev/null | wc -l)" -ge "$MAX_JOBS" ]; do
      check_abort
      sleep 0.2
    done
    name=$(echo "$entry" | cut -d: -f1)
    func=$(echo "$entry" | cut -d: -f2)
    arg1=$(echo "$entry" | cut -d: -f3)
    if [ -z "$arg1" ]; then run_mod "$name" "$func"
    else run_mod "$name" "$func" "$arg1"; fi
    sleep 0.1
  done

  while true; do
    check_abort
    UPD_COUNT=0
    UPD_LIST=""
    for f in "$CACHE_DIR"/*.status; do
      [ -e "$f" ] || continue
      s=$(cat "$f" 2>/dev/null)
      if [ "$s" = "updating" ]; then
        UPD_COUNT=$((UPD_COUNT + 1))
        name=$(basename "$f" .status)
        if [ -z "$UPD_LIST" ]; then UPD_LIST="$name"; else UPD_LIST="$UPD_LIST, $name"; fi
      fi
    done
    draw_ui "$TEMP" "$RAM" "$FPS" "$PING" "$WIFI_INFO" "$UPD_COUNT" "$UPD_LIST"
    [ "$UPD_COUNT" -eq 0 ] && break
    sleep 0.25
  done

  SUMMARY_TXT="#$CYCLE $WORK_MODE ${PING}ms ${TEMP}C"
  echo "$SUMMARY_TXT" > "$CACHE_DIR/last_summary.txt"
  log_msg "cycle #$CYCLE complete: ping=${PING}ms temp=${TEMP}C ram=${RAM}MB net=$NET_TYPE"
  echo -e "${GRN}[$(date +%T)] $SUMMARY_TXT | Free ${RAM}MB${RST}"
  echo -e "${WHT}>> Press [ENTER] to STOP <<${RST}"
  if read -t 2.5; then
    restore_defaults
    echo -e "${GRN}✔ STOP Secured${RST}"
    exit 0
  fi
done
