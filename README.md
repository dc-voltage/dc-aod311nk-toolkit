# DC Voltage Network — Nokia AOD311NK (5G ODU) Toolkit

> **Disclaimer:** This repository is provided strictly for **educational, authorized security research, and personal hardware administration** on devices you own or are explicitly authorized to test.

## Screenshots

| Nokia FWAG Overview (5G SA Connected) | Jio 5G SA Speedtest |
|---|---|
| ![Nokia Overview](assets/nokia_overview.png) | ![Jio 5G Speedtest](assets/speedtest_jio_5g.png) |

| Access Control (LAN) | Access Control (WAN) |
|---|---|
| ![Access Control LAN](assets/access_control_lan.png) | ![Access Control WAN](assets/access_control_wan.png) |

## Device Overview

| Component | Details |
|---|---|
| **Hardware** | Nokia FastMile 5G Receiver / ODU (`AOD311NK`) |
| **SoC / Modem** | Qualcomm `SDXLEMUR` (Snapdragon X62), `ARMv7l` |
| **Kernel / OS** | Linux `5.4.289` (`PREEMPT`), QTI reference Linux + BusyBox |
| **RootFS / Storage** | Read-only SquashFS `/` with RAM `overlay` on `/etc`, `/var`, `/home`; persistent UBIFS on `/configs` (`ubi29`) and `/systemrw` (`ubi2_0`); Hardware RI on `/dev/mtd30` |
| **Web Stack** | `lighttpd` (`/webs/`, Angular frontend `/web_whw/`) + C CGI binaries (`libcfgbase.so`) |

---

## Repository Layout

```text
dc-aod311nk-toolkit/
├── assets/                # Redacted WebUI & Speedtest screenshots
├── dc_aod311nk_setup.sh   # Idempotent POSIX /bin/sh deployment & persistence script
├── README.md              # Architecture, methodology, findings & usage guide
└── .gitignore             # Excludes logs, backups, keys, and device dumps
```

---

## Step-by-Step Working Method

1. **VLAN 1999 Discovery (Stock Carrier Mode)**
   - In stock `BATL` mode, untagged Ethernet (`eth0`) is enslaved to `br_gre` (`169.254.51.1/24`), while management (`bridge0`) listens on **802.1Q VLAN 1999** (`eth0.1999`).
   - Creating a temporary `eth0.1999` interface on the host (`192.168.0.150/24` for `BATL`, `192.168.1.150/24` for `FWAG`) restores immediate access.
2. **Hardware `OperatorID` Switch (`BATL` -> `FWAG`)**
   - Switched safely via `ri_host set OperatorID FWAG` (which recalculates IEEE 802.3 CRC-32 across all 4 redundant blocks in `/dev/mtd30`), verified with `ri_host checkintegrity`.
   - Factory resetting after switching to `FWAG` transitions the default LAN IP cleanly from `192.168.0.1` to `192.168.1.1`.
3. **Persistent Boot Hook (`/configs/aic_conf.json` + `/configs/perm_ssh.sh`)**
   - `/bin/Aic` executes `DetectorList` entries from `/configs/aic_conf.json` on every boot (even surviving factory resets).
   - `/configs/perm_ssh.sh` maintains SSH (`:22`), `superadmin` WebAccount keep-alive, `FWAG` WebUI RBAC unhide bind-mount, physical SIM Slot 1 (`AT+QUIMSLOT=1`), and CPU `performance` governor (`1.80 GHz`).
4. **Physical SIM (pSIM) & 5G SA Activation**
   - Switched Qualcomm baseband multiplexer from internal eSIM (`+QUIMSLOT: 2`) to physical SIM tray (`AT+QUIMSLOT=1`) via `/dev/smd11`.
   - Patched persistent `/etc/data/mobileap_cfg.xml` with `<AutoConnect>1</AutoConnect>`, `<FirstPreferredBackhaul>wwan</FirstPreferredBackhaul>`, and `<APN_Name>jionet</APN_Name>`.
5. **WebUI Unlock & Branding Cleanup**
   - Enabled `InternetGatewayDevice.X_Authentication.WebAccount.Enable = true` (`superadmin`, `Priority = 1`, `is_ctc_admin = 1`) with SHA-256 password hash.
   - Moved carrier branding (`/configs/colors.css`, `/configs/logo_login.svg`, `/configs/logo_side.svg`) to `/configs/airtel_branding_bak/`.
   - Bind-mounted `/configs/fwag_admin_unhide.json` over `/etc/configs/rbac/AdminUser/FWAG/Adminuser.json` while keeping `overview.serviceStatus.voiceInformation = -1` (since AOD311NK has no FXS voice hardware).

---

## Tools & Utilities Used

- **On-Device:** `ssh`, `cfgcli`, `ri_host`, `QCMAP_ConnectionManager`, `lighttpd`, `iptables`/`ip6tables`, `/dev/smd11` AT interface, `netstat`, `brctl`
- **Reverse Engineering & Analysis:** `strings`, `grep`, `readelf`/`nm`, Ghidra, Angular bundle inspection (`/webs/web_whw/chunk-*.js`), `tcpdump`, `nmap`

---

## Key Security & Firmware Findings

- **WebUI `/webs/` Shell Scripts & CGIs:**
  - `/webs/cat.sh` checks `if [ $fpath ]` (always true because `$fpath` is a non-empty string).
  - `/webs/date.sh` and `/webs/cmdtrace.sh` pass unquoted parameters to `date -s` and `ping`/`traceroute`.
  - `/webs/diag_web_app.cgi` uses `system()` with unanchored regexes (`^ping|trace|ping\+trace`).
- **NR5GSA Overview Discrepancy:**
  - When `QCMAP` brings up `rmnet_data1` independently of `cfgmgr`, `cfgmgr` may report `Status = Down` / `RSRP = -32768` until `cfgmgr` and `QCMAP` sync cleanly on boot.
- **Voice Card Artifact:**
  - Unhiding `overview.serviceStatus.voiceInformation` causes `Voice: Not connected` to render on hardware without FXS ports; keeping it `-1` resolves the cosmetic UI clutter.
- **CellLock Audit:**
  - `X_ALU-COM_CellLockActivate = true` with an empty `X_ALU-COM_CellLockList5G` should be monitored if unexpected cell re-scans occur.
- **Auxiliary SSHD (`:2227`):**
  - Rescue `sshd` instances bound to `0.0.0.0:2227` rely on `iptables` WAN `INPUT` drop rules; binding strictly to the LAN bridge IP is recommended.

---

## Usage (`dc_aod311nk_setup.sh`)

Copy the script to the ODU (or pipe over SSH as `root`):

```sh
# 1. Run read-only diagnostics first
ssh root@192.168.1.1 'sh -s -- --check' < dc_aod311nk_setup.sh

# 2. Apply full persistent setup (with your own superadmin password & SSH key)
scp dc_aod311nk_setup.sh root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "sh /tmp/dc_aod311nk_setup.sh --apn jionet --superadmin-pass '<PASSWORD_REDACTED>'"
```

> **Redaction Note:** All device-specific identifiers (`<SN_REDACTED>`, `<IMEI_REDACTED>`, `<IMSI_REDACTED>`, `<MAC_REDACTED>`, `<SSH_PUBKEY_REDACTED>`, `<PASSWORD_HASH_REDACTED>`) are strictly omitted from this repository.
