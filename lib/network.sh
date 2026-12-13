#!/bin/bash

# Apply explicit host route so camera traffic always uses the selected Wi-Fi interface
apply_camera_route() {
  local iface="$1"
  [ -z "$iface" ] && return 0

  if command -v ip >/dev/null 2>&1; then
    sudo -n ip route replace "${IP}/32" dev "$iface" 2>/dev/null || \
      sudo ip route replace "${IP}/32" dev "$iface" 2>/dev/null
  fi
  if command -v sysctl >/dev/null 2>&1; then
    sudo -n sysctl -w "net.ipv4.conf.${iface}.rp_filter=0" >/dev/null 2>&1 || \
      sudo sysctl -w "net.ipv4.conf.${iface}.rp_filter=0" >/dev/null 2>&1
  fi
}

# Wait for camera Wi-Fi to appear and connect via selected interface
connect_camera_wifi() {
  local wifi_iface="${SELECTED_WIFI_IFACE:-$CONFIG_WIFI_IFACE}"

  if [ "$DO_WIFI" -ne 1 ]; then
    echo "Keeping existing network connection (Wi-Fi switch skipped)."
    return 0
  fi

  if ! command -v nmcli >/dev/null 2>&1; then
    echo "Note: nmcli not found, skipping automatic Wi-Fi connection."
    return 0
  fi

  if [ -z "$wifi_iface" ]; then
    wifi_iface=$(nmcli -t -f DEVICE,TYPE device | awk -F: '$2=="wifi"{print $1; exit}')
  fi

  if [ -z "$wifi_iface" ]; then
    echo "Error: No Wi-Fi network interface found." >&2
    exit 1
  fi

  echo "Note: Managing Wi-Fi and routing requires sudo privileges."
  sudo -v || exit 1

  local current_ssid
  current_ssid=$(nmcli -t -f ACTIVE,DEVICE,SSID dev wifi | awk -F: -v dev="$wifi_iface" '$1=="yes" && $2==dev {print $3; exit}')
  if [ "$current_ssid" = "$SSID" ]; then
    apply_camera_route "$wifi_iface"
    echo "Already connected to Wi-Fi '${SSID}' on '${wifi_iface}' (routed ${IP} -> ${wifi_iface})."
    return 0
  fi

  echo "Waiting for camera Wi-Fi '${SSID}' on interface '${wifi_iface}' (Ctrl+C to abort)..."
  local found_ssid=""
  while [ "$STOP_REQUESTED" -eq 0 ]; do
    sudo nmcli device wifi rescan ifname "$wifi_iface" >/dev/null 2>&1
    found_ssid=$(nmcli -t -f DEVICE,SSID dev wifi list ifname "$wifi_iface" 2>/dev/null | awk -F: -v ssid="$SSID" '$2==ssid {print $2; exit}')

    if [ "$found_ssid" = "$SSID" ]; then
      echo -e "\nCamera Wi-Fi '${SSID}' detected! Connecting via '${wifi_iface}'..."
      sudo nmcli connection delete "$SSID" >/dev/null 2>&1

      if sudo nmcli connection add type wifi con-name "$SSID" ifname "$wifi_iface" ssid "$SSID" \
           wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$WIFI_PASS" >/dev/null && \
         sudo nmcli connection up "$SSID" >/dev/null; then
        apply_camera_route "$wifi_iface"
        echo "Successfully connected to '${SSID}' on '${wifi_iface}' (routed ${IP} -> ${wifi_iface})."
        return 0
      else
        echo "Connection attempt failed, retrying in 2s..."
      fi
    else
      printf "."
    fi
    sleep 2
  done
}

# Wait until the camera IP responds to ping
wait_for_camera() {
  local wifi_iface="${SELECTED_WIFI_IFACE:-$CONFIG_WIFI_IFACE}"
  [ -n "$wifi_iface" ] && apply_camera_route "$wifi_iface"

  echo "Waiting for camera at ${IP} (Ctrl+C to abort)..."
  while [ "$STOP_REQUESTED" -eq 0 ]; do
    if ping -c 1 -W 1 "$IP" >/dev/null 2>&1; then
      echo -e "\nCamera is online at ${IP}!"
      return 0
    fi
    printf "."
    sleep 0.5
  done
}

# Check both network reachability and the camera's HTTP control service.
camera_is_online() {
  ping -c 1 -W 1 "$IP" >/dev/null 2>&1 &&
    curl -s --max-time 1 "http://${IP}/?custom=1&cmd=3016" >/dev/null
}

# Send a single Novatek HTTP command and check XML status
send_novatek_cmd() {
  local cmd="$1"
  local par="$2"
  local label="$3"
  local param_name="${4:-par}"
  local resp status

  resp=$(curl -s --max-time 2 --get \
    --data-urlencode "custom=1" \
    --data-urlencode "cmd=${cmd}" \
    --data-urlencode "${param_name}=${par}" \
    "http://${IP}/")
  status=$(echo "$resp" | sed -n 's:.*<Status>\(.*\)</Status>.*:\1:p')
  if [ "$status" = "0" ]; then
    echo "  [OK] ${label} (cmd=${cmd}, ${param_name}=${par})"
  else
    echo "  [--] ${label} (cmd=${cmd}, ${param_name}=${par}, status=${status:-no response})"
  fi
}

# Apply configured camera settings upon connection
apply_camera_settings() {
  echo "Applying camera settings..."

  if [ "$CAM_SYNC_TIME" = "true" ]; then
    local cur_date cur_time
    cur_date=$(date +%Y-%m-%d)
    cur_time=$(date +%H:%M:%S)
    send_novatek_cmd "3005" "$cur_date" "Sync Date (${cur_date})" "str"
    send_novatek_cmd "3006" "$cur_time" "Sync Time (${cur_time})" "str"
  fi

  [ -n "$CAM_AUDIO_MIC" ]     && send_novatek_cmd "2007" "$CAM_AUDIO_MIC"     "Microphone Audio"
  [ -n "$CAM_OSD_DATE" ]      && send_novatek_cmd "2008" "$CAM_OSD_DATE"      "Date Stamp (OSD)"
  [ -n "$CAM_EV" ]            && send_novatek_cmd "2005" "$CAM_EV"            "Exposure Compensation (EV)"
  [ -n "$CAM_WHITE_BALANCE" ] && send_novatek_cmd "1007" "$CAM_WHITE_BALANCE" "White Balance"
  [ -n "$CAM_WDR" ]           && send_novatek_cmd "2004" "$CAM_WDR"           "WDR (Wide Dynamic Range)"
}

# Play audible alert and show optional desktop notification on low battery
trigger_battery_alert() {
  local level="$1"
  local message="$2"

  if [ "$level" = "critical" ]; then
    # Urgent 3x sound alert via PulseAudio/PipeWire/ALSA or terminal bell fallback
    if command -v paplay >/dev/null 2>&1 && [ -f /usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga ]; then
      paplay /usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga >/dev/null 2>&1 &
    elif command -v pw-play >/dev/null 2>&1 && [ -f /usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga ]; then
      pw-play /usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga >/dev/null 2>&1 &
    else
      printf "\a"
      sleep 0.25
      printf "\a"
      sleep 0.25
      printf "\a"
    fi

    if command -v notify-send >/dev/null 2>&1; then
      notify-send -u critical "Novatek Camera Glasses" "$message" >/dev/null 2>&1
    fi
  else
    # Single warning beep for low battery
    if command -v paplay >/dev/null 2>&1 && [ -f /usr/share/sounds/freedesktop/stereo/dialog-warning.oga ]; then
      paplay /usr/share/sounds/freedesktop/stereo/dialog-warning.oga >/dev/null 2>&1 &
    elif command -v pw-play >/dev/null 2>&1 && [ -f /usr/share/sounds/freedesktop/stereo/dialog-warning.oga ]; then
      pw-play /usr/share/sounds/freedesktop/stereo/dialog-warning.oga >/dev/null 2>&1 &
    else
      printf "\a"
    fi

    if command -v notify-send >/dev/null 2>&1; then
      notify-send -u normal "Novatek Camera Glasses" "$message" >/dev/null 2>&1
    fi
  fi
}

# Query and print human-readable battery level (cmd=3019) with audible warnings
query_battery_status() {
  local resp val label
  resp=$(curl -s --max-time 2 "http://${IP}/?custom=1&cmd=3019")
  val=$(echo "$resp" | sed -n 's:.*<Value>\(.*\)</Value>.*:\1:p')

  [ -z "$val" ] && return 0

  case "$val" in
    0) label="Full (3/3)" ;;
    1) label="Medium (2/3)" ;;
    2)
      label="LOW (1/3)"
      trigger_battery_alert "low" "Battery is low (1/3)!"
      ;;
    3)
      label="CRITICAL / EMPTY (0/3)"
      trigger_battery_alert "critical" "Battery critical! Camera may power off soon."
      ;;
    4) label="Charging (USB connected)" ;;
    5) label="Charging" ;;
    *) label="Unknown (${val})" ;;
  esac

  echo "[$(date +%H:%M:%S)] Battery status: ${label} [raw=${val}]"
}


# Open TCP port 3333, send periodic HTTP keepalive requests, and monitor battery
start_camera_keepalive() {
  exec 3<>/dev/tcp/${IP}/3333 2>/dev/null || return 1
  cat <&3 >/dev/null &
  PORT3333_PID=$!

  # Initial battery status check before streaming starts
  query_battery_status

  # Heartbeat loop (every 2s) + periodic battery check
  (
    local elapsed=0 misses=0
    local interval="${CAM_BAT_INTERVAL:-30}"
    while true; do
      if curl -s --max-time 1 "http://${IP}/?custom=1&cmd=3016" >/dev/null; then
        misses=0
      else
        misses=$((misses + 1))
        if [ "$misses" -ge 2 ]; then
          echo "[!] Camera HTTP keepalive failed twice; marking camera offline."
          touch "$CAMERA_LOST_FLAG"
          break
        fi
      fi
      sleep 2
      elapsed=$((elapsed + 2))
      if [ "$interval" -gt 0 ] && [ "$elapsed" -ge "$interval" ]; then
        query_battery_status
        elapsed=0
      fi
    done
  ) &
  KEEPALIVE_PID=$!
  return 0
}

# Close TCP socket and stop background heartbeat processes
stop_camera_keepalive() {
  if [ -n "$PORT3333_PID" ] || [ -n "$KEEPALIVE_PID" ]; then
    kill "$PORT3333_PID" "$KEEPALIVE_PID" 2>/dev/null
    wait "$PORT3333_PID" "$KEEPALIVE_PID" 2>/dev/null
  fi
  exec 3<&- 2>/dev/null
}
