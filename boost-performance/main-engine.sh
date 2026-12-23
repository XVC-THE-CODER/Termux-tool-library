#!/data/data/com.termux/files/usr/bin/bash

RED='\033[1;31m'
GRN='\033[1;32m'
YLW='\033[1;33m'
CYN='\033[1;36m'
WHT='\033[1;37m'
RST='\033[0m'

export LC_ALL=C.UTF-8
export LANG=C.UTF-8

MODE_ARG="${1:-MAX}"
case "$(echo "$MODE_ARG" | tr '[:lower:]' '[:upper:]')" in
  MEDIUM|MED|M) WORK_MODE="MEDIUM" ;;
  MAX|H|HIGH) WORK_MODE="MAX" ;;
  *)
    echo -e "${RED}[!] Mode tidak valid: '$MODE_ARG'. Gunakan MEDIUM atau MAX.${RST}"
    exit 1
    ;;
esac

PING_TARGET="${PING_TARGET:-1.1.1.1}"
MONITOR_INTERVAL="${MONITOR_INTERVAL:-20}"
case "$MONITOR_INTERVAL" in
  ''|*[!0-9]*) MONITOR_INTERVAL=20 ;;
esac
[ "$MONITOR_INTERVAL" -lt 5 ] && MONITOR_INTERVAL=5

STATE_DIR="$HOME/.local/state/boost_v34"
BACKUP_DIR="$STATE_DIR/backup_$$"
MARKER_DIR="$STATE_DIR/markers"
CACHE_DIR="$HOME/.cache/boost_v34"
LOCK_DIR="$CACHE_DIR/locks"
LOG_FILE="$CACHE_DIR/boost.log"
PID_FILE="$STATE_DIR/boost.pid"
GAMES_FILE="$STATE_DIR/games.txt"
BG_FILE="$STATE_DIR/bg_targets.txt"

mkdir -p "$STATE_DIR" "$BACKUP_DIR" "$MARKER_DIR" "$CACHE_DIR" "$LOCK_DIR"
: > "$LOG_FILE"

if [ -f "$PID_FILE" ]; then
  OLD_PID=$(cat "$PID_FILE" 2>/dev/null)
  if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then
    echo -e "${RED}[!] Instance already running (PID $OLD_PID)${RST}"
    exit 1
  fi
fi
echo "$$" > "$PID_FILE"
rm -rf "$LOCK_DIR"/*.lock 2>/dev/null

[ ! -f "$GAMES_FILE" ] && printf "# Daftar package game (1 per baris)\n" > "$GAMES_FILE"
[ ! -f "$BG_FILE" ] && printf "# Daftar package background aman dibatasi (1 per baris)\n" > "$BG_FILE"

MODULES="package_verifier private_dns block_ads ping_probe wifi_policy display_boost thermal_guard bg_limit ram_trim cache_clean game_compile map_preload sensor_info audio_info"

for mod in $MODULES; do
  echo "idle" > "$CACHE_DIR/$mod.status"
done

log_msg() {
  echo "[$(date +%T)] [$WORK_MODE] $1" >> "$LOG_FILE"
}

ROOTED=0
if command -v timeout >/dev/null 2>&1; then
  timeout 3 su -c "id" >/dev/null 2>&1 && ROOTED=1
else
  su -c "id" >/dev/null 2>&1 && ROOTED=1
fi

AUTH_MODE="direct"
if [ "$ROOTED" -eq 1 ]; then
  AUTH_MODE="root"
elif command -v rish >/dev/null 2>&1; then
  if command -v timeout >/dev/null 2>&1; then
    timeout 3 rish -c "id" >/dev/null 2>&1 && AUTH_MODE="rish"
  else
    rish -c "id" >/dev/null 2>&1 && AUTH_MODE="rish"
  fi
fi

run_priv() {
  case "$AUTH_MODE" in
    root) su -c "$*" ;;
    rish) rish -c "$*" ;;
    *) "$@" ;;
  esac
}

acquire_lock() {
  NAME="$1"
  WAIT=0
  while ! mkdir "$LOCK_DIR/${NAME}.lock" 2>/dev/null; do
    WAIT=$((WAIT + 1))
    [ "$WAIT" -gt 100 ] && return 1
    sleep 0.05
  done
  return 0
}

release_lock() {
  rmdir "$LOCK_DIR/${1}.lock" 2>/dev/null
}

norm_num() {
  VAL="$1"
  case "$VAL" in
    ''|null|NULL) echo "null"; return ;;
  esac
  awk -v v="$VAL" 'BEGIN {
    if (v ~ /^-?[0-9]+(\.[0-9]+)?$/) {
      n = v + 0;
      if (n == int(n)) printf "%d\n", n;
      else printf "%g\n", n;
    } else {
      print v;
    }
  }'
}

backup_setting() {
  NS="$1"
  KEY="$2"
  FILE="$BACKUP_DIR/${NS}_${KEY}.val"
  [ -f "$FILE" ] && return 0
  VAL=$(run_priv settings get "$NS" "$KEY" 2>/dev/null)
  [ -z "$VAL" ] && VAL="null"
  printf '%s\n' "$VAL" > "$FILE"
}

apply_setting_verified() {
  NS="$1"
  KEY="$2"
  VAL="$3"
  backup_setting "$NS" "$KEY"
  ERR=$(run_priv settings put "$NS" "$KEY" "$VAL" 2>&1)
  RC=$?
  if [ "$RC" -ne 0 ]; then
    log_msg "set failed $NS/$KEY: $ERR"
    return 1
  fi
  CUR=$(run_priv settings get "$NS" "$KEY" 2>/dev/null)
  N_EXP=$(norm_num "$VAL")
  N_CUR=$(norm_num "$CUR")
  if [ "$N_CUR" != "$N_EXP" ]; then
    log_msg "verify mismatch $NS/$KEY expected=$VAL($N_EXP) got=$CUR($N_CUR)"
    return 1
  fi
  return 0
}

restore_settings() {
  [ -d "$BACKUP_DIR" ] || return 0
  for f in "$BACKUP_DIR"/*.val; do
    [ -e "$f" ] || continue
    BASE=$(basename "$f" .val)
    case "$BASE" in
      tcp_cc|wifi_scan_always) continue ;;
    esac
    NS="${BASE%%_*}"
    KEY="${BASE#*_}"
    ORIG=$(cat "$f" 2>/dev/null)
    if [ -z "$ORIG" ] || [ "$ORIG" = "null" ]; then
      run_priv settings delete "$NS" "$KEY" >/dev/null 2>&1
    else
      run_priv settings put "$NS" "$KEY" "$ORIG" >/dev/null 2>&1
    fi
  done
}

restore_wifi_scan() {
  if [ -f "$BACKUP_DIR/wifi_scan_always.val" ]; then
    ORIG=$(cat "$BACKUP_DIR/wifi_scan_always.val" 2>/dev/null)
    [ -n "$ORIG" ] && run_priv cmd wifi set-scan-always-available "$ORIG" >/dev/null 2>&1
  fi
}

restore_tcp_cc() {
  if [ "$ROOTED" -eq 1 ] && [ -f "$BACKUP_DIR/tcp_cc.val" ]; then
    ORIG=$(cat "$BACKUP_DIR/tcp_cc.val" 2>/dev/null)
    [ -n "$ORIG" ] && su -c "sysctl -w net.ipv4.tcp_congestion_control=$ORIG" >/dev/null 2>&1
  fi
}

restore_governor() {
  if [ "$ROOTED" -eq 1 ] && [ -f "$BACKUP_DIR/cpu_governors.txt" ]; then
    while IFS=':' read -r GOV_FILE GOV_VAL; do
      [ -n "$GOV_FILE" ] && [ -n "$GOV_VAL" ] && su -c "[ -w '$GOV_FILE' ] && echo '$GOV_VAL' > '$GOV_FILE'" >/dev/null 2>&1
    done < "$BACKUP_DIR/cpu_governors.txt"
  fi
}

restore_bg_targets() {
  [ -f "$BACKUP_DIR/bg_applied.txt" ] || return 0
  while IFS= read -r pkg; do
    [ -z "$pkg" ] && continue
    run_priv cmd appops set "$pkg" RUN_IN_BACKGROUND allow >/dev/null 2>&1
    run_priv am set-standby-bucket "$pkg" active >/dev/null 2>&1
  done < "$BACKUP_DIR/bg_applied.txt"
}

cleanup_all() {
  for pid in $(jobs -p 2>/dev/null); do
    kill "$pid" 2>/dev/null
  done
  sleep 0.2
  for pid in $(jobs -p 2>/dev/null); do
    kill -9 "$pid" 2>/dev/null
  done
  restore_settings
  restore_wifi_scan
  restore_tcp_cc
  restore_governor
  restore_bg_targets
  if command -v termux-wake-unlock >/dev/null 2>&1; then
    termux-wake-unlock >/dev/null 2>&1
  fi
  rm -rf "$BACKUP_DIR" "$LOCK_DIR"/*.lock "$PID_FILE" 2>/dev/null
}

trap 'cleanup_all; exit 0' INT TERM

BRAND=$(getprop ro.product.brand 2>/dev/null)
MODEL=$(getprop ro.product.model 2>/dev/null)
[ -z "$BRAND" ] && BRAND="Generic"
[ -z "$MODEL" ] && MODEL="Device"

detect_max_refresh() {
  if [ -n "${MAX_REFRESH:-}" ]; then
    case "$MAX_REFRESH" in
      ''|*[!0-9]*|0) ;;
      *)
        if [ "$WORK_MODE" = "MEDIUM" ] && [ "$MAX_REFRESH" -gt 90 ]; then
          echo 90
        else
          echo "$MAX_REFRESH"
        fi
        return
        ;;
    esac
  fi
  MAX_HZ=$(run_priv dumpsys display 2>/dev/null | grep -oE 'fps=[0-9]+' | cut -d= -f2 | sort -nr | head -n1)
  case "$MAX_HZ" in
    ''|*[!0-9]*|0) MAX_HZ=60 ;;
  esac
  if [ "$WORK_MODE" = "MEDIUM" ] && [ "$MAX_HZ" -gt 90 ]; then
    MAX_HZ=90
  fi
  echo "$MAX_HZ"
}

TARGET_HZ=$(detect_max_refresh)
if [ "$WORK_MODE" = "MEDIUM" ]; then
  ANIM_SCALE="0.5"
else
  ANIM_SCALE="0"
fi

read_mem_available_mb() {
  awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo 2>/dev/null
}

read_temp_info() {
  TEMP_VAL="unknown"
  TEMP_SRC="none"
  for z in /sys/class/thermal/thermal_zone*; do
    [ -d "$z" ] || continue
    TYPE_VAL=$(cat "$z/type" 2>/dev/null | tr '[:upper:]' '[:lower:]')
    RAW_T=$(cat "$z/temp" 2>/dev/null)
    case "$RAW_T" in
      ''|*[!0-9-]*) continue ;;
    esac
    if [ "$RAW_T" -gt 1000 ] && [ "$RAW_T" -lt 130000 ]; then
      RAW_T=$((RAW_T / 1000))
    fi
    if [ "$RAW_T" -lt 5 ] || [ "$RAW_T" -gt 125 ]; then
      continue
    fi
    if echo "$TYPE_VAL" | grep -qE "cpu|soc|apuss|tsens"; then
      TEMP_VAL="$RAW_T"
      TEMP_SRC="cpu"
      break
    fi
  done
  if [ "$TEMP_VAL" = "unknown" ] && [ -r /sys/class/power_supply/battery/temp ]; then
    BAT_RAW=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)
    case "$BAT_RAW" in
      ''|*[!0-9-]*) ;;
      *)
        if [ "$BAT_RAW" -ge 100 ] && [ "$BAT_RAW" -le 900 ]; then
          BAT_C=$((BAT_RAW / 10))
          if [ "$BAT_C" -ge 5 ] && [ "$BAT_C" -le 80 ]; then
            TEMP_VAL="$BAT_C"
            TEMP_SRC="bat"
          fi
        fi
        ;;
    esac
  fi
  echo "${TEMP_VAL}:${TEMP_SRC}"
}

read_ping_avg() {
  SUM=0
  CNT=0
  for _ in 1 2 3; do
    OUT=$(ping -c 1 -W 1 "$PING_TARGET" 2>/dev/null)
    MS=$(echo "$OUT" | grep -oE 'time[=<][0-9.]+' | grep -oE '[0-9.]+' | head -n1 | cut -d. -f1)
    if [ -n "$MS" ]; then
      SUM=$((SUM + MS))
      CNT=$((CNT + 1))
    fi
  done
  if [ "$CNT" -eq 0 ]; then
    echo "--"
  else
    echo "$((SUM / CNT))"
  fi
}

read_wifi_info() {
  if command -v termux-wifi-connectioninfo >/dev/null 2>&1; then
    JSON=$(termux-wifi-connectioninfo 2>/dev/null)
    SPEED=$(echo "$JSON" | grep -oE '"link_speed_mbps":[[:space:]]*[0-9]+' | grep -oE '[0-9]+')
    RSSI=$(echo "$JSON" | grep -oE '"rssi":[[:space:]]*-[0-9]+' | grep -oE -- '-[0-9]+')
    if [ -n "$SPEED" ] || [ -n "$RSSI" ]; then
      echo "${SPEED:-?}Mbps ${RSSI:-?}dBm"
      return
    fi
  fi
  if [ "$AUTH_MODE" != "direct" ]; then
    INFO=$(run_priv dumpsys wifi 2>/dev/null | grep -m1 "mWifiInfo")
    if [ -n "$INFO" ]; then
      SPEED=$(echo "$INFO" | grep -oE 'link speed[[:space:]]*[0-9]+' | grep -oE '[0-9]+')
      RSSI=$(echo "$INFO" | grep -oE 'RSSI:[[:space:]]*-[0-9]+' | grep -oE -- '-[0-9]+')
      [ -n "$SPEED" ] || [ -n "$RSSI" ] && { echo "${SPEED:-?}Mbps ${RSSI:-?}dBm"; return; }
    fi
  fi
  echo "unavailable"
}

detect_net_type() {
  DEV=$(ip route get 1.1.1.1 2>/dev/null | awk '/dev /{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -n1)
  if [ -n "$DEV" ]; then
    case "$DEV" in
      wlan*|wifi*) echo "WIFI"; return ;;
      rmnet*|ccmni*|ppp*|cellular*) echo "CELL"; return ;;
      *) echo "$DEV"; return ;;
    esac
  fi
  if [ "$AUTH_MODE" != "direct" ]; then
    CONN=$(run_priv dumpsys connectivity 2>/dev/null | grep -oE 'Type: (WIFI|MOBILE)' | head -n1)
    case "$CONN" in
      *WIFI*) echo "WIFI"; return ;;
      *MOBILE*) echo "CELL"; return ;;
    esac
  fi
  echo "UNKNOWN"
}

check_vpn_active() {
  if ip addr show 2>/dev/null | grep -qE "tun[0-9]+|wg[0-9]+"; then
    echo "TUN_ACTIVE"
    return
  fi
  if [ "$AUTH_MODE" != "direct" ]; then
    VPN_STATE=$(run_priv dumpsys connectivity 2>/dev/null | grep -i "VPN" | head -n1)
    if [ -n "$VPN_STATE" ]; then
      echo "VPN_PRESENT"
      return
    fi
  fi
  echo "NONE"
}

bootstrap_once() {
  if command -v termux-wake-lock >/dev/null 2>&1; then
    termux-wake-lock >/dev/null 2>&1
  fi
  VPN_ST=$(check_vpn_active)
  log_msg "bootstrap auth=$AUTH_MODE vpn=$VPN_ST hz=$TARGET_HZ"
}

set_status() {
  echo "$2" > "$CACHE_DIR/$1.status"
}

mod_package_verifier() {
  acquire_lock "sec" || return 1
  apply_setting_verified global package_verifier_enable 1
  rc1=$?
  apply_setting_verified global verifier_verify_adb_installs 1
  rc2=$?
  release_lock "sec"
  [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && return 0
  return 1
}

mod_private_dns() {
  acquire_lock "net" || return 1
  apply_setting_verified global private_dns_specifier dns.adguard.com
  rc1=$?
  apply_setting_verified global private_dns_mode hostname
  rc2=$?
  release_lock "net"
  [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && return 0
  return 1
}

mod_block_ads() {
  acquire_lock "net" || return 1
  DNS_MODE=$(run_priv settings get global private_dns_mode 2>/dev/null)
  DNS_SPEC=$(run_priv settings get global private_dns_specifier 2>/dev/null)
  release_lock "net"
  if [ "$DNS_MODE" = "hostname" ] && [ "$DNS_SPEC" = "dns.adguard.com" ]; then
    return 0
  fi
  return 1
}

mod_ping_probe() {
  acquire_lock "net" || return 1
  if [ "$ROOTED" -eq 1 ] && [ ! -f "$BACKUP_DIR/tcp_cc.val" ]; then
    AVAIL=$(su -c "sysctl -n net.ipv4.tcp_available_congestion_control" 2>/dev/null)
    if echo "$AVAIL" | grep -q "bbr"; then
      CUR_CC=$(su -c "sysctl -n net.ipv4.tcp_congestion_control" 2>/dev/null)
      printf '%s\n' "$CUR_CC" > "$BACKUP_DIR/tcp_cc.val"
      su -c "sysctl -w net.ipv4.tcp_congestion_control=bbr" >/dev/null 2>&1
    fi
  fi
  P=$(read_ping_avg)
  echo "$P" > "$CACHE_DIR/ping.txt"
  release_lock "net"
  [ "$P" != "--" ] && return 0
  return 1
}

mod_wifi_policy() {
  acquire_lock "net" || return 1
  T_INFO=$(read_temp_info)
  T_VAL="${T_INFO%%:*}"
  T_SRC="${T_INFO#*:}"
  rc=0
  if [ ! -f "$BACKUP_DIR/wifi_scan_always.val" ]; then
    SCAN_CUR=$(run_priv cmd wifi status 2>/dev/null | grep -oE 'scan always available: (enabled|disabled)' | awk '{print $NF}')
    [ -n "$SCAN_CUR" ] && printf '%s\n' "$SCAN_CUR" > "$BACKUP_DIR/wifi_scan_always.val"
  fi
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    apply_setting_verified global wifi_power_save 1 || rc=1
    echo "POWER_SAVE" > "$CACHE_DIR/wifi_policy.txt"
  else
    if [ "$T_VAL" != "unknown" ] && { [ "$T_SRC" = "cpu" ] && [ "$T_VAL" -lt 55 ] || [ "$T_SRC" = "bat" ] && [ "$T_VAL" -lt 38 ]; }; then
      apply_setting_verified global wifi_power_save 0 || rc=1
      echo "TURBO_SESSION" > "$CACHE_DIR/wifi_policy.txt"
    else
      apply_setting_verified global wifi_power_save 1 || rc=1
      echo "THERMAL_SAFE" > "$CACHE_DIR/wifi_policy.txt"
    fi
  fi
  run_priv cmd wifi set-scan-always-available disabled >/dev/null 2>&1 || rc=1
  release_lock "net"
  return "$rc"
}

mod_display_boost() {
  acquire_lock "disp" || return 1
  apply_setting_verified system peak_refresh_rate "$TARGET_HZ"
  rc1=$?
  apply_setting_verified global window_animation_scale "$ANIM_SCALE"
  rc2=$?
  apply_setting_verified global transition_animation_scale "$ANIM_SCALE"
  rc3=$?
  apply_setting_verified global animator_duration_scale "$ANIM_SCALE"
  rc4=$?
  if [ "$ROOTED" -eq 1 ] && [ "$WORK_MODE" = "MAX" ]; then
    if [ ! -f "$BACKUP_DIR/cpu_governors.txt" ]; then
      : > "$BACKUP_DIR/cpu_governors.txt"
      for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        VAL=$(su -c "[ -r '$g' ] && cat '$g'" 2>/dev/null)
        [ -n "$VAL" ] && printf '%s:%s\n' "$g" "$VAL" >> "$BACKUP_DIR/cpu_governors.txt"
      done
    fi
    for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
      su -c "[ -w '$g' ] && echo performance > '$g'" >/dev/null 2>&1
    done
  fi
  release_lock "disp"
  [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$rc3" -eq 0 ] && [ "$rc4" -eq 0 ] && return 0
  return 1
}

THERMAL_CAPPED=0
mod_thermal_guard() {
  acquire_lock "disp" || return 1
  T_INFO=$(read_temp_info)
  T_VAL="${T_INFO%%:*}"
  T_SRC="${T_INFO#*:}"
  if [ "$T_VAL" = "unknown" ]; then
    echo "unknown" > "$CACHE_DIR/thermal.txt"
    release_lock "disp"
    return 2
  fi
  if [ "$T_SRC" = "bat" ]; then
    HI_LIM=42
    LO_LIM=38
  else
    HI_LIM=68
    LO_LIM=60
  fi
  rc=0
  if [ "$T_VAL" -ge "$HI_LIM" ] && [ "$THERMAL_CAPPED" -eq 0 ]; then
    if apply_setting_verified system peak_refresh_rate 60; then
      THERMAL_CAPPED=1
      echo "CAP_60HZ (${T_VAL}C/${T_SRC})" > "$CACHE_DIR/thermal.txt"
    else
      rc=1
    fi
  elif [ "$T_VAL" -le "$LO_LIM" ] && [ "$THERMAL_CAPPED" -eq 1 ]; then
    if apply_setting_verified system peak_refresh_rate "$TARGET_HZ"; then
      THERMAL_CAPPED=0
      echo "RESTORE_${TARGET_HZ}HZ (${T_VAL}C/${T_SRC})" > "$CACHE_DIR/thermal.txt"
    else
      rc=1
    fi
  else
    echo "OK_${T_VAL}C/${T_SRC}" > "$CACHE_DIR/thermal.txt"
  fi
  release_lock "disp"
  return "$rc"
}

mod_bg_limit() {
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    return 2
  fi
  [ -s "$BG_FILE" ] || return 2
  acquire_lock "perf" || return 1
  : > "$BACKUP_DIR/bg_applied.txt"
  rc=0
  while IFS= read -r pkg || [ -n "$pkg" ]; do
    pkg=$(echo "$pkg" | sed 's/#.*//; s/[[:space:]]//g')
    [ -z "$pkg" ] && continue
    case "$pkg" in
      *termux*|*keyboard*|*gboard*|*launcher*|*whatsapp*|*telegram*|*vpn*|*wireguard*|*rethink*) continue ;;
    esac
    if run_priv cmd appops set "$pkg" RUN_IN_BACKGROUND ignore >/dev/null 2>&1; then
      run_priv am set-standby-bucket "$pkg" rare >/dev/null 2>&1
      printf '%s\n' "$pkg" >> "$BACKUP_DIR/bg_applied.txt"
    else
      rc=1
    fi
  done < "$BG_FILE"
  release_lock "perf"
  return "$rc"
}

mod_ram_trim() {
  acquire_lock "perf" || return 1
  run_priv pm trim-caches 1024M >/dev/null 2>&1
  rc=$?
  release_lock "perf"
  return "$rc"
}

mod_cache_clean() {
  return 2
}

mod_game_compile() {
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    return 2
  fi
  [ -s "$GAMES_FILE" ] || return 2
  acquire_lock "stor" || return 1
  rc=0
  while IFS= read -r pkg || [ -n "$pkg" ]; do
    pkg=$(echo "$pkg" | sed 's/#.*//; s/[[:space:]]//g')
    [ -z "$pkg" ] && continue
    VER=$(run_priv dumpsys package "$pkg" 2>/dev/null | grep -m1 "versionCode=" | sed -E 's/.*versionCode=([0-9]+).*/\1/')
    [ -z "$VER" ] && { rc=1; continue; }
    MARK="$MARKER_DIR/${pkg}.ver"
    if [ -f "$MARK" ] && [ "$(cat "$MARK")" = "$VER" ]; then
      continue
    fi
    if run_priv cmd package compile -m speed-profile -f "$pkg" >/dev/null 2>&1; then
      printf '%s\n' "$VER" > "$MARK"
    else
      rc=1
    fi
  done < "$GAMES_FILE"
  release_lock "stor"
  return "$rc"
}

mod_map_preload() { return 3; }
mod_sensor_info() { return 3; }
mod_audio_info() { return 3; }

icon_for() {
  ST=$(cat "$CACHE_DIR/$1.status" 2>/dev/null)
  case "$ST" in
    done) printf "${GRN}[OK]${RST}" ;;
    updating) printf "${YLW}[..]${RST}" ;;
    skipped) printf "${WHT}[--]${RST}" ;;
    unsupported) printf "${CYN}[NA]${RST}" ;;
    failed) printf "${RED}[ER]${RST}" ;;
    *) printf "${WHT}[  ]${RST}" ;;
  esac
}

CACHED_NET="UNKNOWN"
CACHED_VPN="NONE"
CACHED_WIFI="unavailable"

refresh_net_cache() {
  CACHED_NET=$(detect_net_type)
  CACHED_VPN=$(check_vpn_active)
  CACHED_WIFI=$(read_wifi_info)
}

draw_ui() {
  AVAIL_MB=$(read_mem_available_mb)
  T_INFO=$(read_temp_info)
  T_VAL="${T_INFO%%:*}"
  T_SRC="${T_INFO#*:}"
  PING=$(cat "$CACHE_DIR/ping.txt" 2>/dev/null)
  THERM=$(cat "$CACHE_DIR/thermal.txt" 2>/dev/null)
  W_POL=$(cat "$CACHE_DIR/wifi_policy.txt" 2>/dev/null)

  printf "\033[H\033[J"
  echo -e "${CYN}+----------------------------------------------------+${RST}"
  printf "${CYN}|${RST} ${WHT}%-50s${RST} ${CYN}|${RST}\n" "BOOST v3.4 | $WORK_MODE | $BRAND $MODEL | AUTH:$AUTH_MODE"
  printf "${CYN}|${RST} %-50s ${CYN}|${RST}\n" "NET:$CACHED_NET | VPN:$CACHED_VPN | HZ:$TARGET_HZ | RAM:${AVAIL_MB}MB"
  printf "${CYN}|${RST} %-50s ${CYN}|${RST}\n" "TEMP:${T_VAL}C($T_SRC) | PING:${PING:-?}ms | WIFI:$CACHED_WIFI"
  echo -e "${CYN}+----------------------------------------------------+${RST}"
  for mod in $MODULES; do
    IC=$(icon_for "$mod")
    EXTRA=""
    case "$mod" in
      thermal_guard) EXTRA="${THERM:-n/a}" ;;
      wifi_policy) EXTRA="${W_POL:-n/a}" ;;
      ping_probe) EXTRA="${PING:-?}ms@$PING_TARGET" ;;
      game_compile) EXTRA="games.txt" ;;
      bg_limit) EXTRA="bg_targets.txt" ;;
      cache_clean) EXTRA="manual/daily" ;;
    esac
    printf "${CYN}|${RST} %b %-18s %-25s ${CYN}|${RST}\n" "$IC" "$mod" "$EXTRA"
  done
  echo -e "${CYN}+----------------------------------------------------+${RST}"
  echo -e "${WHT}Ctrl+C untuk STOP & restore | cfg: $STATE_DIR${RST}"
}

run_mod_once() {
  NAME="$1"
  FUNC="$2"
  set_status "$NAME" "updating"
  draw_ui
  "$FUNC"
  RC=$?
  case "$RC" in
    0) set_status "$NAME" "done" ;;
    2) set_status "$NAME" "skipped" ;;
    3) set_status "$NAME" "unsupported" ;;
    *) set_status "$NAME" "failed" ;;
  esac
  draw_ui
}

bootstrap_once
refresh_net_cache

run_mod_once "package_verifier" "mod_package_verifier"
run_mod_once "private_dns" "mod_private_dns"
run_mod_once "block_ads" "mod_block_ads"
run_mod_once "wifi_policy" "mod_wifi_policy"
run_mod_once "display_boost" "mod_display_boost"
run_mod_once "ram_trim" "mod_ram_trim"
run_mod_once "bg_limit" "mod_bg_limit"
run_mod_once "game_compile" "mod_game_compile"
run_mod_once "map_preload" "mod_map_preload"
run_mod_once "sensor_info" "mod_sensor_info"
run_mod_once "audio_info" "mod_audio_info"
run_mod_once "cache_clean" "mod_cache_clean"

CYCLE=0
while true; do
  CYCLE=$((CYCLE + 1))
  run_mod_once "ping_probe" "mod_ping_probe"
  run_mod_once "thermal_guard" "mod_thermal_guard"
  if [ $((CYCLE % 3)) -eq 0 ]; then
    refresh_net_cache
  fi
  draw_ui
  sleep "$MONITOR_INTERVAL"
done
