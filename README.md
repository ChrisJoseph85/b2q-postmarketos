# b2q-postmarketos

Samsung Galaxy Z Flip3 5G (`b2q`, SM-F711B, SM8350) running **mainline Linux + Alpine**, packaged for **postmarketOS**.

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
- Alpine Linux 3.25 rootfs on `/dev/sda36` (btrfs, ~223 GiB).
- Wi-Fi (`ath11k_pci`, QCA6390), Bluetooth (`hci0`, QCA6390), battery/charger, Docker, btrfs, screen-off GPIO hold, headless VNC.
- Audio: speaker playback route and DMIC microphone capture (DMIC2/3, +20 dB, saved with `alsactl store`).

Open blocker: **ADSP remoteproc** (`qcom_q6v5_pas`) still triggers a hard SoC reset. Likely cause: `pil_adsp_mem` is `0x85200000`/48 MiB in the current DTS, overlapping the stock camera/video/CVP carve-outs; stock uses `0x86100000`/33 MiB. See [docs/STATUS.md](docs/STATUS.md).

Not supported: camera (no mainline SM8350 CAMSS), fingerprint (Goodix GW36T1, proprietary TEE).

## Repository layout

```
device/testing/device-samsung-b2q/   postmarketOS device package (APKBUILD, deviceinfo)
device/testing/linux-samsung-b2q/    postmarketOS kernel package (APKBUILD, config)
kernel/b2q-support.patch             all kernel changes vs. upstream d74658b96e25
kernel/config/arm64-b2q.config       working kernel .config
kernel/dts/                         b2q board device trees (also contained in the patch)
boot/build-images.sh                assembles boot.img / vendor_boot.img / vbmeta
boot/initramfs/init                 first-stage init (USB gadget, modules, switch_root)
prebuilt/                           gpio_off, i2c_peek, max77705_muic_usb (source lost)
esp32/                              attention-light firmware + host tools
docs/STATUS.md                      consolidated bring-up status and open issues
PACKAGING_PROMPT.md                 ready-to-paste prompt to finish postmarketOS packaging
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

Boot images (needs a built kernel tree in `~/flip3-scratch/out/kernel-build` and stock ramdisk in `~/flip3-scratch/firmware/stock_boot`):

```sh
./boot/build-images.sh
```

Flashing (phone in Download Mode):

```sh
heimdall flash --BOOT boot-b2q.img --VENDOR_BOOT vendor_boot-b2q.img
```

postmarketOS: see [PACKAGING_PROMPT.md](PACKAGING_PROMPT.md).
