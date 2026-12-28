# Camera bring-up - Phase 3: camcc-sm8350

Goal: replace the Phase 2 camcc placeholder with a real camera clock and
power-domain driver for the SM8350 camera clock controller, reconstructed
from local evidence only, and wire it into the b2q camera DTS.  Nothing is
flashed, nothing is rebooted, no hardware is touched.

All facts below come from local, read-only sources:

| ID | Source |
|---|---|
| **[KO]** | `/home/cj/flip3-scratch/out/b2q/camera/preserve/kernel_modules/5.4-gki/camcc-lahaina.ko` - the stock vendor camera clock driver, an ARM64 ELF **with a full symbol table** (not stripped) |
| **[VBOOT]** | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_vendor_boot.dts` |
| **[DTBO]** | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_dtbo0.dts` |
| **[MAINLINE]** | `/home/cj/flip3-scratch/kernels/mainline-linux` |
| **[SRC]** | mainline sibling drivers `drivers/clk/qcom/camcc-sm8250.c`, `camcc-sc8280xp.c`, `camcc-sc7280.c` |

---

## 1. Method

`camcc-lahaina.ko` carries its symbol table, so every clock is a named
object (`cam_cc_ife_0_clk`, `cam_cc_pll0`, ...).  Decoding it with
`pyelftools` gives, per clock:

* **type** - from the `clk_ops` symbol in its `clk_init_data`
  (`clk_branch2_ops`, `clk_rcg2_ops`, `clk_alpha_pll_lucid_5lpe_ops`,
  `clk_alpha_pll_zonda_5lpe_ops`, `clk_alpha_pll_postdiv_lucid_5lpe_ops`,
  `clk_regmap_div_ro_ops`);
* **parent(s)** - from the `parent_data` array (`.hw`, `.fw_name`, `.index`);
* **flags** - `CLK_SET_RATE_PARENT` (4) or none;
* **register data** - the initialised integer fields of the object (offsets,
  bit-field widths, M/N values, divider tables).

The struct layouts were cross-checked against [MAINLINE]: the leading fields
of `struct clk_rcg2` match the vendor object exactly (`cmd_rcgr` @0,
`mnd_width` @4, `hid_width` @5, `parent_map` @8, `freq_tbl` @0x10), and the
`clkr` sub-object was located independently from the clock table (a
`struct clk_regmap *` array), which also gives the parent/child direction of
every clock.

Every decoded rate was then validated numerically against the RCG formula
`rate = parent / ((hid + 1) / 2) * m / n`, using the recovered parent and
pre-divider, for example:

| Clock | Table rate | Check |
|---|---|---|
| `cam_cc_mclk0_clk_src` | 24000000 | 960 MHz (PLL2) / 10 * 1/4 |
| `cam_cc_mclk0_clk_src` | 68571429 | 960 MHz / 14 |
| `cam_cc_cci_0_clk_src` | 37500000 | 600 MHz (PLL0 even) / 16 |
| `cam_cc_slow_ahb_clk_src` | 80000000 | 600 MHz / 7.5 |
| `cam_cc_ife_0_clk_src` | 338000000 | PLL3 even, M/N adjusted |

The `.text` probe in [KO] also shows exactly which PLL config belongs to
which PLL: `clk_lucid_5lpe_pll_configure()` for PLL0/1/3/4/5/6 and
`clk_zonda_5lpe_pll_configure()` for PLL2.  When the DT compatible string is
`qcom,lahaina-camcc-v2` (b2q is v2) the probe re-runs the ZONDA configure
with `cam_cc_pll2_config_sm8350_v2`; that variant is what the driver uses.

The vendor PLL config bytes were independently confirmed against [SRC]:
every value that the LUCID_5LPE configure path uses in `cam_cc_pll0_config`
is the same as in `camcc_pll0_config` in `camcc-sc8280xp.c`
(`.l = 0x3e`, `.alpha = 0x8000`, `.config_ctl_val = 0x20485699`,
`.config_ctl_hi_val = 0x2261`, `.config_ctl_hi1_val = 0x2a9a699c`,
`.user_ctl_val = 0x3100`, `.user_ctl_hi_val = 0x805`,
`.test_ctl_hi1_val = 0x01800000`), and `cam_cc_pll2_config_sm8350_v2`
matches `camcc_pll2_config` (`.l = 0x32`, `.config_ctl_val = 0x08200800`,
`.config_ctl_hi_val = 0x05028011`, `.config_ctl_hi1_val = 0x08000000`).
PLL2's VCO (960 MHz) and PLL0's VCO (1200 MHz) fall inside the recovered VCO
ranges.

The clock table `cam_cc_lahaina_clocks` has 120 slots: **119 clocks plus one
hole at index 34**.  The vendor DT uses exactly these indices
(e.g. sensor MCLK0 = `<&clock_camcc 0x4e>` = index 78 = `cam_cc_mclk0_clk`),
so the mainline binding keeps the same numbering.  This also corrects the
Phase 2 placeholder header, which had the MCLK branch and MCLK source
swapped by one (`0x4d`/`0x4e` instead of `0x4e`/`0x4f`).

---

## 2. Register map

| Item | Value | Evidence |
|---|---|---|
| CC base | `0xad00000`, size `0x10000` | [VBOOT] camcc node |
| regmap | 32-bit reg, stride 4, 32-bit val, `fast_io`, `max_register = 0xf008` | [KO] `cam_cc_lahaina_regmap_config` |
| PLL bases | PLL0 `0x0`, PLL1 `0x1000`, PLL2 `0x2000`, PLL3 `0x3000`, PLL4 `0x4000`, PLL5 `0x5000`, PLL6 `0x6000` | [KO] `.offset` of each `cam_cc_pllN` |
| Highest used register | `0xe168` (`cam_cc_csiphy5_clk`) | [KO] |

---

## 3. Clock evidence

Every row below is the vendor object's own initialiser.  `hw sel` is the
value written into the RCG source-select field; the test-clock parent
(`core_bi_pll_test_se`) is dropped (mainline has no such clock and no
frequency table selects it).

### RCGs

| ID | Clock | cmd_rcgr | mnd | hid | parents (hw sel = clock) | rates |
|---|---|---|---|---|---|---|
| 4 | `cam_cc_bps_clk_src` | 0x7010 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 200000000, 400000000, 480000000, 600000000 |
| 6 | `cam_cc_camnoc_axi_clk_src` | 0xc0d4 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 300000000, 400000000 |
| 9 | `cam_cc_cci_0_clk_src` | 0xc098 | 8 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 37500000 |
| 11 | `cam_cc_cci_1_clk_src` | 0xc0b4 | 8 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 37500000 |
| 14 | `cam_cc_cphy_rx_clk_src` | 0xa068 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 400000000 |
| 16 | `cam_cc_csi0phytimer_clk_src` | 0xe0a8 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 300000000 |
| 18 | `cam_cc_csi1phytimer_clk_src` | 0xe0c8 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 300000000 |
| 20 | `cam_cc_csi2phytimer_clk_src` | 0xe0e8 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 300000000 |
| 22 | `cam_cc_csi3phytimer_clk_src` | 0xe10c | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 300000000 |
| 24 | `cam_cc_csi4phytimer_clk_src` | 0xe12c | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 300000000 |
| 26 | `cam_cc_csi5phytimer_clk_src` | 0xe14c | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 300000000 |
| 33 | `cam_cc_fast_ahb_clk_src` | 0x703c | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 100000000, 200000000, 300000000, 400000000 |
| 37 | `cam_cc_icp_clk_src` | 0xc074 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 400000000, 480000000, 600000000 |
| 42 | `cam_cc_ife_0_clk_src` | 0xa010 | 0 | 5 | 0 = bi_tcxo, 7 = cam_cc_pll3_out_even | 19200000, 338000000, 475000000, 600000000, 720000000 |
| 45 | `cam_cc_ife_0_csid_clk_src` | 0xa040 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 75000000, 400000000 |
| 51 | `cam_cc_ife_1_clk_src` | 0xb010 | 0 | 5 | 0 = bi_tcxo, 8 = cam_cc_pll4_out_even | 19200000, 338000000, 475000000, 600000000, 720000000 |
| 54 | `cam_cc_ife_1_csid_clk_src` | 0xb040 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 75000000, 400000000 |
| 60 | `cam_cc_ife_2_clk_src` | 0xb07c | 0 | 5 | 0 = bi_tcxo, 9 = cam_cc_pll5_out_even | 338000000, 475000000, 600000000, 720000000 |
| 63 | `cam_cc_ife_2_csid_clk_src` | 0xb0a8 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 400000000 |
| 67 | `cam_cc_ife_lite_clk_src` | 0xc000 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 400000000, 480000000 |
| 70 | `cam_cc_ife_lite_csid_clk_src` | 0xc01c | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 400000000 |
| 75 | `cam_cc_ipe_0_clk_src` | 0x8010 | 0 | 5 | 0 = bi_tcxo, 4 = cam_cc_pll1_out_even | 19200000, 300000000, 450000000, 525000000, 700000000 |
| 77 | `cam_cc_jpeg_clk_src` | 0xc048 | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 200000000, 400000000, 480000000, 600000000 |
| 79 | `cam_cc_mclk0_clk_src` | 0xe000 | 8 | 5 | 0 = bi_tcxo, 5 = cam_cc_pll2, 6 = cam_cc_pll2 | 19200000, 24000000, 68571429 |
| 81 | `cam_cc_mclk1_clk_src` | 0xe01c | 8 | 5 | 0 = bi_tcxo, 5 = cam_cc_pll2, 6 = cam_cc_pll2 | 19200000, 24000000, 68571429 |
| 83 | `cam_cc_mclk2_clk_src` | 0xe038 | 8 | 5 | 0 = bi_tcxo, 5 = cam_cc_pll2, 6 = cam_cc_pll2 | 19200000, 24000000, 68571429 |
| 85 | `cam_cc_mclk3_clk_src` | 0xe054 | 8 | 5 | 0 = bi_tcxo, 5 = cam_cc_pll2, 6 = cam_cc_pll2 | 19200000, 24000000, 68571429 |
| 87 | `cam_cc_mclk4_clk_src` | 0xe070 | 8 | 5 | 0 = bi_tcxo, 5 = cam_cc_pll2, 6 = cam_cc_pll2 | 19200000, 24000000, 68571429 |
| 89 | `cam_cc_mclk5_clk_src` | 0xe08c | 8 | 5 | 0 = bi_tcxo, 5 = cam_cc_pll2, 6 = cam_cc_pll2 | 19200000, 24000000, 68571429 |
| 111 | `cam_cc_sbi_csid_clk_src` | 0x901c | 0 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 400000000 |
| 117 | `cam_cc_sleep_clk_src` | 0xc14c | 0 | 5 | 12 = sleep_clk | 32000 |
| 118 | `cam_cc_slow_ahb_clk_src` | 0x7058 | 8 | 5 | 0 = bi_tcxo, 2 = cam_cc_pll0, 1 = cam_cc_pll0_out_even, 3 = cam_cc_pll0_out_odd, 10 = cam_cc_pll6_out_even | 19200000, 80000000 |
| 119 | `cam_cc_xo_clk_src` | 0xc130 | 0 | 5 | 0 = bi_tcxo_ao | 19200000 |

### Branches

| ID | Clock | enable/halt reg | mask | halt check | parent |
|---|---|---|---|---|---|
| 0 | `cam_cc_bps_ahb_clk` | 0x7070 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 1 | `cam_cc_bps_areg_clk` | 0x7054 | BIT(0) | HALT | cam_cc_fast_ahb_clk_src |
| 2 | `cam_cc_bps_axi_clk` | 0x7038 | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 3 | `cam_cc_bps_clk` | 0x7028 | BIT(0) | HALT | cam_cc_bps_clk_src |
| 5 | `cam_cc_camnoc_axi_clk` | 0xc0f0 | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 7 | `cam_cc_camnoc_dcd_xo_clk` | 0xc0f8 | BIT(0) | HALT | cam_cc_xo_clk_src |
| 8 | `cam_cc_cci_0_clk` | 0xc0b0 | BIT(0) | HALT | cam_cc_cci_0_clk_src |
| 10 | `cam_cc_cci_1_clk` | 0xc0cc | BIT(0) | HALT | cam_cc_cci_1_clk_src |
| 12 | `cam_cc_core_ahb_clk` | 0xc12c | BIT(0) | HALT_DELAY | cam_cc_slow_ahb_clk_src |
| 13 | `cam_cc_cpas_ahb_clk` | 0xc0d0 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 15 | `cam_cc_csi0phytimer_clk` | 0xe0c0 | BIT(0) | HALT | cam_cc_csi0phytimer_clk_src |
| 17 | `cam_cc_csi1phytimer_clk` | 0xe0e0 | BIT(0) | HALT | cam_cc_csi1phytimer_clk_src |
| 19 | `cam_cc_csi2phytimer_clk` | 0xe100 | BIT(0) | HALT | cam_cc_csi2phytimer_clk_src |
| 21 | `cam_cc_csi3phytimer_clk` | 0xe124 | BIT(0) | HALT | cam_cc_csi3phytimer_clk_src |
| 23 | `cam_cc_csi4phytimer_clk` | 0xe144 | BIT(0) | HALT | cam_cc_csi4phytimer_clk_src |
| 25 | `cam_cc_csi5phytimer_clk` | 0xe164 | BIT(0) | HALT | cam_cc_csi5phytimer_clk_src |
| 27 | `cam_cc_csiphy0_clk` | 0xe0c4 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 28 | `cam_cc_csiphy1_clk` | 0xe0e4 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 29 | `cam_cc_csiphy2_clk` | 0xe104 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 30 | `cam_cc_csiphy3_clk` | 0xe128 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 31 | `cam_cc_csiphy4_clk` | 0xe148 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 32 | `cam_cc_csiphy5_clk` | 0xe168 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 35 | `cam_cc_icp_ahb_clk` | 0xc094 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 36 | `cam_cc_icp_clk` | 0xc08c | BIT(0) | HALT | cam_cc_icp_clk_src |
| 38 | `cam_cc_ife_0_ahb_clk` | 0xa088 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 39 | `cam_cc_ife_0_areg_clk` | 0xa030 | BIT(0) | HALT | cam_cc_fast_ahb_clk_src |
| 40 | `cam_cc_ife_0_axi_clk` | 0xa084 | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 41 | `cam_cc_ife_0_clk` | 0xa028 | BIT(0) | HALT | cam_cc_ife_0_clk_src |
| 43 | `cam_cc_ife_0_cphy_rx_clk` | 0xa080 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 44 | `cam_cc_ife_0_csid_clk` | 0xa058 | BIT(0) | HALT | cam_cc_ife_0_csid_clk_src |
| 46 | `cam_cc_ife_0_dsp_clk` | 0xa03c | BIT(0) | HALT | cam_cc_ife_0_clk_src |
| 47 | `cam_cc_ife_1_ahb_clk` | 0xb068 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 48 | `cam_cc_ife_1_areg_clk` | 0xb030 | BIT(0) | HALT | cam_cc_fast_ahb_clk_src |
| 49 | `cam_cc_ife_1_axi_clk` | 0xb064 | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 50 | `cam_cc_ife_1_clk` | 0xb028 | BIT(0) | HALT | cam_cc_ife_1_clk_src |
| 52 | `cam_cc_ife_1_cphy_rx_clk` | 0xb060 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 53 | `cam_cc_ife_1_csid_clk` | 0xb058 | BIT(0) | HALT | cam_cc_ife_1_csid_clk_src |
| 55 | `cam_cc_ife_1_dsp_clk` | 0xb03c | BIT(0) | HALT | cam_cc_ife_1_clk_src |
| 56 | `cam_cc_ife_2_ahb_clk` | 0xb0d0 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 57 | `cam_cc_ife_2_areg_clk` | 0xb09c | BIT(0) | HALT | cam_cc_fast_ahb_clk_src |
| 58 | `cam_cc_ife_2_axi_clk` | 0xb0cc | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 59 | `cam_cc_ife_2_clk` | 0xb094 | BIT(0) | HALT | cam_cc_ife_2_clk_src |
| 61 | `cam_cc_ife_2_cphy_rx_clk` | 0xb0c8 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 62 | `cam_cc_ife_2_csid_clk` | 0xb0c0 | BIT(0) | HALT | cam_cc_ife_2_csid_clk_src |
| 64 | `cam_cc_ife_lite_ahb_clk` | 0xc040 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 65 | `cam_cc_ife_lite_axi_clk` | 0xc044 | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 66 | `cam_cc_ife_lite_clk` | 0xc018 | BIT(0) | HALT | cam_cc_ife_lite_clk_src |
| 68 | `cam_cc_ife_lite_cphy_rx_clk` | 0xc03c | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 69 | `cam_cc_ife_lite_csid_clk` | 0xc034 | BIT(0) | HALT | cam_cc_ife_lite_csid_clk_src |
| 71 | `cam_cc_ipe_0_ahb_clk` | 0x8040 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 72 | `cam_cc_ipe_0_areg_clk` | 0x803c | BIT(0) | HALT | cam_cc_fast_ahb_clk_src |
| 73 | `cam_cc_ipe_0_axi_clk` | 0x8038 | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 74 | `cam_cc_ipe_0_clk` | 0x8028 | BIT(0) | HALT | cam_cc_ipe_0_clk_src |
| 76 | `cam_cc_jpeg_clk` | 0xc060 | BIT(0) | HALT | cam_cc_jpeg_clk_src |
| 78 | `cam_cc_mclk0_clk` | 0xe018 | BIT(0) | HALT | cam_cc_mclk0_clk_src |
| 80 | `cam_cc_mclk1_clk` | 0xe034 | BIT(0) | HALT | cam_cc_mclk1_clk_src |
| 82 | `cam_cc_mclk2_clk` | 0xe050 | BIT(0) | HALT | cam_cc_mclk2_clk_src |
| 84 | `cam_cc_mclk3_clk` | 0xe06c | BIT(0) | HALT | cam_cc_mclk3_clk_src |
| 86 | `cam_cc_mclk4_clk` | 0xe088 | BIT(0) | HALT | cam_cc_mclk4_clk_src |
| 88 | `cam_cc_mclk5_clk` | 0xe0a4 | BIT(0) | HALT | cam_cc_mclk5_clk_src |
| 104 | `cam_cc_sbi_ahb_clk` | 0x9048 | BIT(0) | HALT | cam_cc_slow_ahb_clk_src |
| 105 | `cam_cc_sbi_axi_clk` | 0x9044 | BIT(0) | HALT | cam_cc_camnoc_axi_clk_src |
| 106 | `cam_cc_sbi_clk` | 0x9014 | BIT(0) | HALT | cam_cc_sbi_div_clk_src |
| 107 | `cam_cc_sbi_cphy_rx_0_clk` | 0x903c | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 108 | `cam_cc_sbi_cphy_rx_1_clk` | 0x9040 | BIT(0) | HALT | cam_cc_cphy_rx_clk_src |
| 109 | `cam_cc_sbi_csid_0_clk` | 0x9034 | BIT(0) | HALT | cam_cc_sbi_csid_clk_src |
| 110 | `cam_cc_sbi_csid_1_clk` | 0x9038 | BIT(0) | HALT | cam_cc_sbi_csid_clk_src |
| 113 | `cam_cc_sbi_ife_0_clk` | 0x904c | BIT(0) | HALT | cam_cc_ife_0_clk_src |
| 114 | `cam_cc_sbi_ife_1_clk` | 0x9050 | BIT(0) | HALT | cam_cc_ife_1_clk_src |
| 115 | `cam_cc_sbi_ife_2_clk` | 0x9054 | BIT(0) | HALT | cam_cc_ife_2_clk_src |
| 116 | `cam_cc_sleep_clk` | 0xc164 | BIT(0) | HALT | cam_cc_sleep_clk_src |

### PLL / postdiv / div

| ID | Clock | Type | Register data | Parent |
|---|---|---|---|---|
| 90 | `cam_cc_pll0` | alpha PLL | base 0x0, clk_alpha_pll_regs, vco lucid_5lpe_vco | bi_tcxo |
| 91 | `cam_cc_pll0_out_even` | PLL postdiv | base 0x0, shift 8, width 4, 0x1->2 | cam_cc_pll0 |
| 92 | `cam_cc_pll0_out_odd` | PLL postdiv | base 0x0, shift 12, width 4, 0x3->3 | cam_cc_pll0 |
| 93 | `cam_cc_pll1` | alpha PLL | base 0x1000, clk_alpha_pll_regs, vco lucid_5lpe_vco | bi_tcxo |
| 94 | `cam_cc_pll1_out_even` | PLL postdiv | base 0x1000, shift 8, width 4, 0x1->2 | cam_cc_pll1 |
| 95 | `cam_cc_pll2` | alpha PLL | base 0x2000, clk_alpha_pll_regs, vco zonda_5lpe_vco | bi_tcxo |
| 96 | `cam_cc_pll3` | alpha PLL | base 0x3000, clk_alpha_pll_regs, vco lucid_5lpe_vco | bi_tcxo |
| 97 | `cam_cc_pll3_out_even` | PLL postdiv | base 0x3000, shift 8, width 4, 0x1->2 | cam_cc_pll3 |
| 98 | `cam_cc_pll4` | alpha PLL | base 0x4000, clk_alpha_pll_regs, vco lucid_5lpe_vco | bi_tcxo |
| 99 | `cam_cc_pll4_out_even` | PLL postdiv | base 0x4000, shift 8, width 4, 0x1->2 | cam_cc_pll4 |
| 100 | `cam_cc_pll5` | alpha PLL | base 0x5000, clk_alpha_pll_regs, vco lucid_5lpe_vco | bi_tcxo |
| 101 | `cam_cc_pll5_out_even` | PLL postdiv | base 0x5000, shift 8, width 4, 0x1->2 | cam_cc_pll5 |
| 102 | `cam_cc_pll6` | alpha PLL | base 0x6000, clk_alpha_pll_regs, vco lucid_5lpe_vco | bi_tcxo |
| 103 | `cam_cc_pll6_out_even` | PLL postdiv | base 0x6000, shift 8, width 4, 0x1->2 | cam_cc_pll6 |
| 112 | `cam_cc_sbi_div_clk_src` | regmap div (RO) | 0x9010, shift 0, width 4 | cam_cc_ife_0_clk_src |


The `NULL` slot at ID 34 is not a clock; the vendor array leaves it empty.

---

## 4. Power domains and resets

GDSC register offsets are `reg - 0xad00000` from the standalone
`qcom,gdsc@...` nodes in [VBOOT]; the flags come from their DT properties.
Resets are from [KO] `cam_cc_lahaina_resets` (7 entries, all bit 0).

| ID | GDSC | GDSCR | Flags | Evidence |
|---|---|---|---|---|
| `CAM_CC_BPS_GDSC` | `cam_cc_bps_gdsc` | `0x7004` | `HW_CTRL`, `POLL_CFG_GDSCR`, `RETAIN_FF_ENABLE` | [VBOOT] `qcom,gdsc@ad07004`, `qcom,support-hw-trigger`, `qcom,retain-regs` |
| `CAM_CC_IFE_0_GDSC` | `cam_cc_ife_0_gdsc` | `0xa004` | `POLL_CFG_GDSCR`, `RETAIN_FF_ENABLE` | [VBOOT] `qcom,gdsc@ad0a004`, `qcom,retain-regs` |
| `CAM_CC_IFE_1_GDSC` | `cam_cc_ife_1_gdsc` | `0xb004` | `POLL_CFG_GDSCR`, `RETAIN_FF_ENABLE` | [VBOOT] `qcom,gdsc@ad0b004` |
| `CAM_CC_IFE_2_GDSC` | `cam_cc_ife_2_gdsc` | `0xb070` | `POLL_CFG_GDSCR`, `RETAIN_FF_ENABLE` | [VBOOT] `qcom,gdsc@ad0b070` |
| `CAM_CC_IPE_0_GDSC` | `cam_cc_ipe_0_gdsc` | `0x8004` | `HW_CTRL`, `POLL_CFG_GDSCR`, `RETAIN_FF_ENABLE` | [VBOOT] `qcom,gdsc@ad08004`, `qcom,support-hw-trigger` |
| `CAM_CC_SBI_GDSC` | `cam_cc_sbi_gdsc` | `0x9004` | `POLL_CFG_GDSCR`, `RETAIN_FF_ENABLE` | [VBOOT] `qcom,gdsc@ad09004` |
| `CAM_CC_TITAN_TOP_GDSC` | `cam_cc_titan_top_gdsc` | `0xc120` | `POLL_CFG_GDSCR`, `RETAIN_FF_ENABLE` | [VBOOT] `qcom,gdsc@ad0c120` |

| Reset ID | Register | Evidence |
|---|---|---|
| `CAM_CC_BPS_BCR` | `0x7000` | [KO] `cam_cc_lahaina_resets[0]` |
| `CAM_CC_ICP_BCR` | `0xc070` | [KO] `cam_cc_lahaina_resets[1]` |
| `CAM_CC_IFE_0_BCR` | `0xa000` | [KO] `cam_cc_lahaina_resets[2]` |
| `CAM_CC_IFE_1_BCR` | `0xb000` | [KO] `cam_cc_lahaina_resets[3]` |
| `CAM_CC_IFE_2_BCR` | `0xb06c` | [KO] `cam_cc_lahaina_resets[4]` |
| `CAM_CC_IPE_0_BCR` | `0x8000` | [KO] `cam_cc_lahaina_resets[5]` |
| `CAM_CC_SBI_BCR` | `0x9000` | [KO] `cam_cc_lahaina_resets[6]` |

---

## 5. Driver and device tree

New/changed files in [MAINLINE]:

| File | Change |
|---|---|
| `drivers/clk/qcom/camcc-sm8350.c` | new driver: 7 PLLs, 7 PLL post-dividers, 33 RCGs, 1 regmap divider, 71 branches, 7 GDSCs, 7 resets |
| `drivers/clk/qcom/Kconfig` | new `SM_CAMCC_8350` entry (`select SM_GCC_8350`, `default m if ARCH_QCOM`) |
| `drivers/clk/qcom/Makefile` | `obj-$(CONFIG_SM_CAMCC_8350) += camcc-sm8350.o` |
| `include/dt-bindings/clock/qcom,camcc-sm8350.h` | real clock/GDSC/reset IDs (replaces the Phase 2 placeholders) |
| `arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-camera.dtsi` | real camcc node inputs; `power-domain-names` on camss |

The camcc node now supplies:

```
clocks = <&gcc GCC_CAMERA_HF_AXI_CLK>, <&rpmhcc RPMH_CXO_CLK>,
         <&rpmhcc RPMH_CXO_CLK_A>, <&sleep_clk>;
clock-names = "iface", "bi_tcxo", "bi_tcxo_ao", "sleep_clk";
power-domains = <&rpmhpd SM8350_MMCX>;
```

`iface` is `GCC_CAMERA_HF_AXI_CLK` because the vendor camcc node uses GCC
clock index `0x15`, which is `GCC_CAMERA_HF_AXI_CLK` in
`include/dt-bindings/clock/qcom,gcc-sm8350.h`.  `bi_tcxo`, `bi_tcxo_ao` and
`sleep_clk` are the external parents the recovered parent tables reference.
The CAMSS node gained `power-domain-names = "ife0", "ife1", "ife2", "top"`
so the driver's `pd_name` lookups resolve (TITAN_TOP stays last for the legacy
index fallback).

---

## 6. Build

Build tree `/home/cj/flip3-scratch/out/kernel-build` (out-of-tree build of
[MAINLINE]), `ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-`:

```sh
make -j$(nproc) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     drivers/clk/qcom/camcc-sm8350.o
make -j$(nproc) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     drivers/clk/qcom/camcc-sm8350.ko
make -j$(nproc) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     qcom/sm8350-samsung-b2q.dtb qcom/sm8350-samsung-b2q-full.dtb
```

Results:

* `camcc-sm8350.o` - compiled clean, also with `W=1` (no warnings).
* `camcc-sm8350.ko` - linked clean (`LD [M] drivers/clk/qcom/camcc-sm8350.ko`,
  135,328 bytes).
* both b2q DTBs - built clean (DTC, no warnings).  `CONFIG_SM_CAMCC_8350=m`
  was enabled by the Kconfig default in the build tree's `.config`.

---

## 7. Proven vs TODO

Proven from local evidence:

* Every register offset, bit-field width, parent map, frequency table,
  divider table and VCO range in the driver ([KO], cross-checked as in
  section 1).
* PLL base addresses and types, and the PLL2-v2 configuration ([KO] `.text`).
* GDSC and reset registers ([VBOOT] / [KO]).
* The binding IDs equal the vendor clock-table indices the stock DT uses.
* The driver and both DTBs build.

TODO / not proven (no hardware access, nothing flashed):

1. **Runtime behaviour** - no PLL lock, rate, or GDSC transition has been
   observed on real hardware.  This is the main remaining unknown.
2. **`clk_alpha_pll_zonda_5lpe_ops`** - the vendor uses a `zonda_5lpe` ops
   variant that mainline does not have; the driver uses the closest mainline
   ops, `clk_alpha_pll_zonda_ops`.  Whether the 5LPE variant differs in a way
   that matters (latch/ack bits) is unverified.  Needed: runtime PLL lock
   test, or the vendor `clk-alpha-pll.c` source.
3. **ACD configuration** - the vendor `parent_map` entries also carry an ACD
   index; ACD is not modelled (mainline `clk_rcg2_acd` exists but no ACD
   register data was recovered).
4. **Corner/voltage votes** - the vendor RCGs carry `vdd_mm`/`vdd_mx`
   `clk_vdd_class` votes.  The mainline driver relies on the `SM8350_MMCX`
   power domain and OPP framework instead; the per-clock corner tables are
   not reproduced.
5. **GDSC flags** - `HW_CTRL`/`RETAIN_FF_ENABLE` follow the vendor DT
   properties; their effect on this SoC is untested.
6. **PLL config field 0x04** (value `0x44` on the LUCID PLLs) - not emitted.
   The mainline LUCID_5LPE configure path ignores `cal_l` and writes a fixed
   calibration value, so it has no effect; its exact vendor meaning is not
   proven.
7. **CSID580/VFE580 hw ops, CSIPHY v1.2.3, CCI revision, sensor and S2MPB02
   drivers** - unchanged from Phase 2, still open.

---

## 8. Next step

Flash nothing.  The next step is to build a boot image with the b2q DTB plus
`camcc-sm8350.ko` (and the Phase 2 camss module), boot it, and check
`dmesg` for `camcc-sm8350` probe, PLL lock failures and `qcom-camss`
deferred-probe reasons - then run `tests/camera/test_camera.sh` on the phone.
That runtime log is the evidence needed to close TODO 1-3.
