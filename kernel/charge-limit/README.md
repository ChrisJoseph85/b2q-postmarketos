# Charge-limit follow-up patches

Proposed fixes from the v2 review (`docs/power/CHARGE-LIMIT-V2-REVIEW.md`).
Neither patch was built or tested.

- `0001-max77705-use-cnfg00-as-charge-enable.patch` - driver: make
  `status`/`charge_type` follow the real enable (`CHG_CNFG_00[0]`), clear it on
  unbind, and return a status value (not a charge-type value) when disabled.
  Apply to `/home/cj/flip3/scratch/kernels/mainline-linux` (`patch -p1`).
- `0002-b2q-charge-limit-verify-writes.patch` - daemon: read back the sysfs
  value after each write and log the observed value on failure. Apply in a
  directory containing `b2q-charge-limit` (`patch -p1`).

These do not change the v2 charge-stop mechanism itself; they improve
reporting and error handling around it.
