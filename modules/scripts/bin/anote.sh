#!/usr/bin/env bash
# anote - snippets, cheatsheets and notes in ~/.anote: find one, copy it, type it into the tmux pane, or edit it.
#
# Everything on screen is one list (browse) over rows of "kind, path, line, title". A snippet is taken by its line number,
# never by its title: titles repeat, and hold characters that mean something to grep and awk. What was used last comes
# first. ~/.anote keeps its own local git history, written after every change made here. Usage: anote -h
set -uo pipefail
umask 077

# A popup or a launcher may start us with a bare PATH.
for dir in /bin /usr/bin /usr/local/bin "$HOME/bin" "$HOME/.local/bin"; do
	[[ :${PATH:-}: == *:$dir:* ]] || PATH=$dir:${PATH:-}
done
export PATH

SELF=$(readlink -f "${BASH_SOURCE[0]}")
CONFIG_FILE=${ANOTE_CONFIG_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/anote/config}
ANOTE_DIR=${ANOTE_DIR:-$HOME/.anote}
EDITOR=${EDITOR:-nvim}
DATE_FORMAT=${DATE_FORMAT:-%Y-%m-%d %H:%M:%S}
# shellcheck source=/dev/null
[[ ! -f $CONFIG_FILE ]] || source "$CONFIG_FILE"
export ANOTE_DIR=${ANOTE_DIR%/} EDITOR DATE_FORMAT
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/anote
USED=$STATE/used              # "<epoch> <kind> <path> <title>", tab separated, newest last
COMMANDS=cheats/snippetrc     # one command per line
NEW=snippets/snippetrc.sh     # where -n adds
BAT=$(command -v bat || command -v batcat)

# ── Look: Catppuccin Mocha, as in tmux.conf ──────────────────────────────────
if [[ -n ${ANOTE_COLOR:-} ]] || [[ -t 1 && -z ${NO_COLOR:-} ]]; then
	N=$'\e[0m' B=$'\e[1m'
	MAUVE=$'\e[38;2;203;166;247m' TEAL=$'\e[38;2;148;226;213m' GREEN=$'\e[38;2;166;227;161m' PEACH=$'\e[38;2;250;179;135m'
	RED=$'\e[38;2;243;139;168m' TEXT=$'\e[38;2;205;214;244m' DIM=$'\e[38;2;166;173;200m'
else
	N='' B='' MAUVE='' TEAL='' GREEN='' PEACH='' RED='' TEXT='' DIM=''
fi
# shellcheck disable=SC2054
THEME=(
	--ansi --layout=reverse --height=100% --info=inline-right --pointer=▶ --highlight-line --header-first --padding=0,1
	--tiebreak=begin,index --preview-window='right,55%,border-left,wrap,<60(down,55%,border-top,wrap)'
	--color='bg:#1e1e2e,bg+:#313244,fg:#cdd6f4,fg+:#cdd6f4,hl:#f38ba8,hl+:#f38ba8,border:#6c7086,label:#cba6f7'
	--color='header:#a6adc8,info:#a6adc8,prompt:#cba6f7,pointer:#cba6f7,query:#cdd6f4,spinner:#cba6f7,gutter:#1e1e2e'
	--bind='tab:down,shift-tab:up,ctrl-j:preview-page-down,ctrl-k:preview-page-up,home:first,end:last'
)
say() { printf '  %s\n' "$*"; }
fail() { printf '  %s✖%s %s\n' "$RED" "$N" "$*" >&2; }
die() { fail "$*"; exit 1; }
need() { command -v "$1" >/dev/null || die "$1 is not installed"; }

# ── Where we are ─────────────────────────────────────────────────────────────
PANE='' POPUP='' # the tmux pane that Ctrl-O types into; whether we are a popup above it
locate() {
	local mine session
	command -v tmux >/dev/null || return 0
	if [[ -n ${TMUX:-} ]]; then
		# A popup gets no TMUX_PANE of its own (at best somebody else's), only the session's number at the end of TMUX.
		mine=/dev/$(ps -o tty= -p $$ | tr -d ' ')
		PANE=$(tmux list-panes -a -F '#{pane_tty} #{pane_id}' 2>/dev/null | awk -v t="$mine" '$1 == t { print $2; exit }')
		[[ -z $PANE ]] || return 0
		POPUP=1 session=\$${TMUX##*,}
	else # a window of our own: the tmux that was used last
		session=$(tmux list-clients -F '#{client_activity} #{session_id}' 2>/dev/null | sort -rn | awk 'NR == 1 { print $2 }')
	fi
	[[ -z $session ]] || PANE=$(tmux display-message -p -t "$session:" '#{pane_id}' 2>/dev/null)
}
flash() { # pane, text: in the status line of whoever looks at that pane
	local c
	while IFS= read -r c; do tmux display-message -c "$c" -d 3000 -l " $2 "; done < <(
		tmux list-clients -t "$(tmux display-message -p -t "$1" '#{session_id}')" -F '#{client_name}')
}
tell() { # one line about what was done, where it can still be read when our window is gone
	if [[ -n $POPUP ]]; then flash "$PANE" "✓ $1"
	elif [[ -n ${ANOTE_NOTIFY:-} ]] && command -v notify-send >/dev/null; then notify-send -a anote -t 2500 anote "$1"
	else say "$GREEN✓$N $1"; fi
}
sorry() { if [[ -n $POPUP ]]; then flash "$PANE" "✖ $1"; else fail "$1"; fi; }

# ── The notes ────────────────────────────────────────────────────────────────
prepare() {
	mkdir -p "$ANOTE_DIR"/{cheats,snippets,scratch,notes} "$STATE" || exit 1
	if [[ ! -d $ANOTE_DIR/.git ]] && command -v git >/dev/null; then
		git -C "$ANOTE_DIR" init -q -b main
		printf '%s\n' '/backups/' '*.swp' '*~' >"$ANOTE_DIR/.gitignore"
		record "start"
	fi
}
record() { # message: keep the present state in the local history
	[[ -d $ANOTE_DIR/.git ]] || return 0
	local g=(git -C "$ANOTE_DIR" -c core.hooksPath=/dev/null -c commit.gpgSign=false -c user.name=anote -c user.email=anote@localhost)
	"${g[@]}" add -A 2>/dev/null
	"${g[@]}" diff --cached --quiet 2>/dev/null || "${g[@]}" commit -q -m "$1" >/dev/null 2>&1
	return 0
}
all_files() { find . -type f -not -path '*/.*' -not -path './backups/*' -printf '%P\n' | sort; }
text_files() { all_files | xargs -r -d '\n' grep -lI '' 2>/dev/null; }
heads() { # kind, directory
	find "$2" -type f -not -name '.*' 2>/dev/null | sort | xargs -r -d '\n' awk -v kind="$1" '
		/^####;/ { t = $0; sub(/^####;[ \t]*/, "", t); gsub(/\t/, " ", t); printf "%s\t%s\t%d\t%s\n", kind, FILENAME, FNR, t }' 2>/dev/null
}
as_rows() { awk '{ printf "file\t%s\t1\t%s\n", $0, $0 }'; }
rows() { # what -> kind, path, line, title, what to show
	cd "$ANOTE_DIR" || return
	case $1 in
	snippet) heads snippet snippets ;;
	cheat) heads cheat cheats ;;
	command) [[ ! -f $COMMANDS ]] || awk -v f="$COMMANDS" 'NF { t = $0; gsub(/\t/, " ", t); if (!seen[t]++) printf "command\t%s\t%d\t%s\n", f, FNR, t }' "$COMMANDS" ;;
	file) text_files | as_rows ;;
	cheatfile) text_files | grep '^cheats/' | as_rows ;;
	any) all_files | as_rows ;;
	line) text_files | xargs -r -d '\n' awk 'NF { t = $0; gsub(/\t/, " ", t); printf "line\t%s\t%d\t%s\n", FILENAME, FNR, t }' 2>/dev/null ;;
	all)
		heads snippet snippets
		heads cheat cheats
		rows command
		# Files that are nothing but snippets are in the list already.
		text_files | grep -vxF -e "$COMMANDS" -f <(grep -rlI '^####;' snippets cheats) | as_rows
		return
		;;
	esac
}
list() { # what -> its rows, dressed and with the last used first
	rows "$1" | awk -F'\t' -v used="$USED" -v what="$1" -v n="$N" -v b="$B$TEXT" -v dim="$DIM" -v mauve="$MAUVE" -v teal="$TEAL" '
		BEGIN { while ((getline l < used) > 0) { split(l, u, "\t"); rank[u[2] FS u[3] FS u[4]] = ++last } }
		{
			key = $1 FS $2 FS $4
			label = $1 == "command" ? "command" : $1
			if ($1 == "file") { label = $2; if (!sub(/\/.*/, "", label)) label = "note" }
			show = (key in rank ? mauve "󰋚" n : " ") " "
			if (what == "all") show = show teal sprintf("%-8s", label) n " "
			if ($1 == "line") show = show dim $2 ":" $3 n "  " $4
			else show = show b $4 n ($1 == "cheat" ? "  " dim substr($2, 8) n : "")
			row = $1 FS $2 FS $3 FS $4 FS show "\n"
			if (key in rank) hot[rank[key]] = hot[rank[key]] row; else cold[++count] = row
		}
		END { for (i = last; i > 0; i--) printf "%s", hot[i]; for (i = 1; i <= count; i++) printf "%s", cold[i] }'
}
content() { # kind, path, line -> the text itself
	local f=$ANOTE_DIR/$2
	case $1 in
	snippet | cheat) awk -v from="$3" 'NR > from { if (/^####;/) exit; if (/^###?;/) next; if (NF) on = 1; if (on) print }' "$f" ;;
	command) sed -nE "$3"'{s/;; +/  # /;s/^[ \t]+//;p;q}' "$f" ;;
	line) sed -n "$3"'{s/^[ \t]*//;p;q}' "$f" ;;
	file) cat -- "$f" ;;
	esac
}
preview() { # kind, path, line
	local lang=${2##*.}
	printf '%s%s%s%s\n' "$DIM" "$2" "$([[ $1 == file ]] || echo ":$3")" "$N"
	case $1 in
	snippet | cheat) printf '%s%s%s\n\n' "$MAUVE$B" "$(sed -nE "$3"'{s/^####;[ \t]*//;p;q}' "$ANOTE_DIR/$2")" "$N" ;;
	*) printf '\n' ;;
	esac
	if [[ $1 == line ]]; then
		local from=$(($3 > 8 ? $3 - 8 : 1))
		if [[ -n $BAT ]]; then "$BAT" --color=always -pp --wrap=never --terminal-width="${FZF_PREVIEW_COLUMNS:-80}" --highlight-line "$3" -r "$from:$(($3 + 60))" "$ANOTE_DIR/$2"
		else sed -n "$from,$(($3 + 60))p" "$ANOTE_DIR/$2"; fi
		return
	fi
	TEXT=$(content "$@" | head -n 500)
	if [[ -z $BAT ]]; then printf '%s\n' "$TEXT"
	elif [[ $1 == file ]]; then "$BAT" --color=always -pp --file-name "$2" <<<"$TEXT"
	else "$BAT" --color=always -pp -l "$lang" <<<"$TEXT" 2>/dev/null || "$BAT" --color=always -pp -l bash <<<"$TEXT"; fi
}
used() { # kind, path, title
	printf '%s\t%s\t%s\t%s\n' "$EPOCHSECONDS" "$1" "$2" "$3" >>"$USED"
	if (($(wc -l <"$USED") > 2000)); then tail -n 1000 "$USED" >"$USED.new" && mv -f "$USED.new" "$USED"; fi
}

# ── What can be done with one ────────────────────────────────────────────────
fill() { # ask for every {?name} in TEXT
	local name value
	while [[ $TEXT =~ \{\?([[:alnum:]_-]+)\} ]]; do
		name=${BASH_REMATCH[1]}
		IFS= read -rep "  $name: " value </dev/tty || return 1
		TEXT=${TEXT//"{?$name}"/"${value:-<$name>}"}
	done
}
copy() { # TEXT -> clipboard and tmux buffer
	local ok=1
	# The type is given because wl-copy would guess: a script becomes something many programs do not paste.
	if command -v wl-copy >/dev/null && printf '%s' "$TEXT" | wl-copy --type text/plain >/dev/null 2>&1; then ok=0
	elif [[ -n ${DISPLAY:-} ]] && command -v xclip >/dev/null && printf '%s' "$TEXT" | xclip -selection clipboard >/dev/null 2>&1; then ok=0
	elif command -v clipse >/dev/null && printf '%s' "$TEXT" | clipse -c >/dev/null 2>&1; then ok=0; fi
	if [[ -n $PANE ]] && printf '%s' "$TEXT" | tmux load-buffer - 2>/dev/null; then ok=0; fi
	return $ok
}
clipboard() { wl-paste -n 2>/dev/null || xclip -selection clipboard -o 2>/dev/null || tmux show-buffer 2>/dev/null; }
paste_into() { # pane: type the buffer there. Enter is never pressed, so several lines need a program that knows pasting.
	local lines
	lines=$(tmux show-buffer -b anote | wc -l)
	if ((lines > 0)) && [[ $(tmux display-message -p -t "$1" '#{bracket_paste_flag}') != 1 ]]; then
		TEXT=$(tmux show-buffer -b anote)
		tmux delete-buffer -b anote
		copy && flash "$1" "several lines, typing them here would run them; copied instead"
		return 1
	fi
	tmux paste-buffer -p -d -b anote -t "$1"
}
act() { # copy|type, kind, path, line, title
	TEXT=$(content "$2" "$3" "$4")
	[[ -n $TEXT ]] || { say "$PEACH!$N empty: $5"; sleep 1; return 1; }
	fill || return 1
	used "$2" "$3" "$5"
	case $1 in
	type)
		if [[ -z $PANE ]]; then copy && tell "no tmux open, copied instead: $5"; return; fi
		printf '%s' "$TEXT" | tmux load-buffer -b anote -
		if [[ -n $POPUP ]]; then paste_into "$PANE"
		elif [[ -z ${TMUX:-} ]]; then
			if paste_into "$PANE"; then tell "typed into tmux ($(tmux display-message -p -t "$PANE" '#{session_name}')): $5"
			else tell "several lines, not typed; copied instead: $5"; fi
		else tmux run-shell -b -d 0.3 "$(printf '%q --paste-into %q' "$SELF" "$PANE")"; fi # when our own prompt is back
		;;
	copy) if copy; then tell "copied: $5"; else sorry "no clipboard found (wl-copy, xclip, clipse, tmux)"; fi ;;
	esac
}
edit() { # path below ~/.anote, line
	local e
	read -ra e <<<"$EDITOR"
	if ((${2:-1} > 1)); then e+=("+$2"); fi
	"${e[@]}" "$ANOTE_DIR/$1"
	record "$1"
}
in_window() { # name, our arguments: a popup is too small to write in and closes with us, so go to a window
	tmux new-window -n "$1" -e "ANOTE_DIR=$ANOTE_DIR" -e "EDITOR=$EDITOR" -- "$SELF" "${@:2}"
}
open() { # path, line
	used file "$1" "$1"
	if [[ -n $POPUP ]]; then in_window "${1##*/}" --edit "$1" "$2"; else edit "$1" "$2"; fi
}
scratch() { # this month's page, with a heading that goes away again if nothing was written
	local f size sum e
	if [[ -n $POPUP ]]; then in_window scratch --scratch; return; fi
	page
	f=$PAGE size=$(stat -c %s "$f")
	printf '\n#### %s\n\n' "$(date "+$DATE_FORMAT")" >>"$f"
	sum=$(sha256sum <"$f")
	read -ra e <<<"$EDITOR"
	if [[ ${e[0]} == *vi* ]]; then e+=('+normal G$'); else e+=("+$(wc -l <"$f")"); fi
	"${e[@]}" "$f"
	if [[ $(sha256sum <"$f") == "$sum" ]]; then
		truncate -s "$size" "$f"
		if [[ -n $PAGE_NEW ]]; then rm -f "$f"; fi
	fi
	record "scratch"
}
page() { # PAGE: this month's scratch file
	PAGE=$ANOTE_DIR/scratch/$(date +%Y-%m).txt PAGE_NEW=''
	if [[ ! -s $PAGE ]]; then printf '# Scratch Notes - %s\n' "${USER:-$(id -un)}" >"$PAGE"; PAGE_NEW=1; fi
	[[ -z $(tail -c 1 "$PAGE") ]] || echo >>"$PAGE"
}
jot() { # text
	page
	printf '\n#### %s\n%s\n' "$(date "+$DATE_FORMAT")" "$1" >>"$PAGE"
	record "note"
	say "$GREEN✓$N note added: ${PAGE/#"$HOME"/\~}"
}
add() { # title, may be empty: a new snippet from stdin or the clipboard
	local title=$1 f=$ANOTE_DIR/$NEW
	if [[ -t 0 ]]; then TEXT=$(clipboard | tr -d '\0'); else TEXT=$(tr -d '\0'); fi
	[[ -n ${TEXT//[[:space:]]/} ]] || { fail "the clipboard is empty"; return 1; }
	((${#TEXT} <= 50000)) || { fail "the clipboard is too long (${#TEXT} characters)"; return 1; }
	! grep -qE '^##{1,3};' <<<"$TEXT" || { fail "a line in it starts with '####;', that would split the snippets"; return 1; }
	if [[ -z $title ]]; then
		printf '\n%s%s%s\n\n' "$DIM" "$(head -n 12 <<<"$TEXT" | cut -c1-120)" "$N"
		IFS= read -rep '  Title (empty: cancel): ' title </dev/tty || return 1
		[[ -n $title ]] || return 1
	fi
	title=${title//[[:cntrl:]]/ }
	[[ ! -s $f || -z $(tail -c 1 "$f") ]] || echo >>"$f"
	[[ ! -s $f ]] || echo >>"$f"
	printf '####; %s\n%s\n' "$title" "$TEXT" >>"$f"
	used snippet "$NEW" "$title"
	record "snippet: $title"
	say "$GREEN✓$N added: $title  $DIM$NEW$N"
}
new_file() {
	local f
	cd "$ANOTE_DIR" || return
	IFS= read -rep '  File (Tab completes): ' -i 'notes/' f </dev/tty || return
	[[ -n $f && $f != */ && $f != /* && /$f/ != */../* ]] || return
	mkdir -p "$(dirname "$f")"
	open "$f" 1
}
remove() { # kind, path
	local yes
	[[ $1 == file ]] || { say "only files can be deleted; edit a snippet with Ctrl-E"; sleep 1.5; return; }
	IFS= read -rn1 -p "  delete $2? (y/n) " yes </dev/tty
	[[ $yes == [yY] ]] || return
	record "before deleting"
	if ! git -C "$ANOTE_DIR" ls-files --error-unmatch -- "$2" >/dev/null 2>&1 || ! git -C "$ANOTE_DIR" diff --quiet HEAD -- "$2"; then
		say "could not save it to the history, not deleted"; sleep 1.5; return
	fi
	rm -f -- "${ANOTE_DIR:?}/$2"
	record "delete: $2"
}

# ── The list ─────────────────────────────────────────────────────────────────
declare -A NAME=([all]=anote [snippet]=snippet [cheat]=cheat [command]=command [file]=file [cheatfile]="cheat file" [any]=edit [line]=search)
declare -A NEXT=([all]=snippet [snippet]=cheat [cheat]=command [command]=file [file]=all [cheatfile]=all)
browse() { # what, copy|edit|print for Enter
	local what=$1 enter=$2 query='' out key kind path line title header verb
	need fzf
	setsid -f "$SELF" --snapshot >/dev/null 2>&1 # what was changed outside of anote
	while :; do
		case $enter in copy) verb=copy ;; edit) verb=edit ;; *) verb=show ;; esac
		header="Enter $verb   Esc $([[ $what == all || $enter != copy ]] && echo quit || echo "back to all")"
		[[ $enter != copy ]] || header+=$'\n'"Ctrl-  O type into pane   E edit       T kind"$'\n'"       S add clipboard    F new file   G scratch"
		out=$(list "$what" | ANOTE_COLOR=1 fzf "${THEME[@]}" --delimiter='\t' --with-nth=5 --prompt="${NAME[$what]} ❯ " \
			--query="$query" --header="$header" --print-query \
			--expect="$([[ $enter == copy ]] && echo ctrl-o,ctrl-t,ctrl-s,ctrl-f,ctrl-g || echo ctrl-o)" \
			--bind='esc:become(echo esc)' --bind="ctrl-r:reload('$SELF' --rows $what)" \
			--bind="ctrl-e:execute('$SELF' --edit {2} {3})+reload('$SELF' --rows $what)" \
			--bind="shift-delete:execute('$SELF' --remove {1} {2})+reload('$SELF' --rows $what)" \
			--preview="'$SELF' --preview {1} {2} {3}"
			exit "${PIPESTATUS[1]}")
		(($? <= 1)) || return 0 # Ctrl-C
		if [[ $out == esc ]]; then
			if [[ $what == all || $enter != copy ]]; then return 0; fi
			what=all query=''
			continue
		fi
		{ IFS= read -r query; IFS= read -r key; IFS=$'\t' read -r kind path line title _; } <<<"$out"
		case $key in
		ctrl-t) what=${NEXT[$what]:-all}; continue ;;
		ctrl-s) add '' </dev/tty || sleep 1.5; query=''; continue ;;
		ctrl-f) new_file; [[ -z $POPUP ]] || return 0; continue ;;
		ctrl-g) scratch; [[ -z $POPUP ]] || return 0; continue ;;
		esac
		[[ -n ${path:-} ]] || continue
		if [[ $key == ctrl-o ]]; then act type "$kind" "$path" "$line" "$title"
		elif [[ $enter == edit ]]; then open "$path" "$line"
		elif [[ $enter == print ]]; then show "$path"
		else act copy "$kind" "$path" "$line" "$title" || continue; fi
		return 0
	done
}

# ── From the command line ────────────────────────────────────────────────────
show() { # path
	[[ -f $ANOTE_DIR/$1 ]] || die "no such file: $1"
	if [[ -n $BAT && -t 1 ]]; then "$BAT" --color=always -pp "$ANOTE_DIR/$1"; else cat -- "$ANOTE_DIR/$1"; fi
}
search() { # words, as they are; small letters find capitals too
	local case=()
	[[ $1 == *[[:upper:]]* ]] || case=(-i)
	cd "$ANOTE_DIR" || exit 1
	grep -rnIF --color=auto --exclude-dir=backups --exclude-dir='.?*' --exclude='.*' "${case[@]}" -e "$1" . || { say "not found: $1"; return 1; }
}
edit_or_create() { # path
	local dir yes
	[[ $1 != /* && /$1/ != */../* ]] || die "the path is taken from ~/.anote: $1"
	dir=$(dirname "$ANOTE_DIR/$1")
	if [[ ! -d $dir ]]; then
		IFS= read -rp "  no directory $(dirname "$1"), create it? (y/n) " yes
		[[ $yes == [yY] ]] || return 1
		mkdir -p "$dir"
	fi
	open "$1" 1
}
write_config() {
	mkdir -p "$(dirname "$CONFIG_FILE")"
	[[ -f $CONFIG_FILE ]] || cat >"$CONFIG_FILE" <<-E
		# anote: remove the leading # to set one
		# ANOTE_DIR="\$HOME/.anote"
		# EDITOR="nvim"
		# DATE_FORMAT="%Y-%m-%d %H:%M:%S"
	E
	"$EDITOR" "$CONFIG_FILE"
}
doctor() {
	local c clip=''
	for c in wl-copy xclip clipse tmux; do ! command -v "$c" >/dev/null || clip+="$c "; done
	cat <<-E

		  notes     $ANOTE_DIR
		  history   $(git -C "$ANOTE_DIR" log -1 --format='%h, %ar' 2>/dev/null || echo none)
		  counts    $(rows snippet | wc -l) snippets, $(rows cheat | wc -l) cheats, $(rows command | wc -l) commands, $(rows file | wc -l) files
		  editor    $EDITOR
		  clipboard ${clip:-none}
		  fzf, bat  $(command -v fzf || echo none), ${BAT:-none}
		  config    $CONFIG_FILE$([[ -f $CONFIG_FILE ]] || echo " (none, not needed)")

	E
}
usage() {
	local c=$MAUVE$B d=$DIM n=$N
	cat <<-E

		  ${MAUVE}󰠮 ${B}anote$n  ${d}snippets, cheats and notes: find, copy, type$n

		  ${c}anote$n              everything in one list
		  ${c}anote -t$n           snippets
		  ${c}anote -S$n           one-line commands (cheats/snippetrc)
		  ${c}anote -M$n           files, copied whole; ${c}-Ms$n cheats only
		  ${c}anote -s$n [text]    print what matches; without text, search in a list
		  ${c}anote -e$n [file]    edit, or create
		  ${c}anote -p$n [file]    show
		  ${c}anote -n$n [title]   make the clipboard a new snippet; ${d}command | anote -n "title"$n works too
		  ${c}anote -a$n <text>    add a note to the scratch page
		  ${c}anote --scratch$n    open the scratch page (${c}-A$n)
		  ${c}anote -l$n, ${c}-d$n       files, directories
		  ${c}anote -i$n           how to write a snippet
		  ${c}anote -c$n, ${c}--doctor$n config file, state

		  ${B}In the list$n
		  ${c}Enter$n              copy
		  ${c}Ctrl-O$n             type it into the tmux pane, without pressing Enter
		  ${c}Ctrl-E$n             edit
		  ${c}Ctrl-T$n             kind: all, snippet, cheat, command, file
		  ${c}Ctrl-S$n             add the clipboard as a snippet
		  ${c}Ctrl-F$n, ${c}Ctrl-G$n     new file, scratch page
		  ${c}Shift-Del$n          delete the file
		  ${c}Tab$n, ${c}Shift-Tab$n     down, up; ${c}Ctrl-J$n, ${c}Ctrl-K$n in the preview
		  ${c}Esc$n                from a kind back to all, from there quit; ${c}Ctrl-C$n quits at once

		  ${d}What you used last comes first. History of your changes: git -C ~/.anote log -p$n

	E
}
formats() {
	local t=$TEAL n=$N d=$DIM
	cat <<-E

		  ${B}Snippets and cheats$n  ${d}in the files below snippets/ and cheats/$n

		  ${t}####; Title$n
		  the text; everything up to the next ${t}####;$n is copied, empty lines too

		  ${d}Lines that start with ###; or ##; are not copied.$n

		  ${B}One-line commands$n  ${d}in cheats/snippetrc$n

		  ${t}df -h  # disk usage$n         ${d}copied with its comment$n

		  ${B}Blanks$n  ${d}asked for when you use it$n

		  ${t}ssh {?host} systemctl restart {?service}$n

	E
}

main() {
	case ${1:-} in
	-h | --help) usage; return ;;
	-i | --info) formats; return ;;
	--version) echo "anote 4.0"; return ;;
	--rows) list "$2"; return ;;
	--preview) preview "${@:2}"; return ;;
	--paste-into) paste_into "$2"; return ;;
	--snapshot) record "outside of anote"; return ;;
	esac
	prepare
	locate
	case ${1:-} in
	'') browse all copy ;;
	-t | --snippet) browse snippet copy ;;
	-S | --single-snippet) browse command copy ;;
	-M | --multi-snippet) browse file copy ;;
	-Ms | --multi-snippet-cheats) browse cheatfile copy ;;
	-s | --search) if [[ -n ${2:-} ]]; then search "${*:2}"; else browse line edit; fi ;;
	-e | --edit) # with a line number it is our own window or list calling
		if [[ -z ${2:-} ]]; then browse any edit; elif [[ -n ${3:-} ]]; then edit "$2" "$3"; else edit_or_create "$2"; fi ;;
	-p | --print) if [[ -n ${2:-} ]]; then show "$2"; else browse file print; fi ;;
	-n | --new) add "${*:2}" ;;
	-a | --auto) [[ -n ${2:-} ]] || die "the note is missing: anote -a \"text\""; jot "${*:2}" ;;
	-A | --audit | --scratch) scratch ;;
	-l | --list) cd "$ANOTE_DIR" && all_files ;;
	-d | --dir) cd "$ANOTE_DIR" && find . -mindepth 1 -type d -not -path '*/.*' -printf '%P\n' | sort ;;
	-c | --config) write_config ;;
	--remove) remove "$2" "$3" ;;
	--doctor) doctor ;;
	-*) die "unknown option: $1 (help: anote -h)" ;;
	*) show "$1" ;;
	esac
}

main "$@"
