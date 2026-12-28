# Camera bring-up - Phase 7: address/master evidence and MCLK

Goal: settle the IMX563's real 7-bit I2C address and CCI master from vendor
evidence, check whether MCLK0 is actually enabled during probe, retry the chip
ID at `0x0016`, and capture a frame if v4l-utils can be obtained.

**Nothing was applied to the phone in this phase.** It was not reachable:
`172.16.42.1` timed out, no USB gadget interface for it existed, and the only
USB device on the host's `<host-usb-subnet>` link was another Android phone
(confirmed by mDNS, `Android_...local`). The user chose "skip hardware, host
work only". So this document separates what was **proven statically** from
what is **not measured** and must be done next time the phone is connected.

---

## 1. Address and CCI master

### 1.1 CCI master: 0 (proven)

Every one of the 8 stock DTBO variants has:

```
sensor_rear_wide: qcom,cam-sensor0 {
    ...
    cci-master = <0x00>;
```

under `fragment@230 { target = <&cam_cci0>; ... }` (dtbo0 line 13914, and the
equivalent fragment in dtbo1..dtbo7). So the rear-wide sensor is on **CCI0,
master 0**, which in the mainline DT is `cci0_i2c0` (`i2c-bus@0`).

### 1.2 7-bit address: NOT proven by the vendor evidence

The address is **not** in the DTBO. `qcom,cam-sensor0` has no `reg` and no
`slave-addr`; the only `slave-addr` values in the camera fragments belong to
other devices:

| Node | `slave-addr` | 7-bit |
|---|---|---|
| `actuator_rear_wide` (dtbo0:14065) | `<0x18>` | 0x0c |
| `eeprom_rear_wide` (dtbo0:14096) | `<0xa0>` | 0x50 |
| `eeprom_rear_uw` (dtbo0:14116) | `<0xa2>` | 0x51 |
| `eeprom_front` (dtbo0:14189) | `<0xa2>` | 0x51 |
| `ois_rear` (dtbo0:14207) | `<0xc4>` | 0x62 |

The vendor kernel takes the sensor address from userspace. `camera.ko`
contains the strings `slave-addr` (file offset `0x91efc`), `No slave-addr
found` (`0x4816c`) and `slave-addr = 0x%X` (`0xb0074`); `cam_sensor_update_slave_info`
and `cam_sensor_update_i2c_info` are exported by the module.

The HAL module blobs are `QTI Chromatix Header` containers (`Parameter Parser
V2.0.0`) with a metadata section and a separate data section. Parsing the
schema out of `com.samsung.sensormodule.0_sony_imx563_DV0_DV1.bin`
(data section at file offset `0x39340`):

* `sensorSlaveAddress` (schema id `0xc20`) -> **`0`** (tag `0xc20` at data
  offset `0x18f30`, followed by an 8-byte zero)
* in `..._DV2.bin` the same field is id `0xc23` -> also **`0`** (tag at
  `0x192a0`)
* the nearby string pool holds `"sony"` at data `0x19088` and `"imx563"` at
  `0x19090`; the exact field-to-string mapping in this serializer was not
  fully reversed, so it is quoted as raw evidence, not as a name/address
  mapping

The HAL schema in `camera.qcom.so` maps `sensorSlaveAddress` to byte offset
`0x0d` of the parsed sensor-module structure (schema entry at `0xd69110`:
`20 0c 00 00 0d 00 00 00`). Both module blobs carry 0 there, so the blobs do
not state the address. The register-setting blocks' `slaveAddr` tags are also
0 in the data section.

Conclusion: **0x1a remains an inference** (Sony generation sibling of
IMX412, whose driver also uses 0x1a), not a vendor-proven value. The earlier
claim in PHASE5-sensor.md still stands as "inferred".

What would settle it: a CCI scan with MCLK0 actually running. The candidate
list is 0x1a, 0x10, 0x20, 0x34, 0x36 (Sony/Samsung common addresses); the
chip-ID register `0x0016` must then answer `0x0563`.

---

## 2. MCLK0 during probe

Not measured (phone offline). What the code says:

* `cam_cc_mclk0_clk` is a `clk_branch2` at camcc offset **`0xe018`**, enable bit
  **BIT(0)**, `BRANCH_HALT` (`drivers/clk/qcom/camcc-sm8350.c`).
* Its parent `cam_cc_mclk0_clk_src` is a `clk_rcg2` at `0xe000`; the frequency
  table has a 19.2 MHz entry (`src 0`, `pre_div 1`).
* `CAM_CC_MCLK0_CLK` sits inside **`CAM_CC_TITAN_TOP_GDSC`**, whose GDSC
  register is camcc offset **`0xc120`**.
* `imx563_power_on()` does `clk_prepare_enable(inclk)` before the chip-ID read,
  so during `imx563_detect()` the clock is enabled *in software*.
* At the end of probe the driver calls `pm_runtime_idle()`, which suspends the
  device and runs `imx563_power_off()` -> `clk_disable_unprepare()`. So the
  "hardware-enable bit reads N while idle" observation from the last phase is
  expected and does not by itself prove MCLK was off during the chip-ID read.
* The sensor node has **no `power-domains` property**. CCI and CAMSS do
  (`power-domains = <&camcc CAM_CC_TITAN_TOP_GDSC>`), but the sensor does not,
  so nothing in the sensor's own runtime-PM chain keeps the GDSC on.

A fix for the GDSC link is prepared, compiled, and **not applied** (the phone
was offline):
`kernel/camera/0010-arm64-dts-b2q-camera-add-mclk-power-domain.patch`.

To check it on hardware:

```
cat /sys/kernel/debug/clk/clk_summary | grep mclk0
# during probe, and while the device is held active:
devmem 0xad0e018 32      # MCLK0 branch: bit 0 must read 1
devmem 0xad0c120 32      # Titan top GDSC status
```

(`0xad00000` is the camcc base.)

---

## 3. Chip ID

Not attempted - requires the phone. No new value was produced, and none was
invented. The expected value is still `0x0563` at register `0x0016`, which is
itself inferred from Sony's model-number register convention.

## 4. v4l-utils from the old rootfs backup

The backup does contain usable aarch64 binaries:

```
/home/cj/flip3-backups/extracted/rootfs-full/usr/bin/v4l2-ctl         ELF 64-bit LSB pie, ARM aarch64, musl
/home/cj/flip3-backups/extracted/rootfs-full/usr/bin/media-ctl       ELF 64-bit LSB pie, ARM aarch64, musl
/home/cj/flip3-backups/extracted/rootfs-full/usr/bin/v4l2-compliance ELF 64-bit LSB pie, ARM aarch64, musl
```

NEEDED libraries (from `readelf -d`):

| Binary | Libraries |
|---|---|
| `v4l2-ctl`, `v4l2-compliance` | `libv4l2.so.0`, `libstdc++.so.6`, `libgcc_s.so.1`, `libc.musl-aarch64.so.1` |
| `media-ctl` | `libudev.so.1`, `libc.musl-aarch64.so.1` |

All of them are present in the backup rootfs and have been staged on the host
in `/tmp/opencode/v4l-stage/{bin,lib}`. They were **not copied to the phone**
(offline). When it is back, copy both directories to `/tmp/v4l-stage` on the
phone and run with `LD_LIBRARY_PATH=/tmp/v4l-stage/lib`; this touches only
`/tmp`.

Result for the capture task: **SKIP** - no frame was captured.

## 5. Harness counts

Not run this phase (phone offline). Last measured counts, for continuity:

| State | Summary |
|---|---|
| clean phone (no camera DT/modules) | 0 PASS, 7 FAIL, 1 SKIP |
| overlay + camera modules (Phase 6) | 6 PASS, 0 FAIL, 2 SKIP |

`6 PASS` there still does not mean the sensor was identified:
`main-sensor-driver` means "driver bound".

## 6. Cleanup / health

Nothing was applied, loaded, or changed on the phone, so there is nothing to
remove. The runtime overlay source is back to its last hardware-validated
state (the GDSC change exists only as a patch file). The phone was already
unreachable before any work started; this phase did not touch it.

## 7. Exact next step

1. Reconnect the Z Flip3 (USB gadget or LAN) and confirm
   `ssh root@172.16.42.1` works.
2. Apply `0010-arm64-dts-b2q-camera-add-mclk-power-domain.patch` to the camera
   dtsi, rebuild the overlay, and run `apply.sh`.
3. With the IMX563 bound, check `clk_summary` for `cam_cc_mclk0_clk_src` and
   `cam_cc_mclk0_clk` and read camcc `0xe018` bit 0 and `0xc120`.
4. Scan CCI0 master 0 (`/dev/i2c-0` in the mainline DT) at 0x08..0x77 with the
   rails on and MCLK running, then read `0x0016` from each ACK address.
   The address is only confirmed when the read returns `0x0563`.
5. Only then write the 4000x3000 10-bit mode sequence and attempt a capture
   with the staged v4l-utils binaries.
