# Changelog

All notable changes to this project. Format based on [Keep a Changelog](https://keepachangelog.com/), versioning based
on [SemVer](https://semver.org/).

## [1.6.0] - 2026-12-12

CPU yield on ESXi: new VMs start with `set ns vpxparam -cpuyield YES` in their first-boot userdata, so an idle VPX
no longer holds one vCPU at 100 % host CPU. Tested offline (userdata with and without the line); the first-boot
effect on ESXi has not been seen in a deploy yet. A userdata ISO pre-built with 1.5.0 needs to be built again, or the
deploy run with `-CpuYield DEFAULT`.

### Added
- `Deploy-NsVpx.ps1 -CpuYield YES|NO|DEFAULT` (default `YES`): writes `set ns vpxparam -cpuyield <value>` into the
  first-boot userdata, like `kvm/vpx-create.sh` already did. Without it a VPX on ESXi keeps one vCPU at 100 % host CPU
  even without traffic: measured on ESXi 8.0.3 with 14.1-73.58 / 73.66, about 1.8 GHz per VPX before and about
  0.3 GHz after `cpuyield YES` (no reboot needed). `DEFAULT` leaves it out (the old behaviour).

### Changed
- The userdata now contains the cpuyield line by default, so its SHA-256 changes: an ISO built with
  `-NewUserdataIso` by 1.5.0 no longer matches a deploy of this version (the run stops before the ESXi login). Build
  it again, or pass `-CpuYield DEFAULT` to reproduce the 1.5.0 userdata.

## [1.5.0] - 2026-12-09

ESXi deploy from a Linux runner, and a pre-built userdata ISO for runners without an ISO tool. Validated end to end
from Ubuntu 26.04 (PowerShell 7.7, PowerCLI 13.5.2, `xorriso`) against ESXi 8.0.3 with 14.1-73.58; Windows runs
unchanged.

### Added
- `Deploy-NsVpx.ps1` on Linux: the userdata ISO is built with `xorriso` / `genisoimage` / `mkisofs` when not on
  Windows (Windows keeps IMAPI2); the run checks for a tool before the ESXi login. Local work paths are OS-neutral.
  Validated from a Linux runner (Ubuntu 26.04, pwsh 7.7, PowerCLI 13.5.2, `xorriso`) against ESXi 8.0.3 with
  14.1-73.58: datastore copy, `Import-VApp`, ISO, first boot with the LF-only userdata, NITRO first login (with the
  TLS fix below). Same userdata SHA-256 as on Windows for the same values.
- `-NewUserdataIso <file>`: builds only the userdata ISO + `<file>.sha256` (SHA-256 of the userdata text and of the
  ISO) from the userdata parameters, without ESXi or secrets. `-UserdataIso <file>`: the deploy takes that ISO instead
  of building one and stops before the ESXi login unless both hashes match this run's userdata - for runners without
  an ISO tool. The ISO does not depend on the firmware build.

### Fixed
- Linux runner: the first NITRO contact with a fresh VPX failed in the TLS handshake (`AuthenticateAsClient`). A
  fresh VPX's management HTTPS offers only RSA key exchange (AES-GCM / AES-CBC, no ECDHE, no TLS 1.3), and .NET on
  Linux allows only forward-secret suites by default; Windows SChannel accepts RSA key exchange. On Linux the
  connections to the NetScaler and the ESXi key check now add `TLS_RSA_WITH_AES_256/128_GCM_*` to the default
  suites (own `CipherSuitesPolicy`, this process only). Windows and macOS keep the OS default. The NITRO client uses
  `SocketsHttpHandler`; the helper type is now `NsVpxDeploy.Tls`.

### Changed
- The userdata text now has LF line endings only (before: CRLF from the script file mixed with LF). Same lines, same
  content; the first boot reads it (validated 14.1-73.58).
- docs/vmware.md: the NITRO upload of `las_key_pair` (`644`) is accepted by the apply (validated 14.1-73.58).
- docs/vmware.md "Rebuild with the same identity": a full system backup is no longer required for an offline LAS
  activation. Validated on 14.1-73.58: a new VM with the same MAC on 0/1 and BIOS UUID (`-BiosUuid`, even on another
  ESXi host) gets the activation back from the old `/nsconfig/license/las_key_pair/` + the activation file, `apply ns
  laslicense -fixedBandwidth` and a warm reboot. New step-by-step (ssh), the full backup is now optional (old config
  only). Note on the NITRO upload route (`644` file mode). Help text and the LPEID hint of `Deploy-NsVpx.ps1` match.

## [1.4.0] - 2026-12-07

Unattended ESXi deploy: no password prompt when an orchestrator passes the credentials. Covered by offline checks of
the credential handling and the netscaler-nitro pass-through; the next lab deploy validates it end to end.

### Added
- `Deploy-NsVpx.ps1`: unattended credentials. `-EsxCredential` (`[pscredential]`), `-NsrootPassword` and
  `-RpcPassword` (`[securestring]`) replace the matching prompts, e.g. for an orchestrator that reads a vault.
  Whatever is not given is prompted as before. An empty value, or a new nsroot password equal to the image default,
  stops the run before the VM is created. `-NsrootPassword` is the current password for `-InitNsroot` (existing VPX:
  login only, no change) and the LAS modes.

### Changed
- The image's default nsroot password is no longer prompted: it is the public factory default `nsroot` of every
  VPX image (`Deploy-NsVpx.ps1` deploy and `-InitNsroot -FirstLogin`, `kvm/ns-init.sh --first-login`).
  `-NsrootDefaultPassword` / a `default` file in `--secrets-dir` still override it for an image that differs.

## [1.3.0] - 2026-11-30

KVM deploy without Windows. Validated on NetScaler 14.1-73.49 (libvirt on Ubuntu).

### Added
- `kvm/ns-init.sh`: NITRO bootstrap from Linux (POSIX sh, `curl`, `jq`, `openssl`). It does the same steps as
  `-InitNsroot [-FirstLogin]`: management key pinned on first contact (or checked with `--pin`), forced nsroot change,
  optional RPC node password, CallHome + MBF off, save.
  - Secrets come from masked prompts or `--secrets-dir`, never from a command line. Request bodies are built from
    stdin, and the session token goes to curl in a 0600 config file in a private temp folder.
  - Without `--first-login` the new password is optional, so a bootstrap that stopped after the password change can
    be finished.
- `vpx-create.sh INIT=1` (+ `SECRETS_DIR`): create, bootstrap and ISO cleanup in one command. The ISO is kept if the
  bootstrap fails.

## [1.2.0] - 2026-11-30

KVM deployment. Validated on NetScaler 14.1-73.49 (libvirt on Ubuntu, VPX on a Linux bridge).

### Added
- `kvm/vpx-create.sh`: creates a VPX on a KVM host from the Citrix KVM bundle. It puts a qcow2 overlay on the
  read-only base, writes a first-boot userdata ISO (NSIP, route, host name, SNIP, DNS, NTP, `cpuyield`) and adds
  virtio NIC(s) on a bridged libvirt network. It stops on an existing VM or disk, a missing network or an address
  that already answers. `--cleanup` ejects and deletes the ISO afterwards, the same way as the ESXi `-Cleanup`.
- `Deploy-NsVpx.ps1 -InitNsroot -FirstLogin`: NITRO step for a fresh VPX that was not deployed by this script (e.g. on
  KVM). Same as the ESXi deploy: management key pinned on first contact, forced nsroot change with the image's
  default password, CallHome + MBF off, save.
- docs/kvm.md.

### Documentation
- README: KVM section with the commands and requirements.
- docs/vmware.md "Rebuild with the same identity": an offline LAS activation does not survive an ESXi -> KVM move
  (HMAC mismatch, platform ID 450010 vs 450070), even with the same MACs, SMBIOS UUID/serial and a full system
  backup. Path: new request on the KVM VPX.

## [1.1.0] - 2026-10-31

Rebuild a VPX with the old VM's identity, and offline LAS activation (Fixed Bandwidth subscription) over NITRO.
Validated on NetScaler 14.1 builds 73.46 and 73.49 on a standalone ESXi host, including a full rebuild under another
VM name that kept its offline license.

### Added
- `-BiosUuid`: SMBIOS UUID of the new VM (vSphere API, `uuid.action = keep`), refused if another VM still has it.
  Together with `-MacAddress` a rebuilt VM keeps the identity an offline LAS license depends on.
- `-ShowIdentity -VmName`: prints MACs and BIOS UUID of an existing VM as ready-made rebuild parameters.
- `-LasRequest`: offline LAS activation request via NITRO (`show ns licenseactivationdata`, optional
  `-UseHostname`), downloaded from `/nsconfig/license`; shows host name, identifier and build from the request.
- `-LasActivate -ActivationFile`: uploads the Citrix Cloud activation file and applies it
  (`apply ns laslicense -fixedBandwidth`); `-Reboot` saves, warm-reboots and shows the licensing mode.
- `-NsPinnedPublicKey` for the LAS modes (otherwise pinned on first contact with a warning).
- docs/vmware.md: "Offline LAS activation" and "Rebuild with the same identity" (what a rebuild needs to keep an
  offline activation: same MAC on 0/1, same BIOS UUID, full system backup restored, warm reboot from the CLI).

## [1.0.0] - 2026-10-22

First release: unattended NetScaler VPX deployment on a standalone VMware ESXi host (no vCenter, no console clicks).
Validated on NetScaler 14.1 build 73.46 with E1000 and VMXNET3, 1 and 2 NICs.

### Added
- `vmware/Deploy-NsVpx.ps1` (PowerShell 7.2+, Windows, VMware PowerCLI), standalone - no other file needed:
  - OVF import from a datastore (thin), vCPU / memory, `-NicCount` and `-NicType E1000|Vmxnet3`, optional static
    MACs (`-MacAddress`, also outside the VMware manual range via `.vmx`)
  - first-boot **userdata ISO**: NSIP, mask, default route, host name, optional SNIP, DNS, NTP and extra CLI lines
    (`-ExtraConfig`); lines containing `password` are refused - no secrets in the ISO
  - management certificate key **pinned on first contact** (printed as `sha256//...`), forced nsroot password change
    via NITRO (first contact retried while NITRO starts), optional RPC node password, CallHome and MAC-based
    forwarding switched off (the userdata `disable` lines do not stick on 14.1), config saved
  - userdata ISO **removed automatically** after a successful run; kept for diagnosis on failure, with `-SkipNsroot`
    and with `-KeepIso` (the run prints the `-Cleanup` command)
  - `-EsxPinnedPublicKey`: ESXi host key checked before connecting (PowerCLI itself cannot pin)
  - `-WhatIf` dry run (checks, OVF present, userdata), `-ListOvf`, `-Cleanup`, `-InitNsroot` (password step only,
    against a running VPX)
  - all passwords prompted masked at the start; nothing on disk, in the ISO or on a command line
- `docs/vmware.md`: requirements, what the script does, usage, parameters, notes, screenshots, next steps
  (default SSL profile, HTTPS-only management, CA-signed management certificate)

[1.6.0]: https://github.com/bensplittgerber/netscaler-vpx-deploy/releases/tag/v1.6.0
[1.5.0]: https://github.com/bensplittgerber/netscaler-vpx-deploy/releases/tag/v1.5.0
[1.4.0]: https://github.com/bensplittgerber/netscaler-vpx-deploy/releases/tag/v1.4.0
[1.3.0]: https://github.com/bensplittgerber/netscaler-vpx-deploy/releases/tag/v1.3.0
[1.2.0]: https://github.com/bensplittgerber/netscaler-vpx-deploy/releases/tag/v1.2.0
[1.1.0]: https://github.com/bensplittgerber/netscaler-vpx-deploy/releases/tag/v1.1.0
[1.0.0]: https://github.com/bensplittgerber/netscaler-vpx-deploy/releases/tag/v1.0.0
