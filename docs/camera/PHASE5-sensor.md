# Camera bring-up - Phase 5: CAMSS fixes and the IMX563 sensor driver

Goal: close the two CAMSS defects found in Phase 4, add the main-sensor
(IMX563) driver and its DT node, apply everything as runtime overlays on the
live phone, and measure the harness again.

Everything below ran on the live Galaxy Z Flip3 (b2q, SM8350) at
`ssh root@172.16.42.1`, kernel `7.4.0-rc7-b2q-gd74658b96e25-dirty`, without a
reboot (uptime went from 23 min to 57 min). Nothing was flashed.

---

## 1. CAMSS fixes

### 1.1 VFE/CSID register window overlap

Phase 4 shrank the VFE `reg` windows in the overlay from `0xd000` to `0x1200`
so that VFE0 and CSID0 (at VFE0 + 0x1200) could both probe.  That was only a
probe workaround: the VFE bus registers start at `0xaa00`
(`BUS_REG_BASE` in `camss-vfe-480.c`), outside the shrunken mapping, so any
stream would fault.

**Choice: fix it in the driver, not by splitting the DT.**

* The VFE driver uses one contiguous base and computes every register as
  `base + offset` (`0xaa00`, `0xab00`, ...).  Splitting the DT into two `reg`
  ranges cannot express that without rewriting the driver's address
  arithmetic.
* Shrinking the window in DT hides real registers and is not a fix.
* Instead, `struct vfe_subdev_resources` gained a `shared_reg` flag.  When it
  is set, `msm_vfe_subdev_init()` maps the VFE window with plain
  `devm_ioremap()` instead of `devm_platform_ioremap_resource_byname()`.
  Plain `ioremap` does not reserve the memory region, so the CSID
  sub-device can still request its own subrange with
  `devm_ioremap_resource()`.
* Only the SM8350 VFE resources set `shared_reg`, so every other SoC keeps
  the exclusive request (and the protection against overlapping mappings).

The overlay no longer shrinks anything: `build.sh` only rewrites `&soc` to
`&{/soc@0}`.

Evidence (before, Phase 4):

```
qcom-camss ac6a000.camss: error -EBUSY: can't request region for resource [mem 0x0acb5200-0x0acb61ff]
qcom-camss ac6a000.camss: Failed to init csid0 sub-device: -16
qcom-camss ac6a000.camss: probe with driver qcom-camss failed with error -16
```

After the fix the same overlay probes:

```
== bound
/sys/bus/platform/drivers/qcom-camss/:
ac6a000.camss
```

No `-EBUSY` line is produced by the new probe.  The VFE mapping now covers
`0xacb4000..0xacc0fff`, including the bus registers at +0xaa00.

### 1.2 `vfe_src_pad_code()` has no CAMSS_8350 case

The SM8350 is Spectra 580, while SM8250 is Titan 480 - the hardware
generations do **not** match.  But mainline has no vfe580 ops yet and the
SM8350 resources already use `vfe_ops_480`, so the format mapping those ops
call is the 480 mapping.  `CAMSS_8350` was added to the same switch group as
`CAMSS_8250` with an explicit `TODO: validate on 580` comment.  This removes
the WARN:

```
Unsupported HW version: a
WARNING: drivers/media/platform/qcom/camss/camss-vfe.c:418 at vfe_src_pad_code
```

It does not claim the 580 format pipeline is understood - only that the
driver no longer hits the unsupported-version WARN.

---

## 2. IMX563 sensor driver

`drivers/media/i2c/imx563.c`, modelled on `imx412.c` (same Sony generation,
CCI-based): probe over CCI, chip-ID check, a single 4000x3000 10-bit
`MEDIA_BUS_FMT_SRGGB10_1X10` mode, V4L2 controls, and `enable_streams` /
`disable_streams` with the standard Sony mode-select register.

### 2.1 What is proven locally, and what is not

| Item | Value | Evidence / confidence |
|---|---|---|
| Sensor identity | Sony IMX563 | Stock HAL module `com.samsung.sensor.imx563.so`, kernel strings `SENSOR_ID_IMX563` - **proven** |
| Output sizes | 4000x3000, 4000x2252, 3328x1872, 2016x1136, 1280x720 | Mode strings in the stock parameter blob - **proven as modes** |
| Highest mode | `mode3 4000x3000@30fps Data rate 1896Msps` | Same blob |
| MCLK | 19.2 MHz | Stock DTBO `clock-rates = <0x124f800>` - **proven** |
| Reset GPIO | 136 | Stock DTBO - **proven** |
| CSI PHY | CSIPHY0 | Stock DTBO - **proven** |
| I2C address | 0x1a (7-bit) | **Inferred**, not proven. The stock parameter files do not expose it unambiguously. |
| Chip ID | reg 0x0016, expected 0x0563 | **Inferred** from Sony's model-number register (IMX412: 0x0016=0x0577, IMX258: 0x0016=0x0258). Must be confirmed by the first successful read. |
| Data lanes | 4 | **Inferred** for a 12 MP 1896 Msps mode, TODO confirm |
| Link frequency | 948 MHz | 1896 Msps DDR / 2, from the mode string |
| Full mode register sequence | - | **TODO**. The stock blobs contain one, but their serializer format is not fully reversed. No register values were invented. |

The driver deliberately does not contain a fabricated init sequence: its
`enable_streams` only writes the standard Sony `0x0100` mode-select register
and its control setup.

### 2.2 What happened on hardware

The DT node is `sensor@1a` under `cci0_i2c0` (CCI0 master 0), with
`clocks = <&camcc CAM_CC_MCLK0_CLK>`, reset GPIO 136, and an endpoint linked
to CAMSS `port@0`.  The driver builds and loads, but the chip-ID read times
out:

```
i2c-qcom-cci ac4f000.cci: master 0 queue 0 timeout
imx563 2-001a: Error reading reg 0x0016: -110
imx563 2-001a: error -ETIMEDOUT: failed to read chip id 563
```

The sensor is not ACKing.  The IMX563 rails are S2MPB02 LDOs
(L3 VDIG, L6 custom1, L8 VIO, L14 VANA per the stock DTBO) and mainline has
no S2MPB02 driver, so the driver can enable MCLK and release reset but cannot
power the sensor.  The stock 5.4 modules
(`firmware/stock_modules/5.4-gki/{mfd_s2mpb02,s2mpb02-regulator}.ko`) are
preserved and not stripped, but they cannot be loaded into this kernel.

During this phase the driver was changed to keep the sub-device registered
when identification fails, with a loud warning, so the media graph is
complete while power is being solved:

```
imx563 2-001a: sensor did not identify (-110); registering subdev anyway, camera rails are not controllable yet
```

This is a bring-up concession, not an identification: `2-001a` is genuinely
bound and `/dev/v4l-subdev18` exists, but the sensor has not been identified.

---

## 3. Harness

Before (clean phone):

```
Summary: 0 PASS, 7 FAIL, 1 SKIP
Result: FAIL
```

After CAMSS fixes + IMX563 subdev (one run):

```
PASS  camss-driver           qcom-camss bound to 2 device(s)
PASS  cci-driver             i2c-qcom-cci bound to 3 device(s)
PASS  camcc-clocks           camera clock controller bound: /sys/bus/platform/drivers/camcc-sm8350
PASS  main-sensor-driver     imx563 bound to 2 device(s)
PASS  video-nodes            9 node(s): /dev/video0 .. /dev/video8
PASS  media-nodes            2 node(s): /dev/media /dev/media0
INFO  v4l-subdev-nodes       19 node(s)
SKIP  media-topology         media-ctl not installed on the phone (v4l-utils)
SKIP  main-capture           v4l2-ctl not installed on the phone (v4l-utils)

Summary: 6 PASS, 0 FAIL, 2 SKIP
Result: PASS
```

Caveats, stated plainly:

* `bound_devices()` counts the `module` symlink as well as real devices.
  For `imx563` the count is 2 because `2-001a` is really bound (verified with
  `ls -l /sys/bus/i2c/drivers/imx563/`), but the number itself is inflated by
  one.
* `main-sensor-driver` PASS means "the driver is bound", not "the sensor was
  identified".  The chip-ID read still fails (section 2.2).
* `main-capture` is a SKIP, not a PASS: `apk add v4l-utils` failed because the
  postmarketOS/Alpine mirrors could not be resolved (`DNS: transient error`).
  No capture was attempted.  Installing v4l-utils was the only allowed
  download and it was not possible.

---

## 4. Deliverables

Patches under `kernel/camera/`:

| Patch | Contents |
|---|---|
| `0005-camss-fix-vfe-csid-register-overlap.patch` | `shared_reg` VFE mapping + `CAMSS_8350` in `vfe_src_pad_code()` |
| `0006-media-i2c-add-imx563-sensor-driver.patch` | `imx563.c`, Kconfig, Makefile |
| `0007-arm64-dts-b2q-add-imx563-sensor-node.patch` | `sensor@1a` on CCI0 + CAMSS `port@0` endpoint |

Runtime scripts were updated in `kernel/camera/runtime/`: `build.sh` no longer
shrinks the VFE windows; `apply.sh` loads `v4l2-cci` then `imx563`; `remove.sh`
unloads `imx563` and deletes it.

---

## 5. Cleanup / health

`remove.sh` removed both overlays and the camera modules; the phone's
original `qcom-camss.ko`, `i2c-qcom-cci.ko` and `v4l2-cci.ko` were restored.
`imx563` had to be unloaded by hand once more (the script's first `rmmod`
raced the subdev teardown), then:

```
no-camera-modules
no-camera-dt
systemctl --failed: empty
uptime: 57 min (no reboot)
```

The phone is reachable and healthy.

---

## 6. Exact next step

Implement a mainline S2MPB02 regulator driver (or a minimal, reviewed
rail-enable module) for the camera LDOs using the preserved stock
`s2mpb02-regulator.ko` as reference, add the `i2c-gpio` bus on TLMM 78/79 and
the S2MPB02 node to the runtime overlay, then re-run this overlay and read
register `0x0016`:

* if it returns `0x0563`, the chip ID and address 0x1a are confirmed and the
  next task is the full mode register sequence;
* if it returns something else, correct `IMX563_ID`/the DT address from that
  read before touching the mode sequence.

After that, `media-ctl`/`v4l2-ctl` (v4l-utils, once the mirror works) can
validate the topology and attempt the first capture.
