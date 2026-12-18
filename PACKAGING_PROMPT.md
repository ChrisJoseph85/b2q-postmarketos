# Packaging prompt

Copy everything below into a fresh agent thread.

---

## Task

Finish packaging the Samsung Galaxy Z Flip3 (`samsung-b2q`, SM8350) for postmarketOS, starting from this repository. The kernel and device packages already exist under `device/testing/`; make them build, install and boot cleanly with `pmbootstrap`.

## Context

- Device: Samsung Galaxy Z Flip3 5G, `SM-F711B`, codename `samsung-b2q`, SoC SM8350.
- Kernel: mainline Linux `7.4.0-rc7` from upstream `d74658b96e25068f71203c4be3d2c2c827f8b10c`, plus `kernel/b2q-support.patch`.
- The phone currently boots a hand-built image with Alpine 3.25 on `/dev/sda36` (btrfs). The postmarketOS goal is a reproducible image that boots the same hardware headless.
- `device/testing/linux-samsung-b2q/APKBUILD` builds from a local source tree (`_src`). Change it so the source is reproducible: fetch the upstream commit via `source=` (git or tarball) and apply `b2q-support.patch` in `prepare()`.
- `device/testing/linux-samsung-b2q/config-samsung-b2q.aarch64` is the package config; `kernel/config/arm64-b2q.config` is the known-working build config. Reconcile them (`make savedefconfig` or a full diff) and keep the package config authoritative.
- `device/testing/device-samsung-b2q/deviceinfo` already contains the boot-deploy metadata: header v3, board `SRPUC03A018`, page size 4096, offsets `kernel 0x80000 / ramdisk 0x2000000 / tags 0x1e00000 / dtb 0x1f00000`, cmdline `console=ttyGS0 loglevel=7 panic=-1 arm-smmu.disable_bypass=0`, flash method `heimdall-bootimg`.
- The kernel package must patch `text_offset` in `Image` to `0x80000` (Samsung ABL requirement) before installing it as `vmlinuz`.
- Known working hardware: USB gadget networking + SSH (`172.16.42.1`), Wi-Fi (`ath11k_pci`, QCA6390), Bluetooth (`hci0`), battery/charger, btrfs rootfs, Docker, speaker playback, DMIC capture.
- Known open issue: ADSP (`qcom_q6v5_pas`) triggers a hard SoC reset. Do not make ADSP mandatory for boot; leave `&adsp` disabled or the module blacklisted in the shipped image until `pil_adsp_mem` is reconciled with the stock carve-outs (`0x86100000`, 33 MiB).

## Steps

1. Inspect this repo and the current `pmaports` checkout (`pmbootstrap` may already have one in `~/.local/var/pmbootstrap/cache_git/pmaports`).
2. Make `linux-samsung-b2q` fetch sources reproducibly and apply `b2q-support.patch`.
3. Run `pmbootstrap init` for `samsung-b2q` if needed, then `pmbootstrap build device-samsung-b2q linux-samsung-b2q` until both build without errors.
4. Run `pmbootstrap install --no-sshd` (or `--split`) for `samsung-b2q` and verify the generated boot/vendor_boot images match the `deviceinfo` offsets.
5. Document exactly what was changed in `docs/PACKAGING.md`, including the commands used and any remaining failure.

## Constraints

- Follow upstream postmarketOS conventions (`devicepkg-dev`, `postmarketos-installkernel`, `boot-deploy`); do not invent a custom flash format.
- Do not delete working files from this repo. Commit changes on a branch.
- The phone is headless: verify over USB SSH (`root@172.16.42.1`), never assume a display.
- Do not attempt camera or fingerprint work.
- Do not flash anything to the phone unless asked.
