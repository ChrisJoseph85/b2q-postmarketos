# Camera bring-up harness (b2q / SM8350)

`test_camera.sh` runs **on the phone** (Galaxy Z Flip3, postmarketOS) and checks
whether the camera stack is actually usable. It is read-only: it inspects
`/sys`, `/proc` and `/dev`, and writes throwaway files only under `/tmp`
(`/tmp/b2q-camera-test.log`, `/tmp/b2q-camera-test.raw`). It never loads
modules, writes to storage, or changes configuration.

## Running it

Pipe it over SSH (nothing is stored on the phone):

```sh
ssh root@172.16.42.1 'sh -s' < tests/camera/test_camera.sh
```

or copy and run it:

```sh
scp tests/camera/test_camera.sh root@172.16.42.1:/tmp/
ssh root@172.16.42.1 'sh /tmp/test_camera.sh'
```

The exit status is that of the SSH command: **1 while any check FAILs**, 0 when
nothing FAILs (SKIPs are allowed). Check it with:

```sh
ssh root@172.16.42.1 'sh -s' < tests/camera/test_camera.sh; echo "exit=$?"
```

## Output

Every check prints one line:

```
PASS  <name>   <reason>
FAIL  <name>   <reason>
SKIP  <name>   <reason>
INFO  <name>   <reason>     <- not counted
```

followed by `Summary: N PASS, N FAIL, N SKIP`.

## Checks

### 1. Camera kernel drivers / modules

| Check | Asserts |
|---|---|
| `camss-driver` | the `qcom-camss` platform driver exists **and** is bound to at least one device |
| `cci-driver` | the `i2c-qcom-cci` driver exists and is bound |
| `camcc-clocks` | a camera clock controller (`*camcc*`) driver is bound |
| `main-sensor-driver` | an `imx563` i2c driver exists and is bound to the main sensor |

A driver directory that exists but has nothing bound is a FAIL, not a PASS -
registration alone does not mean the hardware probed.

### 2. V4L2 device nodes

Requires at least one `/dev/video*` and one `/dev/media*`. `/dev/v4l-subdev*`
is reported as INFO only.

### 3. Media topology

If `/dev/media*` exists but `media-ctl` is not installed, this is a SKIP with
the reason. Otherwise `media-ctl -p` is read from every media device and the
entity headers must name:

- the main sensor (`imx563`),
- a CSIPHY entity,
- a CSID entity,
- a VFE/IFE entity.

Only `- entity N: <name>` header lines are matched, so a name that merely
appears in a link cannot make a check pass by accident. Front (`imx374`) and
ultra-wide (`imx258`) sensors are reported as INFO, since the Phase-1
milestone is the main sensor.

### 4. Capture from the main sensor

- `v4l2-ctl` missing -> SKIP.
- `media-ctl` missing -> SKIP (without it the IMX563 cannot be mapped to its
  `/dev/videoN` safely).
- Otherwise the script walks the media graph from the IMX563 entity to a
  `/dev/video*` node, enables the links along that path, applies the sensor's
  media-bus format, and captures one frame with
  `v4l2-ctl --stream-mmap --stream-count=1` (under `timeout 20` when available).
- PASS only if the capture command succeeds **and** the frame file is
  non-empty. An empty file is a FAIL.

If the pipeline needs more configuration than the generic steps above, the
FAIL line includes the tail of the v4l2-ctl log so the next phase knows what to
fix. The harness is deliberately not weakened to hide that.

## Current status

As of 2026-12-20 on the running phone kernel (mainline `7.4.0-rc7` + b2q
changes):

```
Summary: 0 PASS, 7 FAIL, 1 SKIP
Result: FAIL
```

All camera drivers are absent (no SM8350 CAMSS, CCI, camcc, or IMX563 driver),
there are no `/dev/video*` or `/dev/media*` nodes, and `v4l2-ctl` is not
installed. The hardware inventory this harness is written against is in
[`docs/camera/INVENTORY.md`](../../docs/camera/INVENTORY.md).
