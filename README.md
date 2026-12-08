# netscaler-vpx-deploy

Unattended deployment of a NetScaler VPX on a hypervisor, without console clicks: import the image, set the
management network at first boot, change the forced nsroot password and switch off what a fresh VPX should not
run. Secrets are prompted masked and never written to disk, the ISO or a command line.

| Hypervisor | Script | Status |
|---|---|---|
| VMware ESXi (standalone host, no vCenter) | [`vmware/Deploy-NsVpx.ps1`](vmware/Deploy-NsVpx.ps1) | validated on 14.1 builds 73.46 and 73.49; Linux runner full deploy validated on 14.1-73.58 |
| KVM (libvirt) | [`kvm/vpx-create.sh`](kvm/vpx-create.sh) + [`kvm/ns-init.sh`](kvm/ns-init.sh) (Linux only) or `Deploy-NsVpx.ps1 -InitNsroot -FirstLogin` | validated on 14.1-73.49 |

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

```sh
# KVM host, Linux only, one command: VM + userdata ISO (NSIP, route, host name, SNIP, DNS, NTP, cpuyield),
# masked prompts, pinned NITRO, forced nsroot change, CallHome + MBF off, save, userdata ISO removed
sudo INIT=1 BASE=/var/lib/libvirt/images/base/NSVPX-KVM-14.1-xx.xx_nc_64.qcow2 NET=lan \
     SNIP=192.0.2.11 DNS=192.0.2.53 NTP=192.0.2.123 sh kvm/vpx-create.sh ns01 192.0.2.10 192.0.2.1
```

Without `INIT=1` the NITRO step runs separately: `sh kvm/ns-init.sh --first-login 192.0.2.10` (Linux) or
`./vmware/Deploy-NsVpx.ps1 -InitNsroot -FirstLogin -Nsip 192.0.2.10` (Windows), then
`sudo sh kvm/vpx-create.sh --cleanup ns01`.

qcow2 overlay on the read-only base image of the Citrix KVM bundle, virtio disk and NIC(s) on a bridged libvirt
network, no secrets in the ISO. All settings and notes: [docs/kvm.md](docs/kvm.md). An offline LAS activation does
**not** move from ESXi to KVM, see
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

- ESXi: PowerShell 7.2+ on Windows or Linux (Linux: `xorriso` / `genisoimage`, or a pre-built userdata ISO), VMware PowerCLI, the VPX OVF package on a datastore of the host, HTTPS to the ESXi
  host and to the new NSIP.
- KVM: libvirt, `virtinst`, `qemu-utils` and `xorriso` on the host, a bridged libvirt network, the Citrix KVM bundle;
  for the NITRO step `curl`, `jq`, `openssl` (Linux) or PowerShell 7.2+ (Windows, no PowerCLI) and HTTPS to the NSIP.

## External orchestration

The VMware deploy path remains a standalone PowerShell 7 / PowerCLI tool, with the KVM path using its own native Linux tooling. A full Linux-runner ESXi deployment was validated on 2026-12-08 (Ubuntu 26.04, PowerCLI 13.5.2, ESXi 8.0.3, VPX 14.1-73.58); see [VMware details](docs/vmware.md) and [validation commit](https://github.com/bensplittgerber/netscaler-vpx-deploy/commit/725a5972b7e2eb10d3522038d72a9fd9e3c445a5). This does not establish vCenter or complete downstream site orchestration compatibility.

External CI, Ansible, Terraform orchestration or an MCP may consume the existing documented interfaces; none is a required dependency. Preserve the userdata/hash checks, no-secrets ISO, credential objects, management TLS trust/pinning and cleanup behavior. Optional structured adapter/results and isolated runner integration are future evaluation, not implemented features. Do not expose arbitrary command execution or weaken the existing trust model. Keep VMware and KVM engines independently usable.

## License

[MIT](LICENSE)
