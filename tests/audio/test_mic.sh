#!/bin/sh
# b2q DMIC capture test (Samsung Galaxy Z Flip3, SM8350, postmarketOS).
#
# Runs ON the phone: records 3 s from the VA DMIC path and asserts that the
# samples are non-zero (the historical failure was a silent -EIO, so "arecord
# exited 0" alone is not enough).
#
# Usage:
#   ssh root@172.16.42.1 'sh -s' < tests/audio/test_mic.sh
#   ssh root@172.16.42.1 'sh -s -- --tx' < tests/audio/test_mic.sh
#
# Options:
#   --tx        test the TX back-end (TX_CODEC_DMA_TX_3, 16 kHz mono) instead
#               of the default VA path (VA_CODEC_DMA_TX_0, 48 kHz stereo)
#   -s SECONDS  capture length (default 3)
#
# The script enables the capture route it needs (the same controls as
# b2q-mic-setup) and restores the VA route afterwards; it installs nothing.
# Exit status: 0 = PASS, 1 = FAIL.

set -u

CARD=0
DUR=3
TX=0
WAV=/tmp/test_mic.$$.wav

while [ $# -gt 0 ]; do
	case "$1" in
		--tx) TX=1 ;;
		-s) DUR=$2; shift ;;
		*) echo "unknown option: $1" >&2; exit 1 ;;
	esac
	shift
done

fail() { echo "FAIL  $*"; rm -f "$WAV"; exit 1; }
pass() { echo "PASS  $*"; rm -f "$WAV"; exit 0; }

# --- 0. ADSP ---------------------------------------------------------------
ST=$(cat /sys/class/remoteproc/remoteproc0/state 2>/dev/null || echo missing)
[ "$ST" = running ] || fail "ADSP remoteproc0 is not running (state=$ST)"

# --- 1. controls ----------------------------------------------------------
if ! amixer -c "$CARD" controls 2>/dev/null | grep -q "'VA DMIC MUX0'"; then
	if [ -x /usr/local/sbin/b2q-mic-setup ]; then
		echo "VA controls missing; running /usr/local/sbin/b2q-mic-setup"
		/usr/local/sbin/b2q-mic-setup || fail "b2q-mic-setup failed"
	else
		fail "VA controls missing (card not set up; run b2q-mic-setup)"
	fi
fi

ctl() { amixer -c "$CARD" sset "$1" "$2" >/dev/null 2>&1 || fail "cannot set '$1' to '$2'"; }
vol() { amixer -c "$CARD" cset name="$1" "$2" >/dev/null 2>&1 || fail "cannot set '$1' to '$2'"; }

# Default VA route: DMIC2/3 -> VA DEC0/1 -> VA_AIF1 CAP -> VA_CODEC_DMA_TX_0
va_on() {
	ctl "VA_AIF1_CAP Mixer DEC0" on
	ctl "VA_AIF1_CAP Mixer DEC1" on
	ctl "VA DEC0 MUX" VA_DMIC
	ctl "VA DEC1 MUX" VA_DMIC
	ctl "VA DMIC MUX0" DMIC2
	ctl "VA DMIC MUX1" DMIC3
	vol "VA_DEC0 Volume" 104
	vol "VA_DEC1 Volume" 104
	ctl "MultiMedia1 Mixer VA_CODEC_DMA_TX_0" on
}

if [ "$TX" = 1 ]; then
	# The VA FE route must be off, otherwise both paths feed MultiMedia1 and
	# the channels mix (measured: L~TX, R~VA).
	va_on
	ctl "MultiMedia1 Mixer VA_CODEC_DMA_TX_0" off
	trap 'amixer -c 0 sset "MultiMedia1 Mixer VA_CODEC_DMA_TX_0" on >/dev/null 2>&1; amixer -c 0 sset "MultiMedia1 Mixer TX_CODEC_DMA_TX_3" off >/dev/null 2>&1' EXIT
	ctl "TX DEC0 MUX" MSM_DMIC
	ctl "TX_AIF1_CAP Mixer DEC0" on
	ctl "TX DMIC MUX0" DMIC2
	vol "TX_DEC0 Volume" 104
	ctl "MultiMedia1 Mixer TX_CODEC_DMA_TX_3" on
	RATE=16000; CH=1; WHAT="TX (TX_CODEC_DMA_TX_3)"
else
	va_on
	RATE=48000; CH=2; WHAT="VA (VA_CODEC_DMA_TX_0)"
fi

# --- 2. record ------------------------------------------------------------
echo "recording ${DUR}s from hw:${CARD},0 at ${RATE} Hz, ${CH} ch - $WHAT"
arecord -D "hw:${CARD},0" -f S16_LE -r "$RATE" -c "$CH" -d "$DUR" "$WAV"
RC=$?
[ "$RC" = 0 ] || fail "arecord failed (rc=$RC)"
[ -s "$WAV" ] || fail "arecord produced no file"

# --- 3. analyse -----------------------------------------------------------
# Skip the 44-byte WAV header, read signed 16-bit LE samples, require a real
# signal: at least one non-zero sample and rms >= 1.0 LSB.
STATS=$(tail -c +45 "$WAV" | od -An -v -t d2 | awk '
	{
		for (i = 1; i <= NF; i++) {
			v = $i + 0
			if (n == 0 || v < mn) mn = v
			if (n == 0 || v > mx) mx = v
			n++
			if (v != 0) nz++
			s += v * v
		}
	}
	END {
		if (n == 0) { print "no samples"; exit 2 }
		rms = sqrt(s / n)
		printf "n=%d nonzero=%d (%.1f%%) rms=%.1f min=%d max=%d",
			n, nz, 100 * nz / n, rms, mn, mx
		exit ((nz > n / 100 && rms >= 1.0) ? 0 : 1)
	}')
RC=$?

if [ "$RC" = 0 ]; then
	pass "$WHAT: $STATS"
fi
fail "$WHAT: silent or broken capture: $STATS"
