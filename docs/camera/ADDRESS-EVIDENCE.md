# Camera bring-up - IMX563 address and CCI-master evidence

Host-only forensic pass over the preserved vendor userspace, vendor kernel
module and stock DTBO. Nothing was applied to the phone.

**Bottom line**

| Question | Answer | Confidence |
|---|---|---|
| Which CCI master is the IMX563 on? | **CCI0, master 0** (`cci0_i2c0`, `/dev/i2c-3`) | **Proven** by all 8 stock DTBOs |
| Which master is the rear-wide module EEPROM on? | **CCI1, master 1** (`cci1_i2c1`, `/dev/i2c-6`), 7-bit **0x50** | **Proven** by all 8 stock DTBOs + the HAL blob |
| IMX563 7-bit slave address | **Not stated anywhere in the preserved vendor files.** Best candidate `0x1a`; strongest alternative `0x10` | **Unproven** |

The important correction to the premise: the EEPROM is *not* on the sensor's
bus. It is on CCI1 master 1, a different CCI controller and a different pair of
pins. An EEPROM timeout on CCI0 master 0 is therefore expected and says
nothing about the IMX563 address. Phase 9 already probed the EEPROM on its
correct bus (0x50 on CCI1 master 1) and it timed out there too - that points at
module power/connection, not at a wrong address (see section 5).

---

## 1. Sources examined

| Source | Path | What it is |
|---|---|---|
| Stock camera overlays | `firmware/stock_boot/dts_decompiled/dtbo_blob.{0..7}` -> `dtbo*.dts` | 8 hardware variants of the camera DTBO. All 8 agree (section 2). |
| Vendor base DT | `out/b2q/camera/preserve/dts/stock_vendor_boot.dts` | CCI/CSIPHY/CAMSS controllers, pin assignments, no sensor child nodes. |
| Module parameter blobs | `firmware/stock_camera/lib64-camera/com.samsung.sensormodule.0_sony_imx563_DV{0_DV1,2}.bin` | `QTI Chromatix Header` / `Parameter Parser V2.0.0` containers. |
| Sensor HAL library | `firmware/stock_camera/lib64-camera/com.samsung.sensor.imx563.so` | 21 KB aarch64 ELF, only exposure/AE functions (section 3.3). |
| Camera HAL | `firmware/stock_camera/lib64-hw/camera.qcom.so` | 14 MB aarch64 ELF; carries the module-data parser. |
| Vendor kernel module | `out/b2q/camera/preserve/kernel_modules/camera.ko` (4.9 MB, not stripped) | IMX563 setfiles and sensor driver. |
| Prior work | `INVENTORY.md`, `PHASE5-sensor.md`, `PHASE7-address.md`, `PHASE9-mclk-test.md` | Hardware results carried forward. |

Not available (and the reason the address cannot be settled): the phone's
`/vendor/etc/camera` XML/config files were never preserved. Every address the
HAL uses is loaded at runtime from those files or from the module `.bin`.

---

## 2. CCI / master map - what is proven

`cci-master` is 0/1 *within* the CCI controller the node is a child of. The
stock DTBO places each node under an explicit `&cam_cciN` overlay, so the
mapping is unambiguous. Pins come from `stock_vendor_boot.dts` `cam_cci0`
(GPIO 107/108 = master 0, 109/110 = master 1) and `cam_cci1` (111/112, 113/114).

| Device | DTBO node (dtbo0 line) | CCI target | `cci-master` | `slave-addr` (8-bit) | 7-bit |
|---|---|---|---|---|---|
| IMX563 rear-wide sensor | `qcom,cam-sensor0` (13914) | `&cam_cci0` (fragment@230) | **0** (13944) | - (no `reg`, no `slave-addr`) | ? |
| Rear-wide EEPROM | `qcom,eeprom0` (14082) | `&cam_cci1` (fragment@231) | **1** (14095) | **0xa0** (14096) | **0x50** |
| Rear-wide actuator | `qcom,actuator0` (14062) | `&cam_cci1` | 1 (14076) | 0x18 (14065) | 0x0c |
| Rear UW sensor | `qcom,cam-sensor2` (14121) | `&cam_cci1` | 0 (14145) | - | ? |
| Rear UW EEPROM | `qcom,eeprom2` (14102) | `&cam_cci1` | 0 (14115) | 0xa2 (14116) | 0x51 |
| Front sensor | `qcom,cam-sensor1` (13964) | `&cam_cci0` | 1 (13989) | - | ? |
| Front EEPROM | `qcom,eeprom1` (14175) | `&qupv3_se6_i2c` | (vestigial 1) | 0xa2 (14189) | 0x51 |
| Rear OIS | `qcom,ois@51` (14205) | `&qupv3_se2_i2c` | - | 0xc4 (14207) | 0x62 |

Cross-check across all 8 DTBO variants (scripted parse of each `dtbo*.dts`):

```
dtbo0..dtbo7  qcom,cam-sensor0  target=cam_cci0  cci-master=0x00  slave-addr=-
dtbo0..dtbo7  qcom,eeprom0      target=cam_cci1  cci-master=0x01  slave-addr=0xa0
```

The fragment numbers change between variants (fragment@230 vs 231 vs 222 ...)
but the targets and masters never do.

Mainline state (`kernel/camera/runtime/dtsi/sm8350-samsung-b2q-camera.dtsi`):
`imx563: sensor@1a` is under `cci0_i2c0` (lines 304-334); `cci0_i2c1`,
`cci1_i2c0` and `cci1_i2c1` are empty (lines 337-376). There is currently **no
EEPROM node at all**, so the only EEPROM probes have been manual.

Phase 9 bus numbering on the phone: `cci0_i2c0` = `/dev/i2c-3`,
`cci0_i2c1` = `/dev/i2c-4`, `cci1_i2c0` = `/dev/i2c-5`,
`cci1_i2c1` = `/dev/i2c-6`.

---

## 3. What the vendor data says about the IMX563 address

### 3.1 Stock DTBO: nothing

`qcom,cam-sensor0` (dtbo0 13914-13963) has `cci-master`, `csiphy-sd-index`,
`gpios`, regulators, `clock-rates = <0x124f800>` (19.2 MHz), but no `reg` and
no `slave-addr`. In the vendor design the sensor address is supplied by
userspace, not by DT.

### 3.2 Module parameter blobs: the field is not serialized at all

Container layout (verified from the header):

* file size `0x53540` (DV0_DV1) / `0x5a788` (DV2)
* metadata descriptors start at `0xf0`, 72 bytes each (`name[32]` + five u64)
* data section base `0x39340` (DV0_DV1) / `0x3e440` (DV2); the header stores
  data offset at `0xc0`, data size at `0xc8` (`0x1a1e0` / `0x1c328`), and
  `offset + size + 0x20` equals the file size exactly.

Metadata descriptor for `sensorSlaveAddress` (file `0x369a8`):

```
73 65 6e 73 6f 72 53 6c 61 76 65 41 64 64 72 65 73 73   sensorSlaveAddress
00 00 00 00 00 00 00 00   0x0000000000000000
ff ff ff ff 00 00 00 00   0x00000000ffffffff
98 90 01 00 00 00 00 00   0x0000000000019098   <- data offset
00 00 00 00 00 00 00 00   0x0000000000000000   <- size = 0
21 0c 00 00 00 00 00 00   0x0000000000000c21   <- schema id
```

`size = 0` means no value was written. The offset `0x19098` is shared with the
next descriptor (`sensorI2CFrequencyMode`, also size 0) and lands on the
length word `07 00 00 00` of the `"imx563"` name string - i.e. it is a
write-cursor artefact, not a value. The `moduleConfiguration` list in the same
blob likewise pairs schema id `0xc21` with the value `0`.

`eepromSlaveAddress` (`0x36be8`) is also size 0, but the EEPROM address *does*
appear in `EEPROMDriverData`: the repeated `slaveAddr` entries of the EEPROM
register sequence are `0xa0` (7-bit 0x50), e.g. file `0x52b60` =
`a0 00 00 00 00 00 00 00`.

DV2 is identical: `sensorSlaveAddress` descriptor at `0x36a80`, data offset
`0x19408`, size 0; the bytes there are again the `"imx563"` length word.

Also in the blob, at data `0x48`/`0x50` (file `0x39388`/`0x39390`):

```
16 00 00 00 00 00 00 00    register 0x0016
63 05 00 00 00 00 00 00    chip id  0x0563
ff ff 00 00 00 00 00 00    mask     0xffff
```

So the sensor model number is confirmed, but the address is not present.

### 3.3 `com.samsung.sensor.imx563.so`: no address

Extracting `.gnu_debugdata` gives the only 50 symbols, all exposure-related:
`CalculateExposure`, `FillExposureSettings`, `GetExposureTime`,
`GetSensitivity`, `TranslateStandardISOValue`, `GetSensorLibraryAPIs`. `.data`
holds a table of type descriptors (pointers into `.rodata` plus ints like
`0x111`, `0xd`), not an I2C address. No byte `0x1a` or `0x10` appears as a
configuration value.

### 3.4 Vendor `camera.ko`: the address comes from userspace

`camera.ko` (the non-GKI one, which has IMX563 support) exports
`cam_sensor_update_i2c_info`. Its disassembly at `0xfdbe8` takes the slave
address from the caller's structure (`ldr w8, [x20]`) and stores it into the
sensor object (16-bit at `[x9]` for one device class, `[x8+16]` for another).
There is no hardcoded sensor address and no per-sensor address table.

The chip-id expectation *is* hardcoded: in `cam_sensor_apply_hyperlapse_settings`
at `.text 0xfd70c-0xfd718`,

```
ldr  x8, [x0, #2600]      ; sensor object
ldrh w8, [x8, #4]         ; sensor id
cmp  w8, #0x563           ; SENSOR_ID_IMX563
b.ne fd764               ; -> "[ASTRO_DBG] sensor_id != SENSOR_ID_IMX563"
```

`.rodata` contains the IMX563 setfiles (`sensor_imx563_setfile_*_channel`,
`*_mipi_setting`, `*_1896_mhz`, ...) but no slave address next to them.

### 3.5 The only device-specific address-like constant

The first block of `SensorDriverData` in the module blob has this sequence at
data offset `0x30`..`0x58` (file `0x39370`..):

```
0x30: 20 00 00 00 00 00 00 00
0x38: 02 00 00 00 00 00 00 00
0x40: 02 00 00 00 00 00 00 00
0x48: 16 00 00 00 00 00 00 00
0x50: 63 05 00 00 00 00 00 00
0x58: ff ff 00 00 00 00 00 00
```

The same slot (word index 6) for the other Sony module blobs on this phone is:

| Blob | word[6] | 8-bit | 7-bit if it were an address |
|---|---|---|---|
| `0_sony_imx563_DV0_DV1` | `0x20` | 0x20 | **0x10** |
| `0_sony_imx563_DV2` | `0x20` | 0x20 | **0x10** |
| `2_sony_imx258` | `0x34` | 0x34 | 0x1a |
| `1_sony_imx374` | `0x34` | 0x34 | 0x1a |
| `12_sony_imx374` | `0x34` | 0x34 | 0x1a |
| `2_lsi_s5k3l6` | `0x5a` | 0x5a | 0x2d |

This is the *only* per-sensor value found that looks like it could be a slave
address, and it would make the IMX563 `0x10`. **But its meaning is not
proven** - the `SensorDriverDataClass::LoadSensorDriverData` parser
(`camera.qcom.so` `0x29a3d0`) consumes the block positionally into a struct
and the field has no public name. It could equally be an internal sensor-type
or module id (note `0x5a` for the lone LSI sensor). It is recorded as a clue,
not a conclusion.

### 3.6 Strings that look promising but are not addresses

* `camera.qcom.so` `0xe87ed` `"imx563"`, next to `"hi1337"`: a sensor-name
  pool used by logging (`"Sensor mode : %d"` follows it).
* `camera.qcom.so` `0x137678` `"0_sony_imx563_DV0_DV1"`: the module `.bin`
  file name loaded by `CreateAllSensorModuleSetManagers`.
* `camera.qcom.so` `0xf7045` `GetOverrideEepromSlaveAddress` and
  `0x1abcb4` `"slave address to override : %x"`: EEPROM override plumbing.
  Nothing equivalent for the sensor was found.

---

## 4. Ranked conclusion

1. **CCI master: CCI0 master 0 (`cci0_i2c0`).** Directly from all 8 stock DTBOs;
   this is not in doubt. Moving the sensor to another CCI bus is *not*
   supported by any vendor evidence.
2. **Address candidate 1: `0x1a` (7-bit).** Current driver/DT value; inferred
   from the IMX412/IMX577 generation sibling. No vendor file proves it.
3. **Address candidate 2: `0x10` (7-bit).** The only alternative with
   device-specific evidence (the `word[6] = 0x20` field, section 3.5), plus it
   is a very common Sony address. Meaning of the field unproven.
4. **Address candidate 3: `0x20`, then `0x34`, `0x36`.** Conventional Sony
   alternates; no local evidence.

There is no vendor-proven address. The 7-bit address is simply not carried in
any preserved vendor artifact; it lived in the un-preserved
`/vendor/etc/camera` configuration or in the HAL's runtime module data.

---

## 5. What to test first on hardware

The address question should not be tested first - the EEPROM test already
failed on its *correct* bus in Phase 9, which means something more basic is
wrong. Order:

1. **EEPROM on the correct bus: 0x50 on `cci1_i2c1` (`/dev/i2c-6`).**
   `i2cget -y 6 0x50 0x00` (or bind an at24 node, see the patch).
   * ACK + plausible data -> CCI1, S2MPB02 VIO (LDO8) and the module connector
     are good. Then go to step 3.
   * still timeout -> stop probing addresses. Check the camera FPC seating
     and measure S2MPB02 LDO8 (VIO 1.8 V) and LDO3/LDO14 at the rear-wide
     connector. Both IMX563 and its EEPROM failing on two different CCI
     controllers with idle-high, pull-up buses is a power/connection
     signature, not an address signature.
2. Do not read the EEPROM on `cci0_i2c0`; it is not there.
3. **Only once the EEPROM answers**, scan `cci0_i2c0` (`/dev/i2c-3`) 0x08..0x77
   with MCLK0 running and reset released, then read register `0x0016` from
   every ACK. The address is confirmed only when it returns `0x0563`.
   Include 0x1a and 0x10 explicitly.
4. If nothing ACKs on CCI0 master 0 even though the EEPROM works, the next
   suspects are the sensor-side rails (the driver still does not request its
   supplies) and the reset/MCLK pinmux, not the address.

---

## 6. Proposed DT change (not applied)

`kernel/camera/0015-arm64-dts-b2q-camera-add-rear-wide-eeprom.patch` adds the
rear-wide EEPROM at 0x50 under `cci1_i2c1`, from the stock DTBO evidence
(`qcom,eeprom0`: `cci-master = <1>`, `slave-addr = <0xa0>`). It makes step 1
above a normal driver bind instead of a manual `i2cget`, and gives a clear
`-ENXIO`/timeout in dmesg.

No patch is proposed for the sensor address: changing `0x1a` to `0x10` would
be speculation, and the sensor is already on the correct CCI master.
