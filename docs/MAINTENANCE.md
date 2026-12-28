# Flip3 (`b2q`) Minimal Maintenance Notes

## Kept active (required)
- **Wi-Fi** (`kernel/dts/`, `firmware/`)
- **Charge limit** (`kernel/charge-limit/`, `b2q-charge-limit` service)
- **SSH** (`sshd`, works over Wi-Fi and USB `172.16.42.1`)
- **Firewall** (`nftables` + `nft_ct.ko` matching the running kernel)

## Disabled / Archived
- **Mic & Bluetooth** are disabled on the Flip3:
  - `b2q-mic-setup.service` removed and archived to `archive/flip-removed/`.
  - `bluetooth.service` disabled and stopped.
  - Modules blacklisted in `/etc/modprobe.d/blacklist-b2q-unused.conf`.
- **Non-essential WIP folders** moved to `archive/` (`audio`, `camera`, `gps`, `ram`, `modem`, `qrtr`, `rmtfs`, `bluetooth`, `vnc`).

## Local kernel backups (not pushed to GitHub)
- Stored on the computer in `archive/flip-removed/boot-backups/` (gitignored):
  - `vmlinuz.pre-psi`
  - `vmlinuz.pre-charge-limit`
- Kept off the Flip3 because if a kernel fails to boot, backups on the phone cannot auto-fallback and flashing is done from the computer.

## Updates
- **postmarketOS packages** (SSH, firewall tools, etc.) update manually with:
  ```bash
  apk update && apk upgrade -a
  ```
- **Custom kernel** does not auto-update. Whenever flashing a new kernel:
  1. Keep `CONFIG_PSI=y` and `CONFIG_NFT_CT=m` (or `=y`).
  2. Install the matching `/lib/modules/<uname -r>/` directory and run `depmod -a <uname -r>`.
  3. Verify boot, Wi-Fi, charging limit, and `systemctl --failed --no-pager` (`0 loaded units listed`).
- **Reboot command** on the Flip3: `sync && reboot -f` (plain `reboot` fails due to D-Bus).
