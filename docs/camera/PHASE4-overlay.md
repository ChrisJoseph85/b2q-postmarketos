# Camera bring-up - Phase 4: runtime device-tree overlays

Goal: apply the b2q camera device tree (camcc, CAMSS, CCI) to the **running**
phone without flashing anything, load the camera modules, and record what the
drivers probe.  Remove everything afterwards and leave the phone healthy.

Everything below ran on the live Galaxy Z Flip3 (b2q, SM8350) at
`ssh root@172.16.42.1`, kernel `7.4.0-rc7-b2q-gd74658b96e25-dirty #5`,
without a reboot (uptime stayed continuous: 4 min at the start, 19 min at the
end).

---

## 1. Method

### 1.1 There is no configfs overlay interface in this kernel

The task description assumed `/sys/kernel/config/device-tree/overlays`.
`/sys/kernel/config` is mounted and only contains `pci_ep` and `usb_gadget`.
The running kernel has `CONFIG_OF_OVERLAY=y` but this kernel tree has **no
`OF_CONFIGFS` option at all** (it is absent from `drivers/of/Kconfig`), so
there is no `device-tree` configfs subsystem to mount or create.

The kernel API is still there and exported:
`of_overlay_fdt_apply()` and `of_overlay_remove()` (`Module.symvers`,
`EXPORT_SYMBOL_GPL`).  So the only userspace path is a tiny module that reads a
`.dtbo` from a file and calls the API:

* `dtbo-loader/dtbo-loader.c` - module parameter
  `dtbos=/tmp/a.dtbo,/tmp/b.dtbo`; applies in order, removes in reverse on
  unload.  Built against the b2q build tree; vermagic matches the running
  kernel exactly (`7.4.0-rc7-b2q-gd74658b96e25-dirty SMP preempt mod_unload aarch64`),
  `CONFIG_MODVERSIONS=n` and `CONFIG_MODULE_SIG=n` on the phone.

### 1.2 The live tree has no `__symbols__`

`dtc -I dtb -O dts /sys/firmware/fdt` shows no `/__symbols__` node.  Standard
overlays reference base nodes with labels (`<&gcc ...>`) and store them as
`__fixups__`; `of_resolve_phandles()` then resolves the label through the
**live** tree's `/__symbols__` and fails with `-EINVAL` if it is absent.

Two things follow:

* `base-symbols.dts` is applied first.  It is a normal overlay fragment
  (`target-path = "/"`) that adds a `/__symbols__` node mapping the labels the
  camera DTS needs (`gcc`, `rpmhcc`, `rpmhpd`, `tlmm`, `apps_smmu`,
  `gem_noc`, `config_noc`, `mmss_noc`, `mc_virt`, `sleep_clk`,
  `vreg_l5b_0p88`, `vreg_l6b_1p2`) to their paths in the live tree.  Values
  are paths, so this file does not depend on phandle numbers.
* the `&soc { ... }` fragment target of the camera DTS is rewritten to
  `&{/soc@0} { ... }` at build time: `soc@0` has no phandle of its own, so a
  label fixup cannot target it, while `&{/path}` compiles to `target-path`
  directly.  `&tlmm` is fine - the tlmm node has a phandle.

### 1.3 Overlay sources

`kernel/camera/runtime/`:

| File | Purpose |
|---|---|
| `dtbo-loader/dtbo-loader.c` | applies/removes `.dtbo` files via `of_overlay_fdt_apply()` |
| `base-symbols.dts` | adds `/__symbols__` for the labels used by the camera DTS |
| `b2q-camera-overlay.dts` | wrapper: `#include "sm8350-samsung-b2q-camera.dtsi"` |
| `overlay-test.dts` | step-1 smoke test: a string property under `/chosen` |
| `build.sh` | cpp + path-target rewrite + VFE reg shrink + `dtc -@` |
| `apply.sh` / `remove.sh` | copy/apply/load and unload/restore over ssh |

The camera overlay reuses the in-kernel camera DTS unchanged (camcc at
`0xad00000`, CAMSS with 6 CSIPHY / 3 CSID / 3 VFE, two CCI controllers and the
CCI pinctrl states).  Only two mechanical rewrites happen in `build.sh`:

1. `&soc` -> `&{/soc@0}` (see above).
2. VFE `reg` sizes `0xd000` -> `0x1200` (see section 4.1 - this is a
   probe-only workaround, not a fix).

### 1.4 Step 1: do overlays work at all?

```
dtc -@ -I dts -O dtb -o overlay-test.dtbo overlay-test.dts
insmod /tmp/dtbo-loader.ko dtbos=/tmp/overlay-test.dtbo
```

* `/proc/device-tree/chosen/b2q-overlay-test` appears with `applied`
  (`cat` prints `applied`).
* `rmmod dtbo-loader` removes it again; the node is gone.
* dmesg: `dtbo-loader: applied /tmp/overlay-test.dtbo as overlay 1`,
  `dtbo-loader: removed overlay 0: 0`.

So runtime overlays do work on this kernel; only the configfs front-end is
missing.

---

## 2. Modules used

Copied from `/home/cj/flip3-scratch/out/kernel-build` (same kernel tree) and
restored afterwards:

| Module | Path on phone |
|---|---|
| `camcc-sm8350.ko` | `.../drivers/clk/qcom/` (new) |
| `qcom-camss.ko` | `.../drivers/media/platform/qcom/camss/` (replaced) |
| `i2c-qcom-cci.ko` | `.../drivers/i2c/busses/` (replaced) |
| `v4l2-cci.ko` | `.../drivers/media/v4l2-core/` (replaced) |
| `dtbo-loader.ko` | `/tmp` |

The phone's original `.ko` files were saved in `/tmp/b2q-orig` first and
copied back at the end (md5 verified: `22ac46ac...`, `a5137233...`,
`e67e8dac...`).

Load order after applying the overlays: `camcc-sm8350` -> `qcom-camss` ->
`i2c-qcom-cci`.  (`i2c-qcom-cci` was also auto-loaded by udev as soon as the
CCI nodes appeared; it deferred until camcc registered the clocks.)

---

## 3. Results

Everything that the DT describes did probe:

| Device | Result |
|---|---|
| `ad00000.clock-controller` (camcc-sm8350) | **bound**; 119 `cam_cc_*` clocks registered |
| `ac4f000.cci`, `ac50000.cci` (i2c-qcom-cci) | **bound**; i2c adapters `i2c-0`..`i2c-3` created |
| `ac6a000.camss` (qcom-camss) | **bound**; `/dev/media0`, 18 subdevs, 9 video nodes |

Subdevices registered: `msm_csiphy0`..`msm_csiphy5`, `msm_csid0`..`msm_csid2`,
`msm_vfe0_rdi0/1/2`, `msm_vfe1_rdi0/1/2`, `msm_vfe2_rdi0/1/2`.

### 3.1 camcc

No PLL lock error is logged by the driver.  The clock tree is visible in
debugfs and the rates are the ones recovered in Phase 3:

```
cam_cc_pll0                1200000000
cam_cc_pll0_out_even        600000000
cam_cc_pll1                 600000000
cam_cc_pll2                 960000000
cam_cc_pll3                 675999902
cam_cc_pll3_out_even        337999951
cam_cc_cci_0_clk_src         37500000
cam_cc_cci_0_clk             37500000
cam_cc_slow_ahb_clk_src      19200000    (enabled by cci@ac50000)
```

`cam_cc_cci_*_clk_src` at 37.5 MHz and the enabled `slow_ahb` come from the
CCI driver actually programming the CCI RCGs, i.e. register writes to camcc
succeed.  PLL0/2/3 are configured but not enabled (`clk_enable_count` 0), so
"lock" itself is not exercised yet - it will happen on the first stream.

### 3.2 Harness counts

Before (clean phone, no camera DT/modules):

```
Summary: 0 PASS, 7 FAIL, 1 SKIP
Result: FAIL
```

After the overlay + modules:

```
PASS  camss-driver           qcom-camss bound to 2 device(s)
PASS  cci-driver             i2c-qcom-cci bound to 3 device(s)
PASS  camcc-clocks           camera clock controller bound: /sys/bus/platform/drivers/camcc-sm8350
FAIL  main-sensor-driver     no imx563 i2c driver (main sensor driver missing)
PASS  video-nodes            9 node(s): /dev/video0 .. /dev/video8
PASS  media-nodes            2 node(s): /dev/media /dev/media0
INFO  v4l-subdev-nodes       18 node(s)
SKIP  media-topology         media-ctl not installed on the phone (v4l-utils)
SKIP  main-capture           v4l2-ctl not installed on the phone (v4l-utils)

Summary: 5 PASS, 1 FAIL, 2 SKIP
Result: FAIL
```

The remaining FAIL is the sensor driver, which is not part of this phase.
(`bound_devices()` in the harness also counts the `module` symlink, so
"2 device(s)" is really one CAMSS device and "3" is two CCI devices.)

---

## 4. Problems found

### 4.1 VFE and CSID register windows overlap

The vendor layout puts CSID0 at `0xacb5200`, inside VFE0
`0xacb4000..0xacc0fff` (same for CSID1/VFE1 and CSID2/VFE2).  The vendor driver
only `ioremap()`s, but mainline CAMSS uses
`devm_platform_ioremap_resource_byname()`, which requests the region
exclusively:

```
qcom-camss ac6a000.camss: error -EBUSY: can't request region for resource [mem 0x0acb5200-0x0acb61ff]
qcom-camss ac6a000.camss: Failed to init csid0 sub-device: -16
qcom-camss ac6a000.camss: probe with driver qcom-camss failed with error -16
```

The runtime overlay shrinks the VFE windows to `0x1200` (CSID starts at
VFE+0x1200), which lets both probe.  **This is only a probe workaround**: the
VFE bus registers live at offset `0xaa00` (`BUS_REG_BASE` in
`camss-vfe-480.c`), outside the mapping, so streaming would fault.  A real
fix needs either a driver change (plain `ioremap` for the shared window, or a
separate `vfe_bus` reg range) or a different DT layout.

### 4.2 CAMSS 8350 has no VFE source-pad format mapping

Opening a VFE video node warns:

```
Unsupported HW version: a
WARNING: drivers/media/platform/qcom/camss/camss-vfe.c:418 at vfe_src_pad_code+0x118/0x200 [qcom_camss]
```

`vfe_src_pad_code()` has no `case CAMSS_8350:` (`a` is the enum value), so the
format negotiation falls through to the warning.  It is a driver gap, not a
hardware failure - the subdevs and nodes are created.

### 4.3 camcc unload warning

On `rmmod camcc-sm8350`:

```
PM: mmcx: unable to remove subdomain cam_cc_titan_top_gdsc
```

The GDSC was registered as a subdomain of the MMCX genpd but cannot be removed
cleanly on module unload.  It did not prevent the unload or leave the phone in
a bad state, but it means module reload cycles leak the subdomain.

---

## 5. Cleanup / health

`remove.sh` does: `rmmod qcom-camss`, `i2c-qcom-cci`, `camcc-sm8350`,
`dtbo-loader`; restores the original `.ko` files; deletes
`camcc-sm8350.ko`.  Result:

* `lsmod` - no camera modules left (`qcom_camss`, `i2c_qcom_cci`,
  `camcc_sm8350`, `dtbo_loader`).  The generic V4L2 core modules
  (`videodev`, `videobuf2_*`, `v4l2_async`, `v4l2_fwnode`) stay loaded -
  `modprobe -r` refuses because `v4l2_async` is still held; they create no
  camera devices on their own.
* `/proc/device-tree/soc@0` - no `camss`, `cci` or `clock-controller@ad00000` nodes.
* `systemctl --failed` - empty.
* ssh still works, `uptime` continuous (no reboot), no panic.

---

## 6. What the overlay proved, and what is still missing

Proved:

1. Runtime DT overlays work on this kernel through
   `of_overlay_fdt_apply()`, even with no configfs interface and no
   `__symbols__` in the base tree (a symbols overlay supplies them).
2. `camcc-sm8350` probes on real hardware, registers all 119 clocks and the
   expected PLL rates.
3. `i2c-qcom-cci` probes both CCI controllers and creates all four i2c buses.
4. `qcom-camss` probes with all 6 CSIPHY, 3 CSID and 3 VFE subdevices and
   creates the media device and video nodes.
5. The phone survives the whole sequence and returns to its previous state.

Still missing / next blockers:

1. **Sensor drivers** - `imx563` (main), plus the other modules, and their
   DT nodes under the CCI i2c buses.  This is the remaining harness FAIL and
   the blocker for any capture test.
2. **VFE/CSID register overlap** - needs a driver or DT change before
   streaming can work (section 4.1).
3. **CAMSS 8350 format mapping** - add the `CAMSS_8350` cases to the VFE/CSID
   source-pad code (section 4.2).
4. **Real stream test** - only possible after 1-3; then check camcc PLL lock,
   CSIPHY PHY lock and frame capture.
5. **camcc GDSC subdomain removal** on unload (section 4.3).
6. The CSID/VFE 580 ops themselves (Spectra 580 specifics) remain validated
   only as far as probe and subdevice creation.

Next step: add the IMX563 driver + sensor node (CCI bus) to the same overlay,
then capture a frame on `/dev/video*` once the VFE overlap is resolved.
