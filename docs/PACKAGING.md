# postmarketOS packaging

State of the `samsung-b2q` pmaports packages and the steps run.

## Packages

`device/testing/linux-samsung-b2q`

- Kernel source is pinned to upstream `torvalds/linux`
  `d74658b96e25068f71203c4be3d2c2c827f8b10c`.
- `source=linux-<commit>.tar.gz` is generated from a local clone with
  `./gen-source.sh` (`git archive` of the exact commit, `gzip -n`, so it is
  deterministic). The tarball is gitignored and is not committed.
- `prepare()` applies `b2q-support.patch` inside the kernel tree, creates the
  out-of-tree build dir and copies the package config.
- `package()` patches the arm64 `Image` header `text_offset` to `0x80000`
  (Samsung ABL requirement), installs it as `/boot/vmlinuz`, installs modules
  under `/usr/lib/modules`, the DTBs under `/boot/dtbs`, and
  `/usr/share/kernel/samsung-b2q/kernel.release` (needed by
  `postmarketos-mkinitfs`).
- `config-samsung-b2q.aarch64` was reconciled with the known-working
  `kernel/config/arm64-b2q.config`; the only difference was
  `CONFIG_BATTERY_MAX17042`, now `=y` in both.

`device/testing/device-samsung-b2q`

- `deviceinfo_header_version="3"` (`deviceinfo_bootimg_header_version` is not
  read by pmbootstrap 3.12).
- Heimdall partitions: `BOOT`, `VENDOR_BOOT`, `VBMETA`.
- Offsets match `boot/build-images.sh`: base `0`, kernel `0x8000`, ramdisk
  `0x2000000`, tags `0x1e00000`, dtb `0x1f00000`, pagesize `4096`.
- Depends on `android-tools` in addition to `mkbootimg`; `boot-deploy` refuses
  to create a boot image without it.

## Build

The kernel was built by GitHub Actions run
[50356690593](https://github.com/ChrisJoseph85/b2q-linux/actions/runs/50356690593)
on `ChrisJoseph85/b2q-linux`, branch `ci/kernel-build-20261218`. It produced
`Image`, `sm8350-samsung-b2q.dtb`, `sm8350-samsung-b2q-full.dtb` and modules for
`7.4.0-rc7-b2q-gd74658b96e25-dirty`.

The artifacts were packaged as `linux-samsung-b2q` with
`pmbootstrap build --envkernel` (packaging-only APKBUILD), and
`device-samsung-b2q` with a normal `pmbootstrap build`. The rootfs was created
with:

```sh
pmbootstrap install --no-image --password <password>
```

`--no-image` fills `$WORK/chroot_rootfs_samsung-b2q` instead of creating a
disk image, so no loop devices are needed. Result: 432 MiB rootfs with
`boot.img`, `vendor_boot.img`, `initramfs`, both DTBs and the kernel modules.

## Boot images

`boot-deploy` produced a vendor_boot with `0x10000000`-based load addresses,
while the known-working bring-up images use base `0`. The flashed images were
therefore assembled with `mkbootimg` to match `boot/build-images.sh` exactly,
with the new kernel/initramfs and
`pmos.rootfsopts=subvol=@pmos` appended to the cmdline:

- `boot-pmos.img`: kernel + pmOS initramfs, cmdline above.
- `vendor_boot-pmos.img`: stock vendor ramdisk + full b2q DTB, board
  `SRPUC03A018`, base 0, offsets as in `deviceinfo`.
- `vbmeta-disabled.img`: copy of the existing working image.

`unpack_bootimg` verified that the embedded kernel, initramfs and DTB are
byte-identical to the built files.

## Rootfs deployment

The rootfs was written to a new btrfs subvolume on the phone, leaving the
running Alpine root (and the default subvolume) untouched:

```sh
btrfs subvolume create /@pmos
mount -o subvol=@pmos /dev/sda36 /mnt/pmos
# tar stream with numeric owners, extracted on the phone
```

A snapshot of the current Alpine root was attempted first but `btrfs
subvolume snapshot /` fails with `Text file busy` on this filesystem; the
current root was not modified, so this is only a missing extra backup.

The staged rootfs has the host SSH public key in
`/root/.ssh/authorized_keys`, generated SSH host keys, and the `user` password
`<password>`. The pmOS cmdline selects the subvolume, so the Alpine root remains
the default and can still be booted for recovery.

## Flashing (pending)

The phone must be in Download Mode (physical key combination). Heimdall is
usable as the normal user on this host (`04e8` USB devices are in the
`adbusers` group), so no sudo is needed for flashing.

Planned commands:

```sh
heimdall flash --BOOT boot-pmos.img --VENDOR_BOOT vendor_boot-pmos.img \
  --VBMETA vbmeta-disabled.img --no-reboot
```

Restore images are untouched in
`/home/cj/flip3-scratch/firmware/stock_boot` and
`/home/cj/flip3-scratch/out/b2q` (SHA-256 sums in
`/tmp/opencode/restore-images.sha256`).
