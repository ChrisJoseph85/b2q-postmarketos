# Flip3 Wi-Fi hotspot + charger-based low-power policy

Implemented on the Samsung Galaxy Z Flip3 (b2q, SM8350, ath11k QCN6855) running
postmarketOS ("Nura edge"). No flashing, no reboot, no audio playback. The USB
link (`usb0`, 172.16.42.1) was never touched and SSH stayed up throughout.

## Result

| Item | Value |
|---|---|
| Hotspot | **working**, SSID **`Flip3-Hotspot`**, WPA2-PSK, password `<rotated-default>` (rotated to random 24-char PSK on Ubuntu `2026-12-28`) |
| AP interface | `ap0` (virtual AP vif) |
| AP address | `192.168.50.1/24` |
| STA interface | `wlp1s0` (unchanged, still connected to the home network) |
| AP+STA concurrent | **yes** - ath11k advertises `#{ managed } <= 2, #{ AP, ... } <= 16` |
| Low power | after **600 s** without charger; resumes instantly when charging |
| Policy service | `b2q-power-policy.service` (enabled, running) |
| Hotspot service | `b2q-hotspot.service` (managed by the policy) |
| Failed systemd units | **0** |

*(Historical Alpine note: the legacy default PSK referenced below was rotated to a fresh 24-character random PSK in `/etc/b2q/hotspot.conf` on Ubuntu `2026-12-28`.)*

## Hardware/driver facts

`iw list` on the phone (after installing `iw`):

```
Supported interface modes:
         * managed
         * AP
         * P2P-client
         * P2P-GO
         * P2P-device
valid interface combinations:
         * #{ managed } <= 2, #{ AP, P2P-client, P2P-GO } <= 16, #{ P2P-device } <= 1,
           total <= 16, #channels <= 1, STA/AP BI must match, ...
         * #{ managed } <= 2, #{ AP, P2P-client, P2P-GO } <= 16, #{ P2P-device } <= 1,
           total <= 4, #channels <= 2, STA/AP BI must match
```

So AP and STA can run at the same time on separate vdevs.

### Important practical finding: the AP must share the STA channel

* AP started on channel 1 while the STA was connected on channel 11:
  hostapd reported `state=ENABLED`, but no client (the phone's own second STA
  vif, nor the host's Wi-Fi scan) could see `Flip3-Hotspot`.
* AP started on channel 11 (the STA channel): the scan of the host laptop saw
  it immediately.

The driver's `STA/AP BI must match` note hints that concurrent AP+STA is meant
to be co-channel. `b2q-hotspot` therefore follows the STA channel whenever the
STA is connected (2.4 GHz -> `hw_mode=g`, 5 GHz -> `hw_mode=a`), and only falls
back to `DEFAULT_CHANNEL=1` when the STA is down. The beacon interval is 100 on
both sides (the home AP also uses 100).

5 GHz AP mode is implemented by the channel mapping but was **not tested**,
because the only network available is 2.4 GHz.

## What was installed

These tools were genuinely missing (checked before installing):

```
apk add hostapd iw dnsmasq nftables
```

`unudhcpd` was already present but it only leases a single IP; `dnsmasq` is the
DHCP/DNS server for the hotspot. `nftables` provides NAT for hotspot clients.
No package was downloaded for anything already available.

`unudhcpd` (USB DHCP) and `dnsmasq` (hotspot DHCP) both listen on UDP 67, but
`unudhcpd` binds its socket to `usb0` (`SO_BINDTODEVICE`, see its strings:
"Trying to bind to interface"), so the two do not answer each other's clients.

## Files on the phone

| File | Purpose |
|---|---|
| `/usr/local/bin/b2q-hotspot` | start/stop/status of the AP, DHCP and NAT |
| `/usr/local/bin/b2q-power-policy` | the charger-driven policy daemon |
| `/etc/b2q/hotspot.conf` | SSID, PSK, interfaces, subnet |
| `/etc/b2q/hostapd.conf.in` | hostapd template (`@AP_IF@ @SSID@ @PSK@ @HW_MODE@ @CHANNEL@`) |
| `/etc/b2q/dnsmasq-hotspot.conf` | DHCP range 192.168.50.10-100, DNS 1.1.1.1/9.9.9.9 |
| `/etc/b2q/nft-hotspot.nft` | NAT/forward for 192.168.50.0/24 via `wlp1s0` or `usb0` |
| `/etc/b2q/power-policy.conf` | policy settings (`LOWPOWER_AFTER=600`, interval 60 s) |
| `/etc/systemd/system/b2q-hotspot.service` | oneshot unit wrapping `b2q-hotspot` |
| `/etc/systemd/system/b2q-power-policy.service` | long-running policy daemon |
| `/etc/sysctl.d/90-b2q-hotspot.conf` | `net.ipv4.ip_forward=1` |
| `/var/log/b2q-power-policy.log` | decision log |

Copies of the scripts/units/config live in this repo under
`services/`.

## Policy logic

`b2q-power-policy` runs one check every 60 s:

| Charger | Time since unplug | Action |
|---|---|---|
| online | - | `b2q-power normal` + hotspot ON |
| offline | < 600 s | keep normal + hotspot ON |
| offline | >= 600 s | `b2q-power low` (hotspot OFF, CPU capped at 300 MHz) |
| online again | - | `b2q-power normal` + hotspot ON |

Details:

* The unplug timestamp is stored in `/var/lib/b2q/power-policy/offline_since`,
  so a policy restart does not reset the 10-minute timer (no flapping).
* The timer is cleared when the charger is online.
* The hotspot is re-checked every tick (`systemctl is-active`); if it died it
  is restarted.
* If low power was entered **by hand** (`b2q-power low`, i.e. `/run/b2q-power`
  exists but the policy did not do it), the policy honours it: it keeps the
  hotspot off and does not override the CPU setting while charging. Clearing it
  by hand (`b2q-power normal`) restores normal mode and restarts the timer.
* Decision source: `/sys/class/power_supply/max77705-charger/online`
  (`1` = plugged). The battery `status` can read "Discharging" while the
  charge limit is active, so `online` is the authoritative plug indicator.

### Test hooks

The policy is entirely configurable through the file named by
`B2Q_POLICY_CONF` (or `/etc/b2q/power-policy.conf`): `CHARGER_ONLINE` can point
at a mock file and `LOWPOWER_AFTER` can be shortened. `--once` runs a single
tick, `--status` prints the current state and `DRY_RUN=1` only logs actions.

## Test evidence

### 1. Hotspot is on the air

Host laptop scan (the host's full association test would have dropped its main
connection, so only a scan was done):

```
$ nmcli dev wifi rescan; nmcli -t -f SSID,SECURITY,CHAN,SIGNAL dev wifi list | grep -i flip
Flip3-Hotspot:WPA2:11:100
```

On the phone:

```
$ b2q-hotspot status
hotspot: UP (hostapd pid 3149)
state=ENABLED
freq=2462
channel=11
clients: 0
    inet 192.168.50.1/24 scope global ap0
$ netstat -uln | grep -E ':67|:53'
udp  0 0 0.0.0.0:67 ...
udp  0 0 192.168.50.1:53 ...
```

`wlp1s0` stays associated with the home network at the same time:

```
$ iw dev wlp1s0 link
Connected to <ap-bssid> (on wlp1s0)
        SSID: <home-wifi>
```

Note: a second STA vif on the same radio cannot see its own AP (the firmware
does not deliver its own beacons back), and monitor mode is not supported by
ath11k, so over-the-air verification was done from the host scan above.

### 2. Policy transitions (threshold temporarily set to 6 s, charger mocked)

Neither the charger could be unplugged nor the phone's `online` value written,
so the policy was pointed at a mock file `/tmp/b2q-policy-test/online` and the
threshold was set to 6 s. The real actions (`b2q-power low/normal`,
hotspot stop/start) were executed.

```
policy starting: interval=2s threshold=6s charger=/tmp/b2q-policy-test/online dry_run=0
charger online (online=1, state=unknown) -> restore
normal mode + hotspot ON
charger disconnected; starting 6s timer
charger offline for 6s (>= 6s) -> low power
LOW POWER mode (hotspot OFF, CPU capped)
charger online (online=1, state=low) -> restore
normal mode + hotspot ON
```

Transitions proven: **online -> normal+hotspot**, **offline < threshold ->
stays normal**, **offline >= threshold -> low power (hotspot off, CPU capped)**,
**reconnect -> normal+hotspot**.

### 3. Timer survives a policy restart

With a 20 s threshold and the mock charger offline, the policy was killed after
4 s and restarted. The second instance did **not** log "starting timer" again
and did not switch mode - it continued the existing countdown:

```
policy starting: interval=1s threshold=20s ...
charger disconnected; starting 20s timer
charger offline for 0s (< 20s) -> keep normal + hotspot
normal mode + hotspot ON
policy stopping
policy starting: interval=1s threshold=20s ...
policy stopping
```

### 4. External low power is respected (dry run)

```
low power active externally; hotspot OFF, leaving power as is
[dry-run] systemctl stop b2q-hotspot.service
charger offline for 4s (< 30s) -> keep normal + hotspot
[dry-run] /usr/local/bin/b2q-power normal
[dry-run] systemctl start b2q-hotspot.service
normal mode + hotspot ON
```

Afterwards the configuration was restored to `LOWPOWER_AFTER=600` and the real
charger path, and `b2q-power-policy.service` was restarted.

## Operation

```sh
# hotspot
b2q-hotspot start|stop|restart|status
# policy
b2q-power-policy --status
systemctl status b2q-power-policy
systemctl restart b2q-power-policy
# low power by hand (the policy will honour it)
b2q-power low
b2q-power normal
# logs
tail -f /var/log/b2q-power-policy.log
journalctl -u b2q-hotspot -u b2q-power-policy
```

## Caveats

* AP+STA is co-channel: while the STA is connected, the AP uses the STA's
  channel. This is a driver limitation, not a configuration choice.
* The STA config still contains a `Flip3-Hotspot` network, but it is
  `disabled=1` on `wlp1s0`, so the phone will not try to join its own AP.
* 5 GHz AP mode is untested (no 5 GHz network available).
* Client association/DHCP through the air could not be exercised (only one
  other Wi-Fi radio was available and associating would have dropped its main
  connection); beacon presence, WPA2 security and both DHCP/DNS listeners were
  verified instead.
