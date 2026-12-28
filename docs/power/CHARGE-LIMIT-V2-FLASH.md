# Charge limit v2 - flash and hardware verification session

Date: 2026-12-20 (Asia/Karachi)
Device: Samsung Galaxy Z Flip3 (b2q, SM8350), postmarketOS, UFS
Kernel after flash: `7.4.0-rc7-b2q-gd74658b96e25-dirty`

## 1. Images flashed

| Partition | File | sha256 |
|---|---|---|
| BOOT | `/home/cj/flip3-scratch/out/b2q-pmos/charge-limit-boot/boot.img` | `2739ca0c1ae188c2a915824da9053beab6e0f08add6248f41cb96d1bc9e41835` |
| VENDOR_BOOT | `/home/cj/flip3-scratch/out/b2q-pmos/charge-limit-boot/vendor_boot.img` | `6c5253809d8d6669106f8f5c6078c2e80869971a97e603e82a9a1883047cf360` |

Command:

```bash
heimdall print-pit --no-reboot        # PIT summary, session kept open
heimdall flash --resume \
  --BOOT .../charge-limit-boot/boot.img \
  --VENDOR_BOOT .../charge-limit-boot/vendor_boot.img
```

Both uploads reported `successful` (heimdall v2.2.2).

## 2. Why these images

- The BOOT image contains kernel Image
  `41fe4323635499df01dd7c6eb146d0156d10f3d59e9c78fe944d54476d43cd59`, byte-identical to
  `/home/cj/flip3-scratch/out/kernel-build/arch/arm64/boot/Image`, the build documented as
  v2 (CI `9aba26d`) in `CHARGE-LIMIT-V2-REVIEW.md` and `charge-limit-boot/README.md`.
- Disassembly of the built driver shows the v2 code path:
  `regmap_update_bits_base(reg 0x7 = MAX77705_CHG_REG_CNFG_00, mask 0x1, val ? 1 : 0)`.
  The discarded v1 image (`v1-cnfg09/boot.img`) has a different kernel
  (`b24ffc16...`) and drove `CHG_CNFG_09[7]` instead.
- VENDOR_BOOT contains the b2q full DTB `bbce151c...` (same as
  `/boot/dtbs/qcom/sm8350-samsung-b2q-full.dtb`) and the matching initramfs.
- The phone's regenerated `/boot/boot.img` and `/boot/vendor_boot.img` turned out to be
  byte-identical to the staged files (checked afterwards, once the phone booted), so the
  two candidate sets were in fact the same images. `/boot/vmlinuz` also hashes to
  `41fe4323...`.

## 3. Rollback

`heimdall` (v2.2.2) has no `dump` action - only `flash`, `print-pit`, `download-pit`,
`detect`, `close-pc-screen`, `info`, `version` - so fresh partition dumps were not
possible. The pre-change dumps in `charge-limit-boot/rollback/` are the rollback:

| File | sha256 | Notes |
|---|---|---|
| `boot-current.img` | `14463a7c...` | kernel `13c78adb...` (pre-v1) |
| `vendor_boot-current.img` | `7d64a210...` | initramfs `f7bb4cfa...` |
| `vbmeta-current.img` | `c249f529...` | already the disabled vbmeta |

Rollback command (Download Mode):

```bash
heimdall flash \
  --BOOT .../charge-limit-boot/rollback/boot-current.img \
  --VENDOR_BOOT .../charge-limit-boot/rollback/vendor_boot-current.img
```

`/boot` also keeps `vmlinuz.pre-charge-limit` and `vmlinuz.ci-backup`, and the modules
tree has `.pre-charge-limit` copies, if a complete rollback is wanted.

## 4. Procedure notes / pitfalls

1. The phone was already in Download Mode when the session started, so the
   `04e8:685d` USB gadget was present immediately.
2. The first `heimdall print-pit` **without `--no-reboot`** succeeded (PIT downloaded)
   but left the bootloader unresponsive: every following command failed with
   `ERROR: Protocol initialisation failed!`. A USB port reset (USBDEVFS_RESET) did not
   recover it; only a physical re-entry into Download Mode did.
   **Lesson: always use `print-pit --no-reboot` and then `--resume` for the next action.**
3. The user was notified by ringing/pinging the OnePlus via KDE Connect and by the ESP
   attention LED. After re-entry the protocol handshake worked on the first try and the
   flash completed normally.
4. After flashing the device rebooted on its own and postmarketOS came back on SSH
   (`root@172.16.42.1`) within ~40 s.

## 5. Hardware A/B test (daemon stopped)

Charger connected (USB host port), battery 75%. Register file:
`/sys/kernel/debug/regmap/1-0069/registers` (offsets from base 0xB0).

Baseline:

```
cap=75  cur=80937 uA  volt=4150156 uV  thr=100
02: df   04: 31   07: 05   10: 97
```

`echo 0 > charge_control_end_threshold`:

```
thr=0  status=Discharging
02: df   04: 38   07: 04   10: 97
```

Current trace over 60 s (2 s samples): fell from +81 mA to roughly 0
(-10..+15 mA noise, mean ~0) and `voltage_now` stopped rising, drifting down
4.150 V -> 4.109 V. After 60 s: `07: 04` still held (`02: df  04: 38  10: 97`).

`echo 100 > charge_control_end_threshold`:

```
02: df   04: 31   07: 05   10: 96
current: 133750, 143125, 144687, 154062, 157187 uA
```

### Result

| phase | CNFG_00 (07) | battery current |
|---|---|---|
| baseline | `05` | +80.9 mA |
| stopped (`0`) | `04` | ~0 mA (net discharge) |
| resumed (`100`) | `05` | +134..157 mA |

**The charger stops.** Clearing `CHG_CNFG_00[0]` halts battery charging and setting
it restores it; bit 2 (BUCK) stayed set. This is exactly the behaviour v1 failed to
achieve with `CHG_CNFG_09[7]`.

Caveat: `INT_OK[4]` (CHG_OK) stayed set and `status` only changed to `Discharging`
because `CHG_CNFG_09[7]` reporting issues (F1 in the review) - neither is a valid
criterion. The battery current is the decisive one and it passed.

## 6. Final state

- Daemon `b2q-charge-limit` restarted and active (stop 80%, resume 70%, 30 s interval).
- Threshold restored to `100`, `status=Charging`, capacity ~76%.
- ESP alert cleared.
- v2 kernel booted and healthy; rollback images remain in
  `charge-limit-boot/rollback/`.
