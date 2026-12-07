# Deploying a VPX on KVM (libvirt)

`kvm/vpx-create.sh` runs as root on the KVM host and creates the VM with a first-boot userdata ISO. The NITRO
bootstrap then runs on **Linux** (`kvm/ns-init.sh`, also chained by `vpx-create.sh INIT=1`: one command, no Windows) or
from **Windows** (`vmware/Deploy-NsVpx.ps1 -InitNsroot -FirstLogin`). Both do the same steps: management key pinned
on first contact, forced nsroot change, CallHome + MBF off, save. Validated on NetScaler 14.1-73.49 (Ubuntu host,
libvirt, VPX on a Linux bridge).

## Linux only (one command)

```sh
# KVM host: create, masked prompts (default + new nsroot password), wait for the VPX, bootstrap, remove the ISO
sudo INIT=1 BASE=/var/lib/libvirt/images/base/NSVPX-KVM-14.1-xx.xx_nc_64.qcow2 NET=lan \
     DNS=192.0.2.53 NTP=192.0.2.123 sh kvm/vpx-create.sh ns01 192.0.2.10 192.0.2.1

# unattended: secrets from files instead of prompts (folder 0700, file 'new'; the image default is 'nsroot')
sudo INIT=1 SECRETS_DIR=/run/ns-secrets BASE=... NET=lan sh kvm/vpx-create.sh ns01 192.0.2.10 192.0.2.1
```

`kvm/ns-init.sh` also runs on its own, against any VPX it reaches over HTTPS:

```sh
sh kvm/ns-init.sh --first-login 192.0.2.10                       # fresh VPX: default password -> new one
sh kvm/ns-init.sh --pin 'sha256//...' 192.0.2.10                 # existing VPX: current password, new one optional
sh kvm/ns-init.sh --first-login --secrets-dir /run/ns-secrets --pin-out /run/ns-secrets/pin 192.0.2.10
```

| Option | |
|---|---|
| `--first-login` | fresh VPX: login with the image's default password + `new_password` (forced change) |
| `--secrets-dir DIR` | files `new`, `rpc`, `current` (existing VPX) and optionally `default` (only for an image whose default is not `nsroot`), one value each; refused if group/others can read them. Without it: masked prompts |
| `--pin sha256//...` | expected management key; mismatch stops the run. Without it: pinned on first contact and printed |
| `--pin-out FILE` | write the pin to a file (for the next tools) |
| `--rpc` | also set the RPC node password (HA: the same on both nodes) |
| env `WAIT` / `DISABLE_FEATURE` / `DISABLE_MODE` | seconds to wait for 443 (900) / `CH` / `MBF`; empty = leave as is |

Secrets never go on a command line: request bodies are built by `jq` from stdin and piped into `curl`, and the session
token is passed in a 0600 curl config file in a private temp folder that is removed on exit (also on Ctrl+C).
Without `--first-login` and without a new password it only does the CH/MBF/save part, e.g. to finish a bootstrap that
stopped after the password change. Needs `curl`, `jq`, `openssl`.

## Requirements

- KVM host: `qemu-system-x86`, `qemu-utils`, `libvirt-daemon-system`, `virtinst`, `xorriso`.
- A libvirt network bridged to the LAN, e.g. `lan` = forward mode `bridge` on `br0`. With libvirt's default NAT
  network the NSIP is not reachable from outside the host.
- The Citrix KVM bundle (`NSVPX-KVM-14.1-xx.xx_nc_64.tgz`) unpacked on the host. The script uses its `.qcow2` as a
  read-only base, and each VPX gets its own qcow2 overlay.
- NITRO step on Linux: `curl`, `jq`, `openssl` (on the KVM host or any Linux box with HTTPS to the NSIP). Or Windows
  with PowerShell 7.2+ (PowerCLI is not needed for it).

## With Windows for the NITRO step

```sh
# KVM host, as root: create + first boot (prints the userdata)
sudo BASE=/var/lib/libvirt/images/base/NSVPX-KVM-14.1-xx.xx_nc_64.qcow2 NET=lan \
     SNIP=192.0.2.11 DNS=192.0.2.53 NTP=192.0.2.123 sh kvm/vpx-create.sh ns01 192.0.2.10 192.0.2.1
```

```powershell
# Windows, once the VPX is booting (the first contact is retried for up to 5 minutes): the default password of the
# image + the new nsroot password (masked); management key pinned on first contact, forced password change,
# CallHome + MBF off, save. Prints the pin for the next NITRO tools.
./vmware/Deploy-NsVpx.ps1 -InitNsroot -FirstLogin -Nsip 192.0.2.10 -NoProxy
```

```sh
# KVM host: remove the userdata ISO (running VM: eject, the empty IDE drive stays; VM off: drive removed)
sudo sh kvm/vpx-create.sh --cleanup ns01
```

## Settings

Arguments: `<name> <nsip> <gateway> [mask]` (mask default `255.255.255.0`). Environment:

| Variable | Default | |
|---|---|---|
| `BASE` | required | base qcow2 of the Citrix KVM bundle |
| `NET` | `lan` | libvirt network for all NICs |
| `NICS` | 1 | number of virtio NICs (0/1 = management, 1/1, ...) |
| `MEM` / `VCPU` | 4096 MiB / 2 | |
| `SNIP` | none | SNIP address, same mask |
| `DNS`, `NTP` | none | space-separated servers; NTP also enables `ntp sync` |
| `HOST` | `<name>` | host name |
| `CPUYIELD` | `YES` | `set ns vpxparam -cpuyield YES`: the packet engine gives idle CPU back to the host. `NO` = VPX default (one vCPU at 100 %) |
| `IMG` | `/var/lib/libvirt/images` | folder for the overlay and the ISO |

The VM uses machine type `pc` (as in the Citrix template), `host-passthrough` CPU, a virtio disk and NICs, the ISO as
an IDE CD-ROM, and VNC on 127.0.0.1 (console in `virsh console` / Cockpit). Autostart stays off. The script stops if
the VM, its disk or the libvirt network is wrong, or if the NSIP / SNIP already answers ping.

## Notes

- The userdata ISO carries no secrets. The password change happens over NITRO with masked prompts.
- `disable ns feature/mode` lines in the userdata do not stick on 14.1, so the NITRO step switches CallHome and MBF off.
- `restore system backup` resets `cpuyield` to DEFAULT. Set it again afterwards.
- IDE CD-ROMs cannot be hot-unplugged, so `--cleanup` on a running VM ejects the ISO with `--force` (FreeBSD may lock
  the tray).
- An offline LAS activation from an ESXi VPX does not carry over to KVM, see
  [Rebuild with the same identity](vmware.md#rebuild-with-the-same-identity-keeps-an-offline-las-license). Activate
  the KVM VPX with a new request (`-LasRequest` / `-LasActivate`).
