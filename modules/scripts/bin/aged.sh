#!/usr/bin/env bash
# ==============================================================================
# Script: aged.sh
# Description: Open an age file: asks for the secret key, shows what is inside
# Usage: aged [FILE] [-o OUT]
# ==============================================================================
set -uo pipefail
umask 077

usage() {
  cat <<'EOF'
aged - open an age file, asking for the secret key

  aged FILE          ask for the key, show the text
  aged FILE -o OUT   write it to OUT instead
  aged               pick from the .age files in this directory
  aged FILE | less   the text goes to the pipe, the question to the terminal

The key is the line that starts with AGE-SECRET-KEY-. It is not shown, not stored
and not passed on a command line. Content that is not plain text is written beside
FILE, without the .age. An existing file is never overwritten.
EOF
}

red='' dim='' off=''
if [[ -t 2 && -z ${NO_COLOR:-} ]]; then
  red=$'\e[38;2;243;139;168m' dim=$'\e[38;2;166;173;200m' off=$'\e[0m'
fi
say() { printf '%s\n' "$dim$*$off" >&2; }
warn() { printf '%s\n' "$red✖$off $*" >&2; }
die() { warn "$@"; exit 1; }

file='' out=''
while (($#)); do
  case $1 in
    -h | --help) usage; exit 0 ;;
    -o | --output) [[ -n ${2:-} ]] || die "-o needs a file name"; out=$2; shift ;;
    -?*) die "unknown option: $1 (see aged -h)" ;;
    *) [[ -z $file ]] || die "one file at a time"; file=$1 ;;
  esac
  shift
done
command -v age >/dev/null || die "age is not installed"

if [[ -z $file ]]; then
  shopt -s nullglob
  files=(*.age)
  ((${#files[@]})) || die "no .age file in $PWD"
  file=${files[0]}
  if ((${#files[@]} > 1)); then
    file=$(printf '%s\n' "${files[@]}" | fzf --height=40% --reverse --prompt='open> ') || exit 130
  fi
  say "$file"
fi
[[ -f $file ]] || die "no such file: $file"
[[ -r $file ]] || die "cannot read $file"
[[ -z $out || ! -e $out ]] || die "$out exists already"
{ : </dev/tty; } 2>/dev/null || die "no terminal to ask for the key"

dir=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/aged.XXXXXX") || exit 1
trap 'rm -rf -- "$dir"' EXIT
trap 'exit 130' INT TERM HUP

opened=''
for _ in 1 2 3; do
  printf 'Key: ' >/dev/tty
  IFS= read -rs key </dev/tty || { echo >/dev/tty; exit 130; }
  echo >/dev/tty
  key=${key//[[:space:]]/}
  if [[ $key != AGE-SECRET-KEY-* ]]; then
    warn "that is not an age secret key, it starts with AGE-SECRET-KEY-"
    continue
  fi
  if printf '%s\n' "$key" | age -d -i - -o "$dir/plain" "$file" 2>"$dir/err"; then
    opened=1
    break
  fi
  grep -q 'no identity matched' "$dir/err" || die "$(sed -n 's/^age: error: //p' "$dir/err")"
  warn "this key does not open $file, it was encrypted to another one"
done
unset key
[[ -n $opened ]] || exit 1
[[ -e $dir/plain ]] || : >"$dir/plain" # age writes no file for empty content

if [[ -z $out && -t 1 ]] && LC_ALL=C grep -qaP '[\x00-\x08\x0e-\x1f\x7f]' "$dir/plain"; then
  out=${file%.age}
  [[ $out != "$file" && ! -e $out ]] || die "not plain text; name a file for it: aged $file -o OUT"
fi
if [[ -z $out ]]; then
  cat -- "$dir/plain"
else
  (set -C && cat -- "$dir/plain" >"$out") || die "could not write $out"
  say "written to $out ($(stat -c %s -- "$out") bytes)"
fi
