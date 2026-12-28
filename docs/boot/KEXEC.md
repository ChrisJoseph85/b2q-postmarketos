# Kexec boot testing on b2q (Galaxy Z Flip3, SM8350)

Date: 2026-12-20. Host: `/home/cj/flip3-scratch/out/b2q-pmos`.
Phone: `ssh root@172.16.42.1` (USB, key auth), postmarketOS/Alpine.

## Verdict

**The kexec hand-off does not complete on this device as configured.** The
first kernel loads and jumps into the second kernel (`kexec_core: Starting new
kernel` + `Bye!` in the persistent log), but the second kernel never writes a
single line to the ramoops console. The phone's watchdog then resets the SoC
after roughly 32 s and the normal flashed system boots again. Consequently:

- same-kernel kexec boot: **not proven** (the phone always comes back from a
  watchdog reset on the normal boot, not from the kexec'd kernel),
- different-DTB kexec boot: **not proven / not testable yet**.

Nothing was flashed or written to any partition. Every attempt ended in a
normal boot of the working system.

## Environment

| | |
|---|---|
| Running kernel | `7.4.0-rc7-b2q-gd74658b96e25-dirty #5`, built 2026-12-19 20:20:15 IST |
| Running kernel image | extracted read-only from `/dev/sda19` (`boot`), sha256 `b24ffc16…dc1c` |
| kexec-tools | `2.0.32-r2` (`/usr/sbin/kexec`), installed with `apk add --no-cache kexec-tools` |
| Kernel config | `CONFIG_KEXEC=y`, `CONFIG_KEXEC_FILE=y`, `CONFIG_OF_OVERLAY=y`, `CONFIG_CRYPTO_SHA256=y` |
| Lockdown | none (`/sys/kernel/security/lockdown` absent) |
| `kernel.kexec_load_disabled` | 0 |
| pstore | ramoops `0x100000@0xf0b00000`, works (console + dmesg + pmsg records) |
| RAM | 8 GB |

## What is actually deployed (important)

The files in `/boot` are **not** all the running ones. Verified by reading the
partitions read-only (`dd if=/dev/sda19 …`, `/dev/sda21`, `/dev/sda22`) and
comparing hashes:

- `/boot/vmlinuz` is kernel **#6** (built 21:39:28), sha256 `41fe4323…cd59`.
  The running kernel is **#5**. `/boot/vmlinuz` must therefore not be assumed
  to be "the same kernel". Use the image extracted from `/dev/sda19` for a
  true same-kernel test.
- `/boot/sm8350-samsung-b2q-full.dtb` differs from the running DTB
  (`/sys/firmware/fdt`, sha256 `3fa314ba…bfcc` vs `bbce151c…1428`). Always use
  the dumped running DTB as the baseline.
- `/boot/initramfs` (sha256 `e1809502…104b`) is byte-identical to the ramdisk
  at offset 4096 of the deployed `vendor_boot` partition (`/dev/sda21`), so it
  is the right initramfs.
- `/boot/boot.img` and `/boot/vendor_boot.img` do **not** match the deployed
  partitions (they are newer staged images). Only the ramdisk inside
  `/boot/vendor_boot.img` happens to match.

Useful commands:

```sh
ssh root@172.16.42.1 'cat /proc/cmdline > /root/cmdline.txt'
ssh root@172.16.42.1 'cat /sys/firmware/fdt > /root/current.dtb'
ssh root@172.16.42.1 'dd if=/dev/sda19 bs=1M of=/root/boot-part.img'   # read-only
# kernel = boot-part.img[4096 : 4096+kernel_size] (Android boot header v3)
```

## kexec-tools invocation facts (verified)

These cost several wasted boot cycles, so they are recorded here:

1. **`--dtb` is silently ignored by the default load path.** kexec-tools 2.0.32
   defaults to the file-based `kexec_file_load` syscall on this system, and
   that path explicitly discards the DTB (`arm64_opts.dtb = NULL`). Proof:
   `kexec -l KERNEL --dtb=/nonexistent.dtb …` returns 0. Use **`-c`**
   (`--kexec-syscall`) to force classic `kexec_load`; then a nonexistent DTB is
   correctly rejected with `Cannot open '/nonexistent.dtb'`.
2. **The kernel type name is case-sensitive.** `--type=Image` selects the
   plain arm64 Image loader (`image_arm64_load`), where `--dtb` is honoured.
   `--type=image` fails with `Unsupported kernel type image`, and without
   `--type` a kernel that starts with the PE/EFI-stub `MZ` header is classified
   as `vmlinuz` (`pez_arm64_load`), a different path.
3. `/proc/kcore` is not readable here, so kexec-tools warns
   `can't get the VA_BITS from kcore` and derives `PHYS_OFFSET` from
   `/proc/iomem` (`0x80600000`). Loads still succeed.
4. Segment placement for the running kernel: kernel `0x8b800000`
   (size `0x2bd0000`), initrd `0x8e3d0000`, DTB `0x8eff7000`, purgatory
   `0x8f00e000`. Note the initrd starts 1 MiB before the end of the kernel's
   reserved `image_size` (the kernel segment ends at `0x8e4d0000`), i.e. it sits
   in the kernel's BSS tail. This is a possible secondary hazard, but it cannot
   explain a failure before console init.

Correct dry-load form:

```sh
kexec -l -c --type=Image /root/running-kernel \
  --initrd=/boot/initramfs --dtb=/root/variant.dtb \
  --command-line="$(cat /root/cmdline.txt)"
cat /sys/kernel/kexec_loaded          # 1 when staged
kexec -u                             # unload
```

The arm64 mechanism itself is sound: kexec-tools fixes up `/chosen/bootargs`,
`linux,initrd-start/end` and `kaslr-seed` in the supplied DTB, loads it, and
purgatory sets `x0 = arm64_dtb_addr` before branching to `arm64_kernel_entry`
(`purgatory/arch/arm64/entry.S`).

## Test matrix and results

Every test was preceded by a successful `kexec -l` and `kexec_loaded=1`.
"Returned #5" means the phone came back ~32 s later running the flashed #5
kernel; the marker is read from `/proc/device-tree`.

| # | Kernel | DTB | Load path | Result |
|---|--------|-----|-----------|--------|
| 1 | #5 (running) | running | default file syscall, PE | returned #5, no marker |
| 2 | #5 | variant (marker in `/chosen` and `/`) | `-c`, PE | returned #5, no marker, model unchanged |
| 3 | #5 | variant | `-c --type=Image` | returned #5, no marker |
| 4 | #6 (`/boot/vmlinuz`) | variant | `-c --type=Image` | returned **#5**, not #6 |
| 5 | #6 | running (no `--dtb`) | `-c --type=Image` | returned **#5** |
| 6 | #6 | running | `-s` file syscall, Image | returned **#5** |
| 7 | #6 | running | `-c --type=Image`, `nokaslr` | returned **#5** |
| 8 | #5 | variant | `-c --type=Image`, probe initramfs | no probe output in pstore |

Test 8 used a custom 854 KiB initramfs (busybox + musl from the deployed
initramfs) whose `/init` reads the DTB markers, writes them to `/dev/kmsg` and
`/dev/pmsg0`, then reboots. If the second kernel had reached userspace at all,
the markers would have been preserved in ramoops.

`nokaslr` (test 7) required trimming the command line: `/proc/cmdline` is
exactly 2047 bytes and kexec-tools rejects anything longer than that. The
unused `softdog.*` parameters were dropped for that test.

## What the persistent log shows

`/var/lib/systemd/pstore/console-ramoops-0` after a failed attempt ends with:

```
sd 0:0:0:0: [sda] Synchronizing SCSI cache
arm-smmu 15000000.iommu: disabling translation
kexec_core: Starting new kernel
psci: CPU1 killed (polled 0 ms)
...
psci: CPU7 killed (polled 0 ms)
Bye!
```

So the outgoing kernel completed the hand-off and killed the secondary CPUs.
There is **no** following kernel output: no `Booting Linux`, no `Linux version`,
no ramoops console re-registration. The second kernel dies at the earliest entry
stage, before console init. (The `dmesg-ramoops-0` record in the same directory
is an old CI-kernel panic from 2026-12-18 and is unrelated.)

## Working hypotheses for the early death

Not yet confirmed - all require an early console:

1. **EL2 entry.** The system boots with `nohyp_uart`: there is no hypervisor and
   the kernel runs at EL2. The second kernel is entered from EL2 with hardware
   state left by the first. Mainline arm64 supports EL2 entry, but this SoC's
   combination may not.
2. **EFI-stub entry / PE wrapping.** The running Image begins with the PE/EFI
   stub (`MZ`), `text_offset = 0`. The Image loader jumps to the image start.
   Whether the stub is a valid non-EFI entry path here is unproven.
3. **Inherited hardware state.** UFS, USB PHY, PMIC, SMMU and the watchdog are
   inherited. A second kernel must reinitialise them; UFS re-init after kexec is
   a known problem class on Qualcomm. This would fail later than observed, but
   is worth checking once console output exists.
4. **Purgatory.** A purgatory failure would look exactly like this (no kernel
   output at all).

## Safety / recoverability

- No partition was written. Reads of `/dev/sda19/21/22` were done with `dd`
  to `/tmp`/`/root` only.
- A failed kexec always ended with the SoC watchdog resetting into the normal
  flashed boot. The phone was reachable again ~32 s later in every case.
- A hard reset (power + volume down) is the guaranteed fallback.
- `panic=-1` is in the flashed command line, so a hung second kernel does not
  auto-reboot by itself; the watchdog is what recovers it.
- Always `kexec -u` when abandoning a staged image.

## Caveats: what does not survive a kexec

- Nothing in RAM from the first kernel: `/tmp` is a fresh tmpfs, all processes,
  mounts, network state and kernel modules are gone.
- The USB gadget/network must be re-created by the initramfs; if the second
  kernel never reaches the initramfs, SSH does not come back until the phone
  resets.
- Hardware state is inherited, not reset: UFS controller, USB PHY, PMIC,
  SMMU, watchdog, display, remoteprocs. A second kernel that assumes a
  power-on state can fail.
- With the broken screen, `console=tty0` is not a usable diagnostic; the only
  practical early console is UART, or instrumenting early code to write into
  the ramoops region.
- The `dtb` passed is what purgatory hands over in `x0`; but any DTB variant is
  irrelevant until the second kernel runs.

## Next steps

1. **Get early output from the second kernel.** This is the blocker. Options:
   UART access, or a one-off instrumented kernel that writes a progress byte to
   the ramoops console buffer from early assembly. Without this, the remaining
   hypotheses cannot be separated.
2. Test purgatory separately: a purgatory build that writes a known value to
   ramoops before branching would prove whether the jump reaches the kernel.
3. If EL2 is the problem, compare with a kernel built without
   `CONFIG_ARM64_VHE`/with EL1 entry, or boot the first kernel at EL1.
4. Revisit UFS/USB re-init once the second kernel reaches console init.
5. Only after a same-kernel kexec boot works, retry the DTB marker test and
   then the camera DTB (`camss` + `camcc`).

## Ready-to-use script

`scripts/b2q-kexec-test.sh` (run on the phone):

```sh
scp scripts/b2q-kexec-test.sh root@172.16.42.1:/root/
ssh root@172.16.42.1 'sh /root/b2q-kexec-test.sh \
  --kernel /root/running-kernel --dtb /root/variant.dtb \
  --initrd /boot/initramfs --cmdline /root/cmdline.txt'
```

It refuses to run unless all four inputs are given and readable, validates the
arm64 Image magic and FDT magic, enforces the 2047-byte command-line limit, and
does a **dry load only** unless `--boot` is passed. It uses `-c --type=Image`
because that is the only combination in which `--dtb` is honoured.

## Reproduce the staging commands

```sh
# running kernel (read-only extraction from the boot partition)
dd if=/dev/sda19 of=/tmp/boot-part.img bs=1M
python3 - <<'PY'
import struct
b=open('/tmp/boot-part.img','rb').read()
ks=struct.unpack_from('<I',b,8)[0]
open('/tmp/running-kernel','wb').write(b[4096:4096+ks])
PY

# variant DTB with harmless markers
fdtput -t s /tmp/current.dtb /chosen b2q-kexec-test chosen-marker
fdtput -t s /tmp/current.dtb / b2q-root-test root-marker

# load
ssh root@172.16.42.1 'kexec -l -c --type=Image /root/running-kernel \
  --initrd=/boot/initramfs --dtb=/root/variant.dtb \
  --command-line="$(cat /root/cmdline.txt)"'
```
