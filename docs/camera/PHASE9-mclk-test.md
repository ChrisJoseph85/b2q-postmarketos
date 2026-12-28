# Camera bring-up - Phase 9: MCLK on hardware, CCI still silent

Goal: with the phone back on USB, run the prepared one-shot bring-up (overlay
with the MCLK power-domain fix), read back MCLK0/camcc, scan CCI0 master 0,
read chip ID `0x0016`, and run the harness.

**Result in one line: MCLK0 is now proven enabled on hardware (the Phase 7
open question is closed), but the IMX563 still does not ACK at any address -
not even at address level - and no chip ID could be read. No frame.**

---

## 1. What ran

Host: `cd kernel/camera/runtime && ./camera-bringup.sh`, log
`/tmp/opencode/camera-next.log`. The overlay was built from
`dtsi/sm8350-samsung-b2q-camera.dtsi` (patch 0010 applied, `power-domains` on
`sensor@1a`), applied with the dtbo-loader, then
`camcc-sm8350 -> qcom-camss -> i2c-qcom-cci -> imx563` (+ i2c-gpio, S2MPB02)
loaded.

Phone: `samsung-b2q`, `7.4.0-rc7-b2q-gd74658b96e25-dirty`, reachable as
`root@172.16.42.1`, 0 failed units before and after.

## 2. MCLK0 / camcc - the open question is now closed

Held runtime-active (`power/control = on`, driver rebound), sampled by the
script:

```
cam_cc_mclk0_clk_src   1  1  0  19200000  ...  Y  deviceless
cam_cc_mclk0_clk       1  1  0  19200000  ...  Y  3-001a
MCLK0 branch (0xad0e018): 0x00000001
Titan top GDSC (0xad0c120): 0xf8282800
```

* `cam_cc_mclk0_clk_src` is enabled at **19.2 MHz** (enable_count 1).
* `0xe018` bit 0 = 1: the MCLK0 branch is enabled and not halted.
* `0xc120` bit 31 = 1: the Titan top GDSC is ON.
* GPIO 100 is muxed to `cam_mclk` by `3-001a` (pinctrl-pins), so the clock
  reaches the pin.

**MCLK was not the blocker.** (It was the thing to prove, and Phase 7's
"not measured" is now measured.)

## 3. CCI0 master 0 - no ACK, at any address

`/dev/i2c-3` is `cci@ac4f000/i2c-bus@0` (resolved from the DT path, not a
hard-coded number).

```
scanning /dev/i2c-3 0x08..0x77 (reg 0x0016)
0 address(es) ACKed
chip id 0x0016 at 0x1a: read failed
```

The scan only reports a *complete* register read, so it cannot distinguish an
address NACK from a register NACK. Address-only probes (`reg 0x0000`, the
write phase is ACKed/NACKed by the address alone) at the candidate list:

```
0x10, 0x1a, 0x20, 0x34, 0x36  ->  ENXIO (NACK) on every one
```

So the IMX563 is not answering even at address level - this is not a wrong
chip-ID register.

### 3.1 Bus electrical state (read-only, TLMM pad registers)

`b2q-cam-tool regread` of the TLMM IN registers (`0xf100000 + n*0x1000 + 4`),
CCI pinmux confirmed by `pinmux-pins`:

| Pins | Bus | Level |
|---|---|---|
| GPIO107/108 (CCI0 master0) | i2c-3 | **1 / 1** (idle high, pull-up) |
| GPIO109/110 (CCI0 master1) | i2c-4 | 0 / 0 |
| GPIO111/112 (CCI1 master0) | i2c-5 | 0 / 0 |
| GPIO113/114 (CCI1 master1) | i2c-6 | 1 / 1 |

Vendor (`stock_vendor_boot.dts`, `cam_cci0`) confirms DATA0/CLK0 = 107/108,
DATA1/CLK1 = 109/110, so our pin mapping is right. The sensor bus is
idle-high: pull-ups are present and the lines are not clamped.

### 3.2 Error classes

* bus 3 (CCI0 m0): `-ENXIO` - a real NACK from the controller.
* bus 4 (CCI0 m1), bus 5 (CCI1 m0), bus 6 (CCI1 m1): `Connection timed out`
  (`master N queue 0 timeout`) - the lines of those buses are held low, the
  signature of an attached but unpowered camera module. That is consistent:
  the S2MPB02 driver registers only the four IMX563 LDOs, so the other
  cameras' rails (e.g. the front camera's VIO on LDO10 in the vendor DT) are
  off.

### 3.3 Iterations this phase (one variable at a time)

Every attempt below was built as a private overlay under `/tmp/opencode` and
applied with `DTBO=<variant> ./camera-bringup.sh` (`apply.sh` gained a
backwards-compatible `DTBO` override for this):

1. **CCI0 at 400 kHz** instead of 1 MHz (vendor defines 100k/400k/1M modes;
   an all-address NACK can be an overspeed artifact). Result: still
   `0 address(es) ACKed`, `0x1a` NACK.
2. **Reset driven manually, with MCLK running.** Built a variant without
   `reset-gpios` so the driver leaves GPIO136 alone, and added
   `tools/b2q-gpio-tool.c` (static aarch64, GPIO v2 chardev - the phone has no
   `/sys/class/gpio` and no libgpiod) to drive the line by hand:

   | Reset (GPIO136) | MCLK | Probe 0x1a |
   |---|---|---|
   | held released (high) | on | NACK |
   | pulse low 50 ms -> release, 150 ms | on | full scan: 0 ACKed |
   | held asserted (low) | on | NACK |

   Sequencing and polarity are ruled out; Phase 6 had already tried both
   polarities through the driver.

### 3.4 Rails

`/sys/class/regulator` readback while the stack was up:

```
s2mpb02-ldo3   enabled 1100000 uV   (VDIG)
s2mpb02-ldo6   enabled 1800000 uV   (V_C1)
s2mpb02-ldo8   enabled 1800000 uV   (VIO)
s2mpb02-ldo14  enabled 2800000 uV   (VANA)
```

These are the Phase 6 register values (0xa8/0xb0/0xb0/0xd8) via the driver.
A fresh direct PMIC re-read was **not** done this phase: the deployed
`b2q-cam-tool i2c-read` uses 16-bit register addressing and the S2MPB02 is an
8-bit-register device, so such a read would return garbage. Phase 6's direct
reads stand.

Note the imx563 driver never requests these supplies (`regulator_bulk_enable`
is absent); they stay on because the regulator driver marks them
`regulator-always-on`. That is a latent bug for a future driver revision.

## 4. Chip ID

`0x0016` at `0x1a`: no answer (`-ENXIO`). Expected `0x0563` was never read.
This is consistent with 3: the address itself NACKs.

## 5. Harness

With overlay + modules + v4l-utils:

```
PASS camss-driver / cci-driver / camcc-clocks / main-sensor-driver
PASS video-nodes (9) / media-nodes (2)
PASS main-sensor-topology / csiphy-topology / csid-topology / vfe-topology
FAIL main-capture  imx563 entity is not linked to any /dev/video* node
Summary: 10 PASS, 1 FAIL, 0 SKIP
```

After cleanup (`./camera-bringup.sh --clean`), clean phone:

```
Summary: 0 PASS, 7 FAIL, 1 SKIP
```

The `10 PASS` includes `main-sensor-driver` = "driver bound", which is not
identification. `main-capture` only PASSes once the sensor answers and a
mode is written.

## 6. Frame

**Not captured.** The sensor never answered, so no mode sequence was written
and no capture was attempted. `v4l2-ctl`/`media-ctl` are installed and working
on the phone, ready for the moment there is an ACK.

## 7. Conclusion

MCLK is on. The CCI0 master 0 bus is electrically idle-high and the controller
returns real NACKs. The sensor does not respond at address level for any of
0x08..0x77, at 1 MHz or 400 kHz, with reset held released, pulsed or asserted.
The remaining explanations are hardware-side, not clock-side:

1. the IMX563 module is not (well) connected / its rail does not reach it -
   note that the module's own EEPROM (0x50, CCI1 master1, VIO on) also timed
   out; or
2. the sensor is dead; or
3. it is not on CCI0 master 0 at all (the vendor DT says it is, and the other
   CCI buses are clamped-low/unpowered).

## 8. Exact next step

Before more software: verify the rear-wide camera module connection and that
the S2MPB02 outputs actually reach the sensor connector (the module EEPROM
timing out on a powered bus is the strongest hint). If hardware is fine, the
next software lever is to extract the real slave address/master from the
vendor userspace sensor library rather than the (zeroed) HAL metadata, and to
make the imx563 driver request its supplies explicitly.

## 9. Cleanup / health

`./camera-bringup.sh --clean` ran `remove.sh`: camera modules and DT nodes are
gone (`lsmod`/`/proc/device-tree` clean), the extra `b2q-gpio-tool` was deleted
from the phone. `PM: mmcx: unable to remove subdomain cam_cc_titan_top_gdsc`
is logged on unload but `pm_genpd_summary` shows no Titan GDSC left - it is a
teardown-order warning, not a leak. 0 failed units, ssh works, uptime
continuous (no reboot).

Host-side changes kept: `apply.sh` `DTBO` override, `tools/b2q-gpio-tool.c`
(+ built binary). Experimental dtsi/overlays live only under
`/tmp/opencode/phase9*`.
