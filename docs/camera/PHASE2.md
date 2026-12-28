# Camera bring-up - Phase 2, milestone 1 (CAMSS on SM8350)

Goal: add SM8350 support to the mainline CAMSS driver, add the camera nodes to
the b2q device tree, and build both. Runtime bring-up is out of scope (nothing
is flashed).

All facts below come from local, read-only sources:

| ID | Source |
|---|---|
| [DTBO] | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_dtbo0.dts` |
| [VBOOT] | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_vendor_boot.dts` |
| [MAINLINE] | `/home/cj/flip3-scratch/kernels/mainline-linux` (`d74658b96`) |
| [INV] | `docs/camera/INVENTORY.md` (Phase 1) |

---

## 1. What the evidence says about SM8350

[VBOOT] describes the SM8350 camera hardware as:

| Block | Instances | Compatible | Registers |
|---|---|---|---|
| CSIPHY | 6 | `qcom,csiphy-v1.2.3` | `0xac6a000` ... `0xac74000`, 0x2000 each |
| CCI | 2 | `qcom,cci` | `0xac4f000`, `0xac50000` |
| CSID | 3 full + 2 lite | `qcom,csid580`, `qcom,csid-lite580` | full: `0xacb5200`, `0xacc4200`, `0xacf0200` |
| VFE | 3 full + 2 lite | `qcom,vfe580`, `qcom,vfe-lite580` | full: `0xacb4000`, `0xacc3000`, `0xacef000` |
| CamCC | 1 | `qcom,lahaina-camcc-v2` | `0xad00000`, 0x10000 |

That is the Spectra 580 generation. It is **not** identical to SM8250: SM8250
is VFE480/CSID480 in mainline, while SM8350 is VFE580/CSID580. It is also not
SM8550 (VFE680/CSID680 gen3). There is no VFE580/CSID580 hw-ops file in
mainline today, so the 580 driver is still a TODO (section 5).

What *is* the same generation as SM8250 is the overall CAMSS architecture:
separate CSIPHY / CSID / VFE blocks, the same interconnect model, and the same
`camss_resources` description. SM8350's CSID registers are separate from the
VFE region ([VBOOT]: `csid0 0xacb5200` vs `vfe0 0xacb4000`), so the
`CAMSS_8250` special case in `camss-csid.c` (CSID inside the VFE region) must
**not** apply to SM8350.

---

## 2. Driver changes (`drivers/media/platform/qcom/camss/`)

Patch: `kernel/camera/0001-camss-add-SM8350-Spectra-580-resources.patch`

- `camss.h`: new `CAMSS_8350` value in `enum camss_version`.
- `camss.c`:
  - `csid_res_8350[]`: 3 full CSID instances (CSID0/1/2), `csid_ops_gen2`,
    clock names `vfeN_csid`, `vfeN_cphy_rx`, `vfeN`, `vfeN_areg`, `vfeN_ahb`.
  - `vfe_res_8350[]`: 3 full VFE instances (VFE0/1/2), `vfe_ops_480`,
    power domains `ife0`, `ife1`, `ife2`.
  - `sm8350_resources`: `CAMSS_8350`, `pd_name = "top"`, CSIPHY table reused
    from SM8250 (6 instances, same 3ph-1-0 model), interconnect paths reused
    from SM8250.
  - `qcom,sm8350-camss` match entry.
- `camss-csiphy-3ph-1-0.c`: `CAMSS_8350` uses the gen2 path and the SM8250
  lane register table.

Only the 3 full CSID/VFE instances are modelled in this milestone. The two
lite CSID and two lite VFE instances are documented TODO.

---

## 3. Device tree changes

Patch: `kernel/camera/0002-arm64-dts-qcom-b2q-add-camera-nodes.patch`
and `kernel/camera/0003-dts-b2q-include-camera-nodes.patch`

New file `arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-camera.dtsi`, included by
`sm8350-samsung-b2q.dts`:

- `camcc: clock-controller@ad00000` - placeholder clock/power-domain provider
  at the proven base address. There is no `camcc-sm8350` driver yet, so the
  clock/power-domain IDs are placeholders in
  `include/dt-bindings/clock/qcom,camcc-sm8350.h` (the clock numbers are the
  vendor indices observed in [VBOOT], documented as not-an-ABI).
- `camss@ac6a000` - CSIPHY0-5, CSID0-2 and VFE0-2 with the [VBOOT]
  addresses and interrupts, `iommus` from the vendor `qcom,cam_smmu`
  (SIDs 0x800/0x840/0xc00/0xc40), the SM8350 `mmss_noc`/`config_noc`
  interconnect paths, and the driver clock names.
- `cci@ac4f000`, `cci@ac50000` - CCI controllers with [VBOOT] addresses and
  interrupts, TLMM 107-114 pinmux.
- CSIPHY rails: [VBOOT] shows 0p9 = pm8350 L5B and 1p2 = pm8350 L6B, mapped to
  the board's `vreg_l5b_0p88` / `vreg_l6b_1p2`.

**Why the b2q DTS and not `sm8350.dtsi`:** the nodes still depend on a
`camcc-sm8350` driver that does not exist, and on placeholder clock IDs. Keeping
them in the board file avoids pushing a half-defined clock binding into the SoC
dtsi. Once camcc lands they can move.

---

## 4. Build

Build tree `/home/cj/flip3-scratch/out/kernel-build`, configured with the b2q
config.

```sh
cd /home/cj/flip3-scratch/out/kernel-build
make -j$(nproc) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     qcom/sm8350-samsung-b2q.dtb qcom/sm8350-samsung-b2q-full.dtb
make -j$(nproc) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     drivers/media/platform/qcom/camss/
make -j$(nproc) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- modules
```

Results:

- `qcom/sm8350-samsung-b2q.dtb` and `qcom/sm8350-samsung-b2q-full.dtb`: built
  clean (DTC, no warnings).
- `drivers/media/platform/qcom/camss/qcom-camss.o`: compiled and linked clean
  (all camss objects, `LD [M] qcom-camss.o`).
- `modules` (full tree): built clean, exit 0, `LD [M]
  drivers/media/platform/qcom/camss/qcom-camss.ko` (1,858,624 bytes). No
  camss warnings or errors in the log.

The decompiled b2q DTB contains the `camss@ac6a000`, `camcc@ad00000`,
`cci@ac4f000` and `cci@ac50000` nodes, so the phandles and clock references all
resolved.

---

## 5. Proven vs TODO

Proven from local evidence:

- Block inventory and base addresses/IRQs ([VBOOT]).
- CSIPHY count 6, CSID/VFE 3 full + 2 lite ([VBOOT]).
- CamCC base and the GDSC registers (`ad0a004`, `ad0b004`, `ad0b070`,
  `ad0c120`, ...) ([VBOOT]).
- CSIPHY analogue rails (pm8350 L5B/L6B) ([VBOOT]).
- CSID registers are outside the VFE region ([VBOOT]).
- The driver builds with the SM8350 compatible.

TODO (unknown, not invented):

1. **camcc-sm8350 clock driver** - the single biggest blocker. The vendor
   `camcc-lahaina.ko` is preserved, but no register map for the PLLs/RCGs is
   available locally. Needed: the vendor clock list/register offsets (from
   `camcc-lahaina.ko` disassembly or downstream source).
2. **CSID580 / VFE580 hw ops** - mainline reuses CSID gen2 and VFE480 as
   placeholders. Needed: the 580 register maps (diff VFE480 and VFE680, verify
   against the vendor driver).
3. **CSIPHY v1.2.3** - reuses the 3ph-1-0 model; the v1.2.3 register
   differences are unverified.
4. **Lite CSID/VFE instances** - not modelled yet.
5. **CCI hardware revision** - the DT uses the generic `qcom,msm8996-cci`
   (CCI v2) binding; this must be confirmed on hardware.
6. **Sensor drivers** - IMX563 and IMX374 have no mainline driver (IMX258
   does). Needed: new i2c drivers with the Samsung setfiles.
7. **S2MPB02 regulator driver** - no mainline driver; needed for the sensor
   rails.

---

## 6. What would need to be flashed and tested later

Nothing was flashed, and no reboot was performed. When the remaining drivers
land:

- Build the b2q kernel + DTBs, then flash the boot image containing
  `sm8350-samsung-b2q.dtb` (and the camss/cci/camcc modules in the initramfs or
  rootfs) - **not** boot/vendor_boot on a locked device, per the project rules.
- Boot, check `dmesg` for `qcom-camss` probe and deferred-probe reasons.
- Run `tests/camera/test_camera.sh` on the phone; it should move from
  `camss-driver FAIL` to PASS first, then the V4L2/media checks.
- Then bring up CCI and read the sensor IDs over i2c to settle
  IMX563/IMX374/IMX258.

Baseline of the harness on the phone today (read-only run, current kernel
`7.4.0-rc7-b2q-gd74658b96e25-dirty`):

```
Summary: 0 PASS, 7 FAIL, 1 SKIP
Result: FAIL
```

The 7 failures are exactly the missing camss, cci, camcc and imx563 drivers,
the missing `/dev/video*` and `/dev/media*` nodes, and the missing media
topology - consistent with the inventory.
