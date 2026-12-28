# Unproven carve-outs - per-region research

Follow-up to `docs/ram/AUDIT.md` §7/§8.  The audit kept ~407 MiB as
"retained but unproven".  This round re-examines the five named regions
(plus `dfps_data_region`) and asks one question per region:

> Is it *provably* unused in our configuration, or must it stay?

Constraints for every check: read-only.  Nothing was flashed, no boot
partition was written, the phone was not rebooted, and nothing was
downloaded.  The phone was only read over SSH (`/proc/iomem`,
`/sys/firmware/devicetree`, `journalctl -k`).

## Sources

| Tag | File |
|---|---|
| **[MAINLINE]** | `/home/cj/b2q-postmarketos/kernel/dts/*.dts*` and `/home/cj/flip3-scratch/kernels/mainline-linux/arch/arm64/boot/dts/qcom/sm8350*.dts*` |
| **[STOCK-VB]** | `/home/cj/flip3-scratch/firmware/stock_boot/dts_decompiled/stock_vendor_boot.dts` |
| **[STOCK-DTBO]** | `.../stock_dtbo0.dts` (the overlay Android actually applies; `androidboot.dtbo_idx=0`) |
| **[STOCK-FDT]** | `/home/cj/flip3-scratch/out/b2q/live-phone/fdt.dts` - the merged FDT the stock boot chain handed to Linux |
| **[STOCK-IOMEM]** | `/home/cj/flip3-scratch/out/b2q/live-phone/iomem.txt` - the stock kernel's `/proc/iomem` |
| **[STOCK-KERNEL]** | `/home/cj/flip3-scratch/firmware/stock_boot/unpacked_boot/kernel` (strings) and its embedded config |
| **[OURS]** | the running b2q kernel, `7.4.0-rc7-b2q`, `/proc/iomem` and `/sys/firmware/devicetree` |

The decisive evidence is **[STOCK-FDT] + [STOCK-IOMEM]**: they show what
the real firmware reserves and what the stock Linux kernel is actually
allowed to use.  A range that stock Linux uses as System RAM cannot be
owned by firmware.

## Summary

| Region | Size today | Owner | Classification | Reclaimable |
|---|---|---|---|---|
| `cdsp_secure_heap` | 70 MiB | TZ / CDSP secure heap | **64 MiB PROVABLY UNUSED**, 6 MiB UNKNOWN | **64 MiB** |
| `removed_mem` | 104 MiB | bootloader/secure firmware, unknown | **10 MiB PROVABLY UNUSED**, 94 MiB UNKNOWN | **10 MiB** |
| `sec_debug_rdx_bootdev` | 173 MiB | Samsung `sec_debug` RDX dump | **UNKNOWN** | 0 |
| `splash_region` | 35 MiB | bootloader display / continuous splash | **UNKNOWN** | 0 |
| `uh_guest_region` | 20 MiB | Haven hypervisor (probable) | **UNTOUCHABLE** | 0 |
| `uh_heap_region` | 2 MiB | Haven hypervisor (probable) | **UNTOUCHABLE** | 0 |
| `dfps_data_region` | 1 MiB | DSI PHY / display | **UNKNOWN** | 0 |
| | | | **Total** | **74 MiB = 75,776 KiB** |

Patches for the two partial reclaims are in
`kernel/ram/unproven/` (see its `README.md`).

---

## 1. `cdsp_secure_heap` - 70 MiB @ `0x80c00000`

**Owner:** secure world / CDSP secure-buffer heap.  In the stock tree it is
an ION `SECURE_CARVEOUT` heap consumed by the CDSP.

**Evidence**

* [MAINLINE] `sm8350.dtsi:457` reserves the full generic size:

  ```dts
  cdsp_secure_heap: memory@80c00000 {
          reg = <0x0 0x80c00000 0x0 0x4600000>;   /* 70 MiB */
          no-map;
  };
  ```

* [STOCK-VB] `:65` starts with the same 70 MiB, but [STOCK-DTBO]
  `fragment@149` (`:12533-12537`) overrides it:

  ```dts
  target = <&cdsp_secure_heap>;
  __overlay__ {
          reg = <0x00 0x80c00000 0x00 0x600000>;   /* 6 MiB */
  };
  ```

* [STOCK-FDT] `:77-80` confirms the merged result:

  ```dts
  cdsp_secure_heap: cdsp_secure_heap@80c00000 {
          no-map;
          reg = <0x00 0x80c00000 0x00 0x600000>;
          phandle = <0xe2>;
  };
  ```

* [STOCK-IOMEM] `:337` shows the rest is ordinary Linux RAM:

  ```
  81200000-851fffff : System RAM
  ```

  i.e. stock reserves only `0x80c00000-0x811fffff` (6 MiB) and gives the
  remaining **64 MiB** to the kernel.  This is not a range that merely
  happens to be unused - it is in the buddy allocator and can be handed to
  any stock process.

* The only stock consumer is the `SECURE_CARVEOUT` ION heap
  ([STOCK-VB] `:11592-11597`, `memory-region = <0xe2>; token = <0x20000000>;`).
  The stock config enables `CONFIG_MSM_CDSP_LOADER=y`,
  `CONFIG_QCOM_CDSP_RM=y` and `CONFIG_ION_MSM_HEAPS=y`.
  In our tree `&cdsp` is disabled and there is no ION.

**Classification:** the 6 MiB kept by stock is **UNKNOWN** (secure-world
owned at least in stock; keep it).  The other **64 MiB is PROVABLY UNUSED**:
stock Linux uses those exact bytes as System RAM, so the firmware cannot own
them.

**Risk if fully removed (all 70 MiB):** the 6 MiB secure heap could be
mapped by TZ; reusing it could fault the secure world.  That is why the
patch keeps 6 MiB.  Reclaiming the 64 MiB excess carries the same risk as
stock using them, i.e. none demonstrated.

**Patch:** `kernel/ram/unproven/0001-...CDSP-secure-heap...patch` (+64 MiB).

---

## 2. `removed_mem` - 104 MiB @ `0xd8800000`

**Owner:** unknown; the name (`removed_region`) and `no-map` say it is memory
the bootloader removed from Linux's use, presumably for secure firmware.

**Evidence**

* [MAINLINE] `sm8350.dtsi:551` reserves the generic 104 MiB:

  ```dts
  removed_mem: memory@d8800000 {
          reg = <0x0 0xd8800000 0x0 0x6800000>;
          no-map;
  };
  ```

* [STOCK-VB] `:167-170` has the same 104 MiB, but [STOCK-DTBO] overrides it
  twice - `fragment@148` (`:12525-12529`) to 120 MiB and then `fragment@170`
  (`:12712-12716`) to the final 94 MiB:

  ```dts
  reg = <0x00 0xd8800000 0x00 0x5e00000>;   /* 94 MiB */
  ```

* [STOCK-FDT] `:181-184` confirms 94 MiB, still `no-map` and with no
  consumer (`phandle = <0x2cf>` is never referenced).

* [STOCK-IOMEM] `:357` shows the last 10 MiB of *our* reservation is stock
  RAM:

  ```
  de600000-df6fffff : System RAM
  ```

  The 94 MiB core (`d8800000-de5fffff`) is absent from stock iomem, exactly
  as expected for a `no-map` firmware region.

* No driver in [MAINLINE] or [STOCK-KERNEL] references the node; it is a
  bootloader/secure-world reservation.

**Classification:** the **94 MiB core is UNKNOWN** (firmware-owned, no proof
of what it holds - keep).  The **10 MiB over-reservation is PROVABLY
UNUSED**, because stock Linux uses `de600000-df6fffff` as System RAM.

**Risk if fully removed:** the no-map region is very likely secure firmware
or hypervisor memory.  Handing it to Linux could corrupt the secure world
and brick the device.  The patch does **not** do that; it only shrinks the
node to the stock 94 MiB.

**Patch:** `kernel/ram/unproven/0002-...removed_mem...patch` (+10 MiB).

---

## 3. `sec_debug_rdx_bootdev` - 173 MiB @ `0x100000000`

**Owner:** Samsung `sec_debug` (RDX = the debug-dump/upload buffer).  It is
`map` (not `no-map`), i.e. ordinary mapped DRAM that is merely reserved.

**Evidence**

* [MAINLINE] `sm8350-samsung-b2q-reserved.dtsi:9-11`:

  ```dts
  sec_debug_rdx_bootdev: sec_debug_rdx_bootdev {
          reg = <0x1 0x0 0x0 0xad00000>;   /* 173 MiB */
  };
  ```

  No `no-map`, and no phandle consumer anywhere in the DT.

* [STOCK-DTBO] `:12480-12484` adds `no-ship;` and a phandle; [STOCK-FDT]
  `:344-348` has the same node.  The phandle (`0x72b` / `0x1b7`) is never
  referenced by another node.

* The stock kernel finds it by name, not phandle.  [STOCK-KERNEL] strings:

  ```
  sec_debug_user_reset:%s() failed to find sec_debug_rdx_bootdev
  sec_debug_get_rdx_bootdev_region
  sec_debug_map_rdx_bootdev_region
  sec_debug_free_rdx_bootdev
  sec_debug_user_reset:%s() memblock_free failed (ret : %d)
  ```

  The stock config has `CONFIG_SEC_DEBUG=y`.  So the only known user is a
  debug driver that can even free the region back to the allocator.  Our
  mainline kernel has no `sec_debug` driver.

* The stock boot arguments say the dump path is off on this unit:

  ```
  androidboot.em.rdx_dump=false
  sec_debug.enable=0  sec_debug.enable_user=0
  androidboot.force_upload=0x0  sec_debug.dump_sink=0x0
  ```

* [STOCK-IOMEM] `:364` nevertheless shows it still reserved at runtime:
  `100000000-10acfffff : reserved`.  Stock does not free it by default.

**Classification: UNKNOWN (keep).**  The case for reclaiming is strong -
no Linux consumer, debug disabled, mapped memory - but not a proof: the
bootloader reserves it across boots and may preserve a crash dump there,
and we cannot inspect its contents (no `/proc/kcore`; `/dev/mem` is blocked
by `CONFIG_STRICT_DEVMEM`).  Removing it would at minimum destroy any
pending Samsung RDX dump.  The audit's "when in doubt, keep" rule applies.
If someone wants to experiment, this is the next candidate, but it is not
included as a patch.

**Risk if removed:** loss of Samsung RDX/crash-dump data; no known
functional or boot impact, but not proven.

---

## 4. `splash_region` - 35 MiB @ `0xe4000000`

**Owner:** bootloader display / continuous-splash framebuffer.

**Evidence**

* [MAINLINE] `sm8350-samsung-b2q-reserved.dtsi:40-43` reserves 35 MiB with
  `no-map`; [STOCK-VB] `:280-284` reserves the same size (without
  `no-map`), and [STOCK-DTBO] `fragment@137` moves it to `0xe4000000`.
* [STOCK-IOMEM] `:359` shows the splash + DFPS pair reserved at runtime:
  `e0400000-e63fffff : reserved`.
* [STOCK-KERNEL] contains the SDE continuous-splash code that consumes it,
  e.g. `continuous splash memory free failed`, `splash memory smmu map
  failed`, `plane%d pipe:%d used in cont-splash`.
* In **[OURS]** no display node is enabled at all - there is no `&mdss`,
  `&dsi0` or `&dsi_phy0` reference in `kernel/dts/`.  Linux therefore never
  reads the buffer.

**Classification: UNKNOWN (keep).**  Linux does not use it, but the
bootloader's display controller may still be scanning it out (continuous
splash), and we cannot stop or inspect that without a display driver.  A
reclaim would at best corrupt the visible boot image and at worst feed
garbage to a still-running DSI pipeline.  No proof of safety without a
display handover test.

**Risk if removed:** visible display corruption / lost continuous splash;
no proven crash risk, but no proof either.

---

## 5. `uh_guest_region` (20 MiB) and `uh_heap_region` (2 MiB)

**Owner:** almost certainly the Qualcomm Haven hypervisor (Samsung
"uh" = user-hypervisor guest/heap).  There is no Linux driver for them.

**Evidence**

* [MAINLINE] `sm8350-samsung-b2q-reserved.dtsi:19-27` reserves both with
  `no-map`.
* [STOCK-FDT] `:32-38` has both, without `no-map`, and [STOCK-IOMEM] `:350`
  shows them reserved under System RAM:
  `b0200000-b17fffff : reserved`.
* [STOCK-FDT] `:34967` declares the hypervisor:
  ```dts
  hypervisor {
          compatible = "qcom,haven-hypervisor-1.0", "qcom,haven-hypervisor", "simple-bus";
  ```
* Neither node has a compatible string, a phandle consumer, or any string
  in [STOCK-KERNEL].  They sit next to the Samsung TIMA region
  (`b0100000`), in the secure/hypervisor cluster.

**Classification: UNTOUCHABLE.**  This is hypervisor-owned memory with no
Linux consumer; there is no evidence that could justify reuse.  (Strictly
the owner is inferred from naming/placement, but it is firmware memory
either way.)

**Risk if removed:** corruption of hypervisor/secure-VM state - a real
brick risk.

---

## 6. `dfps_data_region` - 1 MiB @ `0xe6300000` (for completeness)

**Owner:** DSI PHY dynamic-FPS data.

**Evidence:** [MAINLINE] `sm8350-samsung-b2q-reserved.dtsi:45-48`;
[STOCK-VB] `:298-301`; the stock DSI PHY consumes it
(`memory-region = <0x29e>` at [STOCK-VB] `:19464`).  Our `&dsi_phy0` is
disabled/not referenced.

**Classification: UNKNOWN (keep).**  Same display-handover uncertainty as
the splash; 1 MiB is not worth the risk.

---

## Why the remaining regions stay

| Region | Kept because |
|---|---|
| `sec_debug_rdx_bootdev` 173 MiB | no consumer in our kernel, but the bootloader reserves it across boots and may preserve a dump; contents unreadable, no proof |
| `removed_mem` 94 MiB core | `no-map`, no consumer, owner unknown - almost certainly secure firmware |
| `cdsp_secure_heap` 6 MiB | exactly the size stock keeps even with CDSP running; secure-world adjacent |
| `splash_region` 35 MiB | bootloader display may still scan it out; no display driver in our tree to hand over/stop it |
| `uh_guest` 20 MiB + `uh_heap` 2 MiB | Haven hypervisor memory |
| `dfps_data_region` 1 MiB | DSI PHY display data |

The two patches reclaim **74 MiB (75,776 KiB)**, all of it backed by the
stock kernel's own System RAM map - not by inference from disabled drivers.
