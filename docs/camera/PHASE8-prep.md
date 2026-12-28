# Camera bring-up - Phase 8 prep: MCLK power domain, tools, one-shot script

Goal: do every host-side step of the next camera bring-up so that, when the
phone is back on USB, one command runs the whole sequence and leaves a log.

**The phone was offline in this phase.** Nothing was copied to it, loaded on
it, or flashed. Everything below is built, staged and dry-run on the host.

---

## 1. What changed

| Artifact | Change |
|---|---|
| `kernel/camera/runtime/dtsi/sm8350-samsung-b2q-camera.dtsi` | camera dtsi with patch 0010 applied (`power-domains` on `sensor@1a`) |
| `kernel/camera/runtime/dtsi/sm8350-samsung-b2q-camera.dtsi.orig` | the hardware-validated original, byte-identical to the kernel tree copy |
| `kernel/camera/runtime/build.sh` | builds from the runtime dtsi, and also compiles a board DTB when `BOARD_DTS` is set |
| `kernel/camera/runtime/build/b2q-camera.dtbo` | rebuilt overlay, now with the GDSC link |
| `kernel/camera/runtime/build/b2q-camera.hw-validated.dtbo` | overlay rebuilt from `.orig`, for a quick rollback |
| `kernel/camera/runtime/build/sm8350-samsung-b2q*.dtb` | board DTBs compiled from the patched dtsi |
| `kernel/camera/runtime/tools/b2q-cam-tool{,.c}` | static aarch64 helper: `/dev/mem` register read + I2C scan/read |
| `kernel/camera/runtime/v4l-utils/{bin,lib}` | staged aarch64 v4l-utils and their libraries |
| `kernel/camera/runtime/camera-bringup.sh` | the one-shot procedure (section 4) |
| `kernel/camera/runtime/remove.sh` | also removes the installed v4l-utils/helper |

---

## 2. Patch 0010 and the rebuild

Patch 0010 adds:

```dts
/* MCLK0 lives inside the Titan top GDSC. */
power-domains = <&camcc CAM_CC_TITAN_TOP_GDSC>;
```

to the IMX563 node. `CAM_CC_TITAN_TOP_GDSC` is `6` in
`include/dt-bindings/clock/qcom,camcc-sm8350.h`.

The patch was applied to a **private copy** of the dtsi (the shared kernel tree
`/home/cj/flip3-scratch/kernels/mainline-linux` was not modified):

```sh
cd /tmp/opencode/camera-prep/patch
patch -p1 < .../0010-arm64-dts-b2q-camera-add-mclk-power-domain.patch
cp arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-camera.dtsi \
   .../runtime/dtsi/sm8350-samsung-b2q-camera.dtsi
```

Rebuild (host, no phone):

```sh
cd /home/cj/b2q-postmarketos/kernel/camera/runtime
./build.sh                 # uses the runtime dtsi and compiles a board DTB too
```

`dtc` completes with only the pre-existing warnings (`reg_format`,
`interrupts_property`, ... - the overlay has no `#address-cells` of its own,
which is normal for an overlay). No errors.

Verification of the compiled result:

```sh
dtc -I dtb -O dts build/b2q-camera.dtbo | grep -A6 'sensor@1a'
#   power-domains = <&camcc 6>;

dtc -I dtb -O dts build/sm8350-samsung-b2q.dtb | grep -A12 'sensor@1a'
#   power-domains = <0xa3 0x06>;      (camcc phandle, TITAN_TOP_GDSC)

md5sum build/b2q-camera.dtbo              # patched
md5sum build/b2q-camera.hw-validated.dtbo # hardware-validated original
```

### Recovering the hardware-validated overlay

The last overlay that ran on the phone is preserved twice:

* `dtsi/sm8350-samsung-b2q-camera.dtsi.orig` (source), and
* `build/b2q-camera.hw-validated.dtbo` (compiled blob).

To rebuild the blob from the original source:

```sh
mkdir -p /tmp/hwval/dtsi
cp dtsi/sm8350-samsung-b2q-camera.dtsi.orig /tmp/hwval/dtsi/sm8350-samsung-b2q-camera.dtsi
DTSI_DIR=/tmp/hwval/dtsi OUT=/tmp/hwval ./build.sh
```

To roll back on the phone, replace the copied overlay with the hw-validated
blob before running `apply.sh` (or simply revert the dtsi and rebuild).

---

## 3. Staged tools

### 3.1 v4l-utils

`v4l-utils/bin`: `v4l2-ctl`, `media-ctl`, `v4l2-compliance` - all
`ELF 64-bit LSB pie, ARM aarch64, musl`, version **1.32.0**.

`v4l-utils/lib`: `libv4l2.so.0`, `libv4lconvert.so.0`, `libjpeg.so.8`,
`libstdc++.so.6`, `libgcc_s.so.1`, `libudev.so.1`, `libc.musl-aarch64.so.1`.
Every file is checked with `file` to be `ARM aarch64`. The libraries were
cross-checked against the phone rootfs backup
(`/home/cj/flip3-backups/extracted/rootfs-full`): md5 matches for
`libv4l2`, `libstdc++`, `libgcc_s`, `libudev` and the musl libc;
`libv4lconvert` and `libjpeg` are the backup's own files (dereferenced).

Sanity-run under qemu with the backup rootfs as loader root:

```
v4l2-ctl 1.32.0
v4l2-compliance 1.32.0, 64 bits, 64-bit time_t
media-ctl 1.32.0
```

Install step (inside `camera-bringup.sh`): binaries go to
`/usr/local/bin`, a library is copied to `/usr/lib` **only if it is not already
present** in `/usr/lib` or `/lib`. Everything installed is recorded in
`/tmp/b2q-v4l-installed`; `remove.sh` deletes exactly those files.

### 3.2 `b2q-cam-tool`

The phone has no `i2c-tools` and no `devmem`, so this static aarch64 binary
provides both:

```
b2q-cam-tool regread <phys> [8|16|32]     # mmap /dev/mem, print register
b2q-cam-tool i2c-scan <bus> [lo] [hi]     # probe reg 0x0016, print ACKs
b2q-cam-tool i2c-read <bus> <addr> <reg>  # 16-bit reg, 16-bit big-endian value
```

It is built with
`aarch64-linux-gnu-gcc -static -O2 -Wall -Wextra` (no runtime libs at all),
and was smoke-tested under `qemu-aarch64-static`.

---

## 4. The one-shot procedure

When the phone is back:

```sh
cd /home/cj/b2q-postmarketos/kernel/camera/runtime
./camera-bringup.sh                 # default root@172.16.42.1
# or: ./camera-bringup.sh root@<ip> --keep
```

Everything is logged to **`/tmp/opencode/camera-next.log`** on the host
(`LOG=...` overrides it).

What it does, in order:

1. host artifacts: `build.sh`, `dtbo-loader.ko`, `b2q-cam-tool` (rebuilt if
   the source is newer), aarch64 check of every staged binary;
2. reachability check (`ssh ... true`), aborting with a clear message if the
   phone is offline - nothing is half-applied;
3. optional reset: if `imx563`, `camcc_sm8350` or `dtbo_loader` is loaded, run
   `remove.sh` first, so a rerun is idempotent (`--keep` skips this);
4. copy `v4l-utils` + `b2q-cam-tool`, install the missing pieces, then
   `apply.sh`: copy modules + overlay, apply `base-symbols` then the camera
   overlay, and load **camcc-sm8350 -> qcom-camss -> i2c-qcom-cci -> imx563**
   (plus i2c-gpio/S2MPB02, which power the sensor);
5. MCLK/camcc evidence (section 5);
6. CCI0 master 0 scan and chip-ID read (section 5);
7. the harness `tests/camera/test_camera.sh` on the phone with
   `PATH=/usr/local/bin:$PATH`.

Cleanup on request:

```sh
./camera-bringup.sh --clean      # runs remove.sh, then exits
# or directly:
./remove.sh
```

`remove.sh` unloads the camera modules, removes the overlay, restores the
phone's original modules and deletes the installed v4l-utils/helper.

---

## 5. Expected evidence

The script keeps the sensor runtime-active (`power/control = on`) and rebinds
`imx563`, so MCLK0 stays enabled while it samples:

```sh
echo on > /sys/bus/i2c/devices/<bus>-001a/power/control
echo <bus>-001a > /sys/bus/i2c/drivers/imx563/unbind
echo <bus>-001a > /sys/bus/i2c/drivers/imx563/bind
```

### 5.1 MCLK0 and the Titan top GDSC

```
cat /sys/kernel/debug/clk/clk_summary | grep mclk0
```

Expected while active:

```
cam_cc_mclk0_clk_src   19200000   ... enable_count 1
cam_cc_mclk0_clk      19200000   ... enable_count 1
```

camcc registers (`0xad00000` base, read with `b2q-cam-tool regread`):

| Address | Register | Expected with MCLK0 on |
|---|---|---|
| `0xad0e018` | MCLK0 branch (`clk_branch2`) | bit 0 = **1** (branch enabled, not halted) |
| `0xad0c120` | Titan top GDSC status | GDSC **ON** (bit 31 set on the usual qcom GDSC layout) |

If `0xe018` bit 0 is 0 while the clock is forced on, the GDSC link is still
wrong. If bit 0 is 1 but the sensor still NACKs, MCLK was not the blocker.

Note: `/dev/mem` access may be blocked by `CONFIG_STRICT_DEVMEM`. The script
logs the error instead of failing; `clk_summary` is then the primary evidence.

### 5.2 CCI0 master 0 scan

The bus is resolved from the DT path
`/soc@0/cci@ac4f000/i2c-bus@0` (not from a hard-coded `i2c-N` number; in Phase 6
the IMX563 appeared as `3-001a`).

```
b2q-cam-tool i2c-scan <bus> 0x08 0x77
```

Expected when the address and MCLK are right:

```
ACK  0x1a id=0x0563  (IMX563 match)
1 address(es) ACKed
```

Anything else is informative:

| Result | Meaning |
|---|---|
| no ACK at all | sensor not answering: wrong address, reset/rail, or MCLK still off |
| ACK at another address | the real 7-bit address is that one - read `0x0016` there |
| ACK at `0x1a`, id != `0x0563` | something answers, but not an IMX563 |

The chip-ID register is `0x0016`, expected value **`0x0563`** (Sony model
number convention; IMX412 `0x0577`, IMX258 `0x0258`).

### 5.3 Harness

Last known counts: clean phone `0 PASS / 7 FAIL / 1 SKIP`; with overlay +
modules (Phase 6) `6 PASS / 0 FAIL / 2 SKIP`. With v4l-utils installed the two
SKIPs (`media-topology`, `main-capture`) become PASS/FAIL instead of SKIP.
`main-sensor-driver` PASS only means "driver bound" - `main-capture` PASS is
the real proof.

---

## 6. Constraints honored

* No downloads: the toolchain, kernel sources and rootfs backup already on the
  host were used.
* No flashing: nothing touched a boot partition.
* The shared kernel tree and `out/kernel-build` were not modified; the build
  used a private copy under `/tmp/opencode/camera-prep` (verified) and the
  runtime folder.
* Nothing was run on the phone - it is off the USB bus.

## 7. Next step

When the phone is connected:

```sh
cd /home/cj/b2q-postmarketos/kernel/camera/runtime && ./camera-bringup.sh
tail -f /tmp/opencode/camera-next.log
```

If the scan still shows no ACK, the next host-side lever is the reset
polarity/timing and the S2MPB02 rail values (Phase 6), not the address list.
