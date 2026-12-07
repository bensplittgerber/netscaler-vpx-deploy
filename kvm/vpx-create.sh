#!/bin/sh
# Creates a NetScaler VPX on a KVM host (libvirt), run as root on the host. Disk = qcow2 overlay on the read-only
# base image from the Citrix KVM bundle; NSIP / route / host name / SNIP / DNS / NTP via the preboot userdata ISO
# (NetScaler docs: "Apply NetScaler VPX configurations at the first boot ... on KVM"). No secrets in the ISO.
# The nsroot password change (forced at the first login), CallHome / MBF off and the save run afterwards from
# Windows over NITRO:  ./vmware/Deploy-NsVpx.ps1 -InitNsroot -FirstLogin -Nsip <nsip>
#
#   sudo sh vpx-create.sh <name> <nsip> <gateway> [mask]
#   sudo SNIP=192.0.2.11 DNS=192.0.2.53 NTP=192.0.2.123 NET=lan BASE=/var/lib/libvirt/images/base/NSVPX-KVM-14.1-xx.xx_nc_64.qcow2 \
#        sh vpx-create.sh ns01 192.0.2.10 192.0.2.1
#   sudo sh vpx-create.sh --cleanup <name>   after the password change: eject the userdata ISO (running VM: the empty
#                                            IDE drive stays, IDE cannot be hot-unplugged; VM off: drive removed),
#                                            then delete the ISO
# Env:
#   BASE     base qcow2 of the Citrix KVM bundle (required)
#   NET      libvirt network for the NIC(s), bridged to the LAN (default: lan)
#   NICS     number of virtio NICs (1; 0/1 = management, 1/1, ...)
#   MEM      MiB (4096)   VCPU (2)   IMG  image folder (/var/lib/libvirt/images)
#   SNIP     SNIP address (same mask)   DNS / NTP  space-separated servers (NTP also enables ntp sync)
#   HOST     host name (default: <name>)
#   CPUYIELD YES (default) = the packet engine yields idle CPU to the host; NO = VPX default (spins one vCPU at 100 %)
#   INIT     1 = after the create run ns-init.sh --first-login (Linux NITRO bootstrap, no Windows), then --cleanup;
#            SECRETS_DIR = its --secrets-dir (file new; image default nsroot), else masked prompts
#   Full deploy in one command:  sudo INIT=1 BASE=... NET=lan sh vpx-create.sh ns01 192.0.2.10 192.0.2.1
# The VM is created without autostart (virsh autostart <name> to enable).
set -eu
IMG=${IMG:-/var/lib/libvirt/images}
V="virsh -c qemu:///system"

if [ "${1:-}" = --cleanup ]; then
  NAME=${2:?usage: vpx-create.sh --cleanup <name>}
  ISO=$IMG/$NAME-userdata.iso
  T=$($V domblklist "$NAME" --details | awk -v iso="$ISO" '$2=="cdrom" && $4==iso {print $3}')
  if [ -n "$T" ]; then
    if [ "$($V domstate "$NAME")" = running ]; then
      # --force overrides a tray locked by the guest (FreeBSD)
      $V change-media "$NAME" "$T" --eject --live --config --force
      echo "ISO ejected ($T, empty CD drive stays)"
    else
      $V detach-disk "$NAME" "$T" --config
      echo "CD drive $T removed"
    fi
  else
    echo "$ISO not attached to $NAME"
  fi
  [ -f "$ISO" ] && rm -f "$ISO" && echo "$ISO deleted"
  $V domblklist "$NAME"
  exit 0
fi

NAME=${1:?usage: vpx-create.sh <name> <nsip> <gateway> [mask]}
NSIP=${2:?nsip}
GW=${3:?gateway}
MASK=${4:-255.255.255.0}
BASE=${BASE:?set BASE to the base qcow2 of the Citrix KVM bundle}
NET=${NET:-lan}
NICS=${NICS:-1}
MEM=${MEM:-4096}
VCPU=${VCPU:-2}
HOST=${HOST:-$NAME}
CPUYIELD=${CPUYIELD:-YES}
DISK=$IMG/$NAME.qcow2
ISO=$IMG/$NAME-userdata.iso

for c in virt-install qemu-img xorriso; do command -v $c >/dev/null || { echo "$c missing"; exit 1; }; done
[ -r "$BASE" ] || { echo "$BASE not readable"; exit 1; }
$V net-info "$NET" >/dev/null 2>&1 || { echo "libvirt network $NET not found ($V net-list --all)"; exit 1; }
$V dominfo "$NAME" >/dev/null 2>&1 && { echo "VM $NAME exists"; exit 1; }
[ -e "$DISK" ] && { echo "$DISK exists"; exit 1; }
for ip in $NSIP ${SNIP:-}; do
  ping -c1 -W1 "$ip" >/dev/null 2>&1 && { echo "$ip answers ping - address in use"; exit 1; }
done

CFG="add route 0.0.0.0 0.0.0.0 $GW
set ns hostName $HOST"
[ -n "${SNIP:-}" ] && CFG="$CFG
add ns ip $SNIP $MASK -type SNIP"
for d in ${DNS:-}; do CFG="$CFG
add dns nameServer $d"; done
for n in ${NTP:-}; do CFG="$CFG
add ntp server $n"; done
[ -n "${NTP:-}" ] && CFG="$CFG
enable ntp sync"
[ "$CPUYIELD" = YES ] && CFG="$CFG
set ns vpxparam -cpuyield YES"

TMP=$(mktemp -d)
{
  echo '<NS-PRE-BOOT-CONFIG>'
  echo '  <NS-CONFIG>'
  echo "$CFG" | sed 's/^/    /'
  echo '  </NS-CONFIG>'
  echo '  <NS-BOOTSTRAP>'
  echo '    <SKIP-DEFAULT-BOOTSTRAP>YES</SKIP-DEFAULT-BOOTSTRAP>'
  echo '    <NEW-BOOTSTRAP-SEQUENCE>YES</NEW-BOOTSTRAP-SEQUENCE>'
  echo '    <MGMT-INTERFACE-CONFIG>'
  echo '      <INTERFACE-NUM>eth0</INTERFACE-NUM>'
  echo "      <IP>$NSIP</IP>"
  echo "      <SUBNET-MASK>$MASK</SUBNET-MASK>"
  echo '    </MGMT-INTERFACE-CONFIG>'
  echo '  </NS-BOOTSTRAP>'
  echo '</NS-PRE-BOOT-CONFIG>'
} > "$TMP/userdata"
echo "userdata:"; cat "$TMP/userdata"
xorriso -as mkisofs -quiet -V USERDATA -o "$ISO" "$TMP/userdata"
rm -rf "$TMP"

NETARGS=""
i=0; while [ $i -lt "$NICS" ]; do NETARGS="$NETARGS --network network=$NET,model=virtio"; i=$((i + 1)); done

qemu-img create -q -f qcow2 -F qcow2 -b "$BASE" "$DISK"
# machine 'pc' as in the Citrix template; host CPU model; IDE CD-ROM for the userdata; console via VNC on localhost
# shellcheck disable=SC2086
virt-install --connect qemu:///system \
  --name "$NAME" --memory "$MEM" --vcpus "$VCPU" --cpu host-passthrough \
  --machine pc --osinfo freebsd12.3 \
  --import --boot hd \
  --disk path="$DISK",format=qcow2,bus=virtio \
  --disk path="$ISO",device=cdrom,bus=ide,readonly=on \
  $NETARGS \
  --graphics vnc,listen=127.0.0.1 --serial pty --console pty \
  --noautoconsole
$V autostart --disable "$NAME" >/dev/null
$V domiflist "$NAME"
if [ "${INIT:-0}" = 1 ]; then
  # the userdata ISO is removed only after a successful bootstrap (kept for diagnosis otherwise)
  sh "$(dirname "$0")/ns-init.sh" --first-login ${SECRETS_DIR:+--secrets-dir "$SECRETS_DIR"} "$NSIP" ||
    { echo "bootstrap failed - ISO kept. Retry: sh $(dirname "$0")/ns-init.sh --first-login $NSIP; then: sudo sh $0 --cleanup $NAME"; exit 1; }
  exec sh "$0" --cleanup "$NAME"
fi
echo "console: virsh console $NAME (Ctrl+] to leave). NSIP answers after ~1-2 min, then on Linux"
echo "  sh $(dirname "$0")/ns-init.sh --first-login $NSIP"
echo "or on Windows:"
echo "  ./vmware/Deploy-NsVpx.ps1 -InitNsroot -FirstLogin -Nsip $NSIP"
echo "then: sudo sh $0 --cleanup $NAME"
