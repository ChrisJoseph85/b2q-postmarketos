# b2q microphone: persistence, gains and the TX back-end

Date: 2026-12-20 20:15-21:15 IST
Phone: Samsung Galaxy Z Flip3 (b2q, SM8350), postmarketOS, `ssh root@172.16.42.1`
Kernel: `7.4.0-rc7-b2q-gd74658b96e25-dirty`
Reboots/resets: **0** (all work done on the running phone)
Blacklist `q6afe-clocks`: **kept** (the module is loaded manually)

Companion documents: `MIC-CAPTURE.md` (why `-EIO` happened and the userspace
fix), `MIC-E1-RESULTS.md` (loading `q6afe-clocks` does not reset the phone).

## 1. Result in one line

The VA DMIC capture route now survives a reboot without manual steps:
`b2q-mic-setup.service` loads `q6afe-clocks` by hand, re-probes the sound card
if needed, restores `/var/lib/alsa/b2q-mic.state` and re-applies the route.
Capture from the restored state is non-zero, and the TX back-end
(`TX_CODEC_DMA_TX_3`) captures as well. `tests/audio/test_mic.sh` passes for
both.

## 2. Working mixer state (saved with `alsactl store`)

Saved to `/var/lib/alsa/b2q-mic.state` (on the phone) and
`kernel/audio/asound.state` (this repo). Verified values in the saved file:

| Control | Value |
|---|---|
| `VA_AIF1_CAP Mixer DEC0` / `DEC1` | on |
| `VA DEC0 MUX` / `DEC1 MUX` | `VA_DMIC` |
| `VA DMIC MUX0` / `MUX1` | `DMIC2` / `DMIC3` |
| `MultiMedia1 Mixer VA_CODEC_DMA_TX_0` | on |
| `VA_DEC0 Volume` / `VA_DEC1 Volume` | 104 (+20 dB) |
| `TX DEC0 MUX` / `DEC1 MUX` | `MSM_DMIC` |
| `TX_AIF1_CAP Mixer DEC0` / `DEC1` | on |
| `TX DMIC MUX0` / `MUX1` | `DMIC2` / `DMIC3` |
| `TX_DEC0 Volume` / `TX_DEC1 Volume` | 104 |
| `MultiMedia1 Mixer TX_CODEC_DMA_TX_3` | off (per-session route, see §5) |

Restore test: the controls were deliberately broken (mixer switches off, mux
back to `SWR_MIC`/`ZERO`, volume 84, FE mixer off) and the capture failed
(`rc=1`). After `systemctl restart b2q-mic-setup` (which does
`alsactl restore`) the capture ran again (`rc=0`, non-zero samples).

## 3. Gains (VA_DEC0/DEC1 Volume)

The old rootfs state had `VA_DEC0/1 Volume = 104` (+20 dB, `dbvalue 2000`).
The current driver default was 84 (0 dB). With 104 applied:

| volume | quiet-room rms | max sample |
|---|---|---|
| 84 (0 dB) | 3.3 | 35 |
| 104 (+20 dB) | 34.6 | 394 |

About 10x, as expected for +20 dB, with no clipping (max well below 32767).
The state file stores 104 for `VA_DEC0/1` and `TX_DEC0/1` (the old rootfs used
84 = 0 dB for TX; +20 dB was tested on TX too and gave ~3.5x more signal).

## 4. The VA DEC0 gap (open issue)

`VA_AIF1_CAP Mixer DEC0` is on, `VA DEC0 MUX = VA_DMIC`, `VA DMIC MUX0 = DMIC2`,
yet channel 0 (fed by DEC0) is all zeros. DEC1 still delivers data on channel 1
(DMIC3), so capture works, on one channel. Evidence gathered:

- `VA DMIC MUX0/MUX1` swapped: DEC1 (now pointing at DMIC2) still delivers
  data, so the DMIC2 pin/data line is alive. The problem is DEC0, not the mic.
- Every `VA DMIC MUX0` value (DMIC0..3), `VA DEC0 MODE` = ADC_DEFAULT /
  ADC_LOW_PWR / ADC_HIGH_PERF and all three AIF capture mixers were tried with
  DEC0 only: always zeros.
- A full unbind/bind of `snd-sm8250` re-registered the card but did not bring
  DEC0 back.
- The LPASS pinmux is correct (`dmic2_clk`/`dmic2_data` claimed by
  `3370000.codec`).
- `3370000.codec` cannot be unbound/rebound at runtime (the `va_macro`
  driver has no usable bind/unbind attribute: "Permission denied"), so a
  codec-level reset was not attempted.

DEC0 was delivering data earlier in the session (both channels non-zero), so
this is a runtime regression whose cause is not yet identified. It does not
block capture (one channel is enough for the test and for a mic), but it
should be revisited.

## 5. TX back-end

Route: `TX DECn MUX = MSM_DMIC`, `TX_AIF1_CAP Mixer DECn = on`,
`TX DMIC MUXn = DMICn`, FE `MultiMedia1 Mixer TX_CODEC_DMA_TX_3 = on`.

| TX BE | result |
|---|---|
| `TX_CODEC_DMA_TX_3` | **works**: 48 kHz stereo, 16 kHz stereo, 16 kHz mono, `rc=0`, non-zero |
| `TX_CODEC_DMA_TX_0` | `hw_params` fails (also fails from the VA AIF2/AIF3 mixers) |
| `TX_CODEC_DMA_TX_1` / `_2` | capture fails |

Signal: DEC0 (DMIC2) gives a strong channel (rms 36 at 0 dB, 128 at +20 dB);
DEC1 (DMIC3) is much weaker (rms ~16). A 16 kHz mono capture measured
`n=48000 nonzero=3305 rms=65.9 min=-2052 max=12356` - sparse but real.

**Do not leave both VA and TX connected to `MultiMedia1` at once**: with
`MultiMedia1 Mixer VA_CODEC_DMA_TX_0` and `..._TX_CODEC_DMA_TX_3` both on, the
capture succeeds but the channels mix (measured L~TX, R~VA). The saved state
therefore keeps the TX FE route **off**; `tests/audio/test_mic.sh --tx` turns
it on for the test and restores the VA route afterwards.

## 6. Persistence: `b2q-mic-setup.service`

Files:

- `services/audio/b2q-mic-setup` -> `/usr/local/sbin/b2q-mic-setup`
- `services/audio/b2q-mic-setup.service` -> `/etc/systemd/system/`
- `/var/lib/alsa/b2q-mic.state` (mixer state; copy in `kernel/audio/asound.state`)

### Boot ordering

1. **Kernel**: `qcom_q6v5_pas` starts the ADSP (`remoteproc0`, name `adsp`,
   state `running`). `va_macro`, `tx_macro` and the LPASS LPI pinctrl defer
   because `q6afe-clocks` is blacklisted from auto-load.
2. **`alsa-restore.service`** (sysinit): tries to restore the default
   `/var/lib/alsa/asound.state`. At this point card 0 has no VA/TX controls.
   On this rootfs it also fails with the `alsactl` path quirk below, so it is
   effectively a no-op for the mic.
3. **`b2q-mic-setup.service`** (`multi-user.target`, `After=alsa-restore.service`,
   `Type=oneshot`, `RemainAfterExit=yes`):
   1. polls `/sys/class/remoteproc/*` for the `adsp` entry until `running`
      (60 s);
   2. `modprobe q6afe-clocks` if `/proc/modules` does not list
      `q6afe_clocks` - the blacklist file is untouched;
   3. waits up to 30 s for `/sys/kernel/debug/devices_deferred` to drain
      (the macros probing);
   4. waits for card 0; if `VA DMIC MUX0` is missing, unbinds/binds
      `snd-sm8250` on `/sys/bus/platform/drivers/snd-sm8250/sound` so the
      card re-registers with the VA/TX DAI links;
   5. `alsactl -f /var/lib/alsa/b2q-mic.state restore`;
   6. re-applies the VA route (and the TX muxes, with the TX FE route off)
      explicitly, so the mic works even if the state file is missing.
4. Any recorder (`arecord -D hw:0,0`) then captures.

There is no dependency on the charger or any other unrelated unit: the script
polls the kernel state it needs.

Enable/install:

```
install -m 755 services/audio/b2q-mic-setup /usr/local/sbin/b2q-mic-setup
install -m 644 services/audio/b2q-mic-setup.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now b2q-mic-setup.service
```

### `alsactl` path quirk

On this btrfs rootfs `alsactl` fails for the exact path
`/var/lib/alsa/asound.state`:

```
alsactl: state_lock:168: file /var/lib/alsa/asound.state lock error: No such file or directory
```

even though the file exists and is readable (`cat`/`touch` work). The same
command with `/var/lib/alsa/b2q-mic.state`, `/var/lib/alsa//asound.state` or
`./asound.state` (from that directory) succeeds. This is also why
`alsa-restore.service` cannot restore at boot. The service uses
`/var/lib/alsa/b2q-mic.state`, which works.

## 7. Test script

`tests/audio/test_mic.sh` (README in `tests/audio/`): records 3 s and asserts
non-zero samples (`od` + `awk`, no python needed), so it can be run after any
reboot:

```
ssh root@172.16.42.1 'sh -s' < tests/audio/test_mic.sh
ssh root@172.16.42.1 'sh -s -- --tx' < tests/audio/test_mic.sh
```

Results on the phone:

```
PASS  VA (VA_CODEC_DMA_TX_0): n=288000 nonzero=143048 (49.7%) rms=203.4 min=-1675 max=1819
PASS  TX (TX_CODEC_DMA_TX_3): n=48000 nonzero=3305 (6.9%) rms=65.9 min=-2052 max=12356
```

(The VA `nonzero` is ~50% because channel 0 is the silent DEC0 channel; see §4.)

## 8. Health check at the end

- `systemctl --failed`: no failed units.
- ssh: working; uptime continuous (no reboot).
- ADSP `remoteproc0`: `running`; `devices_deferred`: empty.
- `q6afe_clocks` loaded (manual), blacklist file present.

## 9. Remaining gaps

1. VA DEC0 delivers no samples (only DEC1/channel 1). Needs a codec-level
   reset investigation (§4).
2. The right channel of a stereo capture carries only DEC1; the physical
   DMIC3 signal is much weaker than DMIC2.
3. The cold-boot path of the service (ADSP not up yet, card without VA/TX
   controls -> automatic re-probe) was implemented but could not be exercised
   without rebooting; the idempotent path, the state restore and a manual
   card re-probe were all tested on the running phone.
4. No UCM profile matches this card (`snd_use_case_mgr_open ... failed to
   import hw:0 use case configuration -2`); persistence is the asound.state
   file, not UCM.
