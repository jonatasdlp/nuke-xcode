#!/usr/bin/env bash
set -Eeuo pipefail

# Nuke Xcode (with feedback, confirmations, and error handling)
# Usage: ./nuke-xcode.sh [--yes] [--dry-run] [--no-prompt] [--no-pkgutil]
# Notes:
#  - Prefer running without sudo; the script will ask for elevation when needed.
#  - Use --dry-run to see what would be removed.
#  - SIP may prevent direct removal under /System; we use pkgutil instead.

YES=0
DRY_RUN=0
NO_PROMPT=0
NO_PKGUTIL=0
LOGFILE="${TMPDIR:-/tmp}nuke-xcode_$(date +%Y%m%d_%H%M%S).log"

info()  { printf "ℹ️  %s\n" "$*" | tee -a "$LOGFILE"; }
warn()  { printf "⚠️  %s\n" "$*" | tee -a "$LOGFILE" >&2; }
err()   { printf "❌ %s\n" "$*" | tee -a "$LOGFILE" >&2; }
ok()    { printf "✅ %s\n" "$*" | tee -a "$LOGFILE"; }

confirm() {
  if (( YES || NO_PROMPT )); then return 0; fi
  read -r -p "$1 [y/N] " ans || true
  ans_lower=$(echo "$ans" | tr '[:upper:]' '[:lower:]')
  [[ "$ans_lower" == "y" || "$ans_lower" == "yes" ]]
}

need_sudo() {
  if [[ $EUID -ne 0 ]]; then
    if ! sudo -v; then
      err "Could not obtain sudo privileges."
      exit 1
    fi
  fi
}

size_of() {
  local p="$1"
  # -s for summary, -h for human readable, silence errors
  du -sh "$p" 2>/dev/null | awk '{print $1}'
}

remove_path() {
  local p="$1"
  local need_root="${2:-0}"

  if [[ ! -e "$p" ]]; then
    info "Skip (not found): $p"
    return 0
  fi

  local sz
  sz="$(size_of "$p" || true)"
  [[ -n "$sz" ]] || sz="?"

  info "Candidate: $p (size: $sz)"
  if ! confirm "Remove $p?"; then
    info "Skipped: $p"
    return 0
  fi

  if (( DRY_RUN )); then
    ok "[dry-run] Would remove: $p"
    return 0
  fi

  if (( need_root )); then
    need_sudo
    if sudo rm -rf "$p"; then
      ok "Removed (root): $p"
    else
      err "Failed to remove (root): $p"
    fi
  else
    if rm -rf "$p"; then
      ok "Removed: $p"
    else
      # Sometimes files are protected; try sudo as fallback.
      warn "Non-root removal failed: $p. Retrying with sudo…"
      need_sudo
      if sudo rm -rf "$p"; then
        ok "Removed (with sudo): $p"
      else
        err "Failed to remove even with sudo: $p"
      fi
    fi
  fi
}

kill_xcode_processes() {
  local procs=( Xcode xcodebuild simctl Simulator )
  local found=0
  for p in "${procs[@]}"; do
    if pgrep -x "$p" >/dev/null 2>&1; then
      found=1
      warn "Process running: $p"
    fi
  done
  if (( found )); then
    if confirm "Quit/kill Xcode-related processes now?"; then
      for p in "${procs[@]}"; do
        pkill -x "$p" >/dev/null 2>&1 || true
      done
      sleep 1
      for p in "${procs[@]}"; do
        if pgrep -x "$p" >/dev/null 2>&1; then
          warn "$p still running—forcing…"
          pkill -9 -x "$p" >/dev/null 2>&1 || true
        fi
      done
      ok "Xcode-related processes terminated."
    else
      warn "Continuing while processes may be running (can cause failures)."
    fi
  else
    info "No Xcode-related processes are running."
  fi
}

forget_receipts() {
  if (( NO_PKGUTIL )); then
    info "Skipping pkgutil receipt cleanup per --no-pkgutil."
    return 0
  fi
  if (( DRY_RUN )); then
    info "[dry-run] Would scan and forget Xcode-related receipts via pkgutil."
    return 0
  fi
  need_sudo
  local pkgs
  # Common receipts contain Xcode, DTDeviceKitBase, iOSSupport, etc.
  pkgs="$(pkgutil --pkgs | grep -iE 'xcode|dt|iossupport|watchos|tvos|visionos' || true)"
  if [[ -z "$pkgs" ]]; then
    info "No Xcode-related pkgutil receipts found (or SIP/permissions limit visibility)."
    return 0
  fi
  info "Found receipts:"
  printf "%s\n" "$pkgs" | tee -a "$LOGFILE"
  if ! confirm "Forget these receipts with pkgutil --forget?"; then
    info "Skipping pkgutil receipt forget."
    return 0
  fi
  while IFS= read -r pkg; do
    [[ -z "$pkg" ]] && continue
    if sudo pkgutil --forget "$pkg" >/dev/null 2>&1; then
      ok "Forgot receipt: $pkg"
    else
      warn "Could not forget receipt (may be system-protected or already gone): $pkg"
    fi
  done <<< "$pkgs"
}

print_summary() {
  cat <<EOF | tee -a "$LOGFILE"
────────────────────────────────────────────────────────
Done. Log saved at: $LOGFILE
Tips:
 • If you installed Xcode from the App Store, you can reinstall it from App Store.
 • For command line tools only: run 'xcode-select --install' after removal.
 • If Simulator leftovers remain, open '~/Library/Developer/CoreSimulator' and remove devices if desired.
 • If SIP blocked some changes, consider just using 'pkgutil --forget' (already attempted) rather than deleting system files.
────────────────────────────────────────────────────────
EOF
}

# Parse args
while (( "$#" )); do
  case "$1" in
    -y|--yes) YES=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --no-prompt) NO_PROMPT=1 ;;
    --no-pkgutil) NO_PKGUTIL=1 ;;
    -h|--help)
      cat <<'HELP'
Nuke Xcode – remove Xcode.app, caches, prefs, and related receipts.

Usage:
  ./nuke-xcode.sh [--yes] [--dry-run] [--no-prompt] [--no-pkgutil]

Options:
  --yes         Answer "yes" to removal prompts.
  --dry-run     Show what would be removed without deleting anything.
  --no-prompt   Do not ask interactive confirmations (implies --yes).
  --no-pkgutil  Skip pkgutil receipt cleanup.

Log:
  A detailed log is written to $TMPDIR (or /tmp).

HELP
      exit 0
      ;;
    *)
      warn "Unknown argument: $1"
      ;;
  esac
  shift
done

if (( NO_PROMPT )); then YES=1; fi

info "Log file: $LOGFILE"
kill_xcode_processes

# Removal targets (user-level first)
USER_TARGETS=(
  "/Applications/Xcode.app"
  "$HOME/Library/Caches/com.apple.dt.Xcode"
  "$HOME/Library/Developer"
  "$HOME/Library/MobileDevice"
  "$HOME/Library/Preferences/com.apple.dt.Xcode.plist"
  "$HOME/Library/Preferences/com.apple.dt.xcodebuild.plist"
)

# System-level targets that sometimes exist. We DON'T touch /System/Library directly
# (SIP-protected) unless the user insists; pkgutil is safer and already used above.
SYSTEM_TARGETS=(
  "/Library/Preferences/com.apple.dt.Xcode.plist"
  "/private/var/db/receipts/com.apple.pkg.Xcode.bom"
)

info "=== User-level cleanup ==="
for p in "${USER_TARGETS[@]}"; do
  remove_path "$p" 0
done

info "=== System-level cleanup ==="
for p in "${SYSTEM_TARGETS[@]}"; do
  remove_path "$p" 1
done

info "=== Pkgutil receipt cleanup ==="
forget_receipts

print_summary
