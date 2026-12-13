#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${1:-${SCRIPT_DIR}/config.json}"
LIB_DIR="${SCRIPT_DIR}/lib"

STOP_REQUESTED=0
CAMERA_LOST=0
FFMPEG_PID=""
PLAYER_PID=""
PORT3333_PID=""
KEEPALIVE_PID=""
CAMERA_LOST_FLAG="/tmp/novatek_cam_lost_$$"

if [ ! -f "$CONFIG_FILE" ]; then
  echo "Error: Configuration file '$CONFIG_FILE' not found." >&2
  echo "Please copy 'config.example.json' to 'config.json' and adjust your Wi-Fi credentials." >&2
  exit 1
fi

# Load modular libraries
for module in config.sh ui.sh network.sh stream.sh; do
  if [ ! -f "${LIB_DIR}/${module}" ]; then
    echo "Error: Missing required library file '${LIB_DIR}/${module}'." >&2
    exit 1
  fi
  # shellcheck source=/dev/null
  source "${LIB_DIR}/${module}"
done

# Graceful shutdown on Ctrl+C (SIGINT) or SIGTERM
cleanup() {
  trap '' INT TERM EXIT
  STOP_REQUESTED=1
  echo -e "\nStopping recording gracefully..."

  stop_stream
  stop_camera_keepalive
  rm -f "$CAMERA_LOST_FLAG"

  echo "Cleanly exited."
  exit 0
}
trap cleanup INT TERM EXIT

# --- Main Execution Flow ---
load_config "$CONFIG_FILE"
show_selection_dialog
setup_virtual_webcam

while [ "$STOP_REQUESTED" -eq 0 ]; do
  CAMERA_LOST=0
  rm -f "$CAMERA_LOST_FLAG"
  connect_camera_wifi
  [ "$STOP_REQUESTED" -eq 1 ] && break

  wait_for_camera
  [ "$STOP_REQUESTED" -eq 1 ] && break

  apply_camera_settings

  if ! start_camera_keepalive; then
    echo "Failed to initialize camera control port, retrying..."
    sleep 1
    continue
  fi

  run_stream_loop
  stop_camera_keepalive

  if [ "$CAMERA_LOST" -eq 1 ] && [ "$STOP_REQUESTED" -eq 0 ]; then
    echo -e "\nCamera disconnected or powered off. Waiting to reconnect..."
    sleep 1
  else
    break
  fi
done
