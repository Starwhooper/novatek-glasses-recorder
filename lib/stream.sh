#!/bin/bash

# Create v4l2loopback virtual webcam device if needed
setup_virtual_webcam() {
  if [ "$DO_WEBCAM" -eq 1 ]; then
    # Free device if a leftover process is still holding it
    if [ -e "$V4L2_DEV" ] && command -v fuser >/dev/null 2>&1; then
      fuser -k "$V4L2_DEV" >/dev/null 2>&1
    fi

    if [ ! -e "$V4L2_DEV" ]; then
      echo "Creating virtual webcam at ${V4L2_DEV}..."
      if lsmod | grep -q "^v4l2loopback"; then
        sudo modprobe -r v4l2loopback 2>/dev/null
      fi
      sudo modprobe v4l2loopback video_nr=${VIDEO_NR} card_label="${CARD_LABEL}" exclusive_caps=1 || exit 1
      for i in {1..10}; do
        [ -e "$V4L2_DEV" ] && break
        sleep 0.2
      done
    fi
  fi
}

# Stop running ffmpeg and ffplay processes gracefully
stop_stream() {
  if [ -n "$FFMPEG_PID" ] && kill -0 "$FFMPEG_PID" 2>/dev/null; then
    kill -INT "$FFMPEG_PID" 2>/dev/null
    wait "$FFMPEG_PID" 2>/dev/null
  fi
  FFMPEG_PID=""

  if [ -n "$PLAYER_PID" ] && kill -0 "$PLAYER_PID" 2>/dev/null; then
    kill -TERM "$PLAYER_PID" 2>/dev/null
    wait "$PLAYER_PID" 2>/dev/null
  fi
  PLAYER_PID=""
}

# Distribute RTSP stream to file, virtual webcam, and/or ffplay
run_stream_loop() {
  [ "$DO_SAVE" -eq 1 ] && mkdir -p "$SAVE_DIR"

  while [ "$STOP_REQUESTED" -eq 0 ] && [ "$CAMERA_LOST" -eq 0 ]; do
    local ffmpeg_out=()
    local status_msg="Active:"
    local filename ffmpeg_read_fd ffmpeg_write_fd ffmpeg_source_fd watchdog_pid exit_code start_ts runtime
    local flag_file="$CAMERA_LOST_FLAG" camera_online=0 attempt

    if [ "$DO_SAVE" -eq 1 ]; then
      filename="${SAVE_DIR}/cam_$(date +%Y%m%d_%H%M%S).mkv"
      ffmpeg_out+=(-map 0:v:0 -c:v copy "$filename")
      status_msg+=" Save (${filename}) |"
    fi

    if [ "$DO_WEBCAM" -eq 1 ]; then
      #ffmpeg_out+=(-map 0:v:0 -vf format=yuv420p -f v4l2 "$V4L2_DEV")
      ffmpeg_out+=(-map 0:v:0 -vf format=yuv420p -pix_fmt yuv420p -f v4l2 "$V4L2_DEV")
      status_msg+=" Webcam (${V4L2_DEV}) |"
    fi

    if [ "$DO_VIEW" -eq 1 ]; then
      status_msg+=" Preview (ffplay) |"
    fi

    echo "${status_msg%|}"
    start_ts=$SECONDS

    if [ "$DO_VIEW" -eq 1 ]; then
      # Use MPEG-TS (streamable without seeking) and pipe directly to ffplay.
      ffmpeg -loglevel error -rtsp_transport udp -fflags nobuffer -flags low_delay \
        -i "rtsp://${IP}/${RTSP_PATH}" \
        "${ffmpeg_out[@]}" \
        -map 0:v:0 -c:v copy -f mpegts - 2>/dev/null | \
      ffplay -window_title "Novatek Camera Glasses" \
        -loglevel error -fflags nobuffer -flags low_delay -framedrop -f mpegts - &

      PLAYER_PID=$!
      # Find FFmpeg's PID because the pipeline runs in a subshell.
      sleep 0.1
      FFMPEG_PID=$(pgrep -n -f "ffmpeg.*rtsp://${IP}/${RTSP_PATH}")
    else
      ffmpeg -loglevel error -rtsp_transport udp -fflags nobuffer -flags low_delay \
        -i "rtsp://${IP}/${RTSP_PATH}" \
        "${ffmpeg_out[@]}" &
      FFMPEG_PID=$!
    fi


    (
      local misses=0
      while true; do
        sleep 1
        if [ -f "$CAMERA_LOST_FLAG" ]; then
          touch "$flag_file"
          [ -n "$FFMPEG_PID" ] && kill -INT "$FFMPEG_PID" 2>/dev/null
          [ -n "$PLAYER_PID" ] && kill -TERM "$PLAYER_PID" 2>/dev/null
          break
        fi
        if ping -c 1 -W 1 "$IP" >/dev/null 2>&1; then
          misses=0
        else
          misses=$((misses + 1))
          if [ "$misses" -ge 2 ]; then
            touch "$flag_file"
            [ -n "$FFMPEG_PID" ] && kill -INT "$FFMPEG_PID" 2>/dev/null
            [ -n "$PLAYER_PID" ] && kill -TERM "$PLAYER_PID" 2>/dev/null
            break
          fi
        fi
      done
    ) &
    watchdog_pid=$!

    if [ "$DO_VIEW" -eq 1 ]; then
      wait "$PLAYER_PID" 2>/dev/null
    else
      wait "$FFMPEG_PID" 2>/dev/null
    fi
    exit_code=$?

    kill "$watchdog_pid" 2>/dev/null
    wait "$watchdog_pid" 2>/dev/null
    stop_stream

    runtime=$((SECONDS - start_ts))

    # 1. User pressed Ctrl+C
    if [ "$STOP_REQUESTED" -eq 1 ]; then
      break
    fi

    # 2. Camera went offline (detected by watchdog OR immediate ping check)
    for attempt in 1 2; do
      if camera_is_online; then
        camera_online=1
        break
      fi
      sleep 0.5
    done

    if [ -f "$flag_file" ] || [ "$camera_online" -eq 0 ]; then
      rm -f "$flag_file"
      echo -e "\n[!] Camera connection lost (powered off or disconnected). Reconnecting..."
      CAMERA_LOST=1
      break
    fi

    # 3. Check if actual video data was received (> 50 KB) before treating exit_code 0 as manual user close
    local fsize=0
    if [ "$DO_SAVE" -eq 1 ] && [ -f "$filename" ]; then
      fsize=$(stat -c%s "$filename" 2>/dev/null || echo 0)
    fi

    if [ "$DO_VIEW" -eq 1 ] && [ "$exit_code" -eq 0 ]; then
      if [ "$DO_SAVE" -eq 0 ] || [ "$fsize" -ge 51200 ]; then
        echo "Player closed by user. Exiting."
        break
      fi
    fi

    # Clean up empty/incomplete file from failed startup attempt
    if [ "$DO_SAVE" -eq 1 ] && [ -f "$filename" ] && [ "$fsize" -lt 51200 ]; then
      rm -f "$filename"
    fi

    echo "Stream not ready yet, retrying in 0.5s..."
    sleep 0.5
  done
}
