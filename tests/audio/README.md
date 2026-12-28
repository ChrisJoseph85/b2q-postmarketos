# Audio tests (b2q)

`test_mic.sh` records 3 s from the DMIC and asserts the samples are non-zero.

```sh
ssh root@172.16.42.1 'sh -s' < tests/audio/test_mic.sh          # VA path, 48 kHz stereo
ssh root@172.16.42.1 'sh -s -- --tx' < tests/audio/test_mic.sh  # TX path, 16 kHz mono
ssh root@172.16.42.1 'sh -s -- -s 5' < tests/audio/test_mic.sh  # 5 s
```

It enables the route it needs (same controls as `b2q-mic-setup`), records to
`/tmp`, and checks the WAV with `od` + `awk`: at least one non-zero sample,
more than 1% non-zero, and rms >= 1.0 LSB. `--tx` switches the VA FE route off
for the duration (otherwise both paths feed `MultiMedia1` and the channels mix)
and restores it afterwards.

Exit status: 0 = PASS, 1 = FAIL. The historical failure mode was a silent
`-EIO`, so `arecord`'s exit status alone is not trusted.

Details: `docs/audio/MIC-PERSIST.md`.
