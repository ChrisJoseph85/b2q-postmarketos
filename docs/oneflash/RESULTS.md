# One-flash session results - 2026-12-20

Outcome: **oneflash test NOT completed; phone restored to the pre-session
(charge-limit v2) setup and healthy.** No GPS/modem verification was done.

## What was flashed

| # | Image | Result |
|---|---|---|
| 1 | `oneflash/vendor_boot-oneflash.img` (sha `5ea74585…`) | upload successful, **did not boot** |
| 2 | `oneflash/vendor_boot-oneflash.img` (same) | upload successful, **did not boot** |
| 3 | `charge-limit-boot/vendor_boot.img` (sha `6c5253809d8d…47cf360`, matches the v2 kernel in BOOT) | upload successful, **booted** |

Only `VENDOR_BOOT` was written in each case. `BOOT`, `vbmeta` and `dtbo`
were not touched.

## Bootloop question

- `systemctl poweroff` did **not** power the phone off: it **rebooted** (the
  device has no working poweroff; PSCI SYSTEM_OFF does not hold). After that
  reboot the phone was unreachable and a bootloop was observed by the user
  **before anything had been flashed in this session**.
- Two clean flashes of `vendor_boot-oneflash.img` were then performed. After
  each, the phone was absent from USB for ~90 s and came back in **Download
  Mode** (`04e8:685d`); it never enumerated the postmarketOS USB gadget
  (`18d1:d001`) and SSH never answered within 4 minutes.
- Restoring the pre-session `vendor_boot.img` booted the phone: the gadget
  enumerated and SSH came up in ~1 minute.

Conclusion: the bootloop first appeared after the poweroff attempt, before any
flash, so it cannot be attributed to a flash performed in this session. The
`vendor_boot-oneflash.img` (modem DTB + RAM reclaims) did **not** boot on this
unit in two attempts, whereas the pre-session image does. Whether the oneflash
DTB is itself unbootable, or the earlier poweroff left the SoC in a bad state
that the first image could not clear, is **not resolved** - the restore is what
returned the phone to service.

## Restored state (verified after boot)

- `uname -r`: `7.4.0-rc7-b2q-gd74658b96e25-dirty`
- `MemTotal`: `7354188 kB` (the oneflash MemTotal was **never read** - it did not boot)
- `systemctl --failed`: **0 units**
- Bluetooth: `bluetooth.service` active, `hci0` present, not rfkill-blocked
- `b2q-charge-limit`: active, enabled; `charge_control_end_threshold` = 100
- `b2q-mic-setup`: initially **failed** at boot with "no adsp remoteproc
  registered" (a pre-existing ADSP-ready race in the oneshot unit); restarted
  after ADSP was running -> active, "mic route ready (VA on MultiMedia1 ->
  VA_CODEC_DMA_TX_0)"
- `tests/audio/test_mic.sh`: **PASS** - VA (VA_CODEC_DMA_TX_0) n=288000,
  nonzero 99.0%, rms 145.7

No audio was played during the session.

## Not done / follow-ups

- The one-flash RAM/GNSS test was **not completed**: MemTotal after oneflash,
  reserved-memory inspection, RAM stress and the GPS harness were all skipped
  because the oneflash image did not boot.
- `b2q-mic-setup` can fail on a cold boot if the ADSP registers late; consider
  ordering it after the ADSP remoteproc (or adding a retry).
- Rollback that was kept available: `oneflash/rollback/vendor_boot-b2q.img`
  (also `charge-limit-boot/` for BOOT/vbmeta).
