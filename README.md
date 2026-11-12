# netscaler-vpx-deploy

Unattended deployment of a NetScaler VPX on a hypervisor, without console clicks: import the image, set the
management network at first boot, change the forced nsroot password and switch off what a fresh VPX should not
run. Secrets are prompted masked and never written to disk, the ISO or a command line.

| Hypervisor | Script | Status |
|---|---|---|
| VMware ESXi (standalone host, no vCenter) | [`vmware/Deploy-NsVpx.ps1`](vmware/Deploy-NsVpx.ps1) | validated on 14.1 builds 73.46 and 73.49 |
| KVM (libvirt) | - | lab-tested on 14.1-73.49 (see [KVM](#kvm)), script not published yet |

## VMware ESXi

```powershell
Install-Module VCF.PowerCLI -Scope CurrentUser        # once

./vmware/Deploy-NsVpx.ps1 -EsxHost esx01.example.org -ListOvf
./vmware/Deploy-NsVpx.ps1 -EsxHost esx01.example.org -OvfPath '[datastore1] iso/NSVPX-ESX-14.1-xx.xx_nc_64.ovf' `
    -VmName ns01 -Datastore datastore1 -Nsip 192.0.2.10 -Gateway 192.0.2.1 -DnsServer 192.0.2.53 `
    -NtpServer 192.0.2.123 -NicType Vmxnet3 -NoProxy -WhatIf     # then the same line without -WhatIf
```

The userdata ISO is removed at the end of a successful run; after a failure it is kept for diagnosis and the run
prints the `-Cleanup` command.

What it does, all parameters, notes and screenshots: [docs/vmware.md](docs/vmware.md).

![First boot: ESXi console and the deploy script waiting for the NSIP](docs/images/vmware-2-first-boot.png)

In short:
- OVF import with PowerCLI (thin), vCPU / memory / NIC count and type (E1000 or VMXNET3), optional static MACs
- first-boot **userdata ISO** (NSIP, route, host name, SNIP, DNS, NTP, extra CLI lines) - no secrets in it
- management certificate key **pinned on first contact**, forced nsroot change via NITRO, CallHome and
  MAC-based forwarding switched off (the userdata `disable` lines do not stick on 14.1), config saved
- userdata ISO removed automatically after success (kept on failure, `-SkipNsroot`, `-KeepIso`)
- optional ESXi host key check (`-EsxPinnedPublicKey`), dry run (`-WhatIf`), manual ISO cleanup (`-Cleanup`)
- rebuild with the old VM's identity (`-ShowIdentity`, `-MacAddress`, `-BiosUuid`) and **offline LAS activation**
  over NITRO (`-LasRequest`, `-LasActivate`) - see [docs/vmware.md](docs/vmware.md)

## KVM

The KVM path has been tested in a lab with libvirt and NetScaler 14.1-73.49, but the script is not in this repository
yet. Lab results so far:
- The same first-boot **userdata ISO** works on KVM: a file named exactly `userdata`, attached as an IDE CD-ROM, with
  a virtio disk and a virtio NIC on a Linux bridge. NSIP, route and host name are applied at the first boot.
- `set ns vpxparam -cpuyield YES` in the userdata sticks (needed when the host also runs other workloads). A
  `restore system backup` sets it back to DEFAULT.
- The userdata ISO is removed in the same way as on ESXi. A running VM gets an eject and keeps the empty IDE drive,
  because IDE cannot be hot-unplugged. A VM that is off loses the drive.
- An offline LAS activation does **not** move from ESXi to KVM, see
  [Rebuild with the same identity](docs/vmware.md#rebuild-with-the-same-identity-keeps-an-offline-las-license).

## Day 2: firmware upgrade

Upgrading a deployed VPX (or any NetScaler) to a new build is in
[netscaler-nitro](https://github.com/bensplittgerber/netscaler-nitro):
[`Update-NsFirmware.ps1`](https://github.com/bensplittgerber/netscaler-nitro/blob/main/scripts/Update-NsFirmware.ps1)
uploads the build, takes a backup, runs the pre-check, installs, reboots and verifies the new build over NITRO,
using the same pinned management key as the deploy. HA pairs: secondary first, then failover. Tested on VPX on
ESXi and KVM (14.1-73.49 -> 73.58), see
[docs/firmware-upgrade.md](https://github.com/bensplittgerber/netscaler-nitro/blob/main/docs/firmware-upgrade.md).

## Requirements

Windows, PowerShell 7.2+, VMware PowerCLI, the VPX OVF package on a datastore of the host, HTTPS to the ESXi host and
to the new NSIP.

## License

[MIT](LICENSE)
