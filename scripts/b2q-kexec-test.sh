#!/bin/sh
# b2q-kexec-test.sh - load (and optionally boot) a test kernel via kexec.
#
# Runs ON the phone (root), e.g.:
#   scp scripts/b2q-kexec-test.sh root@172.16.42.1:/root/
#   ssh root@172.16.42.1 'sh /root/b2q-kexec-test.sh \
#       --kernel /root/running-kernel --dtb /root/variant.dtb \
#       --initrd /boot/initramfs --cmdline /root/cmdline.txt'
#
# Default is a DRY LOAD only (kexec -l). It never reboots unless --boot is
# given, and it always refuses to run without all four inputs.
#
# IMPORTANT (b2q, 2026-12-20): on this device the kexec hand-off completes
# ("kexec_core: Starting new kernel ... Bye!") but the second kernel never
# reaches console init; the phone watchdog-resets into the normal flashed
# boot after ~32 s. See docs/boot/KEXEC.md. A hard reset always returns to
# the working system; nothing here writes to flash.
#
# Load flags matter:
#   -c          classic kexec_load syscall. The default (file-based
#               kexec_file_load) silently IGNORES --dtb.
#   --type=Image  plain arm64 Image loader. The type name is case-sensitive;
#                 "image" is rejected. Without it a PE/EFI-stub kernel is
#                 classified as "vmlinuz" and the DTB path differs.

set -u

PROG=${0##*/}
KERNEL= DTB= INITRD= CMDLINE= TYPE=Image
DO_BOOT=0

usage() {
	cat <<EOF
Usage: $PROG --kernel FILE --dtb FILE --initrd FILE --cmdline FILE [--type TYPE] [--boot]

Loads a test kernel with kexec on the b2q. All four inputs are mandatory.

  --kernel FILE   arm64 Image to boot
  --dtb FILE      device tree blob to hand to the kernel
  --initrd FILE   initramfs
  --cmdline FILE  file containing the kernel command line (<= 2047 bytes,
                  no trailing newline needed)
  --type TYPE     kexec kernel type (default: Image)
  --boot          actually execute the loaded kernel (kexec -e).
                  Without it the kernel is only loaded and can be
                  inspected/removed with 'kexec -S' / 'kexec -u'.
  -h, --help      this text

The running command line is available as: cat /proc/cmdline > cmdline.txt
The running DTB is available as:        cat /sys/firmware/fdt > current.dtb
EOF
}

die() { echo "$PROG: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
	case $1 in
	--kernel)  [ $# -ge 2 ] || die "--kernel needs a value";  KERNEL=$2;  shift 2 ;;
	--dtb)     [ $# -ge 2 ] || die "--dtb needs a value";     DTB=$2;     shift 2 ;;
	--initrd)  [ $# -ge 2 ] || die "--initrd needs a value";  INITRD=$2;  shift 2 ;;
	--cmdline) [ $# -ge 2 ] || die "--cmdline needs a value"; CMDLINE=$2; shift 2 ;;
	--type)    [ $# -ge 2 ] || die "--type needs a value";    TYPE=$2;    shift 2 ;;
	--boot)    DO_BOOT=1; shift ;;
	-h|--help) usage; exit 0 ;;
	*) die "unknown argument: $1 (try --help)" ;;
	esac
done

# --- guard: all four inputs are required -------------------------------
missing=
[ -n "$KERNEL" ]  || missing="$missing --kernel"
[ -n "$DTB" ]     || missing="$missing --dtb"
[ -n "$INITRD" ]  || missing="$missing --initrd"
[ -n "$CMDLINE" ] || missing="$missing --cmdline"
if [ -n "$missing" ]; then
	usage >&2
	die "refusing to run, missing:$missing"
fi

for f in "$KERNEL" "$DTB" "$INITRD" "$CMDLINE"; do
	[ -r "$f" ] || die "cannot read $f"
	[ -s "$f" ] || die "$f is empty"
done

[ "$(id -u)" = 0 ] || die "must run as root"
command -v kexec >/dev/null 2>&1 || die "kexec not found (apk add kexec-tools)"

# --- validate formats ---------------------------------------------------
hexmagic() { od -An -tx1 -j"$2" -N"$3" "$1" | tr -d ' \n'; }

[ "$(hexmagic "$KERNEL" 56 4)" = "41524d64" ] \
	|| die "$KERNEL is not an arm64 Image (no 'ARMd' magic at offset 56)"

[ "$(hexmagic "$DTB" 0 4)" = "d00dfeed" ] \
	|| die "$DTB is not a device tree blob (bad FDT magic)"

CMD=$(cat "$CMDLINE")
CMD_LEN=${#CMD}
[ "$CMD_LEN" -le 2047 ] \
	|| die "command line is $CMD_LEN bytes; kexec-tools accepts at most 2047"

echo "kernel : $KERNEL"
echo "dtb    : $DTB"
echo "initrd : $INITRD"
echo "type   : $TYPE"
echo "cmdline: $CMD_LEN bytes"
[ "$(command -v sha256sum)" ] && { sha256sum "$KERNEL" "$DTB" "$INITRD"; }

# --- load ---------------------------------------------------------------
# -c is required: the default file-based syscall drops --dtb.
kexec -l -c --type="$TYPE" "$KERNEL" \
	--initrd="$INITRD" --dtb="$DTB" --command-line="$CMD" || die "kexec load failed"

loaded=$(cat /sys/kernel/kexec_loaded 2>/dev/null || echo unknown)
echo "kexec_loaded=$loaded"

if [ "$DO_BOOT" -ne 1 ]; then
	echo "Dry load only. Re-run with --boot to execute, or 'kexec -u' to unload."
	exit 0
fi

cat <<'EOF'
WARNING: executing the loaded kernel now (kexec -e).
On b2q this hand-off is known NOT to complete: the second kernel never
reaches console init and the phone watchdog-resets to the normal boot.
A hard reset (power + volume down) always returns to the working system.
EOF
kexec -e
