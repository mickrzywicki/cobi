# shellcheck shell=bash
# doctor and version.

cmd_version() { echo "cobi $(git -C "$R" describe --tags --always --dirty 2>/dev/null || echo unknown)"; }

# Read-only check of everything cobi needs on this machine; prints how to fix what is missing.
cmd_doctor() {
  local bad=0 c fwd
  probe() {   # label, fix, command...
    local label=$1 fix=$2; shift 2
    if "$@" >/dev/null 2>&1; then echo "  ok    $label"; else echo "  FAIL  $label"; echo "        -> $fix"; bad=1; fi
  }
  for c in git jq tmux column notify-send; do
    probe "$c" "sudo apt install git jq tmux bsdextrautils libnotify-bin" command -v "$c"
  done
  probe "projects directory $PROJECTS" "create it, or set COBI_PROJECTS" test -d "$PROJECTS"
  probe "Claude login on this machine" "run claude once and log in (Pro/Max account)" test -s "$HOME/.claude/.credentials.json"
  probe "coi" "install coi (README, step 2)" command -v coi
  probe "Incus access" "log out and back in after installing coi; needs the incus-admin group" incus info
  probe "coi image" "coi build" sh -c 'incus image list coi-default -f csv | grep -q .'
  image_check
  probe "sudo rule for nft (network allowlist)" "run the coi installer again and accept the nft rule" sudo -n nft list tables
  # Docker's FORWARD drop cuts containers off from the network: Claude then hangs at 0 tokens.
  fwd=$(sudo -n nft list table ip filter 2>/dev/null || true)
  if [[ $fwd == *"hook forward"*"policy drop"* ]]; then
    probe "network of Incus containers next to Docker" "README, \"Docker on the same machine\"" test "${fwd/iifname \"incusbr0\"/}" != "$fwd"
  fi
  if (( bad )); then echo "not ready: fix the above, then run cobi doctor again"; else echo "ready: cd into a project and run cobi new <id>"; fi
  return "$bad"
}
