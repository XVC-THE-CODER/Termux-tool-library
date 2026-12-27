#!/data/data/com.termux/files/usr/bin/bash

RED='\033[1;31m'
GRN='\033[1;32m'
YLW='\033[1;33m'
CYN='\033[1;36m'
WHT='\033[1;37m'
DIM='\033[2m'
BLU='\033[1;34m'
MAG='\033[1;35m'
BG_CYN='\033[46m'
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
  local name="$1"
  local wait=0
  while ! mkdir "$LOCK_DIR/${name}.lock" 2>/dev/null; do
    wait=$((wait + 1))
    [ "$wait" -gt 100 ] && return 1
    sleep 0.05
  done
  return 0
}

release_lock() {
  rmdir "$LOCK_DIR/${1}.lock" 2>/dev/null
}

norm_num() {
  local val="$1"
  case "$val" in
    ''|null|NULL) echo "null"; return ;;
  esac
  awk -v v="$val" 'BEGIN {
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
  local ns="$1"
  local key="$2"
  local file="$BACKUP_DIR/${ns}_${key}.val"
  local val=""
  [ -f "$file" ] && return 0
  val=$(run_priv settings get "$ns" "$key" 2>/dev/null)
  [ -z "$val" ] && val="null"
  printf '%s\n' "$val" > "$file"
}

apply_setting_verified() {
  local ns="$1"
  local key="$2"
  local val="$3"
  local err=""
  local rc=0
  local cur=""
  local n_exp=""
  local n_cur=""
  backup_setting "$ns" "$key"
  err=$(run_priv settings put "$ns" "$key" "$val" 2>&1)
  rc=$?
  if [ "$rc" -ne 0 ]; then
    log_msg "set failed $ns/$key: $err"
    return 1
  fi
  cur=$(run_priv settings get "$ns" "$key" 2>/dev/null)
  n_exp=$(norm_num "$val")
  n_cur=$(norm_num "$cur")
  if [ "$n_cur" != "$n_exp" ]; then
    log_msg "verify mismatch $ns/$key expected=$val($n_exp) got=$cur($n_cur)"
    return 1
  fi
  return 0
}

restore_settings() {
  local f=""
  local base=""
  local ns=""
  local key=""
  local orig=""
  [ -d "$BACKUP_DIR" ] || return 0
  for f in "$BACKUP_DIR"/*.val; do
    [ -e "$f" ] || continue
    base=$(basename "$f" .val)
    case "$base" in
      tcp_cc|wifi_scan_always) continue ;;
    esac
    ns="${base%%_*}"
    key="${base#*_}"
    orig=$(cat "$f" 2>/dev/null)
    if [ -z "$orig" ] || [ "$orig" = "null" ]; then
      run_priv settings delete "$ns" "$key" >/dev/null 2>&1
    else
      run_priv settings put "$ns" "$key" "$orig" >/dev/null 2>&1
    fi
  done
}

restore_wifi_scan() {
  local orig=""
  if [ -f "$BACKUP_DIR/wifi_scan_always.val" ]; then
    orig=$(cat "$BACKUP_DIR/wifi_scan_always.val" 2>/dev/null)
    [ -n "$orig" ] && run_priv cmd wifi set-scan-always-available "$orig" >/dev/null 2>&1
  fi
}

restore_tcp_cc() {
  local orig=""
  if [ "$ROOTED" -eq 1 ] && [ -f "$BACKUP_DIR/tcp_cc.val" ]; then
    orig=$(cat "$BACKUP_DIR/tcp_cc.val" 2>/dev/null)
    [ -n "$orig" ] && su -c "sysctl -w net.ipv4.tcp_congestion_control=$orig" >/dev/null 2>&1
  fi
}

restore_governor() {
  local gov_file=""
  local gov_val=""
  if [ "$ROOTED" -eq 1 ] && [ -f "$BACKUP_DIR/cpu_governors.txt" ]; then
    while IFS=':' read -r gov_file gov_val; do
      [ -n "$gov_file" ] && [ -n "$gov_val" ] && su -c "[ -w '$gov_file' ] && echo '$gov_val' > '$gov_file'" >/dev/null 2>&1
    done < "$BACKUP_DIR/cpu_governors.txt"
  fi
}

restore_bg_targets() {
  local pkg=""
  [ -f "$BACKUP_DIR/bg_applied.txt" ] || return 0
  sort -u "$BACKUP_DIR/bg_applied.txt" -o "$BACKUP_DIR/bg_applied.txt" 2>/dev/null
  while IFS= read -r pkg; do
    [ -z "$pkg" ] && continue
    run_priv cmd appops set "$pkg" RUN_IN_BACKGROUND allow >/dev/null 2>&1
    run_priv am set-standby-bucket "$pkg" active >/dev/null 2>&1
  done < "$BACKUP_DIR/bg_applied.txt"
}

cleanup_all() {
  local pid=""
  printf "\033[?25h"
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
  echo -e "\n${GRN}[OK] Restored.${RST}"
}

trap 'cleanup_all; exit 0' INT TERM

BRAND=$(getprop ro.product.brand 2>/dev/null)
MODEL=$(getprop ro.product.model 2>/dev/null)
[ -z "$BRAND" ] && BRAND="Generic"
[ -z "$MODEL" ] && MODEL="Device"

detect_max_refresh() {
  local max_hz=""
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
  max_hz=$(run_priv dumpsys display 2>/dev/null | grep -oE 'fps=[0-9]+' | cut -d= -f2 | sort -nr | head -n1)
  case "$max_hz" in
    ''|*[!0-9]*|0) max_hz=60 ;;
  esac
  if [ "$WORK_MODE" = "MEDIUM" ] && [ "$max_hz" -gt 90 ]; then
    max_hz=90
  fi
  echo "$max_hz"
}

TARGET_HZ=$(detect_max_refresh)
if [ "$WORK_MODE" = "MEDIUM" ]; then
  ANIM_SCALE="0.5"
  MIN_HZ=60
else
  ANIM_SCALE="0"
  MIN_HZ="$TARGET_HZ"
fi

read_mem_available_mb() {
  awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo 2>/dev/null
}

read_temp_info() {
  local temp_val="unknown"
  local temp_src="none"
  local z=""
  local type_val=""
  local raw_t=""
  local bat_raw=""
  local bat_c=""
  for z in /sys/class/thermal/thermal_zone*; do
    [ -d "$z" ] || continue
    type_val=$(cat "$z/type" 2>/dev/null | tr '[:upper:]' '[:lower:]')
    raw_t=$(cat "$z/temp" 2>/dev/null)
    case "$raw_t" in
      ''|*[!0-9-]*) continue ;;
    esac
    if [ "$raw_t" -gt 1000 ] && [ "$raw_t" -lt 130000 ]; then
      raw_t=$((raw_t / 1000))
    fi
    if [ "$raw_t" -lt 5 ] || [ "$raw_t" -gt 125 ]; then
      continue
    fi
    if echo "$type_val" | grep -qE "cpu|soc|apuss|tsens"; then
      temp_val="$raw_t"
      temp_src="cpu"
      break
    fi
  done
  if [ "$temp_val" = "unknown" ] && [ -r /sys/class/power_supply/battery/temp ]; then
    bat_raw=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)
    case "$bat_raw" in
      ''|*[!0-9-]*) ;;
      *)
        if [ "$bat_raw" -ge 100 ] && [ "$bat_raw" -le 900 ]; then
          bat_c=$((bat_raw / 10))
          if [ "$bat_c" -ge 5 ] && [ "$bat_c" -le 80 ]; then
            temp_val="$bat_c"
            temp_src="bat"
          fi
        fi
        ;;
    esac
  fi
  echo "${temp_val}:${temp_src}"
}

read_ping_avg() {
  local sum=0
  local cnt=0
  local out=""
  local ms=""
  local i=""
  for i in 1 2 3; do
    out=$(ping -c 1 -W 1 "$PING_TARGET" 2>/dev/null)
    ms=$(echo "$out" | grep -oE 'time[=<][0-9.]+' | grep -oE '[0-9.]+' | head -n1 | cut -d. -f1)
    if [ -n "$ms" ]; then
      sum=$((sum + ms))
      cnt=$((cnt + 1))
    fi
  done
  if [ "$cnt" -eq 0 ]; then
    echo "--"
  else
    echo "$((sum / cnt))"
  fi
}

read_wifi_info() {
  local json=""
  local speed=""
  local rssi=""
  local info=""
  if command -v termux-wifi-connectioninfo >/dev/null 2>&1; then
    json=$(termux-wifi-connectioninfo 2>/dev/null)
    speed=$(echo "$json" | grep -oE '"link_speed_mbps":[[:space:]]*[0-9]+' | grep -oE '[0-9]+')
    rssi=$(echo "$json" | grep -oE '"rssi":[[:space:]]*-[0-9]+' | grep -oE -- '-[0-9]+')
    if [ -n "$speed" ] || [ -n "$rssi" ]; then
      echo "${speed:-?}Mbps ${rssi:-?}dBm"
      return
    fi
  fi
  if [ "$AUTH_MODE" != "direct" ]; then
    info=$(run_priv dumpsys wifi 2>/dev/null | grep -m1 "mWifiInfo")
    if [ -n "$info" ]; then
      speed=$(echo "$info" | grep -oiE 'link speed[: ]*[0-9]+' | grep -oE '[0-9]+')
      rssi=$(echo "$info" | grep -oE 'RSSI:[[:space:]]*-[0-9]+' | grep -oE -- '-[0-9]+')
      if [ -n "$speed" ] || [ -n "$rssi" ]; then
        echo "${speed:-?}Mbps ${rssi:-?}dBm"
        return
      fi
    fi
  fi
  echo "unavailable"
}

detect_net_type() {
  local dev=""
  local conn=""
  dev=$(ip route get 1.1.1.1 2>/dev/null | awk '/dev /{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -n1)
  if [ -n "$dev" ]; then
    case "$dev" in
      wlan*|wifi*) echo "WIFI"; return ;;
      rmnet*|ccmni*|ppp*|cellular*) echo "CELL"; return ;;
      *) echo "$dev"; return ;;
    esac
  fi
  if [ "$AUTH_MODE" != "direct" ]; then
    conn=$(run_priv dumpsys connectivity 2>/dev/null | grep -oE 'Type: (WIFI|MOBILE)' | head -n1)
    case "$conn" in
      *WIFI*) echo "WIFI"; return ;;
      *MOBILE*) echo "CELL"; return ;;
    esac
  fi
  echo "UNKNOWN"
}

check_vpn_active() {
  local vpn_state=""
  if ip addr show 2>/dev/null | grep -qE "tun[0-9]+|wg[0-9]+"; then
    echo "TUN_ACTIVE"
    return
  fi
  if [ "$AUTH_MODE" != "direct" ]; then
    vpn_state=$(run_priv dumpsys connectivity 2>/dev/null | grep -E 'Transports:.*VPN|type: VPN|VPN.*CONNECTED' | head -n1)
    if [ -n "$vpn_state" ]; then
      echo "VPN_PRESENT"
      return
    fi
  fi
  echo "NONE"
}

bootstrap_once() {
  local vpn_st=""
  if command -v termux-wake-lock >/dev/null 2>&1; then
    termux-wake-lock >/dev/null 2>&1
  fi
  vpn_st=$(check_vpn_active)
  log_msg "bootstrap auth=$AUTH_MODE vpn=$vpn_st hz=$TARGET_HZ"
}

set_status() {
  echo "$2" > "$CACHE_DIR/$1.status"
}

has_pkg() {
  grep -vE '^[[:space:]]*(#|$)' "$1" 2>/dev/null | grep -q .
}

mod_package_verifier() {
  local rc1=0
  local rc2=0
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
  local rc1=0
  local rc2=0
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
  local dns_mode=""
  local dns_spec=""
  acquire_lock "net" || return 1
  dns_mode=$(run_priv settings get global private_dns_mode 2>/dev/null)
  dns_spec=$(run_priv settings get global private_dns_specifier 2>/dev/null)
  release_lock "net"
  if [ "$dns_mode" = "hostname" ] && [ "$dns_spec" = "dns.adguard.com" ]; then
    return 0
  fi
  return 1
}

mod_ping_probe() {
  local avail=""
  local cur_cc=""
  local p=""
  acquire_lock "net" || return 1
  if [ "$ROOTED" -eq 1 ] && [ ! -f "$BACKUP_DIR/tcp_cc.val" ]; then
    avail=$(su -c "sysctl -n net.ipv4.tcp_available_congestion_control" 2>/dev/null)
    if echo "$avail" | grep -q "bbr"; then
      cur_cc=$(su -c "sysctl -n net.ipv4.tcp_congestion_control" 2>/dev/null)
      printf '%s\n' "$cur_cc" > "$BACKUP_DIR/tcp_cc.val"
      su -c "sysctl -w net.ipv4.tcp_congestion_control=bbr" >/dev/null 2>&1
    fi
  fi
  p=$(read_ping_avg)
  echo "$p" > "$CACHE_DIR/ping.txt"
  release_lock "net"
  [ "$p" != "--" ] && return 0
  return 1
}

mod_wifi_policy() {
  local t_info=""
  local t_val=""
  local t_src=""
  local rc=0
  local scan_cur=""
  acquire_lock "net" || return 1
  t_info=$(read_temp_info)
  t_val="${t_info%%:*}"
  t_src="${t_info#*:}"
  if [ ! -f "$BACKUP_DIR/wifi_scan_always.val" ]; then
    scan_cur=$(run_priv cmd wifi status 2>/dev/null | grep -oE 'scan always available: (enabled|disabled)' | awk '{print $NF}')
    [ -n "$scan_cur" ] && printf '%s\n' "$scan_cur" > "$BACKUP_DIR/wifi_scan_always.val"
  fi
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    apply_setting_verified global wifi_power_save 1 || rc=1
    echo "POWER_SAVE" > "$CACHE_DIR/wifi_policy.txt"
  else
    if [ "$t_val" != "unknown" ] && { [ "$t_src" = "cpu" ] && [ "$t_val" -lt 55 ] || [ "$t_src" = "bat" ] && [ "$t_val" -lt 38 ]; }; then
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
  local rc1=0
  local rc2=0
  local rc3=0
  local rc4=0
  local rc5=0
  local g=""
  local val=""
  acquire_lock "disp" || return 1
  apply_setting_verified system peak_refresh_rate "$TARGET_HZ"
  rc1=$?
  apply_setting_verified system min_refresh_rate "$MIN_HZ"
  rc5=$?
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
        val=$(su -c "[ -r '$g' ] && cat '$g'" 2>/dev/null)
        [ -n "$val" ] && printf '%s:%s\n' "$g" "$val" >> "$BACKUP_DIR/cpu_governors.txt"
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
  local t_info=""
  local t_val=""
  local t_src=""
  local hi_lim=0
  local lo_lim=0
  local rc=0
  acquire_lock "disp" || return 1
  t_info=$(read_temp_info)
  t_val="${t_info%%:*}"
  t_src="${t_info#*:}"
  if [ "$t_val" = "unknown" ]; then
    echo "unknown" > "$CACHE_DIR/thermal.txt"
    release_lock "disp"
    return 3
  fi
  if [ "$t_src" = "bat" ]; then
    hi_lim=42
    lo_lim=38
  else
    hi_lim=68
    lo_lim=60
  fi
  if [ "$t_val" -ge "$hi_lim" ] && [ "$THERMAL_CAPPED" -eq 0 ]; then
    if apply_setting_verified system peak_refresh_rate 60 && apply_setting_verified system min_refresh_rate 60; then
      THERMAL_CAPPED=1
      echo "CAP_60HZ (${t_val}C/${t_src})" > "$CACHE_DIR/thermal.txt"
    else
      rc=1
    fi
  elif [ "$t_val" -le "$lo_lim" ] && [ "$THERMAL_CAPPED" -eq 1 ]; then
    if apply_setting_verified system peak_refresh_rate "$TARGET_HZ" && apply_setting_verified system min_refresh_rate "$MIN_HZ"; then
      THERMAL_CAPPED=0
      echo "RESTORE_${TARGET_HZ}HZ (${t_val}C/${t_src})" > "$CACHE_DIR/thermal.txt"
    else
      rc=1
    fi
  else
    echo "OK_${t_val}C/${t_src}" > "$CACHE_DIR/thermal.txt"
  fi
  release_lock "disp"
  return "$rc"
}

mod_bg_limit() {
  local pkg=""
  local rc=0
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    return 2
  fi
  has_pkg "$BG_FILE" || return 2
  acquire_lock "perf" || return 1
  touch "$BACKUP_DIR/bg_applied.txt"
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
  sort -u "$BACKUP_DIR/bg_applied.txt" -o "$BACKUP_DIR/bg_applied.txt" 2>/dev/null
  release_lock "perf"
  return "$rc"
}

mod_ram_trim() {
  local rc=0
  acquire_lock "perf" || return 1
  run_priv pm trim-caches 1024M >/dev/null 2>&1
  rc=$?
  release_lock "perf"
  return "$rc"
}

mod_cache_clean() {
  local rc=0
  acquire_lock "stor" || return 1
  if [ "$WORK_MODE" = "MAX" ]; then
    run_priv pm trim-caches 2048M >/dev/null 2>&1
  else
    run_priv pm trim-caches 512M >/dev/null 2>&1
  fi
  rc=$?
  echo "$(date +%H:%M:%S)" > "$CACHE_DIR/cache_clean.txt"
  release_lock "stor"
  return "$rc"
}

mod_game_compile() {
  local pkg=""
  local rc=0
  local ver=""
  local mark=""
  if [ "$WORK_MODE" = "MEDIUM" ]; then
    return 2
  fi
  has_pkg "$GAMES_FILE" || return 2
  acquire_lock "stor" || return 1
  while IFS= read -r pkg || [ -n "$pkg" ]; do
    pkg=$(echo "$pkg" | sed 's/#.*//; s/[[:space:]]//g')
    [ -z "$pkg" ] && continue
    ver=$(run_priv dumpsys package "$pkg" 2>/dev/null | grep -m1 "versionCode=" | sed -E 's/.*versionCode=([0-9]+).*/\1/')
    [ -z "$ver" ] && { rc=1; continue; }
    mark="$MARKER_DIR/${pkg}.ver"
    if [ -f "$mark" ] && [ "$(cat "$mark")" = "$ver" ]; then
      continue
    fi
    if run_priv cmd package compile -m speed-profile -f "$pkg" >/dev/null 2>&1; then
      printf '%s\n' "$ver" > "$mark"
    else
      rc=1
    fi
  done < "$GAMES_FILE"
  release_lock "stor"
  return "$rc"
}

mod_map_preload() {
  local pkg=""
  local rc=0
  local n=0
  has_pkg "$GAMES_FILE" || return 2
  acquire_lock "stor" || return 1
  while IFS= read -r pkg || [ -n "$pkg" ]; do
    pkg=$(echo "$pkg" | sed 's/#.*//; s/[[:space:]]//g')
    [ -z "$pkg" ] && continue
    if run_priv cmd package resolve-activity --brief "$pkg" >/dev/null 2>&1; then
      run_priv cmd package compile -m verify -f "$pkg" >/dev/null 2>&1
      n=$((n + 1))
    else
      rc=1
    fi
  done < "$GAMES_FILE"
  echo "${n} game" > "$CACHE_DIR/map_preload.txt"
  release_lock "stor"
  return "$rc"
}

mod_sensor_info() {
  local out=""
  local cnt=""
  [ "$AUTH_MODE" = "direct" ] && return 3
  acquire_lock "info" || return 1
  out=$(run_priv dumpsys sensorservice 2>/dev/null)
  cnt=$(echo "$out" | grep -ciE '^[[:space:]]*0x[0-9a-f]+\)')
  case "$cnt" in
    ''|*[!0-9]*|0)
      cnt=$(echo "$out" | grep -ci 'sensor')
      ;;
  esac
  release_lock "info"
  case "$cnt" in
    ''|*[!0-9]*|0)
      echo "n/a" > "$CACHE_DIR/sensor_info.txt"
      return 3
      ;;
  esac
  echo "${cnt} sensor" > "$CACHE_DIR/sensor_info.txt"
  return 0
}

mod_audio_info() {
  local out=""
  local mode=""
  [ "$AUTH_MODE" = "direct" ] && return 3
  acquire_lock "info" || return 1
  out=$(run_priv dumpsys audio 2>/dev/null)
  mode=$(echo "$out" | grep -m1 -oE 'mode=[A-Z_]+' | cut -d= -f2)
  release_lock "info"
  [ -z "$mode" ] && mode="NORMAL"
  echo "$mode" > "$CACHE_DIR/audio_info.txt"
  return 0
}

bar() {
  local v="$1"
  local m="$2"
  local w="${3:-18}"
  local f=0
  local e=0
  local i=0
  case "$v" in
    ''|*[!0-9-]*) v=0 ;;
  esac
  [ "$m" -le 0 ] && m=1
  [ "$v" -lt 0 ] && v=0
  [ "$v" -gt "$m" ] && v="$m"
  f=$((v * w / m))
  e=$((w - f))
  printf "${GRN}"
  i=0
  while [ "$i" -lt "$f" ]; do
    printf "█"
    i=$((i + 1))
  done
  printf "${DIM}"
  i=0
  while [ "$i" -lt "$e" ]; do
    printf "░"
    i=$((i + 1))
  done
  printf "${RST}"
}

term_w() {
  local w=""
  w=$(tput cols 2>/dev/null)
  case "$w" in
    ''|*[!0-9]*) w=80 ;;
  esac
  [ "$w" -lt 60 ] && w=60
  [ "$w" -gt 110 ] && w=110
  echo "$w"
}

hr() {
  local w=""
  local i=0
  w=$(term_w)
  printf "${CYN}"
  while [ "$i" -lt "$w" ]; do
    printf "─"
    i=$((i + 1))
  done
  printf "${RST}\n"
}

icon_for() {
  local st=""
  st=$(cat "$CACHE_DIR/$1.status" 2>/dev/null)
  case "$st" in
    done) printf "${GRN}● OK ${RST}" ;;
    updating) printf "${YLW}◐ .. ${RST}" ;;
    skipped) printf "${DIM}○ -- ${RST}" ;;
    unsupported) printf "${CYN}○ NA ${RST}" ;;
    failed) printf "${RED}● ER ${RST}" ;;
    *) printf "${DIM}○    ${RST}" ;;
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
  local avail_mb=""
  local total_mb=""
  local used_mb=0
  local t_info=""
  local t_val=""
  local t_src=""
  local ping=""
  local therm=""
  local w_pol=""
  local mod=""
  local ic=""
  local extra=""
  avail_mb=$(read_mem_available_mb)
  total_mb=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo 2>/dev/null)
  case "$total_mb" in
    ''|*[!0-9]*|0) total_mb=4096 ;;
  esac
  case "$avail_mb" in
    ''|*[!0-9]*) avail_mb=0 ;;
  esac
  used_mb=$((total_mb - avail_mb))
  t_info=$(read_temp_info)
  t_val="${t_info%%:*}"
  t_src="${t_info#*:}"
  ping=$(cat "$CACHE_DIR/ping.txt" 2>/dev/null)
  therm=$(cat "$CACHE_DIR/thermal.txt" 2>/dev/null)
  w_pol=$(cat "$CACHE_DIR/wifi_policy.txt" 2>/dev/null)

  printf "\033[H"
  hr
  printf " ${BG_CYN}${WHT} BOOST v3.4 ${RST} ${MAG}%s${RST}  %s %s  ${DIM}auth:%s  %s${RST}\033[K\n" "$WORK_MODE" "$BRAND" "$MODEL" "$AUTH_MODE" "$(date +%H:%M:%S)"
  hr
  printf " ${CYN}NET${RST} %-6s ${CYN}VPN${RST} %-11s ${CYN}WIFI${RST} %-16s ${CYN}HZ${RST} %s\033[K\n" "$CACHED_NET" "$CACHED_VPN" "$CACHED_WIFI" "$TARGET_HZ"
  printf " ${CYN}RAM${RST} "
  bar "$used_mb" "$total_mb" 20
  printf " %s/%sMB free:%sMB\033[K\n" "$used_mb" "$total_mb" "$avail_mb"
  if [ "$t_val" != "unknown" ]; then
    printf " ${CYN}TMP${RST} "
    bar "$t_val" 90 20
    printf " %s°C (%s) %s\033[K\n" "$t_val" "$t_src" "${therm:-}"
  else
    printf " ${CYN}TMP${RST} ${DIM}unknown${RST}\033[K\n"
  fi
  case "$ping" in
    ''|*[!0-9]*)
      printf " ${CYN}PNG${RST} ${DIM}-- ms @%s${RST}\033[K\n" "$PING_TARGET"
      ;;
    *)
      printf " ${CYN}PNG${RST} "
      bar "$ping" 200 20
      printf " %sms @%s\033[K\n" "$ping" "$PING_TARGET"
      ;;
  esac
  hr
  for mod in $MODULES; do
    ic=$(icon_for "$mod")
    extra=""
    case "$mod" in
      thermal_guard) extra="${therm:-n/a}" ;;
      wifi_policy) extra="${w_pol:-n/a}" ;;
      ping_probe) extra="${ping:-?}ms" ;;
      game_compile) extra="games.txt" ;;
      bg_limit) extra="bg_targets.txt" ;;
      cache_clean) extra="$(cat "$CACHE_DIR/cache_clean.txt" 2>/dev/null)" ;;
      map_preload) extra="$(cat "$CACHE_DIR/map_preload.txt" 2>/dev/null)" ;;
      sensor_info) extra="$(cat "$CACHE_DIR/sensor_info.txt" 2>/dev/null)" ;;
      audio_info) extra="$(cat "$CACHE_DIR/audio_info.txt" 2>/dev/null)" ;;
      private_dns|block_ads) extra="dns.adguard.com" ;;
      display_boost) extra="${TARGET_HZ}Hz anim:${ANIM_SCALE}" ;;
    esac
    printf "  %b  %-18s ${DIM}%s${RST}\033[K\n" "$ic" "$mod" "$extra"
  done
  hr
  printf " ${DIM}Ctrl+C stop + restore   cfg: %s${RST}\033[K\n" "$STATE_DIR"
  printf "\033[J"
}

run_mod_once() {
  local name="$1"
  local func="$2"
  local rc=0
  set_status "$name" "updating"
  draw_ui
  "$func"
  rc=$?
  case "$rc" in
    0) set_status "$name" "done" ;;
    2) set_status "$name" "skipped" ;;
    3) set_status "$name" "unsupported" ;;
    *) set_status "$name" "failed" ;;
  esac
  draw_ui
}

printf "\033[?25l\033[2J"
bootstrap_once
refresh_net_cache

run_mod_once "package_verifier" "mod_package_verifier"
run_mod_once "private_dns" "mod_private_dns"
run_mod_once "block_ads" "mod_block_ads"
run_mod_once "wifi_policy" "mod_wifi_policy"
run_mod_once "display_boost" "mod_display_boost"
run_mod_once "thermal_guard" "mod_thermal_guard"
run_mod_once "ping_probe" "mod_ping_probe"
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
