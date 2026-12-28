# Entering Download Mode on b2q: what the record actually shows

Date: 2026-12-20. Device: Galaxy Z Flip3 (`b2q`, SM-F711B, SM8350, serial
`<redacted>`). Host-only research; the phone was not touched.

## Verdict

**There is no proven way to enter Download Mode (USB `04e8:685d`) unattended
from the current mainline/postmarketOS system.** The one automatic entry in
the record was `adb reboot download` **from stock/rooted Android** - it needs
Android's `adb` and its reboot handling, which pmOS does not run. On the
mainline system the equivalent command, `reboot download`, is proven to do a
plain reboot instead. The only other way Download Mode appeared without keys
is the bootloader's own fallback after a failed boot, which is neither
controllable nor reliable.

## Mechanism 1 - what actually worked: `adb reboot download` from Android

Thread `34e6dd53-d145-4302-accd-40e18513ff6c` ("Galaxy Z Flip3 mainline
bringup") - the phone was running the stock/rooted Android at the time, with
`adb` reachable.

Exact command (activity position 50):

```sh
adb reboot download && for i in $(seq 1 20); do
  sleep 1
  if heimdall detect >/dev/null 2>&1; then echo "DOWNLOAD_MODE_READY"; exit 0; fi
done
echo "TIMEOUT"; exit 1
```

Output: `DOWNLOAD_MODE_READY` after ~12 s. `heimdall flash ...` succeeded in
the very next step (position 52).

The same pattern, all successful, repeats at activity positions **80, 142,
168, 213, 268** of the same thread. Position 268 is embedded in a build chain
(`... build-images.sh; adb reboot download; for ... heimdall detect ...`).

So the mechanism was: **reboot reason "download" delivered by Android**, then
the bootloader brought up Odin mode, then the host polled for `04e8:685d`.
This is a property of Android's reboot path, not of Linux in general.

## Mechanism 2 - fallback: the bootloader drops to Download Mode on a failed boot

Whenever a flashed mainline image failed to boot, the phone often came up in
Download Mode by itself (`lsusb` -> `04e8:685d`), no keys involved.

- Thread `d4a2bb82-824d-4d5c-8b06-4bbc66d7b83e` ("Flip3 Headless Linux
  Server"), activity position 249: *"the bootloader dropped into **Download
  Mode** (USB `04e8:685d`), which is exactly the recovery path, and it's
  reachable without key combos."* (Earlier, position 248: `adb reboot` from
  Android plus a bad kernel -> Download Mode.)
- Thread `34e6dd53-...`, positions 410 and 455: after bad flashes,
  `heimdall detect` succeeds with no user action.

**Unreliable:** the same thread at position 438 records *"heimdall can't see
the phone right now - it's bootlooping, not in Download Mode"*, and
`d4a2bb82` has the line *"boot or boot-looping without automatically entering
Download Mode"*. You get the fallback only sometimes, and only by first
breaking the boot - a bad trade.

## What does NOT work from pmOS: `reboot download`

Thread `f64671f7-dd3b-4bac-8ffa-bff6e3577ebb` ("Finish b2q Audio Debugging"),
activity positions 17-21, phone running mainline pmOS/Alpine over SSH:

```sh
ssh root@172.16.42.1 "reboot download" || true
for i in $(seq 1 30); do
  if lsusb | grep -q "04e8:685d"; then echo "Download mode detected"; break; fi
  sleep 1
done
heimdall flash --VENDOR_BOOT /home/cj/flip3-scratch/out/b2q/vendor_boot-b2q.img
```

Result (position 17): `ERROR: Failed to detect compatible download-mode
device.` and `SSH_READY` - the phone simply rebooted and came back to pmOS.
The agent's own reasoning at position 21: *"Standard download mode command
triggered a normal reboot instead of halting execution."* It then abandoned
Download Mode and wrote the image with `dd` to `/dev/sda21` over SSH
(positions 22 onward).

Why: `reboot` here is busybox, which ignores the extra word and calls
`reboot(2)` with no command string. Nothing carries a "download" reason to the
bootloader.

## Can it be done unattended now?

**No proven method.** Ranked options:

| Route | Evidence | Risk |
|---|---|---|
| `reboot download` from pmOS | Proven NOT to work (f64671f7 p17-21) | none, but useless |
| Key combo | Required per `docs/PACKAGING.md`; blind sequence documented in threads | needs a human |
| Bootloader fallback after a failed boot | Works sometimes (d4a2bb82 p249); sometimes bootloops (34e6dd53 p438) | medium - you must break the boot |
| PON reboot-mode magic `0x02` | **Untested**, plausible | low (transient register) |
| Write IMEM restart reason / misc BCB | **Untested**, magic unknown | high (bootloop) |

### Untested candidate worth trying first: PON reboot-mode `bootloader`

The current kernel supports the Qualcomm PON reboot-reason path:

- `out/kernel-build/.config`: `CONFIG_REBOOT_MODE=y`,
  `CONFIG_NVMEM_REBOOT_MODE=m`, `CONFIG_POWER_RESET_QCOM_PON=m`.
- `arch/arm64/boot/dts/qcom/pmk8350.dtsi`:

  ```dts
  reboot-mode {
      compatible = "nvmem-reboot-mode";
      nvmem-cells = <&reboot_reason>;
      nvmem-cell-names = "reboot-mode";
      mode-recovery = <0x01>;
      mode-bootloader = <0x02>;
  };
  ```

- Modules exist in the build: `qcom-pon.ko`, `nvmem-reboot-mode.ko`.

If `qcom-pon` + `nvmem-reboot-mode` are loaded, a reboot carrying the command
string `bootloader` writes `0x02` to the PON restart-reason cell. Whether
Samsung's ABL treats `0x02` as Download Mode is **unknown** - it may just boot
normally, or enter a fastboot-like state (Samsung exposes no fastboot).
`/sys/class/reboot-mode/reboot_modes` is read-only, and busybox cannot pass
the command string, so it needs a tiny helper:

The kernel takes a command string only through
`LINUX_REBOOT_CMD_RESTART2` (`0xA1B2C3D4`), which busybox never uses:

```c
/* reboot-mode.c - gcc -static -o reboot-mode reboot-mode.c */
#include <unistd.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
int main(void) {
    sync();
    return syscall(SYS_reboot, 0xfee1dead, 672274793 /* 0x28121969 */,
                   0xA1B2C3D4 /* LINUX_REBOOT_CMD_RESTART2 */, "bootloader");
}
```
On the next free phone session, first check (read-only):

```sh
ssh root@172.16.42.1 'lsmod | grep -E "qcom_pon|nvmem_reboot"; cat /sys/class/reboot-mode/reboot_modes'
```

If `bootloader recovery` is listed, the test is: `reboot-mode bootloader`,
watch `lsusb` for `04e8:685d` for ~20 s, and fall back to the key combo if it
does nothing.

### Do not do this: arbitrary writes to misc / IMEM

The stock kernel has `qcom,msm-imem-restart_reason` at IMEM `0x65c` and
`msm_poweroff.download_mode` / `qcom_dload_mode.download_mode`, but the magic
value Android used for `reboot download` is not established in any of our
records, and mainline has no driver for it. Writing a guessed value into the
misc partition or IMEM can leave the phone in a bootloop (recoverable only by
the key combo). No such attempt exists in the history; keep it that way
unless there is a real need.

## Key combos (the reliable fallback)

From the threads (`d4a2bb82` p268, p271; `e6d721ab-cb2c-45c5-99a0-5f9537d24c55`
p185):

- **Leave Download Mode / reboot:** hold **Power + Volume Down** for
  ~10-15 s (feel for the vibration).
- **Enter Download Mode:** hold **Power + Volume Down** until the warning
  appears (~7 s), release, then press **Volume Up** once.
- **Blind variant** (broken screen): Power + Vol Down 10 s, release, wait
  ~2 s, tap Volume Up.
- Heimdall reboots the phone by itself after a successful flash, so no combo
  is needed to leave Download Mode then (`d4a2bb82` p398).

## Evidence index

| Thread | Position | What |
|---|---|---|
| `34e6dd53-d145-4302-accd-40e18513ff6c` | 50, 80, 142, 168, 213, 268 | `adb reboot download` -> `DOWNLOAD_MODE_READY` (from Android) |
| `34e6dd53-...` | 52 | `heimdall flash` immediately after |
| `34e6dd53-...` | 410, 455 | auto fallback to `04e8:685d` after failed boot |
| `34e6dd53-...` | 438 | bootlooping, NOT in Download Mode |
| `d4a2bb82-824d-4d5c-8b06-4bbc66d7b83e` | 248-249 | `adb reboot` + bad kernel -> bootloader Download Mode, "reachable without key combos" |
| `d4a2bb82-...` | 268, 271, 398 | key-combo guidance; heimdall reboots after flash |
| `f64671f7-dd3b-4bac-8ffa-bff6e3577ebb` | 17 | `ssh ... "reboot download"` -> `ERROR: Failed to detect compatible download-mode device` |
| `f64671f7-...` | 21 | "triggered a normal reboot instead of halting execution" |
| `f64671f7-...` | 22+ | fallback: `dd` the image to `/dev/sda21` over SSH |
| `e6d721ab-cb2c-45c5-99a0-5f9537d24c55` | 185 | key combo for Download Mode |
