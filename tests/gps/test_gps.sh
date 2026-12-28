#!/bin/sh
# GPS/GNSS bring-up test harness for the Samsung Galaxy Z Flip3 (b2q, SM8350).
#
# Runs ON the phone. Read-only with respect to the system: it inspects
# /proc, /sys, /dev and firmware files, and (only if qmicli is installed)
# issues a QMI LOC query to the modem. It installs and changes nothing.
#
# Checks, in order:
#   A. modem/GNSS kernel drivers and remoteproc present and running
#   B. qrtr / rmtfs services up
#   C. /dev/gnss* device present
#   D. QMI LOC service can be queried and reports a fix (SKIP if qmicli missing)
#
# Each check prints PASS, FAIL or SKIP with a reason. Exit status is non-zero
# while any check FAILs. A SKIP never counts as a pass.
#
# Usage:  ssh root@172.16.42.1 'sh -s' < tests/gps/test_gps.sh
#         (see tests/gps/README.md)

set -u

PASS=0
FAIL=0
SKIP=0
FAILS=""

pass() {
	PASS=$((PASS + 1))
	printf 'PASS  %s\n' "$1"
	shift
	[ $# -gt 0 ] && printf '      %s\n' "$*"
	return 0
}

fail() {
	FAIL=$((FAIL + 1))
	FAILS="$FAILS
  - $1"
	printf 'FAIL  %s\n' "$1"
	shift
	[ $# -gt 0 ] && printf '      %s\n' "$*"
	return 0
}

skip() {
	SKIP=$((SKIP + 1))
	printf 'SKIP  %s\n' "$1"
	shift
	[ $# -gt 0 ] && printf '      %s\n' "$*"
	return 0
}

firmware_dir() {
	for d in /lib/firmware /usr/lib/firmware; do
		if [ -d "$d" ]; then
			printf '%s\n' "$d"
			return 0
		fi
	done
	return 1
}

printf 'b2q GPS/GNSS harness\n'
printf 'host:   %s\n' "$(uname -n 2>/dev/null)"
printf 'kernel: %s\n' "$(uname -r 2>/dev/null)"
printf 'date:   %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
printf '\n'

# ---------------------------------------------------------------- A. modem/GNSS
printf '== A. modem/GNSS kernel drivers and remoteproc ==\n'

# A1: modem firmware must be available for the MPSS remoteproc to boot.
FW=$(firmware_dir)
if [ -n "$FW" ] && [ -e "$FW/qcom/sm8350/modem.mdt" ]; then
	pass "A1 modem firmware present" "$FW/qcom/sm8350/modem.mdt"
else
	fail "A1 modem firmware present" \
		"no qcom/sm8350/modem.mdt under ${FW:-/lib/firmware}; MPSS cannot boot without it"
fi

# A2: is there an mpss/modem remoteproc at all?
MPSS=""
FOUND_RPROC=""
for r in /sys/class/remoteproc/*; do
	[ -e "$r/name" ] || continue
	n=$(cat "$r/name" 2>/dev/null)
	FOUND_RPROC="$FOUND_RPROC $n"
	case "$n" in
		*mpss*|*modem*) MPSS="$r" ;;
	esac
done
if [ -n "$MPSS" ]; then
	pass "A2 mpss remoteproc registered" "$MPSS (name=$(cat "$MPSS/name" 2>/dev/null))"
else
	fail "A2 mpss remoteproc registered" \
		"no mpss/modem remoteproc in /sys/class/remoteproc (found:${FOUND_RPROC:- none})"
fi

# A3: if it exists, it must actually be running.
if [ -n "$MPSS" ]; then
	ST=$(cat "$MPSS/state" 2>/dev/null)
	if [ "$ST" = "running" ]; then
		pass "A3 mpss running" "state=running"
	else
		fail "A3 mpss running" "state=${ST:-unknown}"
	fi
else
	skip "A3 mpss running" "no mpss remoteproc registered (see A2)"
fi

# ------------------------------------------------------------- B. qrtr / rmtfs
printf '\n== B. qrtr / rmtfs services ==\n'

# B1: QRTR address family registered (in-kernel name service lives in qrtr.ko).
if grep -qw QIPCRTR /proc/net/protocols 2>/dev/null; then
	pass "B1 QRTR (AF_QIPCRTR) registered" "QIPCRTR present in /proc/net/protocols"
else
	fail "B1 QRTR (AF_QIPCRTR) registered" \
		"QIPCRTR not in /proc/net/protocols; load qrtr"
fi

# B2: QRTR transport to the modem. Only an IPCRTR channel belonging to the
# MPSS glink-edge (4080000.remoteproc) counts; an ADSP channel is not modem.
QTR=""
QTR_OTHER=""
for c in /sys/bus/rpmsg/devices/*IPCRTR*; do
	[ -e "$c" ] || continue
	case "$c" in
		*4080000*) QTR="$c" ;;
		*) QTR_OTHER="$QTR_OTHER $c" ;;
	esac
done
if [ -n "$QTR" ]; then
	pass "B2 QRTR channel to MPSS" "$QTR"
else
	fail "B2 QRTR channel to MPSS" \
		"no IPCRTR rpmsg channel on the MPSS glink-edge (4080000); other IPCRTR channels:${QTR_OTHER:- none}"
fi

# B3: rmtfs needs both the shared-memory char device and the userspace daemon.
RMTFS_DEV=""
for d in /dev/qcom_rmtfs_mem* /dev/rmtfs; do
	[ -e "$d" ] && RMTFS_DEV="$RMTFS_DEV $d"
done
RMTFS_PROC=""
for c in /proc/[0-9]*/comm; do
	[ -e "$c" ] || continue
	if [ "$(cat "$c" 2>/dev/null)" = "rmtfs" ]; then
		RMTFS_PROC="$c"
		break
	fi
done
if [ -n "$RMTFS_PROC" ] && [ -n "$RMTFS_DEV" ]; then
	pass "B3 rmtfs service up" "daemon: $RMTFS_PROC; shared mem:$RMTFS_DEV"
elif [ -z "$RMTFS_PROC" ] && [ -z "$RMTFS_DEV" ]; then
	fail "B3 rmtfs service up" "no rmtfs daemon and no shared-memory device"
else
	fail "B3 rmtfs service up" \
		"incomplete: shared mem:${RMTFS_DEV:- none}; daemon:${RMTFS_PROC:- none}"
fi

# ------------------------------------------------------------- C. GNSS device
printf '\n== C. GNSS device ==\n'

GNSS_DEV=""
for d in /dev/gnss*; do
	[ -e "$d" ] && GNSS_DEV="$GNSS_DEV $d"
done
if [ -n "$GNSS_DEV" ]; then
	pass "C1 GNSS char device present" "$GNSS_DEV"
else
	fail "C1 GNSS char device present" \
		"no /dev/gnss*; no GNSS receiver driver is bound"
fi

# ---------------------------------------------------------------- D. QMI LOC
printf '\n== D. QMI LOC ==\n'

if ! command -v qmicli >/dev/null 2>&1; then
	skip "D1 QMI LOC position report" "qmicli not installed"
else
	QMI_DEV=${QMI_DEV:-qrtr://0}
	OUT=$(timeout 45 qmicli -d "$QMI_DEV" \
		--loc-start --loc-get-position-report --loc-timeout=30 2>&1)
	RC=$?
	if printf '%s\n' "$OUT" | grep -qi 'latitude'; then
		pass "D1 QMI LOC position report" "fix reported via $QMI_DEV"
		printf '%s\n' "$OUT" |
			grep -i -E 'latitude|longitude|altitude|timestamp' |
			sed 's/^/      /'
	else
		fail "D1 QMI LOC position report" \
			"qmicli rc=$RC via $QMI_DEV, no latitude in output: $(printf '%s' "$OUT" | head -n 3 | tr '\n' ' ')"
	fi
fi

# -------------------------------------------------------------------- summary
printf '\n== summary ==\n'
printf 'PASS=%d FAIL=%d SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"

if [ "$FAIL" -eq 0 ]; then
	exit 0
fi

printf 'failed checks:%s\n' "$FAILS"
exit 1
