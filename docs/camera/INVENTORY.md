# Camera hardware inventory - Galaxy Z Flip3 (b2q, SM-F711B, SM8350)

Phase 1 of camera bring-up. Everything here comes from local, read-only sources:
stock firmware DTBO/DTS, the preserved stock camera blobs, and the mainline
kernel tree. Nothing was changed on the phone.

## 0. Sources

| ID | Path |
|---|---|
| **[DTBO]** | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_dtbo0.dts` (decompiled from `dtbo.img`, 16202 lines) |
| **[VBOOT]** | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_vendor_boot.dts` (decompiled from `vendor_boot.img`) |
| **[HAL]** | `/home/cj/flip3-scratch/firmware/stock_camera/lib64-camera/` (Samsung camera HAL sensor libraries) |
| **[KO]** | `/home/cj/flip3-scratch/out/b2q/camera/preserve/analysis/camera_ko.nm.txt` and `camera_ko.strings.txt` (analysis of the stock vendor `camera.ko`, preserved) |
| **[MAINLINE]** | `/home/cj/flip3-scratch/kernels/mainline-linux` |

Line numbers are 1-based line numbers in the decompiled DTS files.

---

## 1. Camera modules

Samsung's DT does not name the sensor part in the camera nodes; the nodes are
generic `qcom,cam-sensor` with a `cell-index`. The mapping below combines the
DTB node roles with the HAL/kernel sensor names (section 2), and is marked
inferred where it goes beyond the DT.

| Role | DTB node ([DTBO]) | cell-index | CSIPHY | CCI overlay target | MCLK GPIO | Reset GPIO | Sensor |
|---|---|---|---|---|---|---|---|
| Rear wide (main, AF+OIS) | `sensor_rear_wide` / `qcom,cam-sensor0` (13914) | 0 | 0 | `&cam_cci0` (fragment@230, 13909) | 100 (`CAMIF_MCLK0`) | 136 (`CAM_RESET0`) | Sony IMX563 *(inferred)* |
| Rear ultra-wide | `sensor_rear_uw` / `qcom,cam-sensor2` (14121) | 2 | 2 | `&cam_cci1` (fragment@231, 14056) | 101 (`CAMIF_MCLK1`) | 106 (`UWCAM_RST_N`) | Sony IMX258 *(inferred, alt. S5K3L6)* |
| Front | `sensor_front` / `qcom,cam-sensor1` (13964) | 1 | 3 | `&cam_cci0` (fragment@230) | 102 (`CAMIF_MCLK2`) | 202 (`VT10M1_RST_N`) | Sony IMX374 *(inferred)* |
| Front (full-res) | `sensor_front_full` / `qcom,cam-sensor12` (14009) | 12 | 3 | `&cam_cci0` (fragment@230) | 102 (`CAMIF_MCLK2`) | 202 (`VT10M1_RST_N`) | Sony IMX374 *(inferred)* |

Rear vs front is explicit in the DT: the node names are
`sensor_rear_wide`, `sensor_rear_uw`, `sensor_front`, and the orientation
properties differ:

- rear (both): `sensor-position-roll = <0x5a>` (90), `sensor-position-yaw = <0xb4>` (180)
- front (both): `sensor-position-roll = <0x10e>` (270), `sensor-position-yaw = <0x00>`

The front camera is exposed twice (cells 1 and 12) on the same CSIPHY3, MCLK2 and
reset GPIO - a normal-resolution and a full-resolution node for the same sensor.

### 1.1 Rear wide (main) - [DTBO] 13914-13962

```
sensor_rear_wide: qcom,cam-sensor0 {
    cell-index = <0x00>;
    compatible = "qcom,cam-sensor";
    csiphy-sd-index = <0x00>;
    actuator-src = <&actuator_rear_wide>;
    eeprom-src = <&eeprom_rear_wide>;
    ois-src = <&ois_rear>;
    led-flash-src = <&led_flash_rear_wide>;
    cam_vdig-supply = <&s2mpb02_l3>;
    cam_vio-supply = <&s2mpb02_l8>;
    cam_vana-supply = <&s2mpb02_l14>;
    cam_v_custom1-supply = <&s2mpb02_l6>;
    cam_clk-supply = <&cam_cc_titan_top_gdsc>;
    rgltr-min-voltage = <0x10c8e0 0x1b7740 0x2ab980 0x00 0x1b7740>;
    gpios = <&tlmm>, <0x64 0x00>, <&tlmm>, <0x88 0x00>;
    gpio-reset = <0x01>;
    gpio-req-tbl-label = "CAMIF_MCLK0", "CAM_RESET0";
    cci-master = <0x00>;
    clocks = <&clock_camcc>, <0x4e>;
    clock-rates = <0x124f800>;
    cam,ois = <0x01>;
```

- MCLK0 = GPIO 100, reset = GPIO 136 (`0x64`, `0x88`).
- MCLK 19.2 MHz (`0x124f800`), camcc clock index 78 (`0x4e`).
- Rails: VDD digital 1.1 V (`0x10c8e0`), VIO 1.8 V, VANA 2.8 V (`0x2ab980`), custom1 1.8 V.
- It is the only camera with an actuator, OIS and flash.

### 1.2 Rear ultra-wide - [DTBO] 14121-14166

```
sensor_rear_uw: qcom,cam-sensor2 {
    cell-index = <0x02>;
    csiphy-sd-index = <0x02>;
    eeprom-src = <&eeprom_rear_uw>;
    led-flash-src = <&led_flash_rear_uw>;
    cam_vdig-supply = <&s2mpb02_l4>;
    cam_vio-supply = <&s2mpb02_l10>;
    cam_vana-supply = <&s2mpb02_l12>;
    rgltr-min-voltage = <0x124f80 0x1b7740 0x2932e0 0x00>;
    gpios = <&tlmm>, <0x65 0x00>, <&tlmm>, <0x6a 0x00>;
    gpio-req-tbl-label = "CAMIF_MCLK1", "UWCAM_RST_N";
    cci-master = <0x00>;
    clocks = <&clock_camcc>, <0x50>;
    clock-rates = <0x124f800>;
```

- MCLK1 = GPIO 101, reset = GPIO 106 (`0x65`, `0x6a`), 19.2 MHz, camcc index 80.
- Rails: 1.2 V (`0x124f80`), 1.8 V, 2.7 V (`0x2932e0`).

### 1.3 Front - [DTBO] 13964-14008 (cell 1) and 14009-14055 (cell 12)

```
sensor_front: qcom,cam-sensor1 {
    cell-index = <0x01>;
    csiphy-sd-index = <0x03>;
    eeprom-src = <&eeprom_front>;
    cam_vdig-supply = <&s2mpb02_l5>;
    cam_vio-supply = <&s2mpb02_l9>;
    cam_vana-supply = <&s2mpb02_l15>;
    rgltr-min-voltage = <0x100590 0x1b7740 0x2ab980 0x00>;
    gpios = <&tlmm>, <0x66 0x00>, <&tlmm>, <0xca 0x00>;
    gpio-req-tbl-label = "CAMIF_MCLK2", "VT10M1_RST_N";
    cci-master = <0x01>;
    clocks = <&clock_camcc>, <0x52>;
    clock-rates = <0x16e3600>;
```

- MCLK2 = GPIO 102, reset = GPIO 202 (`0x66`, `0xca`), 24 MHz (`0x16e3600`), camcc index 82.
- Rails: 1.05 V (`0x100590`), 1.8 V, 2.8 V.

> Note: `cci-master` is quoted literally from each node. The rear-wide sensor is
> declared under `&cam_cci0` with `cci-master = <0>`; its EEPROM/actuator are
> declared under `&cam_cci1`. The front sensor is declared under `&cam_cci0` but
> carries `cci-master = <1>`. Whether `cci-master` is per-CCI or global is a
> driver detail ([KO] `cam_cci`), not something the DT settles.

---

## 2. Sensor identities

**The DTBO contains no sensor part numbers.** The names come from the stock
kernel module and the HAL, correlated to DT `cell-index`:

[HAL] files (numeric prefix = DT cell-index):
```
com.samsung.sensormodule.0_sony_imx563_DV0_DV1.bin
com.samsung.sensormodule.0_sony_imx563_DV2.bin
com.samsung.sensormodule.1_sony_imx374.bin
com.samsung.sensormodule.12_sony_imx374.bin
com.samsung.sensormodule.2_sony_imx258.bin
com.samsung.sensormodule.2_lsi_s5k3l6.bin
```

[KO] `camera_ko.nm.txt` (15 imx563 symbols), e.g.:
```
sensor_imx258_setfile_A_mipi_505_mhz
sensor_imx374_setfile_A_mipi_FULL_897_mhz
sensor_imx563_setfile_...
```
[KO] `camera_ko.strings.txt`: `[ASTRO_DBG] sensor_id != SENSOR_ID_IMX563`.

Conclusion (this is an **inference** from module-name correlation, not a
register read):

| Camera | Sensor | Confidence | Why |
|---|---|---|---|
| Rear wide (main) | **Sony IMX563** | high | `sensormodule.0_*imx563*` matches cell 0; kernel has IMX563 setfiles and a `SENSOR_ID_IMX563` string |
| Front | **Sony IMX374** | high | `sensormodule.1_*` and `.12_*imx374` match cells 1 and 12; kernel IMX374 setfiles |
| Rear ultra-wide | **Sony IMX258** (alt. module: Samsung S5K3L6) | medium-high | kernel has only IMX258 setfiles; HAL ships both IMX258 and S5K3L6 module bins for cell 2 |

The definitive check is to read the sensor ID over I2C at runtime (later phase).

---

## 3. Supporting peripherals

### 3.1 Actuator (rear-wide AF) - [DTBO] 14061-14080, under `&cam_cci1`

```
actuator_rear_wide: qcom,actuator0 {
    reg = <0x18>;
    slave-addr = <0x18>;
    cam_vaf-supply = <&s2mpb02_l13>;   /* 2.8 V */
    cam_vio-supply = <&s2mpb02_l8>;    /* 1.8 V */
    cci-master = <0x01>;
```

### 3.2 EEPROMs

| EEPROM | Where | Address | Rail |
|---|---|---|---|
| Rear wide `qcom,eeprom0` ([DTBO] 14081) | `&cam_cci1` | `slave-addr = <0xa0>` (7-bit 0x50) | `s2mpb02_l8` |
| Rear UW `qcom,eeprom2` ([DTBO] 14101) | `&cam_cci1` | `slave-addr = <0xa2>` (7-bit 0x51) | `s2mpb02_l10` |
| Front `qcom,eeprom1` ([DTBO] 14174) | `&qupv3_se6_i2c` (fragment@232), 1 MHz | `slave-addr = <0xa2>` | `s2mpb02_l9` |

The front EEPROM is **not** on a CCI bus - it hangs off the QUP serial-engine
I2C controller `qupv3_se6_i2c`.

### 3.3 OIS MCU - [DTBO] 14203-14240, under `&qupv3_se2_i2c`

```
ois_rear: qcom,ois@51 {
    reg = <0x51>;
    slave-addr = <0xc4>;
    slave-id = <0x460>;
    cam_vio-supply = <&s2mpb02_l7>;    /* 1.8 V  */
    cam_vdig-supply = <&s2mpb02_l18>;  /* 3.3 V  */
    cam_vaf-supply = <&s2mpb02_l13>;   /* 2.8 V  */
    gpios = <&tlmm>, <0xad 0x00>, <&tlmm>, <0xa8 0x00>;
    gpio-req-tbl-label = "MCU_RESET0", "MCU_BOOT0";
```

- Reset GPIO 173, BOOT0 GPIO 168. Firmware `ois_mcu_stm32g_fw.bin` (STM32G MCU),
  HAL `com.samsung.ois.mcu_stm32g.so` ([HAL]).
- The node is `@51` while `slave-addr` is the 8-bit form `0xc4` (= 7-bit 0x62);
  both values are quoted literally from the DT and disagree - worth checking
  on hardware later.

### 3.4 Flash / torch

- PM8350C flash LED controller: `pm8350c_flash: qcom,flash_led@ee00`,
  `compatible = "qcom,pm8350c-flash-led"` ([DTBO] 1791).
- Camera flash nodes `led_flash_rear_wide` (`qcom,camera-flash0`, cell 0) and
  `led_flash_rear_uw` (`qcom,camera-flash2`, cell 2) ([DTBO] 13876, 13886).
- Flash/torch enable pins: `gpio115`, `gpio155` ([DTBO] 185 fragment).

### 3.5 Power rails: S2MPB02 PMIC

`[DTBO] 8693`:
```
s2mpb02_pmic: s2mpb02_pmic@59 {
    compatible = "s2mpb02,s2mpb02mfd";
    reg = <0x59>;
```
It sits on `sw_i2c1: i2c@51`, which is an `i2c-gpio` bus on TLMM GPIOs 78/79
([DTBO] 8680-8692). Rails used by the camera stack: L3, L4, L5, L6, L7, L8, L9,
L10, L12, L13, L14, L15, L18. There is no mainline driver for S2MPB02 in the
current kernel tree (`grep -rin s2mpb02 drivers/` in [MAINLINE] returns nothing).

---

## 4. CSI / ISP block map (stock vendor_boot DTS, [VBOOT])

| Block | Instances | Compatible | Addresses |
|---|---|---|---|
| CSIPHY | 6 | `qcom,csiphy-v1.2.3` | 0 `0xac6a000`, 1 `0xac6c000`, 2 `0xac6e000`, 3 `0xac70000`, 4 `0xac72000`, 5 `0xac74000` (each 0x2000) - [VBOOT] 19713+ |
| CCI | 2 | `qcom,cci` | cci0 `0xac4f000`, cci1 `0xac50000` - [VBOOT] 19863, 19953 |
| CSID | 3 | `qcom,csid580` | csid0 `0xacb5200`, csid1 `0xacc4200`, csid2 `0xacf0200` - [VBOOT] 20829+ |
| CSID lite | 2 | `qcom,csid-lite580` | [VBOOT] 20991, 21032 |
| VFE | 3 | `qcom,vfe580` | vfe0 `0xacb4000`, vfe1 `0xacc3000`, vfe2 `0xacef000` (+ camnoc `0xac42000`) - [VBOOT] 20874+ |
| VFE lite | 2 | `qcom,vfe-lite580` | [VBOOT] 21011, 21052 |
| CamCC | 1 | `qcom,lahaina-camcc-v2` | `0xad00000` - [VBOOT] 6173 |
| ICP (Cortex-A5) | 1 | `qcom,a5` | [VBOOT] 21118 |
| Camera reserved mem | 1 | - | `pil_camera_region@85200000`, size `0x500000` - [VBOOT] 71 |

This is the Spectra 580 generation (CSIPHY 1.2.3 / CSID580 / VFE580).

Sensor-to-CSIPHY assignment (from [DTBO]): main -> CSIPHY0, ultra-wide ->
CSIPHY2, front -> CSIPHY3. The DT does not name the CSID/VFE each sensor uses at
runtime (that is decided by the vendor driver's resource manager).

---

## 5. Mainline support status (verified in [MAINLINE] today)

| Item | Status | Evidence |
|---|---|---|
| `qcom,sm8350-camss` | **Missing** | `drivers/media/platform/qcom/camss/camss.c` match table has msm8916..sm8650, x1e80100 - no sm8350 |
| CAMSS nodes in `sm8350.dtsi` | **Missing** | `grep -nE 'camss\|csiphy\|cci\|camcc' arch/arm64/boot/dts/qcom/sm8350.dtsi` returns nothing |
| CCI SM8350 compatible | **Missing** | `drivers/i2c/busses/i2c-qcom-cci.c` has sm8250/sm8450, no sm8350 |
| IMX563 driver | **Missing** | `drivers/media/i2c/` has no imx563 |
| IMX374 driver | **Missing** | `drivers/media/i2c/` has no imx374 |
| IMX258 driver | **Present** | `drivers/media/i2c/imx258.c` |
| CAMCC SM8350 clock driver | **Missing** | `drivers/clk/qcom/` has camcc-sm8250/sm8450/sm8550... but no camcc-sm8350 |
| S2MPB02 regulator driver | **Missing** | `grep -rin s2mpb02 drivers/` returns nothing |

Consequence: on the phone today there is no CAMSS driver, no CCI driver, no
`/dev/video*`, `/dev/media*` or sensor nodes - which is exactly what the test
harness asserts and currently fails.

---

## 6. What is still unknown (not determinable from local evidence)

1. Sensor I2C slave addresses: the Samsung sensor nodes have no `reg`
   property, so they are only in the vendor `camera.ko`/HAL, not the DTBO.
2. The exact sensor IDs - must be read over I2C at runtime.
3. Which CSID/VFE path each sensor uses at runtime.
4. Whether cell 2 is IMX258 or S5K3L6 on this particular unit.

The test harness (`tests/camera/test_camera.sh`) is written to answer 1-3
empirically as the drivers land.
