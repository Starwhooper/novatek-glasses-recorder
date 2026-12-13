# Novatek Camera Glasses Recorder & Streamer (Linux)

A modular Bash utility to connect to Novatek-based Wi-Fi camera glasses (e.g., Firmware `PFXC_V4.19` / LIVE555 RTSP server), configure camera parameters over HTTP, record streams, preview live video, and expose the feed as a virtual webcam.

## Features
- **Interactive TUI (`whiptail` / `dialog`):** Select Wi-Fi adapter (with bus type, hardware name, current SSID & IP), recording, `ffplay` live preview, and virtual webcam.
- **Auto-Wait & Auto-Reconnect:** Waits for the camera Wi-Fi to appear, configures dedicated host routing (for multi-Wi-Fi setups), and automatically reconnects if the glasses power off or disconnect.
- **Camera Control via HTTP:** Synchronizes system date/time and sets microphone, OSD date stamp, EV, and WDR on connection.
- **Battery Monitor:** Periodically checks battery status (`cmd=3019`) with desktop notifications and audible alerts when low.
- **Multi-Output Pipeline:** Simultaneously saves `.mkv` recordings, plays low-latency live video, and feeds `/dev/videoX` via `v4l2loopback`.

## Requirements
- **Core:** `bash`, `ffmpeg` (includes `ffplay`), `curl`, `iproute2`
- **Networking (optional, for auto-Wi-Fi):** `nmcli` (NetworkManager), `sudo`
- **TUI Menu (optional):** `whiptail` or `dialog`
- **JSON Parsing:** `jq` or `python3`
- **Virtual Webcam (optional):** `v4l2loopback` kernel module
- **Alerts (optional):** `libnotify` (`notify-send`), `pulseaudio-utils` (`paplay`) or `pipewire` (`pw-play`)

## Quick Start
1. Clone the repository:
   ```bash
   sudo git clone https://github.com/starwhooper/novatek-glasses-recorder.git /opt/novatek-glasses-recorder
   ```
2. Change permissions ans ownership
   ```bash
   sudo chown -R "$USER":"$USER" /opt/novatek-glasses-recorder
   ```
3. Create and edit your configuration file:
   ```bash
   cp /opt/novatek-glasses-recorder/config.example.json /opt/novatek-glasses-recorder/config.json
   nano /opt/novatek-glasses-recorder/config.json
   ```
   Change in config.json the wifi.ssid and wifi.password to match the credentials of the camera's access point.

5. Run the script:
   ```bash
   /opt/novatek-glasses-recorder/glasses.sh
   ```
6. Update
   ```bash
   git -C /opt/novatek-glasses-recorder reset --hard origin/main #only necessary if you changed the local code meanwhile
   git -C /opt/novatek-glasses-recorder pull origin main
   ```
