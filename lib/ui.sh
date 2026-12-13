#!/bin/bash

# Display interactive checklist and set DO_WIFI, DO_SAVE, DO_VIEW, DO_WEBCAM, PLAYER
show_selection_dialog() {
  local choices exit_status a0 a1 a2 a3

  while true; do
    if command -v whiptail >/dev/null 2>&1; then
      choices=$(whiptail --title "Novatek Camera Glasses" \
        --checklist "Select functions (Space = Toggle, Enter = Start):\n• Wi-Fi '${SSID}': requires sudo (unchecked = keep current)\n• Video player: select at most one (ffplay OR VLC)" 18 76 5 \
        "WIFI_CONNECT" "Connect to camera Wi-Fi (sudo)" "$STATE_WIFI" \
        "SAVE"         "Save stream to ${SAVE_DIR} (.mkv)" "$STATE_SAVE" \
        "VIEW_FFPLAY"  "Live preview via ffplay (low latency)" "$STATE_FFPLAY" \
        "VIEW_VLC"     "Live preview via VLC (controls & fullscreen)" "$STATE_VLC" \
        "WEBCAM"       "Virtual webcam (${V4L2_DEV})" "$STATE_WEBCAM" \
        3>&1 1>&2 2>&3)
      exit_status=$?
      [ $exit_status -ne 0 ] && { echo "Aborted."; exit 0; }

    elif command -v dialog >/dev/null 2>&1; then
      choices=$(dialog --stdout --title "Novatek Camera Glasses" \
        --checklist "Select functions (Space = Toggle, Enter = Start):\n• Wi-Fi '${SSID}': requires sudo (unchecked = keep current)\n• Video player: select at most one (ffplay OR VLC)" 18 76 5 \
        "WIFI_CONNECT" "Connect to camera Wi-Fi (sudo)" "${STATE_WIFI,,}" \
        "SAVE"         "Save stream to ${SAVE_DIR} (.mkv)" "${STATE_SAVE,,}" \
        "VIEW_FFPLAY"  "Live preview via ffplay (low latency)" "${STATE_FFPLAY,,}" \
        "VIEW_VLC"     "Live preview via VLC (controls & fullscreen)" "${STATE_VLC,,}" \
        "WEBCAM"       "Virtual webcam (${V4L2_DEV})" "${STATE_WEBCAM,,}")
      exit_status=$?
      clear
      [ $exit_status -ne 0 ] && { echo "Aborted."; exit 0; }

    else
      # Fallback CLI prompt
      echo "1) Switch to camera Wi-Fi '${SSID}' (needs sudo; n = keep current)? [y/N]"; read -r a0
      echo "2) Save stream? [Y/n]"; read -r a1
      echo "3) Display live video? (1=ffplay, 2=vlc, n=no) [1]:"; read -r a2
      echo "4) Start virtual webcam? [Y/n]"; read -r a3
      choices=""
      [[ "$a0" =~ ^[yYjJ]$ ]] && choices="$choices WIFI_CONNECT"
      [[ ! "$a1" =~ ^[nN]$ ]]   && choices="$choices SAVE"
      if [ "$a2" = "2" ]; then
        choices="$choices VIEW_VLC"
      elif [[ ! "$a2" =~ ^[nN]$ ]]; then
        choices="$choices VIEW_FFPLAY"
      fi
      [[ ! "$a3" =~ ^[nN]$ ]] && choices="$choices WEBCAM"
    fi

    # Save current state in case the dialog must be re-shown
    [[ "$choices" == *"WIFI_CONNECT"* ]] && STATE_WIFI="ON"   || STATE_WIFI="OFF"
    [[ "$choices" == *"SAVE"* ]]         && STATE_SAVE="ON"   || STATE_SAVE="OFF"
    [[ "$choices" == *"VIEW_FFPLAY"* ]]  && STATE_FFPLAY="ON" || STATE_FFPLAY="OFF"
    [[ "$choices" == *"VIEW_VLC"* ]]     && STATE_VLC="ON"    || STATE_VLC="OFF"
    [[ "$choices" == *"WEBCAM"* ]]       && STATE_WEBCAM="ON" || STATE_WEBCAM="OFF"

    # Prevent selecting both video players simultaneously
    if [ "$STATE_FFPLAY" = "ON" ] && [ "$STATE_VLC" = "ON" ]; then
      if command -v whiptail >/dev/null 2>&1; then
        whiptail --title "Invalid Selection" --msgbox "Please select only one player: either ffplay OR VLC (not both at the same time)." 9 68
      elif command -v dialog >/dev/null 2>&1; then
        dialog --title "Invalid Selection" --msgbox "Please select only one player: either ffplay OR VLC (not both at the same time)." 9 68
        clear
      else
        echo "Error: Please select either ffplay OR VLC."
      fi
      continue
    fi

    break
  done

  DO_WIFI=0; DO_SAVE=0; DO_VIEW=0; DO_WEBCAM=0; PLAYER=""
  [ "$STATE_WIFI" = "ON" ]   && DO_WIFI=1
  [ "$STATE_SAVE" = "ON" ]   && DO_SAVE=1
  [ "$STATE_WEBCAM" = "ON" ] && DO_WEBCAM=1

  if [ "$STATE_VLC" = "ON" ]; then
    DO_VIEW=1
    PLAYER="vlc"
  elif [ "$STATE_FFPLAY" = "ON" ]; then
    DO_VIEW=1
    PLAYER="ffplay"
  fi

  if [ "$DO_SAVE" -eq 0 ] && [ "$DO_VIEW" -eq 0 ] && [ "$DO_WEBCAM" -eq 0 ]; then
    echo "No stream output option selected. Exiting."
    exit 0
  fi

  # Prompt for Wi-Fi interface if Wi-Fi connection is enabled
  if [ "$DO_WIFI" -eq 1 ]; then
    select_wifi_interface
  fi
}

# Let user choose which Wi-Fi interface to use with multi-line details in the header
select_wifi_interface() {
  SELECTED_WIFI_IFACE=""

  if ! command -v nmcli >/dev/null 2>&1; then
    return 0
  fi

  local ifaces=()
  local radio_items=()
  local header_details=""
  local dev state conn hw_model bus_type active_ssid ip_addr net_line short_desc default_flag="ON"
  local configured_iface_available=0 default_idx=1

  while IFS=: read -r dev state conn; do
    [ -z "$dev" ] && continue
    ifaces+=("$dev")
    if [ -n "$CONFIG_WIFI_IFACE" ] && [ "$dev" = "$CONFIG_WIFI_IFACE" ]; then
      default_idx=${#ifaces[@]}
    fi

    # Detect bus type (USB vs PCI)
    bus_type="WLAN"
    if [ -e "/sys/class/net/${dev}/device/subsystem" ]; then
      bus_type=$(basename "$(readlink -f "/sys/class/net/${dev}/device/subsystem")" | tr '[:lower:]' '[:upper:]')
    fi

    # Detect and clean vendor/model name via udevadm
    hw_model=""
    if command -v udevadm >/dev/null 2>&1; then
      hw_model=$(udevadm info -q property -p "/sys/class/net/${dev}" 2>/dev/null | \
        awk -F= '/^ID_MODEL_FROM_DATABASE=/{m=$2} /^ID_VENDOR_FROM_DATABASE=/{v=$2} END{
          if (v != "" && m != "") print v " " m;
          else if (m != "") print m;
          else if (v != "") print v;
        }' | sed -E 's/ (Technology|Semiconductor) Co\.,? Ltd\.?//g; s/ \[.*\]//g; s/ (Wireless|PCIe|Network) Adapter//g; s/ 802\.11[a-z/]+//g')
    fi

    if [ -z "$hw_model" ] && [ -e "/sys/class/net/${dev}/device/driver" ]; then
      hw_model=$(basename "$(readlink -f "/sys/class/net/${dev}/device/driver")")
    fi
    [ -z "$hw_model" ] && hw_model="Unknown adapter"

    # Get active SSID and IPv4 address if connected
    active_ssid=""
    ip_addr=""
    if [[ "$state" == connected* ]]; then
      active_ssid=$(nmcli -t -f ACTIVE,DEVICE,SSID dev wifi 2>/dev/null | awk -F: -v d="$dev" '$1=="yes" && $2==d {print $3; exit}')
      [ -z "$active_ssid" ] && active_ssid="$conn"

      if command -v ip >/dev/null 2>&1; then
        ip_addr=$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n 1)
      fi
      [ -z "$ip_addr" ] && ip_addr=$(nmcli -g IP4.ADDRESS device show "$dev" 2>/dev/null | cut -d/ -f1 | head -n 1)

      if [ -n "$ip_addr" ]; then
        net_line="WLAN: ${active_ssid} | IP: ${ip_addr}"
        short_desc="[${bus_type}] ${active_ssid} (${ip_addr})"
      else
        net_line="WLAN: ${active_ssid} | IP: none"
        short_desc="[${bus_type}] ${active_ssid} (no IP)"
      fi
    else
      net_line="Status: ${state}"
      short_desc="[${bus_type}] ${state}"
    fi

    # Build multi-line overview block for the top of the dialog
    header_details+="\n• ${dev} [${bus_type}]\n"
    header_details+="  Hardware : ${hw_model}\n"
    header_details+="  Netzwerk : ${net_line}\n"

    # Preselect interface from config.json if it is available
    if [ -n "$CONFIG_WIFI_IFACE" ]; then
      if [ "$dev" = "$CONFIG_WIFI_IFACE" ]; then
        default_flag="ON"
        configured_iface_available=1
      else
        default_flag="OFF"
      fi
    elif [ ${#ifaces[@]} -eq 1 ]; then
      default_flag="ON"
    else
      default_flag="OFF"
    fi

    radio_items+=("$dev" "$short_desc" "$default_flag")
    default_flag="OFF"
  done < <(nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device | awk -F: '$2=="wifi"{print $1":"$3":"$4}' | LC_ALL=C sort -t: -k1,1)

  if [ ${#ifaces[@]} -eq 0 ]; then
    echo "Error: No Wi-Fi network interfaces found." >&2
    exit 1
  elif [ ${#ifaces[@]} -eq 1 ]; then
    SELECTED_WIFI_IFACE="${ifaces[0]}"
    if save_wifi_interface "$SELECTED_WIFI_IFACE"; then
      echo "Saved Wi-Fi interface: ${SELECTED_WIFI_IFACE}"
    else
      echo "Warning: Could not save Wi-Fi interface '${SELECTED_WIFI_IFACE}' to '${CONFIG_FILE}'." >&2
    fi
    echo "Using single available Wi-Fi interface: ${SELECTED_WIFI_IFACE}"
    return 0
  fi

  # If the configured interface is currently unavailable, preselect the first available one.
  if [ -n "$CONFIG_WIFI_IFACE" ] && [ "$configured_iface_available" -eq 0 ]; then
    radio_items[2]="ON"
  fi

  # Dynamically calculate dialog height (4 lines per NIC in header + 1 list line per NIC + borders)
  local list_height=${#ifaces[@]}
  local box_height=$(( list_height * 5 + 9 ))
  local prompt_text="Select which interface should connect to '${SSID}':\n${header_details}"

  local exit_status idx
  if command -v whiptail >/dev/null 2>&1; then
    SELECTED_WIFI_IFACE=$(whiptail --title "Select Wi-Fi Interface" \
      --radiolist "$prompt_text" "$box_height" 78 "$list_height" \
      "${radio_items[@]}" \
      3>&1 1>&2 2>&3)
    exit_status=$?
    [ $exit_status -ne 0 ] && { echo "Aborted."; exit 0; }

  elif command -v dialog >/dev/null 2>&1; then
    SELECTED_WIFI_IFACE=$(dialog --stdout --title "Select Wi-Fi Interface" \
      --radiolist "$prompt_text" "$box_height" 78 "$list_height" \
      "${radio_items[@]}")
    exit_status=$?
    clear
    [ $exit_status -ne 0 ] && { echo "Aborted."; exit 0; }

  else
    echo -e "$prompt_text"
    for i in "${!ifaces[@]}"; do
      echo "  $((i+1))) ${ifaces[$i]}"
    done
    echo -n "Select interface [${default_idx}]: "; read -r idx
    idx=${idx:-$default_idx}
    if [[ ! "$idx" =~ ^[1-9][0-9]*$ ]] || [ "$idx" -gt ${#ifaces[@]} ]; then
      echo "Invalid interface selection. Using ${ifaces[$((default_idx-1))]}."
      idx=$default_idx
    fi
    SELECTED_WIFI_IFACE="${ifaces[$((idx-1))]}"
  fi

  if [ -n "$SELECTED_WIFI_IFACE" ]; then
    if save_wifi_interface "$SELECTED_WIFI_IFACE"; then
      echo "Saved Wi-Fi interface: ${SELECTED_WIFI_IFACE}"
    else
      echo "Warning: Could not save Wi-Fi interface '${SELECTED_WIFI_IFACE}' to '${CONFIG_FILE}'." >&2
    fi
  fi
}
