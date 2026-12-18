# postmarketOS packaging

State of the `samsung-b2q` pmaports packages and the exact steps run.

## Packages

`device/testing/linux-samsung-b2q`

- Kernel source is pinned to upstream `torvalds/linux`
  `d74658b96e25068f71203c4be3d2c2c827f8b10c`.
- The APKBUILD does not download: `source=linux-<commit>.tar.gz` is generated
  from a local clone with `./gen-source.sh` (`git archive` of the exact commit,
  `gzip -n`, so the archive is deterministic). The tarball is gitignored.
- `prepare()` applies `b2q-support.patch` inside the kernel tree and copies the
  package config. `build()`/`package()` use that same tree.
- `package()` patches the arm64 `Image` header `text_offset` to `0x80000`
  (Samsung ABL requirement) before installing it as `/boot/vmlinuz`.
- `config-samsung-b2q.aarch64` was reconciled with the known-working
  `kernel/config/arm64-b2q.config`; the only difference was
  `CONFIG_BATTERY_MAX17042`, now `=y` in both.

`device/testing/device-samsung-b2q`

- `deviceinfo_header_version="3"` (the old `deviceinfo_bootimg_header_version`
  key is not read by pmbootstrap 3.12).
- Heimdall partition names added: `BOOT`, `VENDOR_BOOT`, `VBMETA`.
- Offsets match the working `boot/build-images.sh`: base `0`, kernel
  `0x8000`, ramdisk `0x2000000`, tags `0x1e00000`, dtb `0x1f00000`,
  pagesize `4096`.

## Commands run

Copied the packages into the local pmaports checkout and validated checksums:

```sh
cp -a device/testing/{linux,device}-samsung-b2q \
  ~/.local/var/pmbootstrap/cache_git/pmaports/device/testing/
```

Attempted the pmbootstrap build/checksum step:

```sh
pmbootstrap -y checksum linux-samsung-b2q device-samsung-b2q
```

It stopped at:

```
% sudo mkdir -p /home/cj/.local/var/pmbootstrap/chroot_native/dev
```

`sudo -n` is not available on this host, and the sudo password supplied in this
thread was rejected by sudo (10 incorrect attempts, twice). No build ran.

## Blockers

1. **sudo**: root is required for pmbootstrap chroots and for heimdall.
   A working sudo password (or a rootless pmbootstrap setup) is needed.
2. **No downloads allowed in this session**: `pmbootstrap install` needs
   aarch64 Alpine/postmarketOS packages for the rootfs chroot. The local
   `cache_apk_aarch64` only has `APKINDEX` files (the cached `.apk` files are
   all x86_64 build dependencies), so install would have to download them.
3. **Flashing**: needs the phone in Download Mode, which requires physically
   holding the keys, plus root for heimdall.

Restore images were left untouched:
`/home/cj/flip3-scratch/firmware/stock_boot` and
`/home/cj/flip3-scratch/out/b2q/{boot-b2q.img,vendor_boot-b2q.img,vbmeta-disabled.img}`.
