# b2q microphone capture: the `-EIO` explained and fixed (userspace routing)

Date: 2026-12-20 20:10-20:15 IST
Phone: Samsung Galaxy Z Flip3 (b2q, SM8350), postmarketOS, `ssh root@172.16.42.1`
Kernel: `7.4.0-rc7-b2q-gd74658b96e25-dirty #5` (same build as MIC-ANALYSIS/E1)
Resets/reboots: **0** (uptime continuous across the whole session)
Driver code changed: **none** (no patches in `kernel/audio/` were needed)

## 1. Result in one line

`-EIO` was **not** an ADSP/APR rejection. It was an ALSA **capture-read timeout**:
the VA macro capture DAPM path was not powered (the `VA_AIF1_CAP Mixer DEC0`
switch was off), so the DMIC produced no samples, the ADSP never completed the
`ASM_DATA_CMD_READ_V2` buffers, and `snd_pcm_wait` timed out and returned `-EIO`.
With the DAPM path complete, capture works and returns **non-zero samples**.

## 2. Starting state (all already true)

- ADSP `remoteproc0`: `running`.
- `q6afe_clocks` loaded (blacklist `blacklist q6afe-clocks` still in place; it only blocks auto-load).
- `va_macro`, `tx_macro`, `qcom-sc7280-lpass-lpi-pinctrl` bound, `devices_deferred` empty.
- Card 0 re-registered with the VA/TX DAI links and controls (from the E2 work).
- The saved old-rootfs state `/home/cj/flip3-backups/extracted/rootfs-full/var/lib/alsa/asound.state`
  shows what a working configuration looked like: `VA DMIC MUX0=DMIC2`,
  `VA DMIC MUX1=DMIC3`, `VA DEC0..3 MUX=VA_DMIC`, and critically
  `VA_AIF1_CAP Mixer DEC0/DEC1 = true`.

## 3. Reproduce

```
amixer -c 0 sset "MultiMedia1 Mixer VA_CODEC_DMA_TX_0" on
amixer -c 0 sset "VA DMIC MUX0" DMIC2
amixer -c 0 sset "VA DMIC MUX1" DMIC3
arecord -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 3 /tmp/e2-va.wav
```

Result (same as E2):

```
Recording WAVE '/tmp/e2-va.wav' : Signed 16 bit Little Endian, Rate 48000 Hz, Stereo
arecord: pcm_read:2285: read error: I/O error
```

`dmesg` is empty: no q6asm/q6afe error, no APR error, ADSP stays up and later
answers the normal devote (`Unknown cmd 0x100f6`).

## 4. Where the `-EIO` comes from

`-EIO` is produced by the ALSA core, `sound/core/pcm_lib.c:2029`
(`snd_pcm_wait_nocheck`):

```c
if (!tout) {
    pcm_dbg(substream->pcm, "%s timeout (DMA or IRQ trouble?)\n", ...);
    err = -EIO;
    break;
}
```

It is a plain "no period arrived in time" timeout. The message is `pcm_dbg`,
so with `CONFIG_SND_DEBUG`/dynamic debug off it is invisible - which is why the
failure looked silent. It means: open, hw_params, prepare and trigger all
succeeded, but no `ASM_CLIENT_EVENT_DATA_READ_DONE` event was ever delivered
for the queued capture buffers.

Why no data: the AFE port (`VA_CODEC_DMA_TX_0`) is started, but the VA macro
DAPM path from DMIC to the AIF was incomplete. The `VA DMIC*` widgets are
`SND_SOC_DAPM_ADC_E` with `va_macro_enable_dmic` on PRE_PMU/POST_PMD: the DMIC
clock is only enabled when DAPM powers that ADC, which only happens when the
full route `DMIC pin -> VA DMICn -> VA DMIC MUXn -> VA DECn MUX -> VA_AIF1_CAP
Mixer -> VA_AIF1 CAP -> VA_CODEC_DMA_TX_0` is active. With the mixer switch
off, the DMIC clock is never enabled and the capture port produces nothing.

## 5. The fix (userspace mixer settings, no driver change)

```
amixer -c 0 sset "VA_AIF1_CAP Mixer DEC0" on
amixer -c 0 sset "VA DEC0 MUX" VA_DMIC
amixer -c 0 sset "VA DMIC MUX0" DMIC2
amixer -c 0 sset "MultiMedia1 Mixer VA_CODEC_DMA_TX_0" on
arecord -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 3 /tmp/va2.wav   # rc=0
```

First successful capture (`/tmp/va2.wav`, 576044 bytes = 3 s stereo 48 kHz):

```
L n=144000 min=-383 max=471 rms=14.8 nonzero=130618
R n=144000 min=0    max=0   rms=0.0  nonzero=0
```

Left channel carries DMIC2 data; right is still silent because only DEC0 was
enabled. Enabling the second decimator:

```
amixer -c 0 sset "VA_AIF1_CAP Mixer DEC1" on
amixer -c 0 sset "VA DEC1 MUX" VA_DMIC
# VA DMIC MUX1 is already DMIC3
arecord -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 2 /tmp/va6.wav   # rc=0
```

```
L min=-4529 max=4938 rms=122.2 nonzero=93338
R min=-4494 max=4937 rms=122.1 nonzero=93293
```

Both channels now carry non-zero DMIC data.

## 6. The test that proves the cause

Toggle only the capture-path switch and repeat the identical arecord:

```
amixer -c 0 sset "VA_AIF1_CAP Mixer DEC0" off
arecord -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 1 /tmp/va3.wav   # I/O error, rc=1
amixer -c 0 sset "VA_AIF1_CAP Mixer DEC0" on
arecord -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 1 /tmp/va4.wav   # rc=0
```

Same result for the DMIC mux:

```
amixer -c 0 sset "VA DMIC MUX0" ZERO
arecord ... # I/O error, rc=1
amixer -c 0 sset "VA DMIC MUX0" DMIC2
```

So `-EIO` <=> capture DAPM path incomplete. No ADSP error is involved.

## 7. Remaining work / next steps

1. **Persistence:** put these controls in a UCM profile or restore the VA/TX
   section of `asound.state` at boot, so a fresh boot reaches the same state
   (the old rootfs did exactly that with `alsactl restore`).
2. **TX back-end:** same story is expected for `TX_CODEC_DMA_TX_*`
   (`TX_AIF1_CAP Mixer DECn`, `TX DECn MUX=MSM_DMIC`, `TX DMIC MUXn`); the saved
   state has `TX DEC0..3 MUX = MSM_DMIC`.
3. **Signal quality:** RMS 122 at 48 kHz stereo is low but real; check DMIC gain
   (`VA_DEC0 Volume`, `TX_DEC* Volume`) and whether the expected physical mic
   maps to DMIC2/3. The earlier saved `VA_DEC0 Volume = 104` (= +20 dB) is not
   yet applied here.
4. **Right channel mapping:** confirm the second physical DMIC is DMIC3/DEC1.

## 8. Health check at the end

- `systemctl --failed`: none.
- ADSP `remoteproc0`: `running`; `devices_deferred`: 0 entries.
- ssh works; uptime continuous (no reboot, no reset).
- `q6afe_clocks` left loaded as the working state; `blacklist q6afe-clocks`
  untouched. No experimental modules were built or loaded, so nothing to unload.
