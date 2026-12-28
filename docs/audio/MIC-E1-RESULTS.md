# E1/E2 results: loading q6afe-clocks did **not** reset the phone

Date: 2026-12-20 20:02-20:08 IST
Phone: Samsung Galaxy Z Flip3 (b2q, SM8350), postmarketOS
Kernel: `7.4.0-rc7-b2q-gd74658b96e25-dirty #5` (same build as MIC-ANALYSIS.md)
Access: `ssh root@172.16.42.1` over USB networking
Resets used: **0** (the phone was up 1:43 before the test and 1:49 after it)

## 1. Setup (surviving evidence)

- `dmesg -n 8` + `kernel.printk = 8 4 1 7` (console loglevel max).
- `/dev/pmsg0` exists (`c-w--w---- root root 252,0`), so `CONFIG_PSTORE_PMSG=y`.
- Breadcrumbs written to `/dev/pmsg0`:
  - `E1: evidence setup done, loglevel=8, about to modprobe q6afe-clocks`
  - `E1: modprobe returned rc=0`
  - `E2: rebinding sound card` / `E2: bounce done`
- `/sys/fs/pstore/` was empty before the test and is empty after it.
  Note: pmsg/console ramoops are only flushed to pstore on reboot/crash, and
  `/dev/pmsg0` is write-only, so with no crash there is nothing to read back. The
  capture mechanism itself therefore remains unvalidated (see §6).
- Pre-test state: `q6afe_clocks` **not** loaded, blacklist intact
  (`/etc/modprobe.d/blacklist-q6afe-clocks.conf: blacklist q6afe-clocks`),
  ADSP `running`, deferred devices:
  ```
  33c0000.pinctrl
  3220000.codec    tx_macro: unable to get macro clock
  3370000.codec    platform: wait for supplier /soc@0/pinctrl@33c0000/dmic45-active-state
  ```

## 2. E1 - `modprobe q6afe-clocks` with the ADSP up

Command: `modprobe -v q6afe-clocks` (the blacklist only blocks auto-load).

Result: **module loaded, phone stayed up, no reset, no panic.**

Surviving log (full dmesg saved to `docs/audio/pstore/e1-dmesg-full.txt`):

```
[ 6227.067135] qcom-q6afe aprsvc:service:4:4: Unknown cmd 0x100f6
[ 6227.067261] qcom-q6afe aprsvc:service:4:4: Unknown cmd 0x100f6
```

`0x100f6` is the ADSP's response to a `..._HW_DEVOTE_REQUEST` (the kernel has no
handler for the response opcode). Two of them = the vote/devote round trip was
answered by the ADSP, exactly as in the old "working" boot log from kernel #4.
**The ADSP accepted the LPASS macro/dcodec vote requests.**

Immediately afterwards, all three previously deferred consumers probed and bound:

```
33c0000.pinctrl  -> qcom-sc7280-lpass-lpi-pinctrl
3370000.codec    -> va_macro
3220000.codec    -> tx_macro
/sys/kernel/debug/devices_deferred: (empty)
```

Clocks actually enabled at that point (`e1-clk-summary.txt`):

```
LPASS_HW_DCODEC                    users=3  enabled
LPASS_CLK_ID_VA_CORE_MCLK           users=2  enabled  (3370000.codec)
LPASS_CLK_ID_TX_CORE_MCLK           users=1  enabled  (3220000.codec)
LPASS_CLK_ID_TX_CORE_NPL_MCLK       users=1  enabled  (3220000.codec)
fsgen                              users=1  enabled  (3220000.codec, 3370000.codec)
```

This is precisely the H1/H2 trigger path (votes **and** the SM8350-specific MCLK
`SET_PARAM` requests, plus macro MMIO), and it completed without a reset.

## 3. E2 - re-probe the sound card (chosen follow-up)

Observation that motivated it: after E1 the macros were bound, but card 0 was
created at boot while they were deferred, so the VA/TX DAI links were absent
(no `VA DMIC MUX*` controls; card components were only `MultiMedia1` and the two
`cs35l41`). That is a testable consequence of the probe ordering, and it needs no
reset.

Command: unbind/bind `sound` on driver `snd-sm8250`.

Result: **card re-registered with the VA and TX macros as components**
(`3220000.codec`, `3370000.codec` now under
`/sys/kernel/debug/asoc/Samsung-Galaxy-Z-Flip3-b2q/`), 32 new `VA *` / `TX *`
controls, two more ADSP vote round-trips (`Unknown cmd 0x100f6` at 6253), **still
no reset**.

Capture attempt (extra check, VA path):

```
amixer -c 0 sset "MultiMedia1 Mixer VA_CODEC_DMA_TX_0" on
amixer -c 0 sset "VA DMIC MUX0" DMIC2
amixer -c 0 sset "VA DMIC MUX1" DMIC3
arecord -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 3 /tmp/e2-va.wav
```

- `open` and `hw_params` succeed ("Recording WAVE ..."), but the first
  `pcm_read` fails with `I/O error` and the PCM is already `closed` 1.5 s later.
- Same result on the TX back-end (`TX_CODEC_DMA_TX_3`, `TX DMIC MUX0/1`), at
  48 kHz stereo and 16 kHz mono.
- **No kernel error is printed** and the ADSP stays alive (it answers the devote
  after the failed stream). So this is not a crash: the AFE/FE stream start is
  rejected or fails silently.

## 4. What this proves

1. **The "modprobe q6afe-clocks -> hard reset" behaviour did not reproduce** in
   the current state (camera DTBO removed, system idle, kernel #5). The entire
   suspected APR + MMIO path ran successfully.
2. The ADSP handles the LPASS votes, the VA/TX MCLK clock-set and NPL/fsgen
   enables. The `Unknown cmd 0x100f6` messages are benign devote responses.
3. The consumer dependency chain is real and now satisfied:
   `q6afecc -> lpass_tlmm -> vamacro -> txmacro`, all bound.
4. The remaining mic blocker in this boot is **not** the reset: it is a silent
   `-EIO` when starting a capture stream on the VA or TX back-end.

## 5. Updated hypothesis ranking

| # | Hypothesis | Before | Now |
|---|---|---|---|
| H1 | APR message -> ADSP fault -> PAS reset | medium-high | **low** in the current state: votes and MCLK set succeeded, no fault |
| H2 | LPASS MMIO hang -> PMIC watchdog | medium | **low** in the current state: TLMM and macro MMIO succeeded |
| H3 | Unpowered clock controller during deferred probe | low-medium | **low**: probe completed |
| H4 | Deadlock during probe | low | low (probe completed) |
| **H6 (new)** | **State-dependent trigger**: reset only occurs with the camera DTBO/session active, at a different probe time, or on kernel #4 | - | **leading explanation for the historical resets** |
| H5 | ADSP rejects the message (timeout only) | low | low, and it cannot reset the phone |
| **H7 (new)** | Capture `-EIO`: AFE port start / q6asm stream rejected, error path not logged | - | **the actual current mic blocker** |

The analysis' premise "loading q6afe-clocks resets the phone" is true
historically, but not reproducible now. The most likely difference is state:
earlier attempts may have run while the camera overlay was applied (the camera
DTBO was removed at 6066, before this test), or against kernel #4.

## 6. Next steps

1. **Validate pstore capture** (cheap, no reset): write breadcrumbs, then do one
   *normal* `reboot` and read `/sys/fs/pstore`. If pmsg does not survive even a
   clean reboot, E1's evidence mechanism is useless and should be dropped in
   favour of netconsole/serial.
2. **Reproduce the reset deliberately, once**: reload `q6afe-clocks` with the
   camera DTBO applied (or compare kernel #4 vs #5), with breadcrumbs in place.
   If it resets, we get the log; if not, H6 is strengthened. Budget: 1 reset.
3. **Debug capture `-EIO`** (no reset risk): no error is printed, so either
   rebuild q6afe/q6asm with `dev_err`/dynamic debug around `afe_port_start`, or
   test a control path (WSA DMIC / headset mic) to see whether the ADSP capture
   path works at all. The `hw_params` success + instant `read` EIO points at
   `AFE_CMD_AUDIO_START`/q6asm `run` failing without a log.

## 7. Cleanup / health check

- pstore: empty (nothing to clear).
- Blacklist: `blacklist q6afe-clocks` still in place.
- `systemctl --failed`: none.
- ADSP `remoteproc0`: `running`.
- `devices_deferred`: empty.
- ssh: working; uptime continuous, no bootloop.
- `q6afe_clocks` and the VA/TX/LPASS-TLMM drivers are left loaded and bound
  (the working state); a reboot returns to the blacklisted baseline.
