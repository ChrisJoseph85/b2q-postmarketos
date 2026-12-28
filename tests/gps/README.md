# GPS/GNSS test harness (b2q)

`test_gps.sh` runs **on the phone** and checks whether the GNSS path is
actually usable. It is read-only: it inspects `/proc`, `/sys`, `/dev` and the
firmware directory, and only if `qmicli` is installed does it send a QMI LOC
query to the modem. It installs nothing and changes no configuration.

## Running it

Piped over ssh (nothing is copied to the phone):

```sh
ssh root@172.16.42.1 'sh -s' < tests/gps/test_gps.sh
```

or copy it to `/tmp` and run it there:

```sh
scp tests/gps/test_gps.sh root@172.16.42.1:/tmp/
ssh root@172.16.42.1 'sh /tmp/test_gps.sh'
```

Exit status: `0` when no check FAILs, `1` when at least one check FAILs.
SKIPs never fail the run, but they are not passes either.

## Checks

| ID | What is checked | PASS means | FAIL means | SKIP means |
|---|---|---|---|---|
| A1 | Modem firmware in `/lib/firmware/qcom/sm8350/modem.mdt` | firmware file exists | MPSS cannot boot: no modem firmware in the rootfs | - |
| A2 | An `mpss`/`modem` remoteproc in `/sys/class/remoteproc` | the remoteproc is registered | no modem remoteproc at all (currently the case) | - |
| A3 | That remoteproc's `state` | `running` | registered but not running | no remoteproc to inspect (A2 failed) |
| B1 | `QIPCRTR` in `/proc/net/protocols` | QRTR core + in-kernel name service registered | `qrtr` not loaded/registered | - |
| B2 | `IPCRTR` rpmsg channel on the **MPSS** glink-edge (`4080000.remoteproc`) | modem QRTR transport exists | no modem QRTR channel (an ADSP `IPCRTR` channel does not count) | - |
| B3 | `/dev/qcom_rmtfs_mem*` (or `/dev/rmtfs`) **and** a `rmtfs` daemon process | shared memory + daemon both up | one or both missing | - |
| C1 | `/dev/gnss*` | a GNSS char device exists | no GNSS receiver driver bound | - |
| D1 | `qmicli -d qrtr://0 --loc-start --loc-get-position-report` | output contains a latitude (a fix) | qmicli ran but reported no fix | `qmicli` is not installed |

## Notes

- **B2 is deliberately strict.** The phone currently has an `IPCRTR` rpmsg
  channel on the ADSP (`3000000.remoteproc`). That does not make GPS work: the
  GNSS engine is in the modem firmware, so only a channel on
  `4080000.remoteproc` counts.
- **C1 and the QMI path are different things.** Mainline's `/dev/gnss*`
  subsystem is for serial/USB NMEA receivers; Qualcomm GNSS via QMI LOC does
  not necessarily create one. C1 stays a real FAIL until such a device exists,
  but a working QMI path would show it in D1, not C1.
- **D1 needs `qmicli`** (libqmi) on the phone. It is intentionally a SKIP when
  missing rather than a fake pass. `--loc-start` turns the location engine on
  for the query; it is a QMI request, not a persistent configuration change.
  Override the QRTR URI with `QMI_DEV=qrtr://N` if the modem is not node 0.
- No check is allowed to be weakened to pass. If a prerequisite is missing,
  the dependent check reports SKIP with the prerequisite named, and the
  prerequisite itself stays a FAIL.

## Current expected result on b2q

With the modem memory reclaimed and `&mpss` disabled:

- PASS: B1 (QRTR core is loaded)
- FAIL: A1, A2, B2, B3, C1
- SKIP: A3 (no mpss), D1 (`qmicli` missing)
