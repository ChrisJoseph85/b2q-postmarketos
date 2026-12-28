# One-flash plan: modem/GNSS + compatible RAM reclaims

Device: Samsung Galaxy Z Flip3 5G (`b2q`, SM-F711B, SM8350), postmarketOS/Alpine.
Status: **prepared, nothing flashed.** Host-only work; the phone was not
contacted. Companion inputs: [../gps/PHASE2.md](../gps/PHASE2.md),
[../ram/AUDIT.md](../ram/AUDIT.md), [../ram/UNPROVEN-RESEARCH.md](../ram/UNPROVEN-RESEARCH.md),
[../STATUS.md](../STATUS.md).

---

## 1. The patch set (what and why)

The modem DTB needs its **246 MiB** carveout at `0x8b800000` (exactly the span
of the real `modem.mdt` ELF segments, `0x8b800000`-`0x9ae00000`). Everything
kept below is disjoint from it, from the camera/rmtfs regions and from the
sensor (SLPI) stack.

| # | Reclaim | Source patch | Gain | Why it is compatible here |
|---|---|---|---|---|
| 1 | CDSP/NPU carveout `memory@89700000` | `kernel/ram/0001` | 30 MiB | `&cdsp` disabled; region is `0x89700000`-`0x8affffff`, below the modem at `0x8b800000`. |
| 2 | venus video carveout(s) `memory@85700000`, `pil_video_region@9bd00000` | `kernel/ram/0003` | 5 MiB | `&iris` disabled; `0x9bd00000` is above the modem end `0x9ae00000`. |
| 3 | CVP carveout(s) `memory@85c00000`, `pil_cvp_region@9c200000` | `kernel/ram/0004` | 5 MiB | No CVP driver; above the modem. |
| 4 | IPA fw/GSI + GPU zap `memory@8b500000`, `@8b510000`, `@8b51a000` | `kernel/ram/0006` | 112 KiB | `&ipa`/`&gpu` disabled; ends at `0x8b51bfff`, below the modem. |
| 5 | `cdsp_secure_heap` excess: 70 MiB -> 6 MiB | `kernel/ram/unproven/0001` | 64 MiB | Stock b2q firmware keeps only 6 MiB (stock DTBO fragment@149; stock `/proc/iomem` shows `0x81200000`-`0x851fffff` as System RAM). Not modem-related. |
| 6 | `removed_mem` excess: 104 MiB -> 94 MiB | `kernel/ram/unproven/0002` | 10 MiB | Stock b2q FDT keeps 94 MiB (fragment@170) and stock Linux uses `0xde600000`-`0xdf6fffff` as System RAM. The 94 MiB core stays reserved. |
| | **Total** | | **114.109375 MiB = 116,848 KiB** | |

**Deliberately excluded**

| Patch | Region | Why not now |
|---|---|---|
| `kernel/ram/0002` (SLPI) | `memory@88200000`, `pil_slpi_region@9c700000` | SLPI is the sensor DSP; sensor/camera bring-up is in progress and must re-add it. |
| `kernel/ram/0005` (camera) | `memory@85200000`, `pil_camera_region@9b800000` | Camera bring-up in progress; the camera region also overlaps `rmtfs_mem@9b800000`, which the modem needs. |
| modem carveout itself | `memory@8b800000` | Required by MPSS/GNSS. |

All six chosen regions are disjoint from each other and from the modem
carveout, so the gains add up exactly. Verified on the compiled DTB: the
reserved-memory union is **805.476562 MiB** (919.585938 MiB with the modem
DTB alone, 673.585938 MiB on the current default DTB), a delta of exactly
114.109375 MiB.

### Safety: no auto-boot of MPSS

`&mpss` gets `qcom,auto-boot = <0>`. In this kernel
(`drivers/remoteproc/qcom_q6v5_pas.c`) `sm8350-mpss-pas` uses
`mpss_resource_init`, which already has `.auto_boot = false`; the property is
an explicit marker of the requirement (mainline does not parse it). MPSS is
therefore never started at probe: it is started by hand
(`services/modem/mpss-start.sh`) only after SSH is up. If a PAS auth/reset
resets the SoC, the next boot does **not** retry the modem - no bootloop.

---

## 2. Images

Staged in `/home/cj/flip3-scratch/out/b2q-pmos/oneflash/` (existing
known-good images were not overwritten):

| File | SHA-256 | Note |
|---|---|---|
| `vendor_boot-oneflash.img` | `5ea74585a4773e20dfaee75dea7d6f239354e044d8258053f6e249d73b50138f` | **the only image that must be flashed**; header v3, embeds `oneflash.dtb` |
| `boot-oneflash.img` | `ef0033ff38e59f4f6e54cf6482dfa3dbb1ea1f2e4edd7a1a876d939a283170d8` | byte-identical to the current known-good `boot-b2q.img` (DTB lives in vendor_boot); staged for pairing, **not** needed |
| `oneflash.dtb` | `0631c10c7bb553a866e35026df4255c09514786c2236bb6b45b10dd0b24b7e5d` | the compiled combined DT |
| `rollback/vendor_boot-b2q.img` | `826ae3c27657b695804c256b6d3219d073adbd7021edad9d31431adaec7abaf6` | known-good rollback (same as `/home/cj/flip3-backups/`) |
| `rollback/boot-b2q.img` | `ef0033ff38e59f4f6e54cf6482dfa3dbb1ea1f2e4edd7a1a876d939a283170d8` | known-good rollback |
| `rollback/vbmeta-disabled.img` | `c249f529f7020f60ae9a4b29b177d1c54d08578e182f061dfb54f09f429683ef` | only if vbmeta must be reflashed |

DTB contents verified with `dtc`: modem node `memory@8b800000` =
`0xf600000`; `mpss` `status = "okay"`, `memory-region` phandle,
`firmware-name = "qcom/sm8350/modem.mdt"`, `qcom,auto-boot = <0x0>`;
`cdsp_secure_heap` = 6 MiB; `removed_mem` = 94 MiB; CDSP/video/CVP/IPA/GPU
nodes absent; SLPI, camera and rmtfs nodes still present.

`vendor_boot-oneflash.img` was unpacked again and its embedded DTB and vendor
ramdisk compared byte-for-byte with the inputs (`cmp`: OK).

---

## 3. Reproducing the build

Source DTS: `kernel/dts/sm8350-samsung-b2q-oneflash.dts` (includes
`-full.dts` and `-modem.dtsi`, then the six reclaims and `qcom,auto-boot`).
Built in `/tmp/opencode/oneflash/` from a private copy of the mainline qcom
DTS directory and `include/dt-bindings` (no shared-tree writes, no kernel
build needed - the kernel is unchanged):

```sh
cpp -nostdinc -I include -I dts-src -undef -D__DTS__ -x assembler-with-cpp \
    dts-src/sm8350-samsung-b2q-oneflash.dts -o work/oneflash.pp.dts
dtc -I dts -O dtb -o out/oneflash.dtb work/oneflash.pp.dts
mkbootimg --header_version 3 --vendor_boot out/vendor_boot-oneflash.img \
    --vendor_ramdisk <stock unpacked vendor_ramdisk> --dtb out/oneflash.dtb \
    --vendor_cmdline "console=ttyGS0 loglevel=7 panic=-1 arm-smmu.disable_bypass=0" \
    --board SRPUC03A018 --pagesize 4096 --base 0x00000000 \
    --kernel_offset 0x00008000 --ramdisk_offset 0x02000000 \
    --tags_offset 0x01e00000 --dtb_offset 0x01f00000
```

Note: the private build used the repo DTS (without today's in-progress
`sm8350-samsung-b2q-camera.dtsi`), deliberately - camera is out of scope.

---

## 4. The one Download Mode session

### 4.1 Flash

Phone in Download Mode, connected by USB:

```sh
heimdall detect
heimdall print-pit --no-reboot | head        # optional sanity check
heimdall flash --VENDOR_BOOT /home/cj/flip3-scratch/out/b2q-pmos/oneflash/vendor_boot-oneflash.img
```

Only `VENDOR_BOOT` is written. Do **not** flash `boot`, `vbmeta`, `dtbo` or
any other partition: `boot-oneflash.img` is identical to what is already
there and the DTB lives only in `vendor_boot`.

### 4.2 Rollback (if it does not boot)

Re-enter Download Mode and flash the known-good image:

```sh
heimdall flash --VENDOR_BOOT /home/cj/flip3-scratch/out/b2q-pmos/oneflash/rollback/vendor_boot-b2q.img
```

If even that fails, add the boot and vbmeta rollback images:

```sh
heimdall flash \
  --BOOT /home/cj/flip3-scratch/out/b2q-pmos/oneflash/rollback/boot-b2q.img \
  --VENDOR_BOOT /home/cj/flip3-scratch/out/b2q-pmos/oneflash/rollback/vendor_boot-b2q.img \
  --VBMETA /home/cj/flip3-scratch/out/b2q-pmos/oneflash/rollback/vbmeta-disabled.img
```

A bad DTB can only make Linux crash or loop: XBL/TZ/hypervisor do not read
it. The rollback is a normal reflash (or the previous slot), never a brick.

---

## 5. Post-flash test procedure (on the phone)

Run the RAM checks **first** (they are independent of the modem), then bring
MPSS up **last** (the only step that can reset the SoC).

### 5.1 Boot and reach the phone

```sh
# host
lsusb                      # gadget enumerates
ip -br addr                # usb0/usbN
ssh -o ConnectTimeout=10 root@172.16.42.1
```

Liveness = USB gadget (ACM console + NCM) enumerating. `panic=-1` means a
panic hangs instead of rebooting; "no USB after ~60 s" is the failure
signature.

### 5.2 RAM checks (before anything modem-related)

```sh
grep MemTotal /proc/meminfo
# expected: 7219132 kB   (7354188 - 251904 modem + 116848 reclaims)
# acceptable window: ~7216000-7222000 kB (page rounding)

journalctl -k | grep "OF: reserved mem"
# must NOT list 0x89700000, 0x85700000, 0x9bd00000, 0x85c00000,
# 0x9c200000, 0x8b500000, 0x8b510000, 0x8b51a000
# must show cdsp_secure_heap as 6 MiB and removed_mem as 94 MiB
# must show pil_modem_mem 0x8b800000 as 246 MiB

cat /proc/iomem | grep -E "89700000|85700000|85c00000|8b5[0-1]|80c00000|d8800000"
# reclaimed ranges are System RAM; removed_mem starts at d8800000 for 94 MiB

dmesg | grep -iE "panic|Oops|Unable to handle|BUG:"
```

Exercise the reclaimed memory:

```sh
stress-ng --vm 1 --vm-bytes 1G --timeout 60s    # or: memtester 1G 1
grep MemAvailable /proc/meminfo
dmesg | tail -30
```

Re-check the subsystems that matter: SSH, Wi-Fi (`ip link`), Bluetooth
(`hciconfig`/`bluetoothctl`), audio playback, charger/battery. A firmware
that still owned a reclaimed region would show up as a sudden SoC reset.

### 5.3 Install the modem firmware and helpers (once)

```sh
# host; firmware is staged under /home/cj/b2q-postmarketos/firmware/modem/
ssh root@172.16.42.1 'mkdir -p /usr/lib/firmware/qcom/sm8350'
scp firmware/modem/modem.mdt firmware/modem/modem.b* \
    root@172.16.42.1:/usr/lib/firmware/qcom/sm8350/
scp services/modem/mpss-start.sh root@172.16.42.1:/usr/local/bin/
# rmtfs package + rmtfs.service/rmtfs.default per docs/gps/PHASE2.md §5
```

### 5.4 Start rmtfs, then MPSS by hand, watching dmesg

Second SSH session first: `ssh root@172.16.42.1 dmesg -w`.

```sh
ssh root@172.16.42.1
modprobe qrtr qrtr-smd rmtfs_mem qcom_q6v5_pas
ls -l /dev/qcom_rmtfs_mem*             # rmtfs_mem nodes exist
systemctl start rmtfs                 # once installed
rmtfs --help                          # confirm flags for 1.3
sh /usr/local/bin/mpss-start.sh        # writes "start" to the modem remoteproc
cat /sys/class/remoteproc/remoteproc*/name /sys/class/remoteproc/remoteproc*/state
```

Expected order of progress with `tests/gps/test_gps.sh`:

```sh
ssh root@172.16.42.1 'sh -s' < tests/gps/test_gps.sh
```

1. **A1** PASS - firmware present.
2. **A2/A3** PASS - a remoteproc named `modem`, state `running`. This is the
   first place a PAS/TrustZone reset could happen.
3. **B2** PASS - an `IPCRTR` channel under `4080000.remoteproc`.
4. **B3** PASS - rmtfs daemon + shared-memory device.
5. **D1** meaningful once `qmicli` is installed:
   `qmicli -d qrtr://0 --loc-start --loc-get-position-report --loc-timeout=30`.
6. **C1** (`/dev/gnss*`) may legitimately stay FAIL - the QMI LOC path does
   not need the mainline GNSS char device.

**Stop condition:** if the phone resets during A3, MPSS hit the same class
of PAS/TrustZone reset as ADSP (`docs/STATUS.md`). Do not retry in a loop;
reflash the rollback `vendor_boot` if it will not boot.

---

## 6. Expected results

| Check | Expected |
|---|---|
| `MemTotal` | `7219132 kB` (was `7354188 kB`), i.e. -246 MiB modem +114.1 MiB reclaims |
| reserved-memory union | `805.476562 MiB` (was `673.585938 MiB`, 919.585938 with modem only) |
| modem remoteproc | registered, `offline` until `mpss-start.sh`, then `running` |
| RAM stability | 1 GiB allocation + 60 s stress with no reset, no Oops |
| GPS | A1/A2/A3/B1/B2/B3 PASS; D1 depends on `qmicli`; C1 may FAIL |

## 7. Risks

1. **PAS/TrustZone reset on MPSS start** - the main unknown, cannot be tested
   offline; mitigated by manual start only (no bootloop) and a ready rollback.
2. **Reclaimed RAM still owned by firmware** - mitigated by using only regions
   stock Linux itself uses as System RAM or whose driver is disabled, and by
   testing RAM before starting the modem.
3. **rmtfs vs camera overlap** remains (camera region kept, rmtfs kept);
   irrelevant while camera is off.
4. **rmtfs CLI flags** for the installed 1.3 are unverified offline.
