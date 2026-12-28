# b2q RAM audit - where the 8 GB goes and what can be reclaimed

Device: Samsung Galaxy Z Flip3 5G (`b2q`, SM-F711B, SM8350, 8 GB LPDDR5)
Running: mainline `7.4.0-rc7-b2q-gd74658b96e25-dirty`, postmarketOS/Alpine
MemTotal: **7,354,188 kB** (7,181.8 MiB)

All evidence is read-only and local: the live FDT of the running phone
(`ssh root@172.16.42.1 'cat /sys/firmware/fdt'`, decompiled with `dtc`),
`/proc/iomem`, `/proc/meminfo`, `dmesg`, `/sys/kernel/debug/memblock/*`,
the DTS in `kernel/dts/`, the mainline tree in
`/home/cj/flip3-scratch/kernels/mainline-linux/`, and the stock firmware
DTS in `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/`.
Nothing was flashed, written to the phone or rebooted.

---

## 0. TL;DR

| Question | Answer |
|---|---|
| Physical RAM | 8 GiB in the address window `0x80000000-0x27fffffff` |
| Handed to Linux (`/memory`) | 8,311,808 KiB = 8,117 MiB (75 MiB is holes the bootloader removed) |
| Reserved-memory carve-outs (union) | **673.59 MiB** (40 DT nodes, 713.19 MiB of node sizes - 39.6 MiB is overlap) |
| Kernel + early allocations | ~261.6 MiB (kernel image, SWIOTLB, vmemmap, page tables, ...) |
| MemTotal today | 7,354,188 KiB = 7,181.8 MiB |
| **Reclaimable today, provably unused** | **64.61 MiB = 66,160 KiB** (6 opt-in patches) |
| MemTotal after all 6 patches | 7,420,348 KiB = 7,246.4 MiB |
| Hard ceiling if the *unproven* regions were ever proven safe | ~7,653 MiB (not recommended, see §8) |

Safest first patch: `0001-b2q-ram-reclaim-cdsp.patch` (+30 MiB, CDSP is
disabled and never boots).

---

## 1. How this was measured

| Evidence | Command / file |
|---|---|
| Live reserved-memory list, flags | `ls /proc/device-tree/reserved-memory/`, `od -An -tx1 .../reg`, presence of `no-map`/`reusable`/`compatible` |
| Kernel view of each carve-out | `dmesg \| grep "OF: reserved mem"` |
| Memory map / reservations | `cat /proc/iomem` |
| What the kernel itself reserved | `cat /sys/kernel/debug/memblock/{memory,reserved}` |
| Totals | `/proc/meminfo`, the `Memory:` line in `dmesg` |
| Owners / labels | `sm8350.dtsi` (mainline) reserved-memory block, `kernel/dts/*.dts*`, `stock_vendor_boot.dts`, `stock_dtbo0.dts` |
| Runtime users | `/sys/class/remoteproc/*`, `/sys/bus/rpmsg/devices/`, `lsmod`, `ps aux`, `/dev/fastrpc-adsp`, `/dev/qcom_rmtfs_mem1` |

Union / per-group figures were computed by parsing the decompiled live FDT
(`/tmp/opencode/ramaudit/*.py`, reproducible: `python3 reconcile.py`,
`python3 groups.py`).

---

## 2. Reconciliation: where the ~1 GB goes

### 2.1 Address space

| Item | Size | Evidence |
|---|---|---|
| Address window `0x80000000-0x27fffffff` | 8,192 MiB | `/memory/reg` |
| Hole `0xb9700000-0xb9cfffff` | -6 MiB | `/memory/reg` ranges |
| Hole `0xbbb00000-0xbfffffff` | -69 MiB | `/memory/reg` ranges |
| **`/memory` (memblock)** | **8,117 MiB = 8,311,808 KiB** | `dmesg`: `Memory: .../8311808K available` |

The two holes are ranges the Samsung bootloader removed from the memory node;
they are not described anywhere in the DT, so Linux cannot use or reclaim
them. The lower 2 GiB (`0x0-0x7fffffff`) is outside the RAM window entirely.

### 2.2 From memblock to MemTotal

```
 8,311,808 KiB  memory node total
-  689,752 KiB  reserved-memory carve-outs (673.59 MiB, union)
-  267,868 KiB  kernel and early allocations
= 7,354,188 KiB  MemTotal (matches /proc/meminfo exactly)
```

The 267,868 KiB "kernel + early" bucket, from `dmesg` and
`/sys/kernel/debug/memblock/reserved`:

| Item | Size | Evidence |
|---|---|---|
| Kernel image (code+rodata+rwdata+init+bss) | ~43.5 MiB | `dmesg`: `19136K kernel code, 5822K rwdata, 15316K rodata, 3584K init, 716K bss` |
| SWIOTLB | 64 MiB | `dmesg`: `software IO TLB: mapped [mem 0xfa000000-0xfe000000] (64MB)` |
| CMA | 32 MiB | `dmesg`: `cma: Reserved 32 MiB at 0xfe000000` (counted in MemTotal, listed for completeness) |
| vmemmap + linear-map page tables + misc early allocations | ~157 MiB | memblock `reserved` entries flagged `RSV_KERN` at `0x276268000-0x27effffff` (141.5 MiB) and `0x27f068000-0x27fffffff` (15.6 MiB); a `struct page` array for 8 GiB at 4 KiB pages is ~128 MiB by itself |

(The CMA row is counted inside MemTotal, which is why the row sum is ~3 MiB
above the bucket.)

These `RSV_KERN` ranges are allocated by the kernel itself (`memblock_alloc`
in early boot), are **not** in the device tree, and cannot be changed by
editing a DTS. SWIOTLB can be tuned from the kernel command line
(`swiotlb=`, `CONFIG_SWIOTLB_DYNAMIC`) and CMA with `cma=` - both are outside
the scope of this audit but are the only non-DT RAM knobs on the device.

---

## 3. Every carve-out, with owner and classification

Classification:

* **UNTOUCHABLE** - hypervisor, TZ/secure world, XBL or other firmware that is
  alive at runtime. Never remove.
* **NEEDED TODAY** - the running system uses it (via a driver or firmware
  channel).
* **UNUSED IN OUR CONFIG** - owned by a Linux-loaded remoteproc or driver that
  is disabled and does not run. Candidate for reclaim.
* **KEEP** - not proven unused, or holding state we still want. Kept per the
  "when in doubt, keep" rule, with the reason.

Table is in address order. Sizes are node sizes; where several nodes cover the
same range the overlap is noted. `nm` = `no-map`, `cmp` = `compatible`.

| # | Range | Size | DT node -> owner | Flags | Class | Evidence / why |
|---|---|---|---|---|---|---|
| 1 | `0x80000000` | 6.000 MiB | `memory@80000000` -> `hyp_mem` | nm | **UNTOUCHABLE** | Hypervisor image, resident. `sm8350.dtsi:424`, stock `stock_vendor_boot.dts:28`. |
| 2 | `0x80700000` | 1.375 MiB | `memory@80700000` -> `xbl_aop_mem` | nm | **UNTOUCHABLE** | XBL/AOP firmware. `sm8350.dtsi:429`. |
| 3 | `0x80860000` | 0.125 MiB | `memory@80860000` -> `cmd_db` | nm, cmp `qcom,cmd-db` | **NEEDED** | RPMh command DB, read by rpmh regulators/clock drivers. `sm8350.dtsi:434`. |
| 4 | `0x80880000` | 0.078 MiB | `memory@80880000` -> `reserved_xbl_uefi_log` | nm | **UNTOUCHABLE** | XBL UEFI log buffer. `sm8350.dtsi:440`. |
| 5 | `0x80900000` | 2.000 MiB | `smem@80900000` -> `smem` | nm, cmp `qcom,smem` | **NEEDED** | Shared memory for GLINK/QRTR/SMD; `qrtr_smd` and the ADSP GLINK channels run on it. `sm8350.dtsi:445`. |
| 6 | `0x80b00000` | 1.000 MiB | `memory@80b00000` -> `cpucp_fw_mem` | nm | **UNTOUCHABLE** | CPCP firmware (power/thermal). `sm8350.dtsi:452`. |
| 7 | `0x80c00000` | 70.000 MiB | `memory@80c00000` -> `cdsp_secure_heap` | nm | **KEEP** | Secure heap handed to TZ for the CDSP protected VM. Even with CDSP off it is TZ-owned memory; reuse could fault the secure world. `sm8350.dtsi:457`. |
| 8 | `0x85200000` | 48.000 MiB | `memory@86100000` -> `pil_adsp_mem` | nm | **NEEDED** | `remoteproc0 = adsp running`; audio (q6afe/q6asm, CS35L41, DMICs) works. `sm8350.dtsi:477`, overridden in `-full.dts:103`. Note: 48 MiB vs stock 33 MiB (`stock_vendor_boot.dts:89`) - do not shrink without an ADSP test cycle. |
| 9 | `0x89700000` | 30.000 MiB | `memory@89700000` -> `pil_cdsp_mem` | nm | **UNUSED** | `&cdsp` disabled, no CDSP remoteproc/rpmsg, only `/dev/fastrpc-adsp` exists. `sm8350.dtsi:487`, `:2509`. |
| 10 | `0x8b500000` | 0.062 MiB | `memory@8b500000` -> `pil_ipa_fw_mem` | nm | **UNUSED** | `&ipa` disabled (`sm8350.dtsi:1871`). |
| 11 | `0x8b510000` | 0.039 MiB | `memory@8b510000` -> `pil_ipa_gsi_mem` | nm | **UNUSED** | IPA GSI, `&ipa` disabled. |
| 12 | `0x8b51a000` | 0.008 MiB | `memory@8b51a000` -> `pil_gpu_mem` | nm | **UNUSED** | GPU zap shader, `&gpu` disabled (`sm8350.dtsi:2061`). |
| 13 | `0x8b51c000` | 1.000 MiB | `pil_spss_region@8b51c000` | nm | **KEEP** | SPSS (secure processor subsystem) copy from `-reserved.dtsi:61`. TZ-managed; overlaps #14. |
| 14 | `0x8b600000` | 1.000 MiB | `memory@8b600000` -> `pil_spss_mem` | nm | **KEEP** | SPSS, `sm8350.dtsi:507`. TZ-managed. |
| 15 | `0x9b800000` | 2.500 MiB | `memory@9b800000` -> `rmtfs_mem` | nm, cmp `qcom,rmtfs-mem` | **NEEDED** | `/dev/qcom_rmtfs_mem1` exists, `qcom,vmid = MSS_MSA`. Overlaps #16/#17. `sm8350.dtsi:517`. |
| 16 | `0x9b800000` | 5.000 MiB | `memory@85200000` -> `pil_camera_mem` | nm | **UNUSED** | Camera not supported (no CAMSS/camcc); `-full.dts:107` moved it onto #15. |
| 17 | `0x9b800000` | 5.000 MiB | `pil_camera_region@9b800000` | nm | **UNUSED** | Samsung copy, `-reserved.dtsi:66`, `stock_dtbo0.dts` fragment 147. |
| 18 | `0x9bd00000` | 5.000 MiB | `memory@85700000` -> `pil_video_mem` | nm | **UNUSED** | `&iris` (venus) disabled, no video decode. |
| 19 | `0x9bd00000` | 5.000 MiB | `pil_video_region@9bd00000` | nm | **UNUSED** | Samsung copy, `-reserved.dtsi:71`. |
| 20 | `0x9c200000` | 5.000 MiB | `memory@85c00000` -> `pil_cvp_mem` | nm | **UNUSED** | No CVP driver in this tree. |
| 21 | `0x9c200000` | 5.000 MiB | `pil_cvp_region@9c200000` | nm | **UNUSED** | Samsung copy, `-reserved.dtsi:76`. |
| 22 | `0x9c700000` | 22.000 MiB | `memory@88200000` -> `pil_slpi_mem` | nm | **UNUSED** | `&slpi` disabled, no sensor stack, no SLPI rpmsg channel. `sm8350.dtsi:482`. |
| 23 | `0x9c700000` | 22.000 MiB | `pil_slpi_region@9c700000` | nm | **UNUSED** | Samsung copy, `-reserved.dtsi:81`. |
| 24 | `0x9fb00000` | 0.004 MiB | `hdm_region@9fb00000` | nm | **KEEP** | Samsung HDM (hypervisor debug) mailbox, `-reserved.dtsi:29`. Tiny; TZ-adjacent. |
| 25 | `0xa0001000` | 0.004 MiB | `kaslr_region@a0001000` | nm | **KEEP** | KASLR seed for the bootloader. Tiny. |
| 26 | `0xb0100000` | 1.000 MiB | `tima_region@b0100000` | nm | **UNTOUCHABLE** | Samsung TIMA (TZ integrity), `-reserved.dtsi:14`. |
| 27 | `0xb0200000` | 2.000 MiB | `uh_heap_region@b0200000` | nm | **KEEP** | Samsung "uh" secure heap, `-reserved.dtsi:19`. TZ-adjacent, no proof of non-use. |
| 28 | `0xb0400000` | 20.000 MiB | `uh_guest_region@b0400000` | nm | **KEEP** | Samsung "uh" guest image, `-reserved.dtsi:24`. Same. |
| 29 | `0xd0000000` | 8.000 MiB | `memory@d0000000` -> `hyp_reserved_mem` | nm | **UNTOUCHABLE** | Hypervisor debug VM (`qheebsp_dbg_vm`), `sm8350.dtsi:526`, stock `:143`. |
| 30 | `0xd0800000` | 118.965 MiB | `memory@d0800000` -> `pil_trustedvm_mem` | nm | **UNTOUCHABLE** | Trusted VM image for TZ, `sm8350.dtsi:531`. |
| 31 | `0xd7ef7000` | 0.035 MiB | `memory@d7ef7000` -> `qrtr_shbuf` | nm | **NEEDED** | QRTR shared buffer, `sm8350.dtsi:536`. |
| 32 | `0xd7f00000` | 0.500 MiB | `memory@d7f00000` -> `chan0_shbuf` | nm | **NEEDED** | QRTR/neuron channel 0, `sm8350.dtsi:541`. |
| 33 | `0xd7f80000` | 0.500 MiB | `memory@d7f80000` -> `chan1_shbuf` | nm | **NEEDED** | QRTR/neuron channel 1, `sm8350.dtsi:546`. |
| 34 | `0xd8800000` | 104.000 MiB | `memory@d8800000` -> `removed_mem` | nm | **KEEP** | Bootloader-removed memory, owner unknown (stock reserves 120 MiB, `stock_dtbo0.dts` fragment 148 -> 0x7800000). No proof of non-use. `sm8350.dtsi:551`. |
| 35 | `0xe4000000` | 35.000 MiB | `splash_region@e4000000` | nm | **KEEP** | Continuous-splash framebuffer (`cont_splash_region`), written by the bootloader; MDSS may still scan it out. `stock_dtbo0.dts:12158`. |
| 36 | `0xe6300000` | 1.000 MiB | `dfps_data_region@e6300000` | nm | **KEEP** | Display DFPS data, `stock_dtbo0.dts:12167`. |
| 37 | `0xf0000000` | 9.000 MiB | `sec_debug_region@f0000000` | nm | **NEEDED** | Samsung `sec_log` area; ABL reads it on the next boot (documented in `b2q.dts:215`). |
| 38 | `0xf0900000` | 2.000 MiB | `ss_plog@f0900000` | nm | **NEEDED** | Samsung persistent log. |
| 39 | `0xf0b00000` | 1.000 MiB | `ramoops@f0b00000` | nm, cmp `ramoops` | **NEEDED** | pstore/ramoops crash log, the main debugging tool (`b2q.dts:221`, `STATUS.md`). |
| 40 | `0x100000000` | 173.000 MiB | `sec_debug_rdx_bootdev` | mapped, non-reusable (`no-ship` in stock) | **KEEP** | Samsung RDX debug-dump device. It is *mapped* (not `no-map`), so the kernel could technically use it, but nothing proves the bootloader is done with it. Largest single candidate for a future investigation, not for a patch today. |

**Union = 673.59 MiB.** Node sizes sum to 713.19 MiB because of the deliberate
duplicates (mainline + Samsung copies of camera/video/cvp/slpi/spss), see §4.

Per-class totals (indicative - overlapping nodes make per-class sums
non-additive):

| Class | Size |
|---|---|
| UNTOUCHABLE | ~136.4 MiB |
| NEEDED TODAY | ~65.7 MiB |
| KEEP (unproven / wanted) | ~406.8 MiB |
| UNUSED IN OUR CONFIG | ~104.1 MiB of node sizes, **64.6 MiB net reclaimable** (overlaps) |

---

## 4. Overlaps and DTS hygiene

The running DT contains several pairs that reserve the same bytes. They do no
harm (the union is what is reserved) but they make the numbers confusing and
they hide real collisions:

| Range | Nodes | Comment |
|---|---|---|
| `0x9b800000-0x9ba7ffff` | `rmtfs_mem`, `pil_camera_mem`, `pil_camera_region` | rmtfs is *inside* camera. This is why reclaiming camera yields 2.5 MiB, not 5. |
| `0x9bd00000-0x9c1fffff` | `pil_video_mem`, `pil_video_region` | mainline + Samsung copy |
| `0x9c200000-0x9c6fffff` | `pil_cvp_mem`, `pil_cvp_region` | mainline + Samsung copy |
| `0x9c700000-0x9dcfffff` | `pil_slpi_mem`, `pil_slpi_region` | mainline + Samsung copy |
| `0x8b600000-0x8b61bfff` | `pil_spss_mem`, `pil_spss_region` | mainline + Samsung copy |

`dmesg` prints `OF: reserved mem: OVERLAP DETECTED!` for each of these at
every boot. They are harmless, but if the camera is ever enabled the rmtfs
collision must be fixed first (move one of them).

---

## 5. Reclaim plan (opt-in patches)

`kernel/ram/` holds six patches against
`kernel/dts/sm8350-samsung-b2q-full.dts`, ordered by risk (lowest first).
Each deletes the reservation node(s) **and** the driver's `memory-region`
phandle, and adds a comment saying what to re-add.

| Patch | Region(s) | MemTotal gain | Risk |
|---|---|---|---|
| `0001-b2q-ram-reclaim-cdsp.patch` | `memory@89700000` (CDSP/NPU) | **+30 MiB (30,720 KiB)** | Lowest: `&cdsp` disabled, no CDSP rpmsg, no fastrpc-cdsp device. |
| `0002-b2q-ram-reclaim-slpi.patch` | `memory@88200000`, `pil_slpi_region@9c700000` (SLPI/sensors) | **+22 MiB (22,528 KiB)** | Low today; sensors need it back later. |
| `0003-b2q-ram-reclaim-video.patch` | `memory@85700000`, `pil_video_region@9bd00000` (venus) | **+5 MiB (5,120 KiB)** | Low: `&iris` disabled. |
| `0004-b2q-ram-reclaim-cvp.patch` | `memory@85c00000`, `pil_cvp_region@9c200000` (CVP) | **+5 MiB (5,120 KiB)** | Low: no CVP driver. |
| `0005-b2q-ram-reclaim-camera.patch` | `memory@85200000`, `pil_camera_region@9b800000` (camera) | **+2.5 MiB (2,560 KiB)** | Low: camera unsupported; rmtfs stays. |
| `0006-b2q-ram-reclaim-ipa-gpu.patch` | `memory@8b500000`, `memory@8b510000`, `memory@8b51a000` (IPA, GPU zap) | **+0.109 MiB (112 KiB)** | Low, tiny. |
| **Total** | | **+64.61 MiB (66,160 KiB)** | |

Expected MemTotal after all six: 7,354,188 + 66,160 = **7,420,348 KiB**.

The gains were verified by compiling the patched tree and comparing the
reserved-memory union of the resulting DTB with the live one:
673.586 MiB -> 608.977 MiB (delta 64.609 MiB).

These patches reclaim only memory owned by Linux-loaded subsystems that are
disabled. That is the same reasoning already used for the 256 MiB modem region
in `-full.dts:139-146` ("Reclaim 256 MiB pil_modem_mem; modem is unused"),
which has been booting fine.

---

## 6. Risk analysis and how to test

### 6.1 Why this cannot brick the phone

The DTB is consumed only by Linux (it lives in `vendor_boot`, header v3).
The bootloader, XBL, TZ and the hypervisor do not read it, so no patch can
change what the boot chain does - the worst case is a Linux crash or a
bootloop, both recoverable by re-flashing the known-good `boot-b2q.img` /
`vendor_boot-b2q.img` (or booting the previous slot image).

The real danger of deleting a reservation is *Linux writing over memory that
firmware is still using*. That is why the patches never touch hypervisor,
TZ/secure, XBL, AOP, SCM or SPSS regions, and why the unproven ones (§8) are
kept.

### 6.2 Per-patch risk

* **CDSP/SLPI/video/CVP/camera/IPA/GPU** - the only writer of these regions is
  the corresponding `qcom_q6v5_pas`/driver probe, and each driver is
  `disabled`. If a driver were ever enabled without its region, probe fails
  cleanly with `-ENOMEM`/`memory-region` lookup error - it does not corrupt
  anything. The patches also delete the `memory-region` phandle so this
  failure mode is explicit.
* The one caveat: SLPI is the sensor DSP. Reclaiming it today is fine, but
  sensor bring-up must re-add it.
* The camera region overlaps rmtfs; the patch keeps `rmtfs_mem`, so
  `/dev/qcom_rmtfs_mem1` is unaffected.

### 6.3 Bootloop / regression test procedure

1. Keep a known-good `boot-b2q.img` and `vendor_boot-b2q.img` on the host (and
   the current running pair) - rollback is a re-flash in Download Mode.
2. Apply **one** patch, rebuild `vendor_boot`, flash only that.
3. Liveness check: the USB gadget (ACM console + NCM `usb0`) enumerating is the
   signal that userspace started. `panic=-1` means a panic hangs instead of
   rebooting, so "no USB after ~60 s" is the failure signature.
4. Verify success on the phone:
   ```
   grep MemTotal /proc/meminfo                 # expect +30720 kB for P1
   dmesg | grep "OF: reserved mem"             # the region must be gone
   cat /proc/iomem                            # the range must be System RAM now
   dmesg | grep -iE "panic|Oops|Unable to handle"
   ```
5. Exercise the memory: the region is ordinary System RAM after the patch, so
   any allocation will touch it (e.g. `stress-ng --vm 1 --vm-bytes 1G`); a
   firmware still owning the region would show up as a sudden SoC reset (as
   with the old ADSP issue) - that is why each patch is one region, so the
   culprit is unambiguous.
6. Re-check the subsystems that matter: audio playback/record (ADSP), Wi-Fi
   (`ath11k_pci`), Bluetooth, battery, SSH.
7. Only then apply the next patch.

`ramoops` is configured, so if Linux panics the log survives in
`/var/lib/systemd/pstore/console-ramoops-0` on the next successful boot.

---

## 7. What stays reserved, and why

| Region | Size | Why it stays |
|---|---|---|
| Hypervisor + TZ/secure (`hyp_mem`, `hyp_reserved_mem`, `pil_trustedvm_mem`, `tima`, `uh_*`, `cdsp_secure_heap`, `spss`) | ~230 MiB | Resident firmware / secure world. Reusing this memory can fault the SoC - the only true brick risk. |
| XBL/AOP/CPCP/UEFI log | ~2.5 MiB | Firmware that already ran or runs in the background. |
| ADSP, SMEM, QRTR shbufs, cmd_db, rmtfs, ramoops, sec_debug, ss_plog | ~65.7 MiB | In use by the running system (audio, IPC, logs). |
| `sec_debug_rdx_bootdev` | 173 MiB | Mapped Samsung debug dump; not proven unused. |
| `removed_mem` | 104 MiB | Unknown bootloader owner. |
| `splash_region`, `dfps_data_region` | 36 MiB | Display/bootloader state. |
| Others (hdm, kaslr, spss, ...) | ~2 MiB | Tiny, TZ-adjacent. |

---

## 8. Realistic maximum usable RAM

| Scenario | MemTotal | Comment |
|---|---|---|
| Today | 7,181.8 MiB | |
| + the six safe patches | 7,246.4 MiB | Recommended. |
| + if `sec_debug_rdx_bootdev` (173 MiB), `removed_mem` (104 MiB) and `splash_region` (35 MiB) were proven unused | 7,558.4 MiB | Requires real evidence first (what writes RDX and removed_mem, whether MDSS scans the splash). Not a patch today. |
| Absolute ceiling (all non-secure carve-outs gone) | ~7,653 MiB | Excludes the 136.4 MiB of firmware/secure regions and the 75 MiB of memory-map holes and the ~261 MiB kernel overhead. |

The realistic answer is **~7.25 GiB usable**, of which 1 GB is inherently lost
to: 75 MiB address-map holes, ~136 MiB secure/hypervisor firmware, ~66 MiB
live firmware/IPC, ~262 MiB kernel image + vmemmap (128 MiB) + page tables +
SWIOTLB + CMA, and ~407 MiB of retained (partly unproven) carve-outs.
