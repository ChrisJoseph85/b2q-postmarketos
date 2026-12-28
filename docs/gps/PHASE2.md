# GPS/GNSS Phase 2 - modem bring-up prepared offline

Phase 2 prepares the whole modem/GNSS bring-up so it can be flashed and
tested later. **Nothing was flashed, no partition was written, the phone was
not rebooted, and nothing was copied to the phone.** The only phone access was
read-only: `dd` of the stock `modem` partition (`/dev/sda18`) over SSH, plus
read-only `/proc`, `/sys` and `dmesg` inspection.

Phase 1 inventory: [INVENTORY.md](INVENTORY.md).
Test harness: [../../tests/gps/test_gps.sh](../../tests/gps/test_gps.sh).

---

## 1. What is ready

| Item | Path | State |
|---|---|---|
| Opt-in modem DTSI | `kernel/dts/sm8350-samsung-b2q-modem.dtsi` | written, compiles |
| Opt-in board DTS | `kernel/dts/sm8350-samsung-b2q-modem.dts` | written, compiles to `sm8350-samsung-b2q-modem.dtb` |
| DT patch | `kernel/gps/0001-arm64-dts-qcom-b2q-opt-in-modem-gnss.patch` | `git apply --check` passes |
| Modem firmware | `firmware/modem/modem.mdt`, `modem.b00..b27`, `modemr.jsn`, `lahaina/qdsp6m.qdb` | staged, hashed in `firmware/modem/MANIFEST.md` |
| rmtfs unit + config | `services/rmtfs/` | staged |
| QRTR notes | `services/qrtr/README.md` | staged (no daemon needed) |
| MPSS start helper | `services/modem/mpss-start.{sh,service}` | staged, deliberately not enabled |
| Kernel config | `out/kernel-build/.config` | already has every needed option |

---

## 2. Evidence gathered in this phase

### 2.1 The stock modem partition really contains the modem firmware

`/dev/sda18` (GPT label `modem`, 335624 sectors = 164 MiB) is a FAT16
filesystem. Read-only extraction gives:

```
image/modem.mdt       8788
image/modem.b00..b08, b10..b15, b17..b27   (b09 and b16 are absent)
image/modemr.jsn       710
image/lahaina/qdsp6m.qdb  6156721
image/modem_pr/mcfg/...  (carrier config tree, not staged)
```

`modem.b09` and `modem.b16` are absent because those MDT segments have
zero file size - normal for Qualcomm split firmware.

### 2.2 The 246 MiB carveout is exact, not a guess

Parsing the ELF program headers of the real `modem.mdt`:

```
loadable segments = 27
min p_paddr       = 0x8b800000
max p_paddr+p_memsz = 0x9ae00000
span              = 0xf600000  (246.000 MiB)
```

That matches the stock DTBO value `0xf600000` ([INVENTORY] 1.2) and the stock
`vendor_boot` base `0x8b800000`. Consequences:

- 246 MiB is exactly sufficient. The region is tight (no slack).
- The 256 MiB value in `vendor_boot` would overlap the rmtfs shared-memory
  node at `0x9b800000` (`sm8350.dtsi`). The DTBO shrink exists for a reason.

`modemr.jsn` also lists a `gps` / `gps_service` provider, confirming that GNSS
is served by this modem image.

### 2.3 Mainline MPSS data matches the stock modem

`drivers/remoteproc/qcom_q6v5_pas.c`, `mpss_resource_init` (used by
`qcom,sm8350-mpss-pas`):

- default firmware name `modem.mdt`
- `pas_id = 4` (same as the stock `pil-tz-generic` `qcom,pas-id = <4>`)
- no MBA firmware on this SoC (and the modem partition has no `mba.mbn`)
- `auto_boot = false`, so MPSS stays offline until userspace writes `start`

### 2.4 QRTR needs no DT node

`net/qrtr/smd.c` is an rpmsg driver with `MODULE_ALIAS("rpmsg:IPCRTR")`. When
MPSS boots it announces an `IPCRTR` channel on the MPSS glink edge
(`4080000.remoteproc`) and the driver binds automatically. The stock
`qcom,modem_qrtr` / `glinkpkt` / `qrtr-haven` nodes are downstream
`glink_pkt` artifacts; the mainline `qrtr_shbuf` node is present but unused.

### 2.5 rmtfs exists in DT but overlaps the camera carveout

The live phone has `/dev/qcom_rmtfs_mem1` from `memory@9b800000`
(`qcom,rmtfs-mem`, client-id 1, vmid MSS_MSA). The b2q DTS also reserves
`pil_camera_region@9b800000` (0x500000) and moves `pil_camera_mem` there:

```
OF: reserved mem: 0x9b800000..0x9ba7ffff (2560 KiB) ... memory@9b800000
OF: reserved mem: 0x9b800000..0x9bcfffff (5120 KiB) ... memory@85200000
```

It works today only because the camera remoteproc is disabled. If camera is
ever enabled, one of the two regions must move. See `services/rmtfs/README.md`.

---

## 3. Device tree changes (opt-in)

The patch adds:

```
arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-modem.dtsi
arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-modem.dts
arch/arm64/boot/dts/qcom/Makefile   (+ one dtb line)
```

`sm8350-samsung-b2q-modem.dtsi` does exactly three things:

```dts
&reserved_memory {
	pil_modem_mem: memory@8b800000 {
		reg = <0x0 0x8b800000 0x0 0xf600000>;
		no-map;
	};
};

&mpss {
	status = "okay";
	firmware-name = "qcom/sm8350/modem.mdt";
	memory-region = <&pil_modem_mem>;
};
```

It re-declares `pil_modem_mem` because `sm8350-samsung-b2q-full.dts` deletes
`memory@8b800000`. The wrapper DTS includes `-full.dts` first, then the modem
DTSI.

**The default is unchanged.** `sm8350-samsung-b2q-full.dtb` still reclaims the
memory and keeps `&mpss` disabled. Verified by decompiling both DTBs:

| DTB | `memory@8b800000` | mpss |
|---|---|---|
| `sm8350-samsung-b2q-full.dtb` | absent | `status = "disabled"` |
| `sm8350-samsung-b2q-modem.dtb` | `0x8b800000`, `0xf600000` | `status = "okay"`, `memory-region`, `firmware-name = "qcom/sm8350/modem.mdt"` |

To use it without the wrapper, add at the **end** of `-full.dts`:

```dts
#include "sm8350-samsung-b2q-modem.dtsi"
```

(Including it earlier would let the `/delete-node/` in `-full.dts` remove it
again.)

---

## 4. Firmware staging

Staged in `firmware/modem/` (91 MB), extracted read-only from `/dev/sda18`.
`MANIFEST.md` lists every file with size, sha256 and its path inside the
partition.

Later, on the phone, they must be installed as:

```
/usr/lib/firmware/qcom/sm8350/modem.mdt
/usr/lib/firmware/qcom/sm8350/modem.b00 ... b27
/usr/lib/firmware/qcom/sm8350/modemr.jsn        (optional)
```

`qdsp6m.qdb` is staged under `firmware/modem/lahaina/` for completeness; the
mainline q6v5/PAS loader does not request it, so it is optional until proven
needed. The `modem_pr/mcfg` carrier tree is **not** staged - it is carrier
configuration, not needed for MPSS to boot.

The payloads are git-ignored (large binaries), the manifest is tracked.

---

## 5. Services

### rmtfs (required before MPSS starts)

`services/rmtfs/rmtfs.service` + `rmtfs.default`. The `rmtfs` package
(1.3-r0) is in the phone's package index but is **not installed** and its
`.apk` is not cached, so it cannot be installed without network access.
`rmtfs.default` intentionally hard-codes no flags: rmtfs 1.3 links libudev
and discovers `/dev/qcom_rmtfs_mem*` itself. Confirm the exact storage/EFS
flags with `rmtfs --help` on the phone before persisting EFS writes.

### QRTR

No daemon. `modprobe qrtr qrtr-smd`; the name service is in-kernel
(`net/qrtr/ns.c`). See `services/qrtr/README.md`.

### MPSS start

`services/modem/mpss-start.sh` finds the remoteproc whose `name` is `modem`
and writes `start` to its `state`. `mpss-start.service` exists but is
**not** meant to be enabled before MPSS is proven safe on b2q.

---

## 6. Kernel config check

`/home/cj/flip3-scratch/out/kernel-build/.config` already has everything:

```
CONFIG_QCOM_Q6V5_PAS=m        CONFIG_QCOM_Q6V5_COMMON=m
CONFIG_QCOM_Q6V5_MSS=m        CONFIG_QCOM_RPROC_COMMON=m
CONFIG_QCOM_PDR_HELPERS=m     CONFIG_QCOM_SYSMON=m
CONFIG_QCOM_MDT_LOADER=m      CONFIG_QCOM_PIL_INFO=m
CONFIG_QCOM_SCM=y            CONFIG_QCOM_SMEM=y
CONFIG_QCOM_SMP2P=y          CONFIG_QCOM_SMSM=y
CONFIG_RPMSG_QCOM_GLINK=y     CONFIG_RPMSG_QCOM_GLINK_SMEM=m
CONFIG_RPMSG_QCOM_SMD=y       CONFIG_QRTR=m
CONFIG_QRTR_SMD=m            CONFIG_QRTR_MHI=m
CONFIG_QCOM_RMTFS_MEM=m       CONFIG_GNSS=m
```

Nothing needs to be enabled or rebuilt in the kernel. The full kernel was
therefore not rebuilt.

---

## 7. Build results

Built in `/home/cj/flip3-scratch/out/kernel-build`:

```
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j4 \
     qcom/sm8350-samsung-b2q-full.dtb qcom/sm8350-samsung-b2q-modem.dtb
```

Both compile (`DTC arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-modem.dtb`).
No kernel or module rebuild was needed.

---

## 8. RAM tradeoff

The modem carveout costs **246 MiB**. Live `MemTotal` is `7354188 kB`; with the
modem DTB it becomes about `7102284 kB` (~240 MiB less, ~6.77 GiB instead of
~7.01 GiB). The default DTB keeps the memory as System RAM. The wrapper DTB is
opt-in precisely so this is a deliberate choice.

---

## 9. Exact later flash/test sequence

> **Not executed in this phase.** The current project constraints forbid
> flashing and writing to `boot`/`vendor_boot`. Steps 3+ require the user's
> explicit go-ahead. `build-images.sh` embeds the DTB in **vendor_boot**
> (header v3), so the modem DTB cannot be tested without updating
> `vendor_boot` (or preparing a DTBO overlay instead).

### 0. Preconditions / recovery

- Working `vendor_boot` backup: `/home/cj/flip3-backups/vendor_boot-b2q.img`
  (and stock `/home/cj/flip3-scratch/firmware/stock_boot/vendor_boot.img`).
- Working boot image: `/home/cj/flip3-backups/boot-b2q.img`.
- Charged battery, USB cable, `heimdall`, phone reachable as `root@172.16.42.1`.
- `ramoops` is already configured on this device.

### 1. Build the modem DTB

```sh
cd ~/flip3-scratch/out/kernel-build
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j4 \
     qcom/sm8350-samsung-b2q-modem.dtb
```

### 2. Package vendor_boot with the modem DTB

`boot/build-images.sh` now accepts a `DTB` override (kernel unchanged, so
`boot-b2q.img` does not need to be flashed):

```sh
cd ~/b2q-postmarketos
DTB=~/flip3-scratch/out/kernel-build/arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-modem.dtb \
  ./boot/build-images.sh
```

The script self-checks that the embedded DTB equals the built one.

### 3. Flash (ONLY with explicit approval)

Phone in Download Mode:

```sh
heimdall flash --VENDOR_BOOT ~/flip3-scratch/out/b2q/vendor_boot-b2q.img
```

Recovery if it does not boot: reflash
`/home/cj/flip3-backups/vendor_boot-b2q.img` the same way.

### 4. Install firmware + services on the phone rootfs

```sh
ssh root@172.16.42.1 'mkdir -p /usr/lib/firmware/qcom/sm8350'
scp firmware/modem/modem.mdt firmware/modem/modem.b* \
    root@172.16.42.1:/usr/lib/firmware/qcom/sm8350/
# later, once rmtfs is installed:
scp services/rmtfs/rmtfs.service root@172.16.42.1:/etc/systemd/system/
scp services/rmtfs/rmtfs.default root@172.16.42.1:/etc/default/rmtfs
```

### 5. Bring it up by hand (watch dmesg)

```sh
ssh root@172.16.42.1
dmesg -w            # in a second session
modprobe qrtr qrtr-smd rmtfs_mem qcom_q6v5_pas
ls -l /dev/qcom_rmtfs_mem*
rmtfs --help        # confirm the flags for the installed version
systemctl start rmtfs
sh /path/to/mpss-start.sh
```

### 6. First test after flashing

Run the existing harness:

```sh
ssh root@172.16.42.1 'sh -s' < tests/gps/test_gps.sh
```

Expected order of progress:

1. **A1** passes (firmware present).
2. **A2/A3** pass (`remoteprocN` name `modem`, state `running`) - this is the
   real first milestone and the first place a SoC reset could happen.
3. **B2** passes (an `IPCRTR` channel under `4080000.remoteproc`).
4. **B3** passes once rmtfs is installed and running.
5. **D1** becomes meaningful after `qmicli` is installed: `qmicli -d qrtr://0
   --loc-start --loc-get-position-report --loc-timeout=30`.
6. **C1** (`/dev/gnss*`) may legitimately stay FAIL: the QMI LOC path does not
   need the mainline GNSS char device.

If the phone resets at step A3, stop: MPSS hits the same class of PAS/TrustZone
reset as ADSP (see `docs/STATUS.md`), and a PAS reset is not capturable in
ramoops.

---

## 10. Leftover unknowns / risks

1. **PAS/TrustZone reset.** The modem firmware may be rejected by Samsung's TZ
   (signature/auth) or reset the SoC inside `qcom_scm_pas_auth_and_reset()`,
   exactly like ADSP. This is the main blocker and cannot be tested offline.
2. **No MBA.** `mpss_resource_init` has no MBA firmware for SM8350 and the
   modem partition has no `mba.mbn`; assumed correct, unproven.
3. **rmtfs CLI flags and EFS partitions.** rmtfs 1.3 is not installed and its
   flags could not be verified offline. Which of `modemst1`, `modemst2`, `fsg`
   it should serve, and whether writes are needed, is unproven.
4. **qdsp6m.qdb** - staged but not requested by mainline; whether the modem
   needs it is unknown.
5. **rmtfs vs camera carveout overlap** at `0x9b800000` - harmless while camera
   is disabled, must be resolved if camera is ever enabled.
6. **Samsung-specific PAS metadata.** Whether the stock modem image is directly
   usable by mainline `qcom_q6v5_pas` (rather than Samsung's `pil-tz-generic`)
   is unknown.
7. **No `/dev/gnss*`.** There is no mainline Qualcomm QMI/LOC GNSS driver; the
   QMI userspace path (`qmicli`/`gnssd`) is the intended route.

---

## 11. Reproducing the firmware extraction

Done read-only over SSH; the partition image was kept only in `/tmp`.

```sh
ssh root@172.16.42.1 'dd if=/dev/sda18 bs=1M 2>/dev/null' > /tmp/opencode/modem_sda18.img
sha256sum /tmp/opencode/modem_sda18.img
# ce0f9631d3971791f9c0af5cb58310481fb63eed7a9c6c69aab1c48c6ae65e1e  (171839488 bytes)
```

The image is FAT16; files were listed/extracted with a small read-only Python
FAT reader, then hashed into `firmware/modem/MANIFEST.md`.
