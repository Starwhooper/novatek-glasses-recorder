#!/bin/bash

#!/bin/bash

load_config() {
  local cfg="$1"
  if [ ! -f "$cfg" ]; then
    echo "Error: Configuration file '$cfg' not found." >&2
    exit 1
  fi

  if command -v jq >/dev/null 2>&1; then
    SSID=$(jq -r '.wifi.ssid // empty' "$cfg")
    WIFI_PASS=$(jq -r '.wifi.password // empty' "$cfg")
    CONFIG_WIFI_IFACE=$(jq -r '.wifi.interface // empty' "$cfg")

    IP=$(jq -r '.camera.ip // "192.168.1.254"' "$cfg")
    RTSP_PATH=$(jq -r '.camera.rtsp_path // "xxx.mov"' "$cfg")
    BUFFER_SIZE=$(jq -r '.camera.buffer_size // "65536"' "$cfg")

    CAM_SYNC_TIME=$(jq -r 'if .camera.settings.sync_time == null then "true" else (.camera.settings.sync_time | tostring) end' "$cfg")
    CAM_AUDIO_MIC=$(jq -r 'if .camera.settings.audio_mic == null then "" else (.camera.settings.audio_mic | tostring) end' "$cfg")
    CAM_OSD_DATE=$(jq -r 'if .camera.settings.osd_date == null then "" else (.camera.settings.osd_date | tostring) end' "$cfg")
    CAM_EV=$(jq -r 'if .camera.settings.ev == null then "" else (.camera.settings.ev | tostring) end' "$cfg")
    CAM_WHITE_BALANCE=$(jq -r 'if .camera.settings.white_balance == null then "" else (.camera.settings.white_balance | tostring) end' "$cfg")
    CAM_WDR=$(jq -r 'if .camera.settings.wdr == null then "" else (.camera.settings.wdr | tostring) end' "$cfg")
    CAM_BAT_INTERVAL=$(jq -r '.camera.settings.battery_check_interval // 30' "$cfg")

    SAVE_DIR=$(jq -r '.output.save_dir // "./records"' "$cfg")
    VLC_CACHE=$(jq -r '.output.vlc_cache // 300' "$cfg")
    V4L2_DEV=$(jq -r '.output.v4l2_device // "/dev/video10"' "$cfg")
    VIDEO_NR=$(jq -r '.output.video_nr // 10' "$cfg")
    CARD_LABEL=$(jq -r '.output.card_label // "Novatek Glasses"' "$cfg")

    STATE_WIFI=$(jq -r 'if .defaults.wifi_connect then "ON" else "OFF" end' "$cfg")
    STATE_SAVE=$(jq -r 'if .defaults.save then "ON" else "OFF" end' "$cfg")
    STATE_FFPLAY=$(jq -r 'if .defaults.ffplay then "ON" else "OFF" end' "$cfg")
    STATE_VLC=$(jq -r 'if .defaults.vlc then "ON" else "OFF" end' "$cfg")
    STATE_WEBCAM=$(jq -r 'if .defaults.webcam then "ON" else "OFF" end' "$cfg")
  else
    eval "$(python3 -c '
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
w = d.get("wifi", {})
c = d.get("camera", {})
s = c.get("settings", {})
o = d.get("output", {})
df = d.get("defaults", {})
def val(v): return "" if v is None else str(v)
print(f"SSID={json.dumps(w.get(\"ssid\", \"\"))}")
print(f"WIFI_PASS={json.dumps(w.get(\"password\", \"\"))}")
print(f"CONFIG_WIFI_IFACE={json.dumps(w.get(\"interface\", \"\"))}")
print(f"IP={json.dumps(c.get(\"ip\", \"192.168.1.254\"))}")
print(f"RTSP_PATH={json.dumps(c.get(\"rtsp_path\", \"xxx.mov\"))}")
print(f"BUFFER_SIZE={json.dumps(str(c.get(\"buffer_size\", \"65536\")))}")
print(f"CAM_SYNC_TIME={json.dumps(\"true\" if s.get(\"sync_time\", True) else \"false\")}")
print(f"CAM_AUDIO_MIC={json.dumps(val(s.get(\"audio_mic\")))}")
print(f"CAM_OSD_DATE={json.dumps(val(s.get(\"osd_date\")))}")
print(f"CAM_EV={json.dumps(val(s.get(\"ev\")))}")
print(f"CAM_WHITE_BALANCE={json.dumps(val(s.get(\"white_balance\")))}")
print(f"CAM_WDR={json.dumps(val(s.get(\"wdr\")))}")
print(f"CAM_BAT_INTERVAL={json.dumps(str(s.get(\"battery_check_interval\", 30)))}")
print(f"SAVE_DIR={json.dumps(o.get(\"save_dir\", \"./records\"))}")
print(f"VLC_CACHE={json.dumps(str(o.get(\"vlc_cache\", 300)))}")
print(f"V4L2_DEV={json.dumps(o.get(\"v4l2_device\", \"/dev/video10\"))}")
print(f"VIDEO_NR={json.dumps(str(o.get(\"video_nr\", 10)))}")
print(f"CARD_LABEL={json.dumps(o.get(\"card_label\", \"Novatek Glasses\"))}")
print(f"STATE_WIFI={\"ON\" if df.get(\"wifi_connect\", True) else \"OFF\"}")
print(f"STATE_SAVE={\"ON\" if df.get(\"save\", True) else \"OFF\"}")
print(f"STATE_FFPLAY={\"ON\" if df.get(\"ffplay\", True) else \"OFF\"}")
print(f"STATE_VLC={\"ON\" if df.get(\"vlc\", False) else \"OFF\"}")
print(f"STATE_WEBCAM={\"ON\" if df.get(\"webcam\", False) else \"OFF\"}")
' "$cfg")"
  fi
}

save_wifi_interface() {
  local iface="${1:-}"
  local cfg="${CONFIG_FILE:-}"
  local tmp

  [ -z "$iface" ] || [ -z "$cfg" ] && return 0
  [ -f "$cfg" ] || return 1

  tmp=$(mktemp "${cfg}.tmp.XXXXXX") || return 1
  if command -v jq >/dev/null 2>&1; then
    if ! jq --arg iface "$iface" '.wifi.interface = $iface' "$cfg" > "$tmp"; then
      rm -f "$tmp"
      return 1
    fi
  elif command -v python3 >/dev/null 2>&1; then
    if ! python3 - "$cfg" "$tmp" "$iface" <<'PY'
import json
import sys

cfg, tmp, iface = sys.argv[1:]
with open(cfg, "r", encoding="utf-8") as source:
    data = json.load(source)
data.setdefault("wifi", {})["interface"] = iface
with open(tmp, "w", encoding="utf-8") as target:
    json.dump(data, target, ensure_ascii=False, indent=2)
    target.write("\n")
PY
    then
      rm -f "$tmp"
      return 1
    fi
  else
    rm -f "$tmp"
    echo "Error: Neither 'jq' nor 'python3' is installed to save the Wi-Fi interface." >&2
    return 1
  fi

  chmod --reference="$cfg" "$tmp" 2>/dev/null || true
  if mv -f "$tmp" "$cfg"; then
    CONFIG_WIFI_IFACE="$iface"
    return 0
  fi
  rm -f "$tmp"
  return 1
}


# Read a single key from JSON using jq or python3 fallback
get_json_val() {
  local query="$1"
  if command -v jq >/dev/null 2>&1; then
    jq -r "${query} | if . == null then empty else . end" "$CONFIG_FILE"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    data = json.load(f)
for key in sys.argv[2].strip(".").split("."):
    if isinstance(data, dict) and key in data:
        data = data[key]
    else:
        data = ""
        break
if data is None:
    print("")
elif isinstance(data, bool):
    print("true" if data else "false")
else:
    print(data)
' "$CONFIG_FILE" "$query"
  else
    echo "Error: Neither 'jq' nor 'python3' is installed to parse ${CONFIG_FILE}." >&2
    exit 1
  fi
}
