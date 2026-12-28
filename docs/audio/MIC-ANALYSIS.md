# b2q microphone bring-up: why loading `q6afe-clocks` resets the phone

Analysis date: 2026-12-20. Read-only investigation: kernel source, the live phone
(`ssh root@172.16.42.1`, no writes), the old rootfs backup and the historical logs in
`/home/cj/flip3-scratch/out/b2q/`.

**No experiments were run.** Everything below is source reading plus evidence already on disk.

---

## 0. Executive summary

- `q6dsp_clock_dev_probe()` itself performs **no MMIO and no APR traffic**. It only
  registers 65 `clk_hw`s and publishes an OF clock provider
  (`sound/soc/qcom/qdsp6/q6dsp-lpass-clocks.c:129-184`). Registering a clock can only
  touch hardware if the clock is `CLK_IS_CRITICAL` (`drivers/clk/clk.c`, `__clk_core_init()`
  enables critical clocks) or has an `.init` op. The q6afe clocks have neither.
- Therefore "loading `q6afe-clocks` resets the phone" really means "**the three consumers
  that were deferred on `q6afecc` now probe**". On the live phone they are exactly:
  `33c0000.pinctrl` (lpass TLMM), `3370000.codec` (VA macro) and `3220000.codec` (TX macro)
  (`/sys/kernel/debug/devices_deferred`).
- The first hardware-touching operations are, in order:
  1. VA macro applies `pinctrl-0` (`dmic01/23/45_active`) → LPASS TLMM register
     reads/writes, preceded by `pm_runtime_resume` on the pin controller, which
     `clk_prepare_enable`s `LPASS_HW_MACRO_VOTE` and `LPASS_HW_DCODEC_VOTE`
     (APR `AFE_CMD_REMOTE_LPASS_CORE_HW_VOTE_REQUEST`, 3 s timeout);
  2. VA macro `pm_runtime_resume_and_get()` → `LPASS_CLK_ID_VA_CORE_MCLK` +
     macro + dcodec votes (APR `AFE_PARAM_ID_CLOCK_SET` / vote), then reads the VA
     macro version register at `0x3370000`;
  3. TX macro: `fsgen` (VA macro clock output) + `TX_CORE_MCLK` + `TX_CORE_NPL_MCLK`
     + macro + dcodec, then TX macro register accesses.
- **Top hypothesis (H1):** one of those APR messages makes the stock ADSP firmware
  fault/assert; the ADSP recovery path (`qcom_q6v5_pas` → `qcom_scm_pas_auth_and_reset()`)
  then hard-resets the SoC. `docs/STATUS.md:36` already documents that this SCM call can
  hard-reset the phone without a Linux panic, and `out/b2q/early-boot-audit.md:19`
  documents the PMIC/HW watchdog path (`panic=-1` spins, `PonReason.HARD_RESET`).
- **Runner-up (H2):** an LPASS MMIO access hangs the NoC because the granted "vote" does
  not actually clock the block being touched → PMIC watchdog hard reset (no panic).
- The decisive, cheap first experiment is **E1**: pmsg breadcrumbs + max console loglevel,
  then load `q6afecc` once and read `/sys/fs/pstore` after reboot. `CONFIG_PSTORE_CONSOLE=y`
  and `CONFIG_PSTORE_PMSG=y` are enabled and `/dev/pmsg0` exists, so the last lines
  *should* survive a hard reset even though `CONFIG_FTRACE` is off.

---

## 1. What `q6dsp_clock_dev_probe()` actually does

`q6dsp-lpass-clocks.c:129-184`:

1. `devm_kzalloc` of `struct q6dsp_cc` (an array of 105 clock pointers).
2. `desc = of_device_get_match_data()`; for `qcom,q6afe-clocks` this is
   `q6dsp_clk_q6afe` (`q6afe-clocks.c:94-100`), with `lpass_set_clk = q6afe_set_lpass_clock`,
   `lpass_vote_clk = q6afe_vote_lpass_core_hw`, `lpass_unvote_clk = q6afe_unvote_lpass_core_hw`.
3. `dev_set_drvdata(dev, cc)`.
4. For each of the 65 entries in `q6afe_clks[]`: allocate `struct q6dsp_clk`, set
   `q6dsp_clk_id` (the AFE clock ID, e.g. `Q6AFE_LPASS_CLK_ID_VA_CORE_MCLK = 0x30b`),
   default `rate = 19200000`, choose `clk_q6dsp_ops` (rate clocks) or
   `clk_vote_q6dsp_ops` (vote clocks, `rate == 0`), then `devm_clk_hw_register()`.
5. `devm_of_clk_add_hw_provider(dev, q6dsp_of_clk_hw_get, cc)`.

Nothing here programs LPASS or talks to the ADSP. The only clk-core callback invoked at
registration is `.recalc_rate` (returns the cached `clk->rate`). `.attributes` (the DT
attribute argument, e.g. `LPASS_CLK_ATTRIBUTE_COUPLE_NO = 0x1`) is only stored when a
consumer looks the clock up (`q6dsp_of_clk_hw_get()`, `q6dsp-lpass-clocks.c:109-127`).

### 1.1 Where hardware *can* be touched (the clk ops)

| op | path | hardware effect |
|---|---|---|
| `clk_q6dsp_prepare` | `q6afe_set_lpass_clock()` (`q6afe.c:1244-1261`) → `q6afe_set_param()` → `afe_apr_send_pkt()` | APR `AFE_SVC_CMD_SET_PARAM` (0x100f3) with `AFE_PARAM_ID_CLOCK_SET` (0x10290), **waits up to 3000 ms** (`TIMEOUT_MS`, `q6afe.c:385`) |
| `clk_q6dsp_unprepare` | same with `freq = 0` | APR clock disable |
| `clk_vote_q6dsp_block` | `q6afe_vote_lpass_core_hw()` (`q6afe.c:1935-1965`) | APR `AFE_CMD_REMOTE_LPASS_CORE_HW_VOTE_REQUEST` (0x100f4), waits for `0x100f5`, 3 s |
| `clk_unvote_q6dsp_block` | `q6afe_unvote_lpass_core_hw()` (`q6afe.c:1895-1920`) | APR devote, fire-and-forget |
| `clk_q6dsp_set_rate` | stores `clk->rate` | none |

The APR waits use `wait_event_timeout` (not a spin), so a non-responding ADSP causes a
3 s stall and an error return, **not** a hang by itself.

### 1.2 Why loading the module triggers the consumers

`of_clk_add_hw_provider()` makes the clock provider visible, which retries every deferred
device. On the live phone (read-only, `/sys/kernel/debug/devices_deferred`):

```
3220000.codec    tx_macro: unable to get macro clock
33c0000.pinctrl  (no reason printed)
3370000.codec    platform: wait for supplier /soc@0/pinctrl@33c0000/dmic45-active-state
```

So the dependency chain is `q6afecc → lpass_tlmm → vamacro → txmacro`.
None of the three has a driver bound at the moment (`/sys/bus/platform/devices/*/driver`
does not exist), even though the modules are loaded.

Note also that `sm8350.dtsi` has **no** VA/TX/RX/WSA macro nodes; they come from the board
DTS (`kernel/dts/sm8350-samsung-b2q-full.dts:209-241`). `lpass_tlmm` is the only mainline
SM8350 node that consumes `q6afecc` (`sm8350.dtsi:2025-2036`).

---

## 2. What can produce a *hard reset with no Linux panic*

The important constraint: a synchronous external abort or a kernel oops would print to the
console and be captured by ramoops; the observed resets are silent. Plausible mechanisms:

1. **ADSP firmware fault → PAS restart → SoC reset.**
   `qcom_scm_pas_auth_and_reset()` is documented to hard-reset this phone
   (`docs/STATUS.md:36`). A bad clock-set/vote message is exactly the kind of thing that
   makes a DSP firmware assert. The reset happens inside the recovery path, before Linux
   can log anything useful.
2. **Bus hang on gated LPASS MMIO → PMIC watchdog.**
   If the vote succeeds but the specific block (TLMM, VA macro, TX macro) is still not
   clocked/powered, an access can stall the interconnect forever. With
   `CONFIG_HARDLOCKUP_DETECTOR` off and `panic=-1`, a watchdog reset is silent.
3. **Unpowered clock controller touched during the global deferred-probe retry.**
   Precedent: `dispcc_sm8250` (`docs/STATUS.md:28`). Usually ends in a synchronous
   external abort (visible panic), so it fits "silent reset" less well, but it is kept
   because the precedent is real.
4. **Deadlock during probe** (`prepare_lock`, `afe->lock`, runtime PM) → watchdog.
   Nothing in the source suggests a lock inversion, so this is low.
5. **ADSP simply rejects the clock request** → 3 s timeout, probe fails, *no reset*.
   This is what the code does by design, so rejection alone cannot explain the reset;
   it only matters combined with (1).

---

## 3. Historical comparison (what was different)

Available local evidence:

- **Old rootfs** (`/home/cj/flip3-backups/extracted/rootfs-full/`):
  - `lib/modules/<ver>/kernel/sound/soc/qcom/qdsp6/q6afe-clocks.ko` is present.
  - `/etc/modprobe.d/blacklist-lpass-debug.conf` contains only `blacklist dispcc_sm8250`
    - **`q6afe-clocks` was not blacklisted** in that root.
  - `/var/lib/alsa/asound.state` contains a saved VA configuration:
    `VA DMIC MUX0 = DMIC2`, `VA DMIC MUX1 = DMIC3`, several `VA_DMIC` values, plus
    `TX DMIC MUX*` controls and `Mic Jack`. This is a mainline `lpass-va-macro` /
    `lpass-tx-macro` control set, i.e. someone had the VA/TX macros bound and configured
    DMIC capture at some point.
  - `/etc/local.d/alsa-restore.start` runs `alsactl restore` at boot.
- **Old boot log** (`var/log/dmesg`, kernel `#4 ... Dec 17 09:22`, not the current `#5`):
  - ADSP boots and is "up" (10.9 s).
  - `qcom-q6afe aprsvc:service:4:4: Unknown cmd 0x100f6` **twice**. 0x100f6 is the basic
    response to a `..._HW_DEVOTE_REQUEST` - i.e. the ADSP *answered* a vote/devote
    round-trip (the TLMM clocks were voted at probe and unvoted at autosuspend). So the
    APR vote path was working on that build.
  - No VA/TX macro probe in that log (macro modules probably not loaded that boot).
- **Current phone** (kernel `#5`, Dec 19): both `dispcc_sm8250` and `q6afe-clocks`
  blacklisted; VA/TX/TLMM deferred as shown above.

Differences that could matter: kernel build `#4` → `#5` (many local patches in the dirty
tree), the board DTS gaining the VA/TX macro nodes and DAI links, and the blacklist
flipping from `dispcc` to `q6afe-clocks`. The old evidence says the vote path itself
worked before; it does not prove the VA/TX MCLK-set path ever ran.

**Documentation conflict to flag:** `docs/STATUS.md:22` lists "Microphone capture: VA macro
DMIC, DMIC2/3 at +20 dB" as *working*, while the current task statement says mic capture
does not work. `asound.state` supports that it worked at some point; the current live
state (macros never bound) says it does not work now. Treat STATUS.md as historical.

---

## 4. Hypothesis ranking

| # | Hypothesis | Confidence | Key evidence for | Evidence against |
|---|---|---|---|---|
| H1 | APR message → ADSP fault → PAS reset | **medium-high** | PAS reset documented for this phone; ADSP is stock firmware; reset only when q6afecc consumers probe; no panic | vote round-trip worked in old log; no ADSP dump available |
| H2 | LPASS MMIO hang → watchdog | medium | silent reset; TLMM/MACRO MMIO happens right after votes | if the vote succeeded the block should be clocked |
| H3 | Unpowered clock controller during deferred-probe retry | low-medium | `dispcc_sm8250` precedent | would normally panic |
| H4 | Deadlock in probe | low | silent reset | no lock inversion found |
| H5 | ADSP rejects message (timeout only) | low | - | cannot reset the phone by itself |

Sub-hypotheses inside H1/H2 worth separating: the **vote** path (`LPASS_HW_MACRO_VOTE`,
`LPASS_HW_DCODEC_VOTE`, used by TLMM and all macros) vs. the **MCLK set** path
(`VA_CORE_MCLK 0x30b`, `TX_CORE_MCLK 0x30c`, `TX_CORE_NPL_MCLK 0x30d`).

---

## 5. Experiment plan (do NOT run until the camera session ends)

All experiments that load `q6afecc` can reset the phone. They must be scheduled and
coordinated by the manager. None of them modifies the phone image; E1-E3 only load modules
and read files. E7/E8 need a manager decision because they write sysfs.

### E1 - Capture where it dies (first, lowest effort, no code change)
- **Setup:** console loglevel max (`dmesg -n 8`), then write breadcrumbs to `/dev/pmsg0`
  (`echo "before modprobe" > /dev/pmsg0`), then `modprobe q6afe-clocks`.
- **After the reset:** read `/sys/fs/pstore/pmsg-ramoops-0` and
  `/sys/fs/pstore/console-ramoops-0` on the next boot.
- **Expected / proves what:**
  - Breadcrumb present but no later console lines → AP died quickly (MMIO hang or TZ reset).
  - Console lines show `AFE failed to vote`/`DSP returned error` or PAS/ADSP messages
    → H1.
  - Console shows the last line inside `lpi_gpio_*`/macro register access → H2.
  - pstore empty again → ramoops console capture is not working for this reset type;
    fall back to E2.
- **Risk:** one known reset. Requires the camera session to be over.

### E2 - Is it the consumers at all? (`q6afecc` alone)
- **Setup:** unload/blacklist `snd-soc-lpass-va-macro`, `snd-soc-lpass-tx-macro` and
  `pinctrl-sc7280-lpass-lpi` for one boot, then `modprobe q6afe-clocks`.
- **Expected / proves what:** no reset → the trigger is a consumer probe (continue with
  E3). Still resets → the trigger is clock registration / the global deferred-probe retry
  (H3), not the audio consumers.
- **Risk:** one reset possible.

### E3 - Bisect the consumers
- **Setup:** load `q6afecc` with only `pinctrl-sc7280-lpass-lpi` allowed (macros
  blacklisted), then in a later boot only `va_macro`, then only `tx_macro`.
- **Expected / proves what:** the first configuration that resets identifies the consumer.
  TLMM-only uses the **vote** path; VA-only uses **MCLK set**; TX adds NPL + `fsgen`.
- **Risk:** up to three resets.

### E4 - Disable APR to split H1/H2
- **Setup:** temporary local patch: make `q6afe_set_lpass_clock()` and
  `q6afe_vote_lpass_core_hw()` return 0 without sending anything (print the request
  instead). Load `q6afecc` with all consumers.
- **Expected / proves what:**
  - No reset and the macros bind → the trigger is an APR message (H1), and the clock
    votes are not needed for register access.
  - Still resets → APR is innocent; the trigger is MMIO or the clk core (H2/H3).
- **Bonus:** if the macros bind and `arecord` captures DMIC, the votes are not needed for
  mic capture at all → the DTS could drop them.
- **Risk:** one reset; needs a rebuild in `/tmp/opencode/mic/`.

### E5 - Which clock ID?
- **Setup:** starting from E4 (or with the debug printk), register only the vote clocks
  (`LPASS_HW_MACRO_VOTE`, `LPASS_HW_DCODEC_VOTE`) in one run, and only the MCLK clocks in
  another (temporary patch limiting `desc->num_clks`).
- **Expected / proves what:** identifies whether the ADSP faults on the generic vote
  request or on the SM8350-specific MCLK clock-set request.
- **Risk:** up to two resets.

### E6 - Remove the pinctrl dependency
- **Setup:** DTS experiment: drop `pinctrl-0 = <&dmic01_active>, <&dmic23_active>,
  <&dmic45_active>` from `vamacro` (or leave only `dmic01`).
- **Expected / proves what:** if the reset disappears, the TLMM pin-state application is
  the trigger (MMIO on TLMM or its clock votes). If it remains, the macro clock path is.
- **Risk:** one reset; needs a DTB rebuild. Also note DMIC pins would not be muxed, so mic
  capture would need another way to set them.

### E7 - Keep the ADSP crashed instead of resetting (needs approval)
- **Setup:** `echo disabled > /sys/class/remoteproc/remoteproc0/recovery` before loading
  `q6afecc`, then collect `dmesg` and the ADSP `coredump`/minidump.
- **Expected / proves what:** if H1 is right, the SoC stays up, the ADSP stays crashed and
  we get the firmware fault reason. If the reset still happens, the reset is not the
  remoteproc recovery path.
- **Risk:** ADSP left crashed until reboot; reversible (re-enable recovery / reboot).
  **This writes sysfs - needs the manager's approval.**

### E8 - Classify the reset (needs approval / after any reset)
- **Setup:** after the next reset, read the PON reason / bootloader log
  (`/sys/class/reboot-mode/qcom-pon`, the XBL `sec_log`, or `last_kmsg` if the vendor boot
  chain is re-flashed) and check whether the phone landed in Download Mode.
- **Expected / proves what:** PMIC watchdog (`PSHOLD`) vs. SCM warm reset vs. TZ reset.
  This alone can rule H2 in or out.
- **Risk:** none beyond the reset that already happened.

### E9 - Validate the "real bug" candidates
- Only after the above: if the attributes-sharing issue in `q6dsp_of_clk_hw_get()` is
  implicated, test with two consumers requesting different attributes.

---

## 6. Open questions / notes for the manager

1. **Which reset type is it?** Without a PON reason or a pstore log we cannot yet tell a
   watchdog reset from an SCM/TZ reset. E1/E8 answer this.
2. **The old "working mic" evidence is real but stale:** `asound.state` proves VA DMIC2/3
   were configured once; the current kernel never binds the VA macro. The regression
   window (kernel `#4` → `#5`, DTS macro nodes added, `q6afe-clocks` blacklisted) should be
   checked against the kernel build history once someone can rebuild.
3. **No code patch is proposed for the reset itself** - the driver is a thin proxy and I
   found no smoking-gun defect. Two latent issues are recorded for later:
   - `q6dsp_of_clk_hw_get()` stores the DT attribute on the *shared* `clk_hw`, so two
     consumers of the same clock with different attributes would overwrite each other.
   - `clk_q6dsp_determine_rate()` returns without setting `req->rate` (works today because
     the clk core pre-fills it, but it violates the clk API contract).
4. All reset experiments must wait for the camera session to finish.
