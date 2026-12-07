#!/bin/sh
# NITRO bootstrap of a VPX from Linux - the same steps as Deploy-NsVpx.ps1 -InitNsroot [-FirstLogin], no Windows:
#   1. waits for 443, pins the management key on first contact (or checks --pin)
#   2. nsroot password: fresh VPX (--first-login) = login with the image's default password + new_password (forced
#      change); existing VPX = login with the current password + set system user nsroot
#   3. optional RPC node password, disable ns feature CH, disable ns mode MBF, save ns config
# Prints the pin (sha256//...) for the next NITRO tools.
#
#   sh ns-init.sh [--first-login] [--secrets-dir DIR] [--pin sha256//...] [--pin-out FILE] [--rpc] <nsip>
#   sh ns-init.sh --first-login 192.0.2.10                        masked prompts
#   sh ns-init.sh --first-login --secrets-dir /run/user/1000/ns 192.0.2.10
#
# Secrets: masked prompts on the terminal, or files in --secrets-dir (no access for group/others):
#   current (existing VPX), new, rpc (only with --rpc), optional default (--first-login; without it the public factory
#   default 'nsroot' is used, never prompted). One value per file.
#   Without --first-login the new password is optional (Enter / no file 'new' = keep it): then only RPC, CH/MBF, save
#   run - e.g. to finish a bootstrap that stopped after the password change.
# Never on a command line: request bodies are built by jq from stdin and piped into curl; the session token goes to
# curl in a 0600 config file in a private temp folder that is removed on exit.
# Env: WAIT (seconds to wait for 443, 900), DISABLE_FEATURE (CH), DISABLE_MODE (MBF); empty = leave as is.
# Needs curl, jq, openssl.
set -eu
umask 077

FIRST=0; DIR=""; PIN=""; PINOUT=""; RPC=0
while [ $# -gt 1 ]; do
  case $1 in
    --first-login) FIRST=1 ;;
    --secrets-dir) DIR=$2; shift ;;
    --pin) PIN=$2; shift ;;
    --pin-out) PINOUT=$2; shift ;;
    --rpc) RPC=1 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
NSIP=${1:?usage: ns-init.sh [--first-login] [--secrets-dir DIR] [--pin sha256//...] [--pin-out FILE] [--rpc] <nsip>}
WAIT=${WAIT:-900}
DISABLE_FEATURE=${DISABLE_FEATURE-CH}
DISABLE_MODE=${DISABLE_MODE-MBF}
BASE=https://$NSIP/nitro/v1/config
for c in curl jq openssl; do command -v $c >/dev/null || { echo "$c missing" >&2; exit 1; }; done

W=$(mktemp -d "${XDG_RUNTIME_DIR:-/dev/shm}/ns-init.XXXXXX")
cleanup() { stty echo 2>/dev/null </dev/tty || true; rm -rf "$W"; }
trap cleanup EXIT
trap 'exit 130' INT TERM

die() { echo "ns-init: $*" >&2; exit 1; }
ok() { echo "  [OK]      $*"; }

# --- secrets ----------------------------------------------------------------------------------------------------
if [ -n "$DIR" ]; then
  [ -d "$DIR" ] || die "$DIR is not a directory"
  [ -z "$(find "$DIR" -maxdepth 1 -perm /077 2>/dev/null)" ] || die "$DIR or a file in it is readable by group/others"
fi
ask() {  # ask <prompt> -> value on stdout, masked, from the terminal
  printf '%s: ' "$1" >/dev/tty
  stty -echo </dev/tty
  IFS= read -r v </dev/tty || v=""
  stty echo </dev/tty
  printf '\n' >/dev/tty
  printf '%s' "$v"
}
secret() {  # secret <file> <prompt> [confirm]
  if [ -n "$DIR" ]; then
    [ -s "$DIR/$1" ] || die "$DIR/$1 missing or empty"
    v=$(cat "$DIR/$1")
  else
    while :; do
      v=$(ask "$2")
      [ -n "$v" ] || { [ "${4:-}" = optional ] && break; echo "empty - again" >/dev/tty; continue; }
      [ "${3:-}" = confirm ] || break
      [ "$v" = "$(ask "$2 (again)")" ] && break
      echo "passwords don't match - again" >/dev/tty
    done
  fi
  case $v in *"
"*) die "$1: value contains a line break" ;; esac
  printf '%s' "$v"
}
if [ $FIRST = 1 ]; then
  # factory default of every VPX image: the public value 'nsroot' - no prompt; a file 'default' overrides it
  if [ -n "$DIR" ] && [ -s "$DIR/default" ]; then CUR=$(secret default 'nsroot DEFAULT password of the image'); else CUR=nsroot; fi
  NEW=$(secret new 'new nsroot password' confirm)
  [ "$NEW" != "$CUR" ] || die "the new nsroot password equals the image default"
else
  # existing VPX: the new password is optional (empty / no file = keep the current one, only CH/MBF/save)
  CUR=$(secret current 'current nsroot password')
  NEW=""
  if [ -z "$DIR" ] || [ -s "$DIR/new" ]; then
    NEW=$(secret new 'new nsroot password (Enter = keep the current one)' confirm optional)
  fi
fi
RPCPW=""
[ $RPC = 1 ] && RPCPW=$(secret rpc 'RPC node password (the SAME on both HA nodes)' confirm)

# --- pin --------------------------------------------------------------------------------------------------------
getpin() {
  openssl s_client -connect "$NSIP:443" </dev/null 2>/dev/null | openssl x509 -pubkey -noout 2>/dev/null |
    openssl pkey -pubin -outform der 2>/dev/null | openssl dgst -sha256 -binary | openssl enc -base64
}
end=$(( $(date +%s) + WAIT ))
echo "waiting for https://$NSIP (up to $WAIT s) ..."
while :; do
  p=$(getpin || true)
  # an empty DER input still hashes: that is the sha256 of nothing, not a key
  [ -n "$p" ] && [ "$p" != "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=" ] && break
  [ "$(date +%s)" -lt "$end" ] || die "$NSIP:443 not reachable after $WAIT s"
  sleep 15
done
if [ -n "$PIN" ]; then
  [ "sha256//$p" = "$PIN" ] || die "$NSIP presents key sha256//$p, expected $PIN - stopped"
else
  PIN="sha256//$p"
  echo "management certificate pin (first contact): $PIN"
fi
[ -n "$PINOUT" ] && printf '%s\n' "$PIN" > "$PINOUT"

# --- NITRO ------------------------------------------------------------------------------------------------------
# nitro <METHOD> <resource[?query]>  (body on stdin, or none) -> HTTP code on stdout, body in $W/resp
nitro() {
  if [ -f "$W/auth" ]; then set -- "$@" -K "$W/auth"; fi
  m=$1; r=$2; shift 2
  if [ "$m" = GET ] || [ "$m" = DELETE ]; then d=""; else d="--data-binary @-"; fi
  # shellcheck disable=SC2086
  curl -sS -k --pinnedpubkey "$PIN" --max-time 60 -X "$m" -H 'Content-Type: application/json' $d \
    -o "$W/resp" -w '%{http_code}' "$@" "$BASE/$r"
}
err() { [ -s "$W/resp" ] || { echo '(empty body)'; return; }; jq -r '"\(.errorcode) \(.message)"' "$W/resp" 2>/dev/null || cat "$W/resp"; }
step() {  # step <label> <METHOD> <resource> (body on stdin)
  lbl=$1; shift
  code=$(nitro "$@") || die "$lbl: connection failed"
  # actions (disable, save) answer HTTP 200 with an empty body = success
  ec=0
  [ -s "$W/resp" ] && ec=$(jq -r '.errorcode // 0' "$W/resp" 2>/dev/null || echo invalid)
  [ "$ec" = 0 ] && [ "$code" -lt 300 ] || die "$lbl: HTTP $code $(err)"
  ok "$lbl"
}
login() {  # login <password>  (sets the session token)
  rm -f "$W/auth"
  code=$(printf '%s\n' "$1" | jq -Rn '{login: {username: "nsroot", password: input}}' | nitro POST login) ||
    die "login: connection failed"
  sid=$(jq -r '.sessionid // empty' "$W/resp" 2>/dev/null || true)
  [ -n "$sid" ] || die "login as nsroot failed: HTTP $code $(err)"
  printf 'header = "Cookie: NITRO_AUTH_TOKEN=%s"\n' "$sid" > "$W/auth"
}
logout() { printf '{"logout":{}}' | nitro POST logout >/dev/null 2>&1 || true; rm -f "$W/auth"; }

if [ $FIRST = 1 ]; then
  # NITRO can lag behind 443 on the first boot -> retry connection errors and 5xx until the deadline
  while :; do
    code=$(printf '%s\n%s\n' "$CUR" "$NEW" |
      jq -Rn '{login: {username: "nsroot", password: input, new_password: input}}' | nitro POST login) || code=000
    sid=$(jq -r '.sessionid // empty' "$W/resp" 2>/dev/null || true)
    [ -n "$sid" ] && break
    if [ "$code" != 000 ] && [ "$code" -lt 500 ]; then die "nsroot password change failed: HTTP $code $(err)"; fi
    [ "$(date +%s)" -lt "$end" ] || die "NITRO on $NSIP not ready: HTTP $code"
    echo "  NITRO not ready (HTTP $code) - retry in 15 s"
    sleep 15
  done
  printf 'header = "Cookie: NITRO_AUTH_TOKEN=%s"\n' "$sid" > "$W/auth"
  ok "nsroot password changed"
  logout
elif [ -n "$NEW" ]; then
  login "$CUR"
  printf '%s\n' "$NEW" | jq -Rn '{systemuser: {username: "nsroot", password: input}}' |
    step 'set system user nsroot (new password)' PUT systemuser
  logout
else
  NEW=$CUR
fi

echo "Connecting to https://$NSIP as nsroot (pinned $PIN)..."
login "$NEW"     # proves the new password
if [ -n "$RPCPW" ]; then
  printf '%s\n' "$RPCPW" | jq -Rn --arg ip "$NSIP" '{nsrpcnode: {ipaddress: $ip, password: input, secure: "YES"}}' |
    step "set ns rpcNode $NSIP -secure YES" PUT nsrpcnode
fi
# `disable ns feature/mode` in the first-boot userdata does not stick on 14.1 -> switch them off here
if [ -n "$DISABLE_FEATURE" ]; then
  jq -n --arg f "$DISABLE_FEATURE" '{nsfeature: {feature: ($f | split(" "))}}' |
    step "disable ns feature $DISABLE_FEATURE" POST 'nsfeature?action=disable'
fi
if [ -n "$DISABLE_MODE" ]; then
  jq -n --arg m "$DISABLE_MODE" '{nsmode: {mode: ($m | split(" "))}}' |
    step "disable ns mode $DISABLE_MODE" POST 'nsmode?action=disable'
fi
printf '{"nsconfig":{}}' | step 'save ns config' POST 'nsconfig?action=save'
logout
echo "Done. Management key pin for the next NITRO tools: $PIN"
