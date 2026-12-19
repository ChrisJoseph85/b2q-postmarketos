# b2q bring-up status (consolidated)

Consolidated from all bring-up threads: headless Linux on the Galaxy Z Flip3 (`b2q`, SM8350), Alpine rootfs, postmarketOS packaging, and the ESP32 attention light.

## Hardware / access

- Device: Samsung Galaxy Z Flip3 5G, `SM-F711B`, codename `b2q`, Snapdragon 888 (SM8350), 8 GB RAM, 256 GB UFS, serial `R5CT62NNN2A`.
- Access: USB NCM gadget. Phone `172.16.42.1`, host `172.16.42.2/24` (`enp0s20f0u1u1i2`, name can change after reboot), `ssh root@172.16.42.1`.
- Rootfs: Alpine Linux 3.25 on `/dev/sda36`, btrfs, ~223 GiB, `compress=zstd,noatime`.
- Boot: `boot-b2q.img` → `/dev/sda19`, `vendor_boot-b2q.img` → `/dev/sda21`, `vbmeta-disabled.img`. Flash with `heimdall flash --BOOT ... --VENDOR_BOOT ...` in Download Mode.
- Kernel: mainline `7.4.0-rc7` (`d74658b96e25`) + local b2q changes, flavor `7.4.0-rc7-b2q-gd74658b96e25-dirty`.

## Working

- Mainline kernel boot, UFS root, btrfs, switch_root from initramfs.
- USB gadget (ACM console + NCM network), SSH.
- Wi-Fi: `ath11k_pci`, QCA6390 (`0000:01:00.0`, `0x17cb:0x1101`).
- Bluetooth: `hci0` `UP RUNNING`, BD address `02:00:00:5A:AD:01` (QCA6390 with `hci_qca` fixes).
- Battery/charger: `max77705-charger` + `max170xx_battery` (simple-battery from stock DTBO: 4.44 V float, 3200 mAh).
- Screen off: `gpio_off --off` holds display GPIOs 12/17/22 low on `f100000.pinctrl`.
- Speaker playback route (`PRIMARY_MI2S_RX` → CS35L41 stereo amps).
- Microphone capture: VA macro DMIC, DMIC2/3 at +20 dB, persisted with `alsactl store` + `/etc/local.d/alsa-restore.start`.
- Docker, headless sway + wayvnc, openjdk21, chronyd, NetworkManager, pipewire/wireplumber.
- ESP32 attention light and bandwidth LED (separate side project, `esp32/`).

## Root causes found (do not re-derive)

- **Late-clock SoC reset:** `dispcc_sm8250` leaves `disp_cc_mdss_*_clk_src` in the clock orphan list with unpowered MMIO; any late clock registration can cause a synchronous external abort. Keep `blacklist dispcc_sm8250` in `/etc/modprobe.d/blacklist-lpass-debug.conf`.
- **Silent DMIC:** PM8350C LDO12 (`vreg_l12c_1p8`, 1.8 V) must be `regulator-always-on`/`boot-on` (matches stock DTBO `fragment@207`). Without it the DMICs output constant zero.
- **CS35L41 probe failure:** needs `cirrus,boost-ind-nanohenry = <1000>` and `cirrus,boost-cap-microfarad = <15>`.
- **VA macro clocks:** use `LPASS_CLK_ID_VA_CORE_MCLK`, `qcom,dmic-sample-rate = <2400000>`, `vdd-micb-supply = <&vreg_s10b_1p8>`, `input-enable` on DMIC data pins.
- **Bluetooth QCA6390:** force operational speed 3 Mbps, keep IBS disabled for QCA6390, and set a fallback BD address when the DT one is missing (`drivers/bluetooth/hci_qca.c`).

## Open issues

1. **ADSP remoteproc resets the SoC.** `modprobe qcom_q6v5_pas` logs `Booting fw image qcom/sm8350/adsp.mdt` and then the phone hard-resets inside `qcom_scm_pas_auth_and_reset()` (no Linux panic, so `console-ramoops-0` cannot capture it).
   - Evidence: stock `pil_adsp_mem` = `0x86100000`, size `0x2100000` (33 MiB). Current mainline DTS = `0x85200000`, size `0x3000000` (48 MiB), overlapping stock `pil_camera_mem` `0x85200000`, `pil_video_mem` `0x85700000`, `pil_cvp_mem` `0x85c00000`. `adsp.mdt` ELF segments span `0x87300000`–`0x89a82000`.
   - Suggested next step: set `pil_adsp_mem` to the stock `0x86100000`/`0x2100000`, keep `&adsp` disabled at boot, and test with `modprobe` while watching `dmesg`/`ramoops`.
2. **Camera:** blocked on missing mainline SM8350 CAMSS (`camcc-sm8350`, `qcom,sm8350-camss`) and `s2mpb02`. Stock camera blobs are preserved outside this repo.
3. **Fingerprint:** Goodix GW36T1, no mainline driver (proprietary TEE/TA).
4. **postmarketOS packaging:** package drafts exist; `pmbootstrap` build not yet completed. See `PACKAGING_PROMPT.md`.
5. **Prebuilt initramfs tools:** `gpio_off`, `i2c_peek`, `max77705_muic_usb` source files were lost; only binaries are kept in `prebuilt/`. Recover or rewrite them if they need changes.

## postmarketOS boot: root cause found (2026-12-19)

- **Symptom:** after flashing pmOS boot/vendor_boot, the phone rebooted instantly, no USB enumeration.
- **Root cause:** `/init_2nd.sh` in the pmOS initramfs was mode `644`, while `/init` is `755`. `init.sh` runs `exec /init_2nd.sh`, which fails with `EACCES`; PID 1 exits with code 126 and the kernel panics (`Attempted to kill init! exitcode=0x00007e00`).
- **How it was found:** `pstore`/`ramoops` (`/var/lib/systemd/pstore/console-ramoops-0` after booting the working hybrid image) contains the full panic log from the failed boot.
- **Fix:** `chmod 755 /usr/share/initramfs/init_2nd.sh` (it is packaged 644), then `mkinitfs -d /boot`. Verified the regenerated vendor_boot ramdisk now has `init` and `init_2nd.sh` at `755` with a valid `#!/bin/busybox ash` shebang.
- Earlier attempts also showed the pmOS initramfs needed the b2q modules (`phy-qcom-qmp-combo`, `gpi`, `i2c-qcom-geni`, `btrfs` + deps) and `pmos.root=/dev/sda36 pmos.rootfsopts=subvol=@pmos`; those are already in the current image (`/etc/mkinitfs/modules-extra/b2q`, `/etc/deviceinfo`, `/etc/fstab`).
- Prepared native boot images: `/home/cj/flip3-scratch/out/b2q-pmos/native-fixed/{boot.img,vendor_boot.img}` (proven 45 MB kernel + fixed pmOS initramfs). Not yet flashed.

## Boot/initramfs notes

- `init` loads `gpi pwrseq-qcom-wcn pci-pwrctrl-pwrseq i2c-qcom-geni phy-qcom-qmp-combo qrtr-mhi qrtr-smd ath11k_pci hci_uart btrfs`, starts `gpio_off --off`, sets up the ACM+NCM gadget, configures `usb0` as `172.16.42.1/24`, and `switch_root`s to `/dev/sda36`.
- `build-images.sh` patches `Image` `text_offset` to `0x80000` and embeds the DTB in `vendor_boot` (header v3).
- CMDLINE: `console=ttyGS0 loglevel=7 panic=-1 arm-smmu.disable_bypass=0`.
- `ramoops@f0b00000` is configured with console/pmsg/ftrace records.
