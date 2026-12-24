#!/bin/bash
# Mayhem Robotics: encrypted Supabase database backup to restricted Google Drive.
# Usage: bash backup-mayhem.sh ["/absolute/path/to/backup folder"]
# macOS defaults to the unique matching Mayhem Shared Drive mount.
# Otherwise set MAYHEM_BACKUP_DEST or pass an absolute path.
set -Eeuo pipefail
umask 077

REF='uemwlhrlzjmviuqbazeu'  # Public Supabase project identifier, not a credential.
PROJECT_DIR="${MAYHEM_SUPABASE_PROJECT_DIR:-$HOME}"
DEST="${1:-${MAYHEM_BACKUP_DEST:-}}"
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

if [[ -z "$DEST" ]]; then
  shopt -s nullglob
  matches=( "$HOME"/Library/CloudStorage/GoogleDrive-*/"Shared drives"/"Mayhem Robotics - Secure Backups" )
  shopt -u nullglob
  if (( ${#matches[@]} == 1 )); then
    DEST="${matches[0]}"
  elif (( ${#matches[@]} > 1 )); then
    fail 'Multiple Mayhem Google Drive folders found: supply an explicit destination.'
  else
    fail 'Cannot find mounted Mayhem Shared Drive. Supply a destination or set MAYHEM_BACKUP_DEST.'
  fi
fi
[[ "$DEST" = /* ]] || fail 'Destination must be an absolute directory path.'
[[ -d "$DEST" && -w "$DEST" ]] || fail 'Backup folder does not exist or is not writable.'
[[ "$DEST" == *GoogleDrive* ]] || fail 'Destination must be a mounted Google Drive folder.'
for cmd in supabase docker age tar shasum cmp mktemp grep tr cp date; do
  command -v "$cmd" >/dev/null 2>&1 || fail "Required tool missing: $cmd"
done
docker info >/dev/null 2>&1 || fail 'Start Docker Desktop and verify its engine is running.'

LINK_FILE="$PROJECT_DIR/supabase/.temp/project-ref"
[[ -r "$LINK_FILE" ]] || fail "No Supabase project link at $LINK_FILE; set MAYHEM_SUPABASE_PROJECT_DIR if linked elsewhere."
LINKED="$(tr -d '\r\n ' < "$LINK_FILE")"
[[ "$LINKED" = "$REF" ]] || fail "Wrong linked project: $LINKED; expected $REF."
printf 'Linked project: %s\nDestination: %s\n' "$LINKED" "$DEST"
printf 'Type YES to export Mayhem database read-only: '
read -r CONFIRM
[[ "$CONFIRM" = YES ]] || fail 'Cancelled.'

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mayhem-supabase-backup.XXXXXXXX")"
cleanup() {
  status=$?
  if [[ -n "${WORK:-}" && -d "$WORK" && "$WORK" = *mayhem-supabase-backup.* ]]; then
    rm -rf -- "$WORK"
  fi
  if (( status != 0 )); then
    printf 'Backup failed; local staging directory cleaned up.\n' >&2
  fi
}
trap cleanup EXIT
cd "$PROJECT_DIR"

printf '\nExporting database roles...\n'
supabase db dump --remote --role-only -f "$WORK/roles.sql"
printf '\nExporting database schema...\n'
supabase db dump --remote -f "$WORK/schema.sql"
printf '\nExporting complete database data...\n'
supabase db dump --remote --data-only --use-copy -f "$WORK/data.sql"
printf '\nExporting public application data...\n'
supabase db dump --remote --schema public --data-only --use-copy -f "$WORK/public-data.sql"

for f in roles.sql schema.sql data.sql public-data.sql; do
  [[ -s "$WORK/$f" ]] || fail "Export missing or empty: $f"
done
(
  cd "$WORK"
  shasum -a 256 roles.sql schema.sql data.sql public-data.sql > SHA256SUMS.txt
  tar -czf backup.tar.gz roles.sql schema.sql data.sql public-data.sql SHA256SUMS.txt
)
NAME="Mayhem-Supabase-$(date -u +%Y-%m-%dT%H%M%SZ).tar.gz.age"
[[ ! -e "$DEST/$NAME" ]] || fail "Backup already exists: $NAME"

printf '\nEncrypting with age. Save the passphrase in your password manager.\n'
age -p -o "$WORK/$NAME" "$WORK/backup.tar.gz"
[[ -s "$WORK/$NAME" ]] || fail 'Encrypted archive is empty.'
printf '\nChecking decryption and archive file list...\n'
age -d "$WORK/$NAME" | tar -tzf - > "$WORK/list.txt"
for f in roles.sql schema.sql data.sql public-data.sql SHA256SUMS.txt; do
  grep -Fxq "$f" "$WORK/list.txt" || fail "Encrypted archive missing $f"
done

printf '\nCopying encrypted archive to restricted Google Drive...\n'
cp "$WORK/$NAME" "$DEST/$NAME"
cmp -s "$WORK/$NAME" "$DEST/$NAME" || fail 'Destination file does not match encrypted source.'
printf '\nVerified local mounted copy: %s\n' "$DEST/$NAME"
printf 'IMPORTANT: Confirm that this file is present in the Google Drive WEB interface.\n'
printf 'Temporary unencrypted files and staged encrypted files are deleted automatically.\n'
