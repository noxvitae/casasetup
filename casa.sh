#!/usr/bin/env bash
# ==============================================================================
# Homelab Bootstrap Script: Ubuntu Server + CasaOS + Low-Spec Optimizations
# + Intel QuickSync (VAAPI) prep for Jellyfin hardware transcoding
# ==============================================================================

set -euo pipefail

# Ensure the script is run as root
if [ "$EUID" -ne 0 ]; then
  echo "[!] Please run this script with sudo or as root."
  exit 1
fi

# Avoid apt hanging on needrestart / grub / config-file prompts during upgrade
export DEBIAN_FRONTEND=noninteractive

# Figure out the non-root user who invoked sudo, so we can add them to the
# render/video groups later (needed for /dev/dri access -> hw transcoding)
TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"

echo "==> [1/6] Updating system packages..."
apt-get update -y
apt-get -y -o Dpkg::Options::="--force-confold" upgrade

echo "==> [2/6] Installing baseline utilities & prerequisites..."
apt-get install -y \
  curl \
  wget \
  git \
  htop \
  net-tools \
  ufw \
  software-properties-common \
  apt-transport-https \
  ca-certificates

echo "==> [3/6] Tuning system for low-spec server workloads..."
# 1. Increase max memory map areas (critical for Proton/Wine, game servers like
#    Sons of the Forest, and reduces pressure when Jellyfin falls back to CPU transcode)
if ! grep -q "vm.max_map_count" /etc/sysctl.conf; then
  echo "vm.max_map_count=262144" >> /etc/sysctl.conf
  sysctl -w vm.max_map_count=262144
fi

# 2. Add a 4GB Swapfile if no swap exists (prevents OOM crashes on low RAM hardware)
SWAP_EXISTS=$(swapon --show | wc -l)
if [ "$SWAP_EXISTS" -le 1 ]; then
  echo "[-] Creating 4GB swapfile..."
  fallocate -l 4G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=4096
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo "/swapfile none swap sw 0 0" >> /etc/fstab
else
  echo "[-] Swap already active, skipping swapfile creation."
fi

echo "==> [4/6] Setting up Intel QuickSync (VAAPI) for Jellyfin hardware transcoding..."
# intel-media-va-driver-non-free covers modern iGPUs (Broadwell+) and includes
# the proprietary bits needed for full codec support (H.264/HEVC/VP9 etc.)
apt-get install -y \
  intel-media-va-driver-non-free \
  vainfo \
  mesa-va-drivers

if [ -e /dev/dri ]; then
  echo "[-] /dev/dri present, iGPU render node found."
  # Add the invoking user to render/video so the Docker daemon (and containers
  # started under this user's context) can access /dev/dri for hw transcode
  usermod -aG render,video "$TARGET_USER" 2>/dev/null || true
  echo "[-] Added '$TARGET_USER' to 'render' and 'video' groups."
  echo "[-] Quick VAAPI check:"
  vainfo || echo "[!] vainfo reported an issue — check driver compatibility after reboot."
else
  echo "[!] No /dev/dri found. This hardware may not expose an iGPU render node,"
  echo "    or drivers need a reboot to load. Jellyfin will fall back to CPU transcoding"
  echo "    until this is resolved."
fi

echo "==> [5/6] Installing CasaOS..."
# Official unattended CasaOS installer
curl -fsSL https://get.casaos.io | bash

echo "==> [6/6] Opening Jellyfin's default port in the firewall (rule only — ufw stays disabled)..."
# ufw is installed but intentionally left disabled by default (matches original
# script's behavior). This just pre-stages the rule so if you ever enable ufw,
# Jellyfin (port 8096) won't get silently blocked.
ufw allow 8096/tcp comment 'Jellyfin' || true

echo "=============================================================================="
echo " Setup Complete!"
echo " Access your CasaOS Dashboard via web browser at: http://$(hostname -I | awk '{print $1}')"
echo ""
echo " Notes for Jellyfin:"
echo "  - In Jellyfin's Playback settings, set Hardware acceleration to 'Intel QuickSync (QSV)'"
echo "    and point it at /dev/dri/renderD128."
echo "  - When you add the Jellyfin container in CasaOS, map /dev/dri into the container"
echo "    (device mapping), not just a volume mount."
echo "  - If /dev/dri wasn't found above, reboot once and re-run 'vainfo' to confirm."
echo "  - Group membership changes for '$TARGET_USER' require logging out/in (or a reboot)"
echo "    to take effect."
echo "=============================================================================="
