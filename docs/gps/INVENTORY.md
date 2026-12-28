# GPS/GNSS inventory - Galaxy Z Flip3 (b2q, SM-F711B, SM8350)

Phase 1 of GPS/GNSS bring-up. Everything here comes from local, read-only
sources: the stock firmware DTBO/vendor_boot DTS, the mainline kernel tree, the
b2q device-tree files, and live read-only inspection of the phone. Nothing was
changed on the phone, nothing was downloaded, nothing was flashed.

## 0. Sources

| ID | Path |
|---|---|
| **[DTBO]** | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_dtbo0.dts` (decompiled from `dtbo.img`, 14850 lines) |
| **[VBOOT]** | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_vendor_boot.dts` (decompiled from `vendor_boot.img`, 21980 lines) |
| **[MAINLINE]** | `/home/cj/flip3-scratch/kernels/mainline-linux` (mainline 7.4.0-rc7 tree) |
| **[B2QDTS]** | `/home/cj/b2q-postmarketos/kernel/dts/` (`sm8350-samsung-b2q.dts`, `-full.dts`, `-reserved.dtsi`) |
| **[PHONE]** | live phone, `ssh root@172.16.42.1`, read-only commands only |
| **[STATUS]** | `/home/cj/b2q-postmarketos/docs/STATUS.md` |

Line numbers are 1-based line numbers in the decompiled DTS files.

---

## 1. How GNSS works on this device

### 1.1 There is no dedicated GNSS device-tree node

Searching both stock DTS files for location hardware finds nothing:

```
$ grep -n -i -E 'gnss|qcom,loc|gps' stock_vendor_boot.dts stock_dtbo0.dts
(no matches)
```

(The only grep hits for `loc` are `qcom,local-pid` properties, not location
nodes.) There is no `qcom,gnss`, no `qcom,loc`, no GPS antenna/regulator/clock
node, and no standalone GNSS reserved-memory region in the stock firmware DT.

**Inference (clearly marked):** on SM8350 the GNSS engine is part of the modem
firmware (MPSS), and applications reach it through the QMI `LOC` service over
QRTR. This is Qualcomm's standard architecture for this SoC generation; the DT
evidence supports it indirectly (the only location-capable subsystem wired up
is the modem, see below) but no stock DT node names GNSS explicitly.

### 1.2 The stock firmware wires up the modem, QRTR and rmtfs

The modem is a TrustZone-protected PIL subsystem in the stock DT:

- **[VBOOT] 10215-10245** - `pil_modem: qcom,mss@8a800000`, `compatible =
  "qcom,pil-tz-generic"`, `qcom,firmware-name = "modem"`, `qcom,pas-id = <0x04>`,
  `qcom,smem-id = <0x1a5>`, `memory-region = <&pil_modem_mem>`,
  `vdd_mss-supply = <&...>`, `mbox-names = "mss-pil"`.
- **[VBOOT] 131-135** - the modem carveout:
  ```
  pil_modem_mem: modem_region@8b800000 {
      no-map;
      reg = <0x00 0x8b800000 0x00 0x10000000>;   /* 256 MiB */
  };
  ```
- **[DTBO] 12595-12601** - `fragment@157` shrinks it:
  ```
  fragment@157 {
      target = <&pil_modem_mem>;
      __overlay__ {
          reg = <0x00 0x8b800000 0x00 0xf600000>;  /* 246 MiB */
      };
  };
  ```
- **[VBOOT] 10027-10060** - `qcom,glink` / `glink_modem: modem` with
  `mbox-names = "mpss_smem"`, `qcom,glink-label = "mpss"`, and
  `qcom,modem_qrtr { qcom,glink-channels = "IPCRTR"; }` - the QRTR transport to
  the modem firmware.
- **[VBOOT] 149-153** - `qrtr_shbuf: qrtr-shmem { reg = <0x00 0xd7ef7000 0x00 0x9000>; }`.
- **[VBOOT] 6007-6012** - `qrtr-haven { compatible = "qcom,qrtr-haven"; ... shared-buffer = <&qrtr_shbuf>; }`.
- **[VBOOT] 8964-8969** - `qcom,rmtfs_sharedmem@0 { compatible = "qcom,sharedmem-uio";
  reg = <0x00 0x280000>; reg-names = "rmtfs"; qcom,client-id = <0x01>; }`.
  rmtfs is the userspace service that lets the modem read/write its shared
  filesystem (modemst/fsg partitions) - a prerequisite for a healthy modem.
- **[DTBO] 12408-12416** - `qcom,glinkpkt` / `glinkpkt-glinkbridge` with
  `qcom,glinkpkt-edge = "mpss"`, channel `glink_bridge`.

**Inference:** modem firmware (which contains the GNSS engine) needs its PIL
carveout, rmtfs and the QRTR/IPCRTR transport. GPS therefore depends on the
whole modem subsystem being up, not on ADSP.

### 1.3 What the mainline kernel provides

| Component | File | Status for b2q |
|---|---|---|
| MPSS remoteproc | `[MAINLINE] arch/arm64/boot/dts/qcom/sm8350.dtsi:2225` `mpss: remoteproc@4080000`, `compatible = "qcom,sm8350-mpss-pas"` | exists but `status = "disabled"` (line 2254) |
| MPSS memory region | `sm8350.dtsi:512` `pil_modem_mem: memory@8b800000 { reg = <0x0 0x8b800000 0x0 0x10000000>; }` | deleted for b2q (see 3.1) |
| MPSS glink edge | `sm8350.dtsi:2255-2263`, `label = "modem"`, `qcom,remote-pid = <1>` | no IPCRTR child node |
| rmtfs shared memory | `sm8350.dtsi:517-524` `rmtfs_mem: memory@9b800000`, size `0x280000`, `qcom,vmid = <QCOM_SCM_VMID_MSS_MSA>` | reserved in the running DT |
| rmtfs userspace | `drivers/soc/qcom/rmtfs_mem.c` (kernel char device) | device exists; **no rmtfs daemon** installed/running |
| QRTR core | `net/qrtr/af_qrtr.c`, `net/qrtr/ns.c` (in-kernel name service) | `CONFIG_QRTR=m`, loaded |
| QRTR over SMD/GLINK | `net/qrtr/smd.c`, matches rpmsg channel name `"IPCRTR"` | `qrtr_smd` loaded; only an ADSP channel exists |
| GNSS char subsystem | `drivers/gnss/` (`core.c`, `serial.c`, `mtk.c`, `sirf.c`, `ubx.c`, `usb.c`) | `CONFIG_GNSS=m`, but **no Qualcomm QMI/LOC backend** exists in mainline |
| QMI/LOC userspace | - | `qmicli`, `gpsd`, `gnssd`, `ModemManager`, `qrtr-lookup` all **missing** on the phone |

Note: the mainline `drivers/gnss` subsystem is a char-device framework for
serial/USB NMEA receivers (u-blox, SiRF, MediaTek) - it is not a Qualcomm QMI
LOC client. A QMI-based bring-up would normally go through `qmicli`/`gnssd`
over QRTR, or a new kernel LOC driver, and may never create `/dev/gnss0`.

---

## 2. Current b2q device state (live, read-only)

Commands were run as `root@172.16.42.1`; outputs are verbatim excerpts.

| Fact | Evidence |
|---|---|
| Kernel running | `Linux samsung-b2q 7.4.0-rc7-b2q-gd74658b96e25-dirty #5 SMP PREEMPT_DYNAMIC ... aarch64` |
| Device tree | `/proc/device-tree/model` = `Samsung Galaxy Z Flip3 (SM-F711B)`, compatible `samsung,b2q qcom,sm8350` |
| RAM | `/proc/meminfo`: `MemTotal: 7354188 kB` (~7.35 GB) |
| Modem carveout is now System RAM | `/proc/iomem`: `8b700000-9b7fffff : System RAM` |
| Remoteprocs | `/sys/class/remoteproc/remoteproc0` = `adsp running`; **no mpss/modem remoteproc** |
| rpmsg channels | `/sys/bus/rpmsg/devices/3000000.remoteproc:glink-edge.IPCRTR.-1.-1` etc. - all on the **ADSP** (3000000), none on MPSS (4080000) |
| rmtfs shared memory | `/dev/qcom_rmtfs_mem1` (char 507:1); `/sys/class/rmtfs` exists; DT `memory@9b800000` compatible `qcom,rmtfs-mem` |
| rmtfs daemon | `ps aux | grep rmtfs` -> nothing; no systemd unit, no package |
| QRTR | modules `qrtr`, `qrtr_smd`, `qrtr_mhi` loaded; `/proc/net/protocols` has `QIPCRTR` |
| GNSS device | `ls /dev/gnss*` -> `No such file or directory`; `/sys/class/gnss` absent |
| Modem firmware in rootfs | `/usr/lib/firmware/qcom/sm8350/` contains only `adsp.*` - **no `modem.mdt`, no `mba.mbn`, no `qdsp6sw.mbn`** |
| Modem firmware partition | `/sys/block/sda/sda18`: `PARTNAME=modem`, 335624 sectors (~164 MiB) - stock firmware partition exists on UFS but is not mounted or used by Linux *(inference: it holds the stock modem images)* |
| Userspace tools | `qmicli`, `gpsd`, `gnssd`, `ModemManager`, `qrtr-ns`, `rmtfs`, `qrtr-lookup`: all MISSING |
| Kernel config | `CONFIG_QRTR=m`, `CONFIG_QRTR_SMD=m`, `CONFIG_GNSS=m`, `CONFIG_QCOM_Q6V5_MSS=m`, `CONFIG_QCOM_Q6V5_PAS=m`, `CONFIG_RPMSG_QCOM_GLINK_SMEM=m`, `CONFIG_QCOM_MDT_LOADER=m` |

---

## 3. b2q device tree and the modem-memory reclaim

### 3.1 The modem carveout is deliberately deleted

**[B2QDTS] `sm8350-samsung-b2q-full.dts:139-145`:**

```dts
/* Reclaim 256 MiB pil_modem_mem (0x8b800000); modem is unused. */
&mpss {
	/delete-property/ memory-region;
};

&reserved_memory {
	/delete-node/ memory@8b800000;
};
```

This is consistent with `[STATUS]` and with the live `/proc/iomem`
(`8b700000-9b7fffff : System RAM`): the 256 MiB modem carveout has become
ordinary RAM. The `mpss` node itself is still `status = "disabled"` (inherited
from `sm8350.dtsi:2254`) - the b2q DTS only removes its memory-region.

`[B2QDTS] sm8350-samsung-b2q-reserved.dtsi` re-reserves Samsung secure-world
regions (TIMA, splash, sec_debug, pil_camera/video/cvp/slpi/spss, ...) but does
**not** re-reserve the modem region.

### 3.2 What this means for GPS

- The GNSS engine lives in MPSS firmware, and MPSS cannot run without its
  carveout and firmware. With the carveout reclaimed, enabling `&mpss` would
  either fail to load or (worse) run the modem over memory the kernel owns.
- ADSP running is irrelevant to GNSS; there is no ADSP-based GNSS node in the
  stock DT.
- Even if MPSS were up, the b2q DT has no `IPCRTR` rpmsg child on the MPSS
  glink-edge, no modem firmware in the rootfs, and no rmtfs daemon - so QMI LOC
  would still be unreachable.
- This is a trade-off, not an accident: the reclaim gives back 256 MiB of RAM,
  but it removes modem/telephony/GNSS (and makes the modemst/fsg shared-memory
  service unusable). Restoring GPS means giving that memory back as a reserved
  carveout.

---

## 4. Gap list for later phases (not done in phase 1)

1. **Memory:** re-reserve the modem region (256 MiB, or the stock DTBO's
   246 MiB at `0x8b800000`) and restore `memory-region` on `&mpss`. This
   reverses the reclaim in `sm8350-samsung-b2q-full.dts`.
2. **Remoteproc:** enable `&mpss` and confirm `qcom,sm8350-mpss-pas` probes.
   Watch for the same class of TrustZone/PAS reset that currently affects ADSP
   (`[STATUS]` open issue 1) - test with ramoops available, never blind.
3. **Firmware:** provide the modem firmware (`modem.mdt`/`.bXX`, and whatever
   MBA/`qdsp6sw` images the SM8350 PIL flow needs) under
   `/lib/firmware/qcom/sm8350/`. The stock `modem` partition (`/dev/sda18`) is
   the local source; extracting it is a later phase.
4. **rmtfs:** install/run the `rmtfs` userspace daemon against
   `/dev/qcom_rmtfs_mem*` so the modem can reach its shared filesystem.
5. **QRTR transport:** get an `IPCRTR` rpmsg channel on the MPSS glink-edge
   (`4080000.remoteproc`), either announced by firmware or described in DT.
6. **LOC client:** `qmicli -d qrtr://0 --loc-start --loc-get-position-report`
   (or gnssd/gpsd) to query the QMI LOC service.
7. **Optional GNSS char device:** only needed if a kernel GNSS driver is added;
   the QMI path does not require `/dev/gnss*`.

---

## 5. Test harness

`tests/gps/test_gps.sh` (run on the phone, read-only) encodes the checks above:
MPSS firmware/remoteproc/running state, QRTR core and MPSS transport, rmtfs,
`/dev/gnss*`, and a QMI LOC position query (`SKIP` when `qmicli` is missing).
See `tests/gps/README.md`.

Expected on the current phone: the modem, rmtfs, GNSS-device and MPSS-QRTR
checks FAIL, the QRTR-core check PASSes, and the QMI LOC check SKIPs because
`qmicli` is not installed.

## 6. Open questions

- Does the SM8350 MPSS PAS flow on this device need a separate MBA region, or
  does the modemd firmware image include it? The stock DT has a single modem
  carveout and no MBA node, which suggests the firmware handles it.
- Is the stock modem firmware on `/dev/sda18` directly usable by mainline
  `qcom_q6v5_pas`, or does it require Samsung-specific PAS metadata?
- Does bringing MPSS up reset the SoC the way ADSP did? Must be tested with
  ramoops and a recovery path before any boot-time enablement.
