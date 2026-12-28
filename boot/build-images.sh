#!/bin/bash
# Assemble b2q boot images from the mainline build.
set -euo pipefail

OUT="$HOME/flip3/scratch/out/b2q"
KB="$HOME/flip3/scratch/out/kernel-build"
STOCK="$HOME/flip3/scratch/firmware/stock_boot"
mkdir -p "$OUT"

IMAGE="$KB/arch/arm64/boot/Image"
# Samsung ABL honors the arm64 header text_offset (stock kernel: 0x80000,
# mainline writes 0). Patch it so the kernel is loaded where ABL expects.
IMAGE_LOAD="$KB/arch/arm64/boot/Image-b2q"
cp "$IMAGE" "$IMAGE_LOAD"
printf '\x00\x00\x08\x00\x00\x00\x00\x00' | dd of="$IMAGE_LOAD" bs=1 seek=8 conv=notrunc 2>/dev/null
# Override with DTB=... to package another board DTB (for example the
# opt-in sm8350-samsung-b2q-modem.dtb used for modem/GNSS bring-up).
DTB="${DTB:-$KB/arch/arm64/boot/dts/qcom/sm8350-samsung-b2q-full.dtb}"
INITRAMFS="$OUT/initramfs.cpio.gz"
VENDOR_RAMDISK="$STOCK/unpacked_vendor_boot/vendor_ramdisk"

CMDLINE="console=ttyGS0 loglevel=7 panic=-1 arm-smmu.disable_bypass=0"

mkbootimg --header_version 3 \
	--kernel "$IMAGE_LOAD" \
	--ramdisk "$INITRAMFS" \
	--cmdline "$CMDLINE" \
	--os_version 11.0.0 --os_patch_level 2026-05 \
	-o "$OUT/boot-b2q.img"

mkbootimg --header_version 3 \
	--vendor_boot "$OUT/vendor_boot-b2q.img" \
	--vendor_ramdisk "$VENDOR_RAMDISK" \
	--dtb "$DTB" \
	--vendor_cmdline "$CMDLINE" \
	--board SRPUC03A018 \
	--pagesize 4096 \
	--base 0x00000000 \
	--kernel_offset 0x00008000 \
	--ramdisk_offset 0x02000000 \
	--tags_offset 0x01e00000 \
	--dtb_offset 0x01f00000

# Verification disabled + hashtree disabled, padded to the stock vbmeta size.
avbtool make_vbmeta_image --output "$OUT/vbmeta-disabled.img" --flags 3 --padding_size 65536

# Self-check: embedded kernel/DTB must match the freshly built ones.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unpack_bootimg --boot_img "$OUT/boot-b2q.img" --out "$tmp/boot" >/dev/null
unpack_bootimg --boot_img "$OUT/vendor_boot-b2q.img" --out "$tmp/vendor" >/dev/null
cmp -s "$tmp/boot/kernel" "$IMAGE_LOAD" || { echo "ERROR: boot-b2q.img kernel is stale"; exit 1; }
cmp -s "$tmp/vendor/dtb" "$DTB" || { echo "ERROR: vendor_boot-b2q.img dtb is stale"; exit 1; }

ls -l "$OUT/boot-b2q.img" "$OUT/vendor_boot-b2q.img" "$OUT/vbmeta-disabled.img"
