# Charge limit v2 review - MAX77705 `CHG_CNFG_00[0]` as charge enable

Offline review of the staged (not flashed) v2 charge-limit work for the Galaxy Z
Flip3 (b2q, SM8350, postmarketOS). Nothing was written to the phone and no
kernel was built; the only phone access was read-only (`ssh`, `cat`, `ls`).

## 0. Sources

| ID | Path |
|---|---|
| **[MAINLINE]** | `/home/cj/flip3-scratch/kernels/mainline-linux` (`drivers/power/supply/max77705_charger.c`, `include/linux/power/max77705_charger.h`, `include/linux/mfd/max77705-private.h`) |
| **[VENDOR]** | `/home/cj/flip3-scratch/firmware/stock_modules/5.4-gki/max77705-charger.ko` (Samsung stock module, symbols intact - disassembled read-only) |
| **[DAEMON]** | `/home/cj/flip3-scratch/out/b2q-pmos/charge-limit/b2q-charge-limit` + `.service` |
| **[BOOT]** | `/home/cj/flip3-scratch/out/b2q-pmos/charge-limit-boot/README.md` (v2 images, sha256 re-checked during this review) |
| **[PHONE]** | live b2q over `ssh root@172.16.42.1`, read-only; still running the **v1** kernel |
| **[CI]** | `/home/cj/flip3-scratch/out/b2q/ci-repo`, branch `ci/charge-limit`: v1 = `c4944c8`, v2 = `9aba26d` |
| **[PATCHES]** | `/home/cj/b2q-postmarketos/kernel/charge-limit/` (proposed, not built or tested) |

## 1. Verdict

**The v2 logic is correct in principle.** `CHG_CNFG_00` bit 0 is the real
charger enable, the mainline driver has no runtime path that sets it back, and
the daemon's 80/70 hysteresis is sound. The one thing that must be proven on
hardware is that clearing bit 0 actually stops battery current - the same class
of test that falsified v1. See section 6.

Three caveats are worth knowing before flashing:

1. `status` and `charge_type` still gate on `CHG_CNFG_09[7]`, which v2 does not
   touch. After the limit stops charging they may keep reporting
   `Charging`/`Fast`. They are **not** valid pass criteria for v2 (section 2.3).
2. The daemon trusts the register readback. If the hardware ignored bit 0 (as it
   ignored `CHG_CNFG_09[7]` in v1), the daemon would be fooled again. The A/B
   current test in section 6 covers that; the daemon patch only adds readback
   verification, not current verification.
3. Stopping the service while charging is disabled leaves the phone not
   charging until reboot or a manual `echo 100`.

## 2. Driver analysis

### 2.1 What v2 changes

`max77705_set_charge_end_threshold()` does
`regmap_update_bits(chg->regmap, MAX77705_CHG_REG_CNFG_00, MAX77705_CHG_MASK,
val ? MAX77705_CHG_MASK : 0)`:

- `MAX77705_CHG_REG_CNFG_00` is register offset 7; with `reg_base = 0xB0` that
  is I2C register **0xB7** on the charger address 0x69 (bus 1 on this device).
- `MAX77705_CHG_MASK` is `BIT(0)` ([MAINLINE] header). Only bit 0 is touched, so
  bit 2 (`BUCK`) and bit 4 (`WDTEN`) are preserved.
- Readback returns 100 when bit 0 is set, 0 otherwise.

The working-tree diff matches [CI] `9aba26d` ("ci: use CHG_CNFG_00 charge enable
for charge limiting"), the successor of the v1 commit `c4944c8`. The staged
`boot.img` provenance (contains Image `41fe4323...`) is recorded in [BOOT];
its sha256 was re-checked here.

### 2.2 Register map evidence from the stock driver

The stock Samsung module [VENDOR] is not stripped, so its writes could be read
from the disassembly:

| Vendor action | Register write | Meaning |
|---|---|---|
| Charge normally (`set_mode_state(2)`) | `update_reg(0xB7, 0x5, 0xF)` | MODE = CHG + BUCK |
| Stop charging (`set_mode_state(1)`) | `update_reg(0xB7, 0x4, 0xF)` | MODE = BUCK only (bit 0 cleared) |
| Safety stop from `get_charging_health()` | `set_mode_state(1)` -> `0x4` | stops charging when the battery looks unhealthy |
| Init | clears bits 3 and 1 of 0xB7 (`mask 0xA`) | BOOST/OTG off, CHG/BUCK preserved |
| Init | sets `0xC0` (CNFG_09) bit 7 | see 2.4 |

`0x4` (buck only, charging off, system still powered) is a mode the vendor
driver deliberately uses, and `0x5` is its charging mode. This directly
supports the v2 assumption. It also shows that the mainline setter's
bit-0-only update is *safer* than the vendor's mask-0xF write: it cannot
accidentally change `BUCK`/`OTG`/`BOOST`.

The mainline header only documents `CNFG_00` bit names (`CHG`, `OTG`, `BUCK`,
`BOOST`, `WDTEN`); there is no full MAX77705 datasheet locally. The vendor
module is the best local register-map documentation and it agrees.

### 2.3 Who can write `CHG_CNFG_00`?

| Writer | When | Effect |
|---|---|---|
| `max77705_charger_initialize()` | probe once | `MAX77705_MODE` (bits 3:0) = `CHG\|BUCK` = 0x5; later clears `WDTEN` |
| `max77705_charger_enable()` | end of probe | writes `CHG_CNFG_09[7]`, **not** `CNFG_00` |
| `max77705_charger_disable()` | driver unbind/remove | writes `CHG_CNFG_09[7]`, **not** `CNFG_00` |
| `max77705_set_charge_end_threshold()` | sysfs (daemon/user) | bit 0 only |
| `chgin` IRQ work | on charger IRQ | only `power_supply_changed()` |
| `aicl` IRQ | on AICL IRQ | `CHG_CNFG_09[6:0]` only |
| MFD driver | probe | `MAINCTRL1` (PMIC, address 0x66) |
| hwmon driver | - | reads only |

No workqueue, IRQ or other driver writes bit 0 after probe. The charger
watchdog is disabled by the driver (`WDTEN` cleared), so the register will not
be reset by the watchdog either.

The only way charging comes back is a driver re-probe (module reload / deferred
probe), which rewrites MODE = 0x5. The daemon re-reads the hardware every cycle
and re-asserts 0 within `INTERVAL` seconds if capacity is still >= 80.

`status`/`charge_type` are computed from `CHG_CNFG_09[7]` first and then
`DETAILS_01`; that bit is no longer the enable. The fuel gauge also computes its
own status from current sign, independent of the charger driver. Patch 0001 in
[PATCHES] makes the charger report the real enable and fixes a
`POWER_SUPPLY_CHARGE_TYPE_NONE` value returned for `STATUS` when disabled.

### 2.4 `CHG_CNFG_09[7]`

The mainline header calls bit 7 `MAX77705_CHG_EN`. The stock driver:

- sets it to 1 during init,
- always masks it off (`& 0x7f`) when reading/writing the input current limit,
- never uses it as a charger on/off control.

The v1 hardware test (write 0: `charge_type` became N/A, current did not stop)
is consistent with this. It is probably an input-limit/AICL enable, not a charge
enable. The proposed driver patch deliberately keeps the existing writes to it
and only adds the real `CNFG_00` control, so no vendor-required behavior is
lost.

## 3. Race analysis

| Pair | Verdict |
|---|---|
| daemon vs daemon (two instances) | Benign: both compute the same action from the same hardware state; writes are idempotent. |
| daemon vs manual sysfs writer | Benign but last-writer-wins. `regmap_update_bits()` is serialized by the regmap lock, so the register is never torn; each cycle re-reads hardware. Inside the 70-80 band a manual value persists; outside it the daemon overrides within 30 s. |
| daemon vs charger IRQ | No shared register: chgin IRQ writes nothing, AICL IRQ writes `CNFG_09[6:0]`. |
| daemon vs probe `initialize()` | Small boot window: `power_supply_register()` creates sysfs before `max77705_charger_initialize()` runs. A daemon write in that window can be overwritten once; it is re-asserted within 30 s. |
| daemon vs driver unbind | `max77705_charger_disable()` clears `CNFG_09[7]`, not `CNFG_00[0]`, so charging stays enabled after unbind. Low impact (unbind is rare); fixed by patch 0001. |

No race in the IRQ/workqueue path can re-enable charging.

## 4. Daemon analysis

Loop: read `capacity` and `charge_control_end_threshold`; if capacity >= 80 and
threshold != 0 write 0; if capacity <= 70 and threshold == 0 write 100; sleep
30 s. The decision is based on the *hardware* value each time, not on cached
state, which is what makes the hysteresis robust.

| Edge case | Behavior | Verdict |
|---|---|---|
| capacity unchanged at 80 | `cur` is already 0 after the first write, so no repeated writes | OK |
| capacity in 71-79 | no action | OK |
| flapping 79/80/81 | stop once at 80; 79/80/81 never resume; resume only at <=70 | OK, no chatter |
| flapping 69/70/71 | resume once at 70; 70/71 never stop; stop only at >=80 | OK |
| exact 80 / exact 70 | stop / resume (inclusive `-ge` / `-le`) | Intended |
| write fails | value unchanged, condition still true, retried every 30 s and logged | OK |
| read fails / non-numeric | skips the cycle | OK |
| control file missing | skips forever, service looks healthy | Minor: no alert |
| charger replug at 80, `cur=0` | stays stopped until capacity <=70 | Intended window, can surprise |
| service restart | state is in hardware, daemon reads it | OK |
| service stop while `cur=0` | charging stays off | Minor: document/restore manually |
| suspend | daemon asleep; battery can drift below 70 while charging is disabled | Intended trade-off |
| `HIGH <= LOW` misconfigured | stop/resume alternate every cycle | Minor: validate at startup |
| capacity inaccurate | limit follows the fuel gauge, not the real SOC | Inherent |

The daemon never verifies that the *battery* stopped charging, only that the
register accepted the value. That is exactly the v1 failure mode, so the
hardware test in section 6 is mandatory. Patch 0002 adds read-back
verification (still not current verification) and better failure logs.

## 5. Design notes (not bugs)

- `CHARGE_CONTROL_END_THRESHOLD` normally means "stop at N%". Here 1..100 all
  mean "charge allowed" and only 0 means "stop". A generic charge-limit tool
  writing 80 would keep charging. Works for our daemon; a dedicated property
  (`CHARGE_BEHAVIOUR`, or a custom attribute) would be cleaner long term.
- The charger's `capacity` comes from the fuel gauge, so the 80% is only as
  accurate as the gauge.
- The stock driver uses `mutex_lock()` around mode changes and a 1-2 ms delay
  after writing; the mainline setter has only the regmap lock and no delay.
  Not needed for a level-triggered register write, but worth remembering if a
  mode change ever proves flaky.

## 6. Hardware verification procedure

Do this **after** flashing v2 and **before** trusting the daemon. It needs no
extra tools: sysfs for writes, regmap debugfs for reads. The phone must be on a
charger, not near 100%.

### 6.1 Preconditions

- v2 flashed (`boot.img`/`vendor_boot.img` sha256 as in [BOOT]); rollback images
  at hand ([BOOT] `rollback/`).
- A supply that can deliver >= 1 A if possible, so the "before" current is a
  clear positive charge current. On a 150 mA USB host port the delta will be
  small (the system load already exceeds the input limit).
- Battery not full (DETAILS_01 `CHG_DTLS` = 1 or 2, constant current/voltage).
- Stop the daemon for the manual test, restore it afterwards:
  `systemctl stop b2q-charge-limit`.

### 6.2 Register dump - offsets, not I2C addresses

`/sys/kernel/debug/regmap/1-0069/registers` prints **offsets from
`CHG_REG_BASE` 0xB0** (the file is read-only, 0400):

| Offset | I2C reg | Name | Useful bits |
|---|---|---|---|
| 02 | 0xB2 | `INT_OK` | [4] CHG_OK, [6] CHGIN_OK |
| 04 | 0xB4 | `DETAILS_01` | [3:0] CHG_DTLS (1 CC, 2 CV), [6:4] BAT_DTLS |
| 07 | 0xB7 | `CNFG_00` | [0] CHG, [2] BUCK, [4] WDTEN |
| 10 | 0xC0 | `CNFG_09` | [6:0] CHGIN limit, [7] the bit v1 used |

Baseline read this review on the running **v1** phone (7%, USB host):

```
02: df    INT_OK      = CHGIN_OK|CHG_OK|... 
04: 41    DETAILS_01  = CHG_DTLS 1 (CC), BAT_DTLS 4 (good)
07: 05    CNFG_00     = CHG=1, BUCK=1, WDTEN=0
10: 84    CNFG_09     = bit7=1, input limit 4
```

Under v2 the `CNFG_00` baseline must be the same `0x05` while charging.

### 6.3 Test A - stop

```
CH=/sys/class/power_supply/max77705-charger
BAT=/sys/class/power_supply/max170xx_battery

cat $BAT/capacity $BAT/current_now $BAT/voltage_now
cat /sys/kernel/debug/regmap/1-0069/registers     # note 02, 04, 07

echo 0 > $CH/charge_control_end_threshold
cat /sys/kernel/debug/regmap/1-0069/registers     # expect 07: 04
for i in $(seq 1 30); do
    echo "$(cat $BAT/current_now) uA  $(cat $BAT/voltage_now) uV"
    sleep 2
done
cat /sys/kernel/debug/regmap/1-0069/registers     # 07 must still be 04
```

Pass criteria, strongest first:

1. **Battery current (decisive):** `current_now` drops by roughly the charge
   current within ~5-10 s (e.g. +1.0 A -> ~0 or negative; on a weak port
   -0.15 A -> more negative). `voltage_now` stops rising.
2. **Register holds:** offset 07 reads `04` immediately and after 60 s (nothing
   re-enables it; bit 2 stays set).
3. **Supporting:** `DETAILS_01[3:0]` leaves 1/2; `INT_OK[4]` CHG_OK clears.
4. **Not valid:** `status`, `charge_type` (still gated on `CNFG_09[7]`), and
   `charge_control_end_threshold == 0` alone (it only mirrors the register).

### 6.4 Test B - resume (same battery, same cable)

```
echo 100 > $CH/charge_control_end_threshold
cat /sys/kernel/debug/regmap/1-0069/registers     # expect 07: 05
cat $BAT/current_now                             # returns to the Test A baseline
```

The A/B comparison is the proof: the only variable is `CNFG_00[0]`, and the
battery current must follow it. A sign flip plus a >= 0.1 A delta (>= 1 A on a
good charger) is conclusive.

If offset 07 becomes `04` but current does **not** change, bit 0 alone is not
sufficient: stop, keep `echo 0` in place, and report the full register dump,
`DETAILS_01`, `INT_OK` and current trace. Do not assume v2 works.

### 6.5 Daemon end-to-end without waiting for 80%

The daemon accepts environment overrides. Stop the service, then drive it with
a fake capacity file while it controls the real charger:

```
systemctl stop b2q-charge-limit
echo 80 > /tmp/cap
CAPACITY=/tmp/cap HIGH=80 LOW=70 INTERVAL=2 /usr/local/bin/b2q-charge-limit &
pid=$!
echo 79 > /tmp/cap     # no change
echo 70 > /tmp/cap     # expect resume (07: 05)
echo 71 > /tmp/cap     # no change
echo 80 > /tmp/cap     # expect stop (07: 04)
kill $pid
echo 100 > /sys/class/power_supply/max77705-charger/charge_control_end_threshold
systemctl start b2q-charge-limit
```

This exercises the hysteresis, the sysfs path and the driver together in a few
seconds. It does not prove the current stopped - section 6.3 does.

### 6.6 Real 80% soak

Leave the daemon running: at capacity >= 80 check `07: 04`, one journal line
`charging stopped`, and a current drop; after the battery reaches <= 70 check
`07: 05`, `charging resumed`, and charging current again. Journal:
`journalctl -u b2q-charge-limit -b`.

### 6.7 Rollback

Flash `rollback/boot-current.img` and `rollback/vendor_boot-current.img` from
Download Mode ([BOOT] has the exact `heimdall` command). The daemon and
`/boot/vmlinuz` would also need the pre-v2 copies listed in [BOOT] if the
rollback is meant to be complete.

## 7. Findings and proposed patches

| # | Severity | Finding | Patch |
|---|---|---|---|
| F1 | Medium (reporting) | `status`/`charge_type` gate on `CNFG_09[7]`, not the real enable, so they can say Charging while stopped | 0001 |
| F2 | Low | `max77705_charger_disable()` (unbind) clears the wrong bit, leaving charging on | 0001 |
| F3 | Low | `max77705_get_status()` returns a charge-type constant when disabled | 0001 |
| F4 | Medium (robustness) | Daemon trusts the register readback; no check that current actually stopped | 0002 (partial) |
| F5 | Low | Stopping the service while stopped leaves charging off | document/manual |
| F6 | Design | `CHARGE_CONTROL_END_THRESHOLD` semantics are inverted (only 0 stops) | note |
| F7 | Low | `HIGH <= LOW` is not validated | note |
| F8 | Info | Suspend can leave the battery below 70 without charging | note |

No functional bug was found that would prevent `CHG_CNFG_00[0] = 0` from
stopping charging; F1-F4 are the reasons verification must use battery current,
not `status`.

Proposed patches (not built, not tested):

- `kernel/charge-limit/0001-max77705-use-cnfg00-as-charge-enable.patch`
- `kernel/charge-limit/0002-b2q-charge-limit-verify-writes.patch`
