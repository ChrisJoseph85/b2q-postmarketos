# b2q-postmarketos

Samsung Galaxy Z Flip3 5G (`b2q`, SM-F711B, SM8350) running **mainline Linux + Ubuntu 24.04.3 LTS** (`@pmos`, with legacy Alpine kept as `@pmos-alpine-bak` rollback), plus **postmarketOS** `pmaports` packaging.

> **Personal use only.** This work was produced with generative-AI tools and is **not** intended for contribution to Nura/postmarketOS, whose AI policy forbids AI-created contributions. It is kept for running and updating the device ourselves.

This repository is the consolidated, cleaned-up source of truth from the whole bring-up effort: kernel support, board device trees, working kernel config, boot/initramfs tooling, and the postmarketOS `pmaports` packages.

## Device

| | |
|---|---|
| Model | Samsung Galaxy Z Flip3 5G (SM-F711B) |
| Codename | `b2q` / `samsung-b2q` |
| SoC | Qualcomm Snapdragon 888 (SM8350) |
| RAM | ~8 GB |
| Storage | UFS, 256 GB |
| Screen | Broken / unused — the phone runs headless |

## Current state (working)

- Boots mainline Linux `7.4.0-rc7` (upstream `d74658b96e25`) with the b2q DTS.
- USB gadget networking (`usb0`, NCM) + SSH: `ssh root@172.16.42.1` (host side `172.16.42.2/24`).
- Live rootfs: **Ubuntu 24.04.3 LTS** on `/dev/sda36` (btrfs `@pmos`, ~223 GiB); legacy Alpine Linux 3.25 kept untouched in `@pmos-alpine-bak` for rollback.
- Wi-Fi (`ath11k_pci`, QCA6390, MAC pinned, mDNS `samsung-b2q.local`), Bluetooth (`hci0`, QCA6390), battery/charger (80/70 limit), Docker, btrfs, screen-off GPIO hold.
- SSH hardened to key-only (`/etc/ssh/sshd_config.d/60-key-only.conf` on `/usr/sbin/sshd.pam`). VNC (`wayvnc`) and `waydroid` have been removed.
- Audio: DMIC microphone capture works (VA and TX back-ends, DMIC2/3, +20 dB, restored at boot by `b2q-mic-setup.service`). Speaker playback runs without error but is unresolved (only a hiss is heard) and is left muted. See [docs/STATUS.md](docs/STATUS.md).

ADSP remoteproc now starts and stays up. Open blocker: **speaker audio** - the CS35L41 amps output but no valid audio reaches them, so only a hiss is heard; the investigation was stopped and the speaker is left muted. Camera is in bring-up (drivers bind, MCLK is proven, but the IMX563 does not ACK). See [docs/STATUS.md](docs/STATUS.md).

Latest consolidated status (2026-12-21): microphone capture works and is persisted across reboot; Bluetooth works; VNC and `waydroid` removed; SSH is key-only with Wi-Fi MAC pinning and mDNS; `ausweisapp2` firewall rule removed; `ffmpeg`/`tmux`/`htop`/`lsblk` installed; DTS regulator voltages audited safe; local incremental kernel rebuild with `CONFIG_PSI=y` prepared. Speaker remains open/unresolved; camera MCLK and CCI bus are proven but the sensor and EEPROM do not respond; `reserved-memory` carveouts are intentionally left untouched. Details and evidence are in [docs/STATUS.md](docs/STATUS.md).

Not supported: fingerprint (Goodix GW36T1, proprietary TEE). Camera is in bring-up: drivers bind and MCLK/CCI are proven, but the IMX563 sensor and EEPROM do not ACK, so no frame has been captured.

## Repository layout

```
device/testing/device-samsung-b2q/   postmarketOS device package (APKBUILD, deviceinfo)
device/testing/linux-samsung-b2q/    postmarketOS kernel package (APKBUILD, config)
kernel/b2q-support.patch             all kernel changes vs. upstream d74658b96e25
kernel/charge-limit/                 follow-up charge-limit patches (unbuilt/untested)
kernel/config/arm64-b2q.config       working kernel .config
kernel/dts/                          b2q board device trees (also contained in the patch)
boot/build-images.sh                 assembles boot.img / vendor_boot.img / vbmeta
boot/initramfs/init                  first-stage init (USB gadget, modules, switch_root)
prebuilt/                            gpio_off, i2c_peek, max77705_muic_usb (source lost)
scripts/                             helper scripts (kexec test)
services/                            hardened Ubuntu hotspot & power-policy units/templates
tests/                               hardware test scripts (audio/, camera/, gps/)
docs/STATUS.md                       consolidated bring-up status and open issues
docs/                                audio/, boot/, camera/, ci/, gps/, oneflash/, power/, ram/
PACKAGING_PROMPT.md                  ready-to-paste prompt to finish postmarketOS packaging
```

## Build

Kernel (upstream base + patch + config):

```sh
git clone --depth 1 https://github.com/torvalds/linux
cd linux && git fetch --depth 1 origin d74658b96e25068f71203c4be3d2c2c827f8b10c && git checkout d74658b96e25
patch -p1 < ../b2q-postmarketos/kernel/b2q-support.patch
cp ../b2q-postmarketos/kernel/config/arm64-b2q.config .config
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j$(nproc) Image modules dtbs
```

Boot images (needs a built kernel tree in `~/flip3/scratch/out/kernel-build` and stock ramdisk in `~/flip3/scratch/firmware/stock_boot`):

```sh
./boot/build-images.sh
```

Flashing (phone in Download Mode):

```sh
heimdall flash --BOOT boot-b2q.img --VENDOR_BOOT vendor_boot-b2q.img
```

postmarketOS: see [PACKAGING_PROMPT.md](PACKAGING_PROMPT.md).
