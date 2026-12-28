# Camera bring-up - Phase 10: rear ultra-wide and front sensor drivers

Goal: prepare mainline drivers and DT nodes for the two remaining cameras of
the Galaxy Z Flip3 (b2q, SM8350) - the rear ultra-wide (Sony IMX258, alternate
module Samsung S5K3L6) and the front (Sony IMX374).

**HOST-ONLY: nothing here was applied to, built for, or tested on the phone.**
The phone was not contacted (other agents use it), nothing was flashed and
nothing was downloaded. All conclusions are from local preserved sources plus
a cross-compile on the host.

---

## 1. What upstream already provides

### 1.1 IMX258 - existing driver, usable

`drivers/media/i2c/imx258.c` already exists in mainline and is a complete
V4L2 sub-device driver:

| Item | Upstream IMX258 driver |
|---|---|
| Bus | CCI (`devm_cci_regmap_init_i2c`, 16-bit registers) |
| Chip ID | `0x0016`, expected `0x0258` |
| Modes | 4208x3120, 2104x1560, 1048x780 |
| Lanes | 2 or 4 |
| Input clock | 19.2 MHz or 24 MHz |
| Link frequencies | 633.6 / 320 MHz (19.2 MHz input), 636 / 321 MHz (24 MHz) |
| Supplies | `vana`, `vdig`, `vif` |
| DT | `sony,imx258` / `sony,imx258-pdaf`, documented in `sony,imx258.yaml` |

So the UW sensor needs **no new driver** - only a DT node (and one small fix,
section 3.2). The 19.2 MHz input clock on this board is supported.

### 1.2 IMX374 - nothing upstream

There is no `imx374.c` and no binding. The driver in this phase is modelled on
`imx563.c` (same Sony generation, CCI, V4L2 sub-device).

---

## 2. Evidence found for the IMX374

The stock parameter blobs (`com.samsung.sensormodule.1_sony_imx374.bin`,
`...12_...`) contain mode names such as:

```
05D_HDR3_D1818_3648x2736_30_24     (cell 12)
09D_HDR3_D1818_3968x2232_30_24
39D_HDR2_D1818_3968x2232_60_24
43D_HDR3_D1818_3216x2208_30_24
24D_HDR3_D1818_2944x2208_30_24
13A_NML3_D798_1988x1120_30_24
04D_NML2_D1818_912x684_120_24
```

* `D1818` is a 1818 Mbps per-lane data rate; the stock kernel setfile symbols
  are named `sensor_imx374_setfile_A_mipi_FULL_909_mhz` (1818 / 2 = 909 MHz
  link frequency) - the two sources agree.
* `_24` matches the 24 MHz MCLK of the front camera in the stock DTBO
  (`clock-rates = <0x16e3600>`).
* The largest mode is 3968x2232; 3648x2736 is the 4:3 still mode exposed by the
  full-res node (cell 12).

The stock `camera.ko` also contains IMX374/IMX258 PLL tables. They are 8-byte
`{ u32 reg, u32 val }` entries: e.g. `MIPI_FULL_909_MHZ_REG_ARRAY` reads as
`{ 0x030f, 0x2f }` (and 906 MHz = 0x2e, 903 = 0x2d, 897 = 0x2b). That is a
useful fragment, but **not** a complete mode sequence, so the driver does not
use it yet.

---

## 3. What was written

### 3.1 `drivers/media/i2c/imx374.c` (new)

Same structure as `imx563.c`:

* CCI regmap, chip-ID read at `0x0016` (expected `0x0374`), V4L2 controls,
  `enable_streams` / `disable_streams` with the standard Sony `0x0100`
  mode-select register.
* One mode: 3968x2232, 10-bit `MEDIA_BUS_FMT_SRGGB10_1X10`, link frequency
  909 MHz.
* 24 MHz input clock.
* Accepts 2 or 4 CSI-2 data lanes (the real count is unproven).
* On identification failure it keeps the sub-device registered with a loud
  warning (same bring-up concession as `imx563.c`) so the media graph stays
  complete while address/rails are being confirmed.

There is deliberately **no fabricated init sequence**: the stock register
sequence is in the vendor blobs but their serializer is not fully reversed.

### 3.2 IMX258 reset GPIO fix

The upstream IMX258 driver declares `reset-gpios` in its binding but never
toggles it. On b2q the UW sensor's `UWCAM_RST_N` is GPIO106, so the driver
would leave the sensor in reset. `imx258_power_on()` now releases XCLR after
rails and clock, and `imx258_power_off()` asserts it again.

### 3.3 S2MPB02 rails

The S2MPB02 driver only registered the four IMX563 LDOs. Added, with the same
register formula (LDO *n* at register `0x1d + n`):

| LDO | Register | Step | Consumer |
|---|---|---|---|
| LDO4 | 0x21 | 12.5 mV | UW VDIG 1.2 V |
| LDO10 | 0x27 | 25 mV | UW VIO 1.8 V |
| LDO12 | 0x29 | 25 mV | UW VANA 2.7 V |
| LDO5 | 0x22 | 12.5 mV | Front VDIG 1.05 V |
| LDO9 | 0x26 | 25 mV | Front VIO 1.8 V |
| LDO15 | 0x2c | 25 mV | Front VANA 2.8 V |

They are `regulator-always-on` in the DT for bring-up, like the IMX563 rails,
because the IMX374 driver does not request supplies yet.

### 3.4 DT nodes

In `sm8350-samsung-b2q-camera.dtsi`:

* `imx258: sensor@1a` on `cci1_i2c0` (CCI1 master 0), MCLK1 GPIO101 at
  19.2 MHz, reset GPIO106, CSIPHY2 endpoint.
* `imx374: sensor@10` on `cci0_i2c1` (CCI0 master 1), MCLK2 GPIO102 at
  24 MHz, reset GPIO202, CSIPHY3 endpoint.
* `cam_mclk1_default` / `cam_mclk2_default` pinmux.
* CSIPHY2/CSIPHY3 endpoints in the CAMSS ports.

---

## 4. Confidence

| Item | IMX258 (UW) | IMX374 (front) |
|---|---|---|
| Sensor identity | **medium-high**: HAL ships imx258 and s5k3l6 for cell 2; kernel has only IMX258 setfiles | **high**: HAL module and kernel setfile names both say imx374 |
| Chip ID register | 0x0016 (**proven** by upstream driver) | 0x0016 (**inferred**, Sony model-number convention) |
| Chip ID value | 0x0258 (**proven** by upstream driver) | 0x0374 (**inferred**) |
| I2C bus | CCI1 master 0 - **medium** (DT fragment targets `&cam_cci1`, `cci-master = <0>`) | CCI0 master 1 - **medium** (DT fragment targets `&cam_cci0`, `cci-master = <1>`) |
| 7-bit address | 0x1a - **candidate** (not in vendor DT) | 0x10 - **candidate** (others: 0x1a, 0x20, 0x34, 0x36) |
| MCLK | GPIO101, 19.2 MHz - **proven** (DTBO) | GPIO102, 24 MHz - **proven** (DTBO) |
| Reset | GPIO106 - **proven** (DTBO) | GPIO202 - **proven** (DTBO) |
| CSIPHY | 2 - **proven** (DTBO) | 3 - **proven** (DTBO) |
| Rails | LDO4/LDO10/LDO12 - **proven** wiring (DTBO) | LDO5/LDO9/LDO15 - **proven** wiring (DTBO) |
| CSI-2 lanes | 4 in DT - **unproven** (driver supports 2/4) | 4 in DT - **unproven** (driver accepts 2/4) |
| Link frequency | 633.6 MHz - **candidate**; vendor setfiles say 505/540/566/646 MHz | 909 MHz - **strong** (`D1818` and `MIPI_FULL_909_MHZ`) |
| Full register sequence | **not needed** (upstream has modes) | **TODO** |

The IMX258 fallback matters: if cell 2 is actually the S5K3L6 module, the
chip ID at 0x0016 will not be 0x0258 and the DT node must change both the
address and the driver (mainline has no S5K3L6 driver).

---

## 5. Build result (host, own copy)

Built in `/tmp/opencode/sensors-uw-front`, a git worktree of
`/home/cj/flip3-scratch/kernels/mainline-linux` with the current b2q camera
state copied in (`/home/cj/flip3-scratch/out/kernel-build` was not used).

```
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- defconfig
scripts/config --enable MEDIA_CAMERA_SUPPORT --enable VIDEO_V4L2_SUBDEV_API \
               --module VIDEO_IMX258 --module VIDEO_IMX374 --module VIDEO_IMX563
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig
make -j4 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     drivers/media/i2c/imx374.ko drivers/media/i2c/imx258.ko
make -j4 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- qcom/sm8350-samsung-b2q.dtb
```

Result:

* `CC [M] drivers/media/i2c/imx374.o` and `imx258.o`: **clean, no warnings**.
* `LD [M] .../imx374.ko` and `imx258.ko`: linked. Because this is a source-only
  tree with no `vmlinux`/`Module.symvers`, modpost reports unresolved external
  symbols; the build was finished with `KBUILD_MODPOST_WARN=1`. That is an
  environment limitation, not a driver error - the objects compile cleanly.
* `DTC arch/arm64/boot/dts/qcom/sm8350-samsung-b2q.dtb`: **compiles** with the
  new sensor nodes and endpoints.

---

## 6. TODO

1. Confirm the IMX374 7-bit address and CCI master (scan).
2. Confirm the IMX258 address and whether cell 2 is IMX258 or S5K3L6.
3. Determine the real CSI-2 lane count for both sensors.
4. Reconcile the IMX258 vendor link rates (505/540/566/646 MHz) with the
   upstream menu (633.6 / 320 MHz) and pick the matching mode.
5. Reverse the vendor mode register sequence for IMX374 (the `camera.ko`
   setfile tables are a starting point: 8-byte `{reg, val}` entries).
6. Make the IMX374 driver request its supplies explicitly instead of relying
   on `regulator-always-on`.
7. Add a `sony,imx374` DT binding (`Documentation/devicetree/bindings/media/i2c/`).

---

## 7. First hardware test (later, when the phone is free)

1. Apply patches 0011-0014 to the kernel, rebuild the camera overlay and the
   modules (`s2mpb02-regulator`, `imx258`, `imx374`, `v4l2-cci`), and boot the
   overlay as in `runtime/apply.sh`. `apply.sh` currently loads only
   `imx563.ko`; `insmod` the two new modules by hand (or extend the script).
2. Check the rails are on at the right voltages:
   `grep -H . /sys/class/regulator/regulator.*/{name,microvolts,state} | grep s2mpb02-ldo`
   (expect LDO4 1.2 V, LDO10 1.8 V, LDO12 2.7 V, LDO5 1.05 V, LDO9 1.8 V,
   LDO15 2.8 V).
3. Resolve the CCI buses from the DT (do not hard-code `/dev/i2c-N`): the UW
   node is `cci1_i2c0`, the front node is `cci0_i2c1`.
4. With MCLK1/MCLK2 enabled (bind the sensor drivers, then check
   `clk_summary` for `cam_cc_mclk1_clk` / `cam_cc_mclk2_clk`), scan the buses at
   the candidate addresses and read register `0x0016`:
   * UW: expect `0x0258`; if the read gives a different Sony ID, check whether
     the module is the S5K3L6 variant.
   * Front: expect `0x0374`; if no address ACKs, retry 0x1a, 0x20, 0x34, 0x36
     before changing the DT.
5. Only after a chip ID matches, validate the media topology with `media-ctl`
   and try a capture with `v4l2-ctl` (v4l-utils is staged on the host, see
   `PHASE7-address.md`).
