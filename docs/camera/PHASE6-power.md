# Camera bring-up - Phase 6: S2MPB02 camera power

Goal: power the IMX563 rails so the chip-ID read at register `0x0016` can
succeed, then re-run the harness and attempt a capture.

Everything ran on the live Galaxy Z Flip3 (b2q, SM8350) at
`ssh root@172.16.42.1`, kernel `7.4.0-rc7-b2q-gd74658b96e25-dirty`, without a
reboot (uptime 1:02 -> 2:07). Nothing was flashed.

Result in one line: **the rails are now real and proven, but the IMX563 still
does not ACK and the chip ID was not read.** The harness is unchanged at
6 PASS / 0 FAIL / 2 SKIP and no frame was captured.

---

## 1. Reversing the S2MPB02 from the preserved vendor module

Reference: `/home/cj/flip3-scratch/firmware/stock_modules/5.4-gki/s2mpb02-regulator.ko`
(not stripped) and `mfd_s2mpb02.ko`.

The vendor MFD talks to the PMIC with `i2c_smbus_read/write_byte_data`, i.e.
8-bit register, 8-bit value. The regulator descriptors were decoded from the
module itself rather than guessed:

* Disassembly of `s2m_enable`/`s2m_is_enabled_regmap` reads `enable_reg` at
  descriptor `+0xb4` and `enable_mask` at `+0xb8`.
* `s2m_get/set_voltage_sel_regmap` reads `vsel_reg` at `+0x98` and `vsel_mask`
  at `+0x9c`.
* The descriptor array is `regulators` at `.data+0xe8`, stride `0x110`
  (confirmed by the `.data` relocation records), with `min_uV`/`uV_step` at
  `+0x50`/`+0x54`.

Decoded table (all 18 LDOs + bucks):

| Rail | vsel/enable reg | vsel mask | enable mask | min_uV | uV step |
|---|---|---|---|---|---|
| LDO1..LDO5 | 0x1e..0x22 | 0x7f | 0x80 | 600000 | 12500 |
| LDO6..LDO18 | 0x23..0x2f | 0x7f | 0x80 | 600000 | 25000 |
| BUCK1/BUCK2 | 0x0c/0x0e | 0xff | (en 0x0b/0x0d mask 0xc0) | 400000 | 6250 |
| BB | 0x10 | 0xff | (en 0x0f mask 0xc0) | 2600000 | 12500 |

So LDO n is a single register `0x1d + n`: bits [6:0] select the voltage
(`V = 600000 + sel * step`), bit 7 enables the output.

IMX563 rails from the stock DTBO (`sensor_rear_wide`):

| Rail | Reg | Target | Selector | Written value |
|---|---|---|---|---|
| VDIG  | L3  0x20 | 1.1 V | (1100000-600000)/12500 = 40 = 0x28 | 0xa8 |
| V_C1  | L6  0x23 | 1.8 V | (1800000-600000)/25000 = 48 = 0x30 | 0xb0 |
| VIO   | L8  0x25 | 1.8 V | 48 = 0x30 | 0xb0 |
| VANA  | L14 0x2b | 2.8 V | (2800000-600000)/25000 = 88 = 0x58 | 0xd8 |

## 2. Driver

`drivers/regulator/s2mpb02-regulator.c` (`CONFIG_REGULATOR_S2MPB02`): an I2C
driver using `regmap` and the standard `regulator_*_regmap` helpers. It
registers **only** the four IMX563 rails. Registering every vendor rail on a
live system would let the regulator core's unused-regulator cleanup switch
off rails whose real consumers (e.g. the display's `panel_vci_sub` on LDO11)
are invisible to a freshly probed driver.

## 3. Device tree

Added to the camera overlay:

* `i2c-cam-pmic`: `i2c-gpio` on TLMM GPIO 78 (SDA) / 79 (SCL), matching the
  stock `sw_i2c1`, with `s2mpb02@59`.
* Four LDO children (`s2mpb02-ldo3/6/8/14`), `regulator-always-on`, at the
  voltages above.
* `cam_mclk0_default` pinmux (GPIO 100 -> `cam_mclk`) and MCLK pinctrl on the
  sensor node. This was a real gap: `pin 100` was `UNCLAIMED` before, so the
  MCLK clock never reached the sensor pin.
* Sensor supplies `vddd`/`vddio`/`vdda` pointing at the rails.

## 4. Evidence

Rails registered on the live phone:

```
i2c-gpio soc@0:i2c-cam-pmic: using lines 621 (SDA) and 622 (SCL)
s2mpb02-regulator 2-0059: registered s2mpb02-ldo3
s2mpb02-regulator 2-0059: registered s2mpb02-ldo6
s2mpb02-regulator 2-0059: registered s2mpb02-ldo8
s2mpb02-regulator 2-0059: registered s2mpb02-ldo14
```

Direct reads of the PMIC over `/dev/i2c-2` after registration (a small static
`i2cscan` helper, no download):

```
addr 0x59 reg 0x20: a8      # LDO3  enabled, sel 0x28 -> 1.1 V
addr 0x59 reg 0x23: b0      # LDO6  enabled, sel 0x30 -> 1.8 V
addr 0x59 reg 0x25: b0      # LDO8  enabled, sel 0x30 -> 1.8 V
addr 0x59 reg 0x2b: d8      # LDO14 enabled, sel 0x58 -> 2.8 V
```

These match the decoded selectors exactly - the rails really are on at the
right voltages, not merely "registered".

CCI itself is functional. Positive control: after briefly powering the cci1
camera rails through the PMIC (restored afterwards), previously clamped buses
answered:

```
bus 5: 0x51 ACK, 0x59 ACK
bus 6: 0x0c ACK, 0x50 TIMEOUT
```

So the mainline CCI driver does perform real I2C transactions on this phone.

The IMX563, however, never ACKs:

```
imx563 3-001a: Error reading reg 0x0016: -6
imx563 3-001a: error -ENXIO: failed to read chip id 563
```

`-ENXIO` is set by the CCI ISR on a NACK error bit. What was tried, on
hardware:

* reset GPIO logical level 0 and 1 (both reset polarities);
* MCLK pinmux added (GPIO 100 now `cam_mclk`);
* classified scans of all four CCI adapters (addresses 0x08..0x77) with the
  sensor powered, using 1-byte write, 1-byte read, and a 16-bit register read
  of `0x0016`;
* a full 2-byte register write (`0x0100 = 0x00`) to 0x1a.

No address on any CCI bus ACKed for the sensor. Two candidate explanations
remain, and the evidence does not yet choose between them:

1. the 7-bit address is not `0x1a` (it was inferred, not proven), or the
   sensor is on a different CCI master than the DT node says; or
2. the sensor is not actually running (reset/clock sequencing), even though
   its rails are on.

## 5. Harness

Before this phase (as handed over): `6 PASS, 0 FAIL, 2 SKIP`.

After applying the overlay with the power driver:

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

No frame was captured. `main-capture` is a SKIP, not a PASS: v4l-utils is not
installed and could not be downloaded. The phone's Wi-Fi (`wlp1s0`) connects to
"<home-wifi>" and then loses the beacon repeatedly, and the host USB link has no
default route, `ip_forward=0` and no passwordless sudo, so NAT could not be set
up either. This is the same blocker as Phase 5.

`main-sensor-driver` PASS still means "driver bound", not "sensor identified".

## 6. Cleanup / health

`remove.sh` unloaded `imx563`, `qcom-camss`, `i2c-qcom-cci`, `v4l2-cci`,
`camcc-sm8350`, `s2mpb02_regulator`, `i2c_gpio` and `dtbo-loader`, restored the
phone's original modules and removed the overlay. Afterwards:

```
no camera modules
no camera DT nodes
systemctl --failed: empty
uptime: 2:07 (no reboot)
```

All PMIC rails touched for the CCI control experiment were written back to
their original values and verified.

## 7. Deliverables

Under `kernel/camera/`:

* `0008-regulator-add-s2mpb02-camera-pmic-driver.patch`
* `0009-arm64-dts-b2q-camera-add-s2mpb02-power.patch`

Runtime scripts `apply.sh`/`remove.sh` now copy/load/unload the S2MPB02
regulator and `i2c-gpio`.

## 8. Exact next step

Determine the IMX563's real 7-bit address and CCI master from the vendor
`camera.ko`/`com.samsung.sensormodule.0_sony_imx563_*.bin` (or the
`imx563_palette` HAL), then re-read `0x0016`. If the address is confirmed and it
still NACKs, the next check is whether `cam_cc_mclk0_clk_src` is actually
enabled during probe (its hardware-enable bit read `N` while idle), because a
sensor with no MCLK will not ACK. Only after an ACK is it worth adding the full
mode register sequence and attempting a capture.
