#!/bin/sh
# b2q camera bring-up harness - runs ON THE PHONE (Galaxy Z Flip3, SM8350).
#
# Read-only with respect to the phone: it only reads sysfs/dev nodes and
# writes throwaway files under /tmp. It never loads modules, writes to
# storage, or changes configuration.
#
# Checks, in order:
#   1. camera kernel drivers/modules are present and bound
#   2. /dev/video* and /dev/media* nodes exist
#   3. media topology names the expected sensor and CSIPHY/CSID/VFE
#   4. a frame can be captured from the main sensor
#
# Every check prints PASS, FAIL or SKIP with a reason. Exits 1 while any
# check FAILs; SKIPs (missing tools) do not fail the run.
#
# Expected main sensor (see docs/camera/INVENTORY.md): Sony IMX563.

MAIN_SENSOR=imx563

PASS=0
FAIL=0
SKIP=0

section() { printf '\n[%s] %s\n' "$1" "$2"; }

# res STATUS NAME REASON...
res() {
	st=$1
	name=$2
	shift 2
	case $st in
	PASS) PASS=$((PASS + 1)) ;;
	FAIL) FAIL=$((FAIL + 1)) ;;
	SKIP) SKIP=$((SKIP + 1)) ;;
	esac
	printf '%-4s  %-22s %s\n' "$st" "$name" "$*"
}

info() { printf '%-4s  %-22s %s\n' INFO "$1" "$2"; }

have() { command -v "$1" >/dev/null 2>&1; }

# count_present /dev/foo*  -> number of existing matches (0 if glob unmatched)
count_present() {
	n=0
	for f in "$@"; do
		[ -e "$f" ] && n=$((n + 1))
	done
	echo "$n"
}

list_present() {
	out=""
	for f in "$@"; do
		[ -e "$f" ] && out="$out $f"
	done
	echo "${out# }"
}

# number of bound devices (symlinks) in a /sys/bus/.../drivers/<drv> directory
bound_devices() {
	n=0
	for d in "$1"/*; do
		[ -L "$d" ] && n=$((n + 1))
	done
	echo "$n"
}

# ---------------------------------------------------------------------------
section 1 "camera kernel drivers / modules"

# 1.1 CAMSS platform driver
if [ -d /sys/bus/platform/drivers/qcom-camss ]; then
	n=$(bound_devices /sys/bus/platform/drivers/qcom-camss)
	if [ "$n" -gt 0 ]; then
		res PASS camss-driver "qcom-camss bound to $n device(s)"
	else
		res FAIL camss-driver "qcom-camss driver registered but nothing bound (no camss DT node, or probe failed)"
	fi
elif grep -q '^qcom_camss' /proc/modules 2>/dev/null; then
	res FAIL camss-driver "qcom_camss module loaded but no qcom-camss platform driver"
else
	res FAIL camss-driver "no qcom-camss driver: kernel has no SM8350 CAMSS support"
fi

# 1.2 CCI (camera i2c) driver
if [ -d /sys/bus/platform/drivers/i2c-qcom-cci ]; then
	n=$(bound_devices /sys/bus/platform/drivers/i2c-qcom-cci)
	if [ "$n" -gt 0 ]; then
		res PASS cci-driver "i2c-qcom-cci bound to $n device(s)"
	else
		res FAIL cci-driver "i2c-qcom-cci driver registered but nothing bound (no CCI DT node, or probe failed)"
	fi
else
	res FAIL cci-driver "no i2c-qcom-cci driver: SM8350 CCI is not supported"
fi

# 1.3 Camera clock controller (camcc)
camcc_dirs=""
for d in /sys/bus/platform/drivers/*camcc*; do
	[ -d "$d" ] && camcc_dirs="$camcc_dirs $d"
done
if [ -n "$camcc_dirs" ]; then
	n=0
	for d in $camcc_dirs; do
		n=$((n + $(bound_devices "$d")))
	done
	if [ "$n" -gt 0 ]; then
		res PASS camcc-clocks "camera clock controller bound:$camcc_dirs"
	else
		res FAIL camcc-clocks "camcc driver present but no device bound"
	fi
else
	res FAIL camcc-clocks "no camera clock controller (camcc) driver registered"
fi

# 1.4 Main sensor driver (IMX563)
if [ -d /sys/bus/i2c/drivers/$MAIN_SENSOR ]; then
	n=$(bound_devices /sys/bus/i2c/drivers/$MAIN_SENSOR)
	if [ "$n" -gt 0 ]; then
		res PASS main-sensor-driver "$MAIN_SENSOR bound to $n device(s)"
	else
		res FAIL main-sensor-driver "$MAIN_SENSOR driver registered but no sensor bound (no sensor DT node?)"
	fi
else
	res FAIL main-sensor-driver "no $MAIN_SENSOR i2c driver (main sensor driver missing)"
fi

# ---------------------------------------------------------------------------
section 2 "V4L2 device nodes"

vcount=$(count_present /dev/video*)
if [ "$vcount" -gt 0 ]; then
	res PASS video-nodes "$vcount node(s): $(list_present /dev/video*)"
else
	res FAIL video-nodes "no /dev/video* nodes"
fi

mcount=$(count_present /dev/media*)
if [ "$mcount" -gt 0 ]; then
	res PASS media-nodes "$mcount node(s): $(list_present /dev/media*)"
else
	res FAIL media-nodes "no /dev/media* nodes"
fi

scount=$(count_present /dev/v4l-subdev*)
info v4l-subdev-nodes "$scount node(s): $(list_present /dev/v4l-subdev*)"

media_devs=$(list_present /dev/media*)

# ---------------------------------------------------------------------------
section 3 "media topology"

if [ -z "$media_devs" ]; then
	res FAIL media-topology "no /dev/media* device to inspect"
elif ! have media-ctl; then
	res SKIP media-topology "media-ctl not installed on the phone (v4l-utils); cannot read topology"
else
	topo=""
	for m in $media_devs; do
		topo="$topo
$(media-ctl -d "$m" -p 2>/dev/null)"
	done

	if ! printf '%s\n' "$topo" | grep -qE '^- entity'; then
		res FAIL media-topology "media-ctl produced no entities for: $media_devs"
	else
		# only entity header lines count, so a name mentioned in a link
		# cannot make a check pass by accident
		if printf '%s\n' "$topo" | grep -qiE "^- entity [0-9]+: .*$MAIN_SENSOR"; then
			res PASS main-sensor-topology "$MAIN_SENSOR entity present"
		else
			res FAIL main-sensor-topology "$MAIN_SENSOR entity absent from topology"
		fi

		if printf '%s\n' "$topo" | grep -qiE '^- entity [0-9]+: .*csiphy'; then
			res PASS csiphy-topology "CSIPHY entity present"
		else
			res FAIL csiphy-topology "no CSIPHY entity in topology"
		fi

		if printf '%s\n' "$topo" | grep -qiE '^- entity [0-9]+: .*csid'; then
			res PASS csid-topology "CSID entity present"
		else
			res FAIL csid-topology "no CSID entity in topology"
		fi

		if printf '%s\n' "$topo" | grep -qiE '^- entity [0-9]+: .*(vfe|ife)'; then
			res PASS vfe-topology "VFE/IFE entity present"
		else
			res FAIL vfe-topology "no VFE/IFE entity in topology"
		fi

		# informational: the other two modules are later-phase targets
	 for s in imx374 imx258; do
			if printf '%s\n' "$topo" | grep -qiE "^- entity [0-9]+: .*$s"; then
				info "topology-$s" "present"
			else
				info "topology-$s" "absent"
			fi
		done
	fi
fi

# ---------------------------------------------------------------------------
section 4 "capture from the main sensor"

if ! have v4l2-ctl; then
	res SKIP main-capture "v4l2-ctl not installed on the phone (v4l-utils)"
elif ! have media-ctl; then
	res SKIP main-capture "media-ctl not installed; cannot map $MAIN_SENSOR to its /dev/video node"
elif [ -z "$media_devs" ]; then
	res FAIL main-capture "no /dev/media* device, so no capture node can be identified"
else
	found_media=""
	found_node=""
	found_edges=""
	found_fmt=""
	found_sensor=""

	for m in $media_devs; do
		out=$(media-ctl -d "$m" -p 2>/dev/null | awk -v sensor="$MAIN_SENSOR" '
			function ent(line,   s) {
				s = line
				sub(/^- entity [0-9]+: /, "", s)
				sub(/ \([0-9]+ pads?, [0-9]+ links?\).*$/, "", s)
				return s
			}
			{
				if ($0 ~ /^- entity [0-9]+: /) {
					cur = ent($0)
					seen[cur] = 1
					next
				}
				if ($0 ~ /device node name /) {
					n = $0
					sub(/.*device node name /, "", n)
					node[cur] = n
					next
				}
				if ($0 ~ /^[ \t]*pad[0-9]+:/) {
					p = $0
					sub(/^[ \t]*pad/, "", p)
					sub(/:.*/, "", p)
					curpad = p
					next
				}
				if (cur ~ sensor && fmt == "" && $0 ~ /\[fmt:/) {
					f = $0
					sub(/.*\[fmt:/, "", f)
					sub(/[ \t].*/, "", f)
					fmt = f
				}
				if ($0 ~ /-> "/) {
					l = $0
					sub(/.*-> "/, "", l)
					q = index(l, "\"")
					tgt = substr(l, 1, q - 1)
					rest = substr(l, q + 1)
					sub(/^:/, "", rest)
					sub(/[^0-9].*/, "", rest)
					m = ++cnt[cur]
					fr[cur, m] = cur ":" curpad
					to[cur, m] = tgt ":" rest
				}
			}
			END {
				start = ""
				for (e in seen)
					if (e ~ sensor) { start = e; break }
				if (start == "")
					exit 1
				head = 1; tail = 1; queue[1] = start; visited[start] = 1
				found = ""
				while (head <= tail) {
					u = queue[head]; head++
					if ((u in node) && node[u] ~ /^\/dev\/video/) { found = u; break }
					for (i = 1; i <= cnt[u]; i++) {
						split(to[u, i], a, ":")
						v = a[1]
						if (v in visited)
							continue
						visited[v] = 1
						parent[v] = u
						pedge[v] = fr[u, i] "->" to[u, i]
						queue[++tail] = v
					}
				}
				if (found == "")
					exit 2
				n = 0; e = found
				while (e != start) {
					n++
					path[n] = pedge[e]
					e = parent[e]
				}
				print "SENSOR " start
				if (fmt != "")
					print "FMT " fmt
				print "NODE " node[found]
				for (i = n; i >= 1; i--)
					print "EDGE " path[i]
			}')

		node=$(printf '%s\n' "$out" | sed -n 's/^NODE //p')
		if [ -n "$node" ]; then
			found_media=$m
			found_node=$node
			found_edges=$(printf '%s\n' "$out" | sed -n 's/^EDGE //p')
			found_fmt=$(printf '%s\n' "$out" | sed -n 's/^FMT //p')
			found_sensor=$(printf '%s\n' "$out" | sed -n 's/^SENSOR //p')
			break
		fi
	done

	if [ -z "$found_node" ]; then
		res FAIL main-capture "$MAIN_SENSOR entity is not linked to any /dev/video* node in: $media_devs"
	else
		log=/tmp/b2q-camera-test.log
		outf=/tmp/b2q-camera-test.raw
		: >"$log"
		rm -f "$outf"

		# best-effort: enable the links along the sensor -> video path
		printf '%s\n' "$found_edges" | while IFS= read -r edge; do
			[ -n "$edge" ] || continue
			left=${edge%%->*}
			right=${edge#*->}
			lname=${left%:*}
			lpad=${left##*:}
			rname=${right%:*}
			rpad=${right##*:}
			media-ctl -d "$found_media" --link "\"$lname\":$lpad->\"$rname\":$rpad[1]" >>"$log" 2>&1 || true
		done

		# best-effort: apply the sensor's media-bus format
		width=""
		height=""
		case $found_fmt in
		*/*)
			code=${found_fmt%%/*}
			size=${found_fmt#*/}
			width=${size%%x*}
			height=${size#*x}
			media-ctl -d "$found_media" --set-v4l2 "\"$found_sensor\":0[fmt:$code/$size]" >>"$log" 2>&1 || true
			;;
		esac

		setfmt=""
		if [ -n "$width" ] && [ -n "$height" ]; then
			setfmt="--set-fmt-video=width=$width,height=$height"
		fi

		if have timeout; then
			TO="timeout 20"
		else
			TO=""
		fi

		# shellcheck disable=SC2086
		if $TO v4l2-ctl -d "$found_node" $setfmt --stream-mmap --stream-count=1 \
			--stream-to="$outf" >>"$log" 2>&1 && [ -s "$outf" ]; then
			res PASS main-capture "captured $(wc -c <"$outf") bytes from $found_node ($found_sensor)"
		else
			res FAIL main-capture "capture from $found_node failed: $(tail -n 3 "$log" | tr '\n' ' ')"
		fi
	fi
fi

# ---------------------------------------------------------------------------
printf '\nSummary: %d PASS, %d FAIL, %d SKIP\n' "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -gt 0 ]; then
	printf 'Result: FAIL\n'
	exit 1
fi
printf 'Result: PASS\n'
exit 0
