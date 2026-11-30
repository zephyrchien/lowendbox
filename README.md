# Seedbox Stack (Gluetun WireGuard + aria2c + rclone + Aria2NG)

A self-hosted Docker Compose seedbox that routes `aria2c` through WireGuard (`vpn` / Gluetun), serves **Aria2NG** via **Nginx** with an internal `/jsonrpc` proxy, and automatically moves completed downloads to Google Drive using a dedicated `rclone` worker container (bypassing the VPN for direct uploads).

## Quick Start

1. **Configure `.env`** (copied from `.env.example` if needed):
   - Replace `WIREGUARD_PRIVATE_KEY` with your Proton VPN WireGuard private key (or uncomment the Custom WireGuard section).
   - Change `ARIA2_RPC_SECRET` from `CHANGE_ME_STRONG_SECRET` to a strong secret.
   - Set `RCLONE_ROOT_FOLDER_ID`, `RCLONE_CLIENT_ID`, `RCLONE_CLIENT_SECRET`, and `RCLONE_TOKEN` (injected into `rclone/rclone.conf` at runtime).
   - Optionally adjust `STORAGE_DIR` (default `./storage`), `RCLONE_REMOTE` (default `gdrive:`), `RCLONE_PREFIX` (optional remote subfolder prefix), and `ARIANG_PORT` (default `8080`).
2. **Confirm your `rclone` remote** in `rclone/rclone.conf`:
   - Ensure the section name matches `RCLONE_REMOTE` (e.g. `[gdrive]`).
3. **Ensure script permissions** (preserved in the zip, or run if needed):
   ```bash
   chmod +x aria2/entrypoint.sh aria2/on-bt-complete.sh aria2/on-complete.sh rclone/worker.sh
   ```
4. **Build and start the stack**:
   ```bash
   docker compose up -d --build
   ```

## Verification

- **Check container status:**
  ```bash
  docker compose ps
  ```
- **Verify VPN exit IP (no IP leak):**
  ```bash
  docker exec aria2 curl -s https://ipinfo.io/ip && echo
  ```
- **Open Aria2NG:**
  - Visit `http://<YOUR_VPS_IP>:8080`.
  - Go to **AriaNg Settings -> RPC**, verify the host/port match `<YOUR_VPS_IP>:8080`, enter your `ARIA2_RPC_SECRET`, and reload.
- **Monitor auto-uploads to Google Drive:**
  ```bash
  docker compose logs -f rclone
  ```
