# b2q bring-up status (consolidated)

Consolidated from all bring-up threads: headless Linux on the Galaxy Z Flip3 (`b2q`, SM8350), Alpine rootfs, and postmarketOS packaging.

## Hardware / access

- Device: Samsung Galaxy Z Flip3 5G, `SM-F711B`, codename `b2q`, Snapdragon 888 (SM8350), 8 GB RAM, 256 GB UFS.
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
- ADSP remoteproc (`qcom_q6v5_pas`) starts and stays up (`remoteproc0` `running`); `q6afe-clocks`, `va_macro`, `tx_macro` and the LPASS pinmux bind.
- Microphone capture: VA macro DMIC (DMIC2/3) and the TX back-end capture non-zero samples at +20 dB, persisted by `b2q-mic-setup.service` (`/var/lib/alsa/b2q-mic.state`). `tests/audio/test_mic.sh` passes. Known gap: VA DEC0 channel is silent - see the 2026-12-20 section.
- Speaker playback route (`PRIMARY_MI2S_RX` → CS35L41 stereo amps) runs without error, but only a hiss is heard - **open/unresolved**, speaker left muted. See the 2026-12-20 section.
- Docker, openjdk21, chronyd, NetworkManager, pipewire/wireplumber.

## Root causes found (do not re-derive)

- **Late-clock SoC reset:** `dispcc_sm8250` leaves `disp_cc_mdss_*_clk_src` in the clock orphan list with unpowered MMIO; any late clock registration can cause a synchronous external abort. Keep `blacklist dispcc_sm8250` in `/etc/modprobe.d/blacklist-lpass-debug.conf`.
- **Silent DMIC:** PM8350C LDO12 (`vreg_l12c_1p8`, 1.8 V) must be `regulator-always-on`/`boot-on` (matches stock DTBO `fragment@207`). Without it the DMICs output constant zero.
- **CS35L41 probe failure:** needs `cirrus,boost-ind-nanohenry = <1000>` and `cirrus,boost-cap-microfarad = <15>`.
- **VA macro clocks:** use `LPASS_CLK_ID_VA_CORE_MCLK`, `qcom,dmic-sample-rate = <2400000>`, `vdd-micb-supply = <&vreg_s10b_1p8>`, `input-enable` on DMIC data pins.
- **Bluetooth QCA6390:** force operational speed 3 Mbps, keep IBS disabled for QCA6390, and set a fallback BD address when the DT one is missing (`drivers/bluetooth/hci_qca.c`).

## Open issues

1. **ADSP remoteproc: starts and stays up now.** The historical "`modprobe qcom_q6v5_pas` → hard SoC reset" did not reproduce in the current state (`docs/audio/MIC-E1-RESULTS.md`: loading `q6afe-clocks`, the macros and the LPASS pinmux all completed with 0 resets). The `pil_adsp_mem` overlap analysis below remains the record of the historical reset; it is no longer a reproducible blocker.
   - Historical evidence: stock `pil_adsp_mem` = `0x86100000`, size `0x2100000` (33 MiB). Current mainline DTS = `0x85200000`, size `0x3000000` (48 MiB), overlapping stock `pil_camera_mem` `0x85200000`, `pil_video_mem` `0x85700000`, `pil_cvp_mem` `0x85c00000`. `adsp.mdt` ELF segments span `0x87300000`–`0x89a82000`.
2. **Speaker:** playback returns `rc=0` but only a hiss is audible at 60-80% volume; the CS35L41 amps output but no valid audio reaches them. Investigation was stopped by the user; speaker is left muted (route off, Analog PCM 0). **Open/unresolved** - see the 2026-12-20 section.
3. **Camera:** bring-up in progress - see the 2026-12-20 section. CAMSS, camcc, CCI and S2MPB02 bind, MCLK is proven on, but the IMX563 does not ACK at any address and no frame has been captured. Stock camera blobs are preserved outside this repo.
4. **Fingerprint:** Goodix GW36T1, no mainline driver (proprietary TEE/TA).
5. **postmarketOS packaging:** package drafts exist; `pmbootstrap` build not yet completed. See `PACKAGING_PROMPT.md`.
6. **Prebuilt initramfs tools:** `gpio_off`, `i2c_peek`, `max77705_muic_usb` source files were lost; only binaries are kept in `prebuilt/`. Recover or rewrite them if they need changes.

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

## 2026-12-20 session

Per-subsystem results from today's bring-up. The phone was reachable early, then off the USB bus; everything after that was host-only. Source reports are under `docs/audio/`, `docs/camera/`, `docs/gps/`, `docs/ram/`, `docs/power/`, `docs/ci/` and `docs/boot/`.

### Audio

- **Speaker: WORKS** - card 0, full-volume tone played.
- **Bluetooth: WORKS** - QCA firmware loaded, `hci0` up.
- **Microphone: BLOCKED.** Loading `q6afe-clocks` (`q6afecc`) hard-resets the SoC. `q6dsp_clock_dev_probe()` itself does no MMIO and no APR traffic; the reset coincides with the three consumers that were deferred on it probing: `33c0000.pinctrl`, `3370000.codec` (VA macro) and `3220000.codec` (TX macro).
  - Top hypothesis (H1, medium-high): the deferred consumers' APR clock-set message (`AFE_PARAM_ID_CLOCK_SET`) / LPASS core vote makes the stock ADSP firmware fault; the `qcom_q6v5_pas` recovery path then calls `qcom_scm_pas_auth_and_reset()`, which is known to hard-reset this phone. Runner-up (H2, medium): an LPASS MMIO access hangs and the PMIC watchdog resets.
  - **E1 experiment queued** (needs one known reset): max console loglevel + pmsg breadcrumbs, load `q6afecc` once, read `/sys/fs/pstore` after reboot. No experiments were run yet. Details: `docs/audio/MIC-ANALYSIS.md`.

### Camera

- **CAMSS, camcc, CCI and S2MPB02 bind on the live phone** through runtime DT overlays (`of_overlay_fdt_apply()` via `dtbo-loader`; this kernel has no configfs overlay interface). `camcc-sm8350` registered 119 clocks; `qcom-camss` created `/dev/media0`, 18 subdevs and 9 video nodes; `i2c-qcom-cci` created `i2c-0`..`i2c-3`; S2MPB02 registered the four IMX563 rails.
- **Harness: 6 PASS / 0 FAIL / 2 SKIP** (clean phone: 0 PASS / 7 FAIL / 1 SKIP). The two SKIPs are `media-topology` and `main-capture` because v4l-utils could not be installed on the phone. `main-sensor-driver` PASS means the driver is bound, not that the sensor was identified.
- **IMX563 does not ACK yet.** The CCI read of chip-ID register `0x0016` returns NACK (`-ENXIO`). The 7-bit address `0x1a` is still an inference: the vendor DTBO has no sensor address and the HAL module blobs carry 0. The rails were proven enabled at the right voltages (LDO3/6/8/14 = `0xa8`/`0xb0`/`0xb0`/`0xd8`). MCLK0 pinmux was missing and was added; the MCLK power-domain fix (patch 0010: `power-domains = <&camcc CAM_CC_TITAN_TOP_GDSC>` on `sensor@1a`) is prepared and compiled but not applied.
- **No frame was captured.** Next step: run `kernel/camera/runtime/camera-bringup.sh` when the phone is back; it scans CCI0 master 0, reads `0x0016`, runs the harness, and logs to `/tmp/opencode/camera-next.log`.

### GPS/GNSS

- Inventory done: GNSS is served by the modem firmware (MPSS) and reached via QMI LOC over QRTR; mainline has no Qualcomm LOC driver. The b2q DTS deliberately reclaims the 256 MiB modem carveout, so restoring GPS means giving that memory back.
- **Harness `tests/gps/test_gps.sh`: 1 PASS / 5 FAIL / 2 SKIP** on the current phone.
- Prepared: an opt-in modem DTB (`sm8350-samsung-b2q-modem.dtb`) with a 246 MiB carveout (exactly the span of the real `modem.mdt` ELF segments, `0x8b800000`-`0x9ae00000`), the real modem firmware extracted read-only from `/dev/sda18` and staged with a manifest, plus rmtfs/QRTR notes and an MPSS start helper. **Testing needs one `vendor_boot` flash** (the DTB is embedded there). Nothing was flashed. The modem DTB costs ~240 MiB of RAM (`MemTotal` ~7,102,284 KiB).

### RAM

- Exact reconciliation: 8 GiB address window -> 8,117 MiB `/memory` (75 MiB bootloader holes) -> minus the 673.59 MiB reserved-memory union and 267,868 KiB of kernel/early allocations -> **`MemTotal` 7,354,188 KiB**, matching `/proc/meminfo`.
- Reclaimable, proven: **64.61 MiB with 6 patches** in `kernel/ram/` (CDSP 30, SLPI 22, video 5, CVP 5, camera 2.5, IPA/GPU 0.109 MiB), expected `MemTotal` 7,420,348 KiB. **A further 74 MiB with 2 patches** in `kernel/ram/unproven/` (64 MiB of `cdsp_secure_heap`, 10 MiB of `removed_mem`), backed by stock Linux's own System RAM map.
- Conflicts noted: the SLPI reclaim must be reverted for sensor bring-up; the camera region overlaps rmtfs at `0x9b800000` and must be resolved if camera is enabled; the modem/GPS DTB consumes the 246 MiB carveout.

### Power / charge limit

- Charge-limit v2 (`CHG_CNFG_00[0]` as the charge enable) logic was reviewed and is **sound**: bit 0 is the real enable, the mainline driver has no runtime path that re-sets it, and the daemon's 80/70 hysteresis is correct. The vendor driver's modes (0x5 charge, 0x4 buck-only) support this.
- Not yet proven on hardware: that clearing bit 0 actually stops battery current. An **A/B current test** is defined (Test A stop, Test B resume, battery `current_now` is the decisive criterion). Awaits Download Mode to flash v2.
- Caveat: `status`/`charge_type` still gate on `CHG_CNFG_09[7]` and are not valid pass criteria. See `docs/power/CHARGE-LIMIT-V2-REVIEW.md`.

### CI

- `build-permissive` failed because `olddefconfig` ran before the toolchain was installed. Fixed by moving "Install toolchain" ahead of the patch/config step (`654f5b8`). **Both jobs green**: run `50622944100`.

### Boot / no-flash test method

- **kexec hands off but the second kernel never runs** (8 attempts). The outgoing kernel logs `kexec_core: Starting new kernel` and `Bye!`, but the second kernel writes nothing to ramoops; the watchdog resets the SoC after ~32 s and the normal flashed system boots. No early second-kernel output, so the remaining hypotheses (EL2 entry, EFI-stub entry, inherited hardware state, purgatory) cannot be separated yet.
- **Runtime DT overlays are the working no-flash test method** - proved with a smoke-test overlay and the camera overlays, applied and removed cleanly with no reboot.

### Update - later results (final consolidation)

Newer reports since the first consolidation (`e3ea816`): `docs/audio/MIC-E1-RESULTS.md`, `MIC-CAPTURE.md`, `MIC-PERSIST.md`, `docs/camera/PHASE9-mclk-test.md`, `PHASE10-uw-front.md`, `ADDRESS-EVIDENCE.md`, `docs/oneflash/PLAN.md`. Where they contradict a line above, this block is the current answer.

#### Audio / microphone - CAPTURE NOW WORKS

- **The "`q6afe-clocks` hard-resets the SoC" result did not reproduce** (E1/E2, 0 resets, uptime continuous). With the ADSP up, `modprobe q6afe-clocks` completed: the ADSP answered the LPASS vote/devote (`Unknown cmd 0x100f6` is a benign devote response), the VA/TX MCLK `SET_PARAM` requests were accepted, and `33c0000.pinctrl`, `3370000.codec` (va_macro) and `3220000.codec` (tx_macro) all bound. H1/H2 are now ranked low; the historical reset is best explained by state (camera DTBO active or an older kernel). See `docs/audio/MIC-E1-RESULTS.md`.
- **The `-EIO` was an ALSA capture-read timeout, not an ADSP rejection.** The VA capture DAPM path was incomplete (`VA_AIF1_CAP Mixer DEC0` off), so the DMIC clock was never enabled, no data arrived, `snd_pcm_wait` timed out and returned `-EIO`. With the full route on, capture returns non-zero samples. Toggling only the mixer switch flips between `-EIO` and success - the cause is proven.
- **Fix is userspace mixer state only** (no driver change): `VA_AIF1_CAP Mixer DEC0/DEC1` on, `VA DECn MUX = VA_DMIC`, `VA DMIC MUX0/1 = DMIC2/3`, `VA_DEC* Volume = 104` (+20 dB, ~10x signal), FE `MultiMedia1 Mixer VA_CODEC_DMA_TX_0` on.
- **Persistence works:** `b2q-mic-setup.service` (enabled, `multi-user.target`, after `alsa-restore`) waits for the ADSP, `modprobe`s `q6afe-clocks` (the blacklist is untouched), waits for deferred probes to drain, re-probes card 0 if the VA/TX controls are missing, then `alsactl -f /var/lib/alsa/b2q-mic.state restore` and re-applies the route. Saved state is in `kernel/audio/asound.state`. `alsa-restore.service` is a no-op for the mic (an `alsactl` path quirk on `/var/lib/alsa/asound.state` on this btrfs rootfs - it works with `/var/lib/alsa/b2q-mic.state`).
- **`tests/audio/test_mic.sh` passes:** VA (`VA_CODEC_DMA_TX_0`) `rms=203.4` (later runs 203-313), TX (`TX_CODEC_DMA_TX_3`) `rms=65.9`. TX BE 3 works at 48/16 kHz; TX BE 0 fails `hw_params`, TX BE 1/2 fail.
- **Known gap - VA DEC0 is silent.** DEC0's path is fully on but channel 0 is all zeros; DEC1 (DMIC3) still delivers data, so capture works on one channel. Swapping the DMIC muxes proved the mic/data line is alive and DEC0 itself is the problem. A full `snd-sm8250` rebind did not restore it; `3370000.codec` cannot be unbound at runtime.
- **Known gap - `q6adm "Failed to close copp -22"`** when capture and playback share `MultiMedia1`; recovered by rebinding `snd-sm8250`.
- The saved state keeps the TX FE route **off** - with both VA and TX on `MultiMedia1`, capture succeeds but the channels mix.

#### Audio / speaker - OPEN, UNRESOLVED (supersedes "Speaker: WORKS")

- The playback path runs (`aplay` returns 0), but at 60-80% volume the user hears only a **hiss**. The CS35L41 amps output but no valid audio reaches them.
- The user stopped the investigation. The speaker is left **muted** (route off, Analog PCM 0). Root cause not found; do not record this as working.

#### Camera

- **MCLK0 is proven on in hardware** (closes the Phase 7 open question): `cam_cc_mclk0_clk_src` enabled at **19.2 MHz**, camcc MCLK0 branch `0xe018` = `0x1` (enabled, not halted), Titan top GDSC `0xc120` bit 31 = 1 (ON), GPIO100 muxed to `cam_mclk`. So the clock is not the blocker.
- **CCI0 master 0 (`cci0_i2c0` = `/dev/i2c-3`) is proven to be the IMX563's bus** - all 8 stock DTBO variants put `qcom,cam-sensor0` under `&cam_cci0` with `cci-master = 0`. Pins GPIO107/108, idle-high with pull-ups.
- **The IMX563 still NACKs at every address** (0x08..0x77 at 1 MHz and 400 kHz; address-only probes at 0x10/0x1a/0x20/0x34/0x36 all `-ENXIO`), with reset released, pulsed or asserted. No chip ID (`0x0563` expected) was ever read.
- **The rear-wide EEPROM also times out:** 0x50 on CCI1 master 1 (`/dev/i2c-6`), a different controller/pin pair, timed out on its powered bus. That points at module power/connection rather than a wrong sensor address.
- The sensor 7-bit address is **not carried in any preserved vendor artifact** (the module blob's `sensorSlaveAddress` has size 0; the HAL blob carries 0). Best candidate 0x1a, strongest alternative 0x10 - both unproven.
- **Harness with overlay + v4l-utils: 10 PASS / 1 FAIL / 0 SKIP** (the FAIL is `main-capture`: no sensor link). Clean phone: 0 PASS / 7 FAIL / 1 SKIP. `main-sensor-driver` PASS only means the driver is bound, not identified.
- **Next test:** the EEPROM at 0x50 on `/dev/i2c-6` (patch 0015 adds an at24 node), then check camera FPC seating and S2MPB02 LDO8/LDO3/LDO14 at the rear-wide connector.
- **IMX258 (rear ultra-wide) and IMX374 (front) drivers were written and compile cleanly** (host build, `KBUILD_MODPOST_WARN=1` because the tree has no `Module.symvers`); the S2MPB02 driver gained their rails; the DTB compiles. **Nothing was tested on the phone.** Patches 0011-0015. See `docs/camera/PHASE10-uw-front.md`.

#### Bluetooth / ADSP

- **Bluetooth: working** (`hci0` up, QCA6390 firmware loads). **ADSP: starts and stays up** (`remoteproc0` `running`, `devices_deferred` empty).

#### One-flash package (GPS + RAM)

- Prepared, nothing flashed: a single `vendor_boot` carrying the modem DTB and six compatible reclaims. **With the modem carveout, `MemTotal` is LOWER than without it - 7,219,132 KiB vs 7,354,188 KiB** (246 MiB modem carveout minus 114.1 MiB of reclaims). The earlier ~7,102,284 KiB figure was the modem DTB alone, before the reclaims. See `docs/oneflash/PLAN.md`.

#### Boot methods

- **kexec** hands off (outgoing kernel logs `kexec_core: Starting new kernel` / `Bye!`) but the second kernel never runs and the watchdog resets after ~32 s. **Runtime DT overlays remain the working no-flash method.**

### Update - 2026-12-21 (cleanup, hardening, audit)

- **Removed:** VNC (`wayvnc` purged, port `5900` closed), `waydroid` (24 packages purged), `/etc/nftables.d/50_ausweisapp2.nft` (TCP `24727`), and `esp32/` from this repository.
- **Installed:** `ffmpeg`, `tmux`, `htop`, and `lsblk` (fixes `boot-deploy`'s BusyBox `lsblk` warning).
- **Hardened:** SSH set to key-only via `/etc/ssh/sshd_config.d/60-key-only.conf` (daemon is `/usr/sbin/sshd.pam`, `UsePAM yes` kept). Wi-Fi MAC pinned with mDNS (`samsung-b2q.local`).
- **CA certs & updates:** 118/118 valid, `/etc/apk/repositories` switched to `https://`, weekly `b2q-ca-certs-update.timer` enabled, `boot-deploy` auto-flash fixed via `/etc/deviceinfo`.
- **DTS regulator audit:** All rails checked against upstream `sm8350-mtp.dts` / live `/sys/class/regulator/`; no `min > max`, no voltage faults. Two minor max diffs remain harmless (`vreg_s11b_0p95` `1.012 V` vs `1.000 V`, `vreg_s1c_1p86` `1.984 V` vs `1.952 V`).
- **Reserved-memory carveouts:** Intentionally left untouched (`sec_debug_rdx_bootdev`, `splash_region`, etc.).
- **Kernel:** Local incremental rebuild with `CONFIG_PSI=y` (no GitHub Actions push) in progress. Existing `.config` already includes `TRANSPARENT_HUGEPAGE=y`, `HUGETLBFS=y`, `KSM=y`, `ZRAM=m`, `IO_URING=y`, `CGROUPS=y`, `MEMCG=y`, `PREEMPT=y`, `QCOM_FASTRPC=m`, `VIDEO_QCOM_VENUS=m`, `DRM_MSM=m`.
- **Audio:** Live 1s mic capture verified (`arecord` 48 kHz S16_LE, `peak=13666`); speaker playback still untested/unresolved.
