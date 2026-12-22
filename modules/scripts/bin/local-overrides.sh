#!/usr/bin/env bash
# local-overrides - retire hand-installed stopgap binaries once the distro package catches up.
#
# A stopgap is a binary put in front of a packaged one (e.g. ~/.local/bin/satty built from a newer
# upstream tag while the repo still ships a broken version). Left there, it silently shadows every
# later package update. This command removes each stopgap as soon as its package reaches the version
# the stopgap was waiting for.
#
# Usage: local-overrides [check|list] [--dry-run] [--quiet] [--list FILE]
#   check (default)  for every entry whose package is installed at >= min-version, move the stopgap
#                    to ~/.local/share/local-overrides/retired/ (kept, not deleted) and notify
#   list             show every entry: installed version, wanted version, state
#   --dry-run        say what check would do, change nothing
#   --quiet          print only actions and problems (used by the systemd path unit)
#   --list FILE      entries file (default: local-overrides.list next to this script in the repo)
#
# Entries file: one "path|package|min-version|why" per line; '#' comments; '~' allowed in path.
# Remove an entry once its stopgap is retired (`list` shows it as "retired").
# Run automatically after every pacman transaction by local-overrides.path (systemd user unit).
set -euo pipefail

self="$(readlink -f "${BASH_SOURCE[0]}")"
list_file="$(dirname "$self")/../local-overrides.list"
retired_dir="${XDG_DATA_HOME:-$HOME/.local/share}/local-overrides/retired"
mode=check dry=false quiet=false

usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$self"; }

while (($#)); do
  case "$1" in
  check | list) mode="$1" ;;
  --dry-run) dry=true ;;
  --quiet) quiet=true ;;
  --list) list_file="${2:?--list needs a file}"; shift ;;
  -h | --help) usage; exit 0 ;;
  *) echo "local-overrides: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[[ -r "$list_file" ]] || { echo "local-overrides: no entries file: $list_file" >&2; exit 1; }

say() { $quiet || printf '%s\n' "$*"; }
notify() {
  printf '%s\n' "$*"
  command -v notify-send >/dev/null && notify-send -a local-overrides "Local override retired" "$*" 2>/dev/null || true
}

# The path unit fires while pacman is still writing its database: wait for the transaction to end.
if [[ "$mode" == check ]]; then
  for ((i = 0; i < 900; i++)); do
    [[ -e /var/lib/pacman/db.lck ]] || break
    sleep 1
  done
fi

[[ "$mode" == list ]] && printf '%-34s %-10s %-14s %-10s %s\n' PATH PACKAGE INSTALLED WANTED STATE

while IFS='|' read -r path pkg want why || [[ -n "${path:-}" ]]; do
  [[ -z "${path// /}" || "${path#\#}" != "$path" ]] && continue
  path="${path/#\~/$HOME}"
  have="$(pacman -Q "$pkg" 2>/dev/null | awk '{print $2}')" || true
  # vercmp ignores the pkgrel only when the wanted version has none: compare the bare version.
  due=false
  [[ -n "$have" ]] && (($(vercmp "${have%-*}" "$want") >= 0)) && due=true

  if [[ "$mode" == list ]]; then
    if [[ ! -e "$path" ]]; then state=retired
    elif $due; then state="due (run check)"
    else state=active; fi
    printf '%-34s %-10s %-14s %-10s %s\n' "${path/#$HOME/\~}" "$pkg" "${have:-missing}" "$want" "$state"
    continue
  fi

  if [[ ! -e "$path" ]]; then
    say "ok: $path already gone ($pkg ${have:-missing}); drop its line from $list_file"
    continue
  fi
  if ! $due; then
    say "keep: $path ($pkg ${have:-missing} < $want: $why)"
    continue
  fi
  dest="$retired_dir/$(basename "$path")-$(date +%Y%m%d-%H%M%S)"
  if $dry; then
    printf 'would retire: %s -> %s (%s %s >= %s)\n' "$path" "$dest" "$pkg" "$have" "$want"
    continue
  fi
  mkdir -p "$retired_dir"
  mv -- "$path" "$dest"
  hash -r
  notify "$path retired: $pkg $have is installed (>= $want). Kept in $dest; drop its line from local-overrides.list."
done <"$list_file"
