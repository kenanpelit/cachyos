#!/usr/bin/env bash
# skt - ssh to a server and land in a tmux session there: attach if it exists, create it if not.
#
# Over there it takes the first of: kt (Kenan's tmux on a server of its own, see tmux-setup.sh), byobu where the
# account uses it, plain tmux. Without any of them it opens a normal shell. Servers come from ~/.ssh/config, what was
# used last from ~/.local/state/skt/recent. Usage: skt -h
set -uo pipefail

SELF=$(readlink -f "${BASH_SOURCE[0]}")
RECENT=${XDG_STATE_HOME:-$HOME/.local/state}/skt/recent # "<epoch> <host> <session>" per connection
CONFIG=$HOME/.ssh/config
DEFAULT=kenan

# ── Look: Catppuccin Mocha, as in tmux.conf ──────────────────────────────────
if [[ -n ${SKT_COLOR:-} ]] || [[ -t 1 && -z ${NO_COLOR:-} ]]; then
	COLOR=1 N=$'\e[0m' B=$'\e[1m'
	MAUVE=$'\e[38;2;203;166;247m' TEAL=$'\e[38;2;148;226;213m' GREEN=$'\e[38;2;166;227;161m' PEACH=$'\e[38;2;250;179;135m'
	RED=$'\e[38;2;243;139;168m' TEXT=$'\e[38;2;205;214;244m' DIM=$'\e[38;2;166;173;200m'
else
	COLOR='' N='' B='' MAUVE='' TEAL='' GREEN='' PEACH='' RED='' TEXT='' DIM=''
fi
# shellcheck disable=SC2054
THEME=(
	--ansi --layout=reverse --border=rounded --height=80% --min-height=20 --info=inline-right --pointer=▶ --highlight-line
	--prompt='❯ ' --header-first --padding=0,1 --tiebreak=begin,index
	--color='bg:#1e1e2e,bg+:#313244,fg:#cdd6f4,fg+:#cdd6f4,hl:#f38ba8,hl+:#f38ba8,border:#6c7086,label:#cba6f7'
	--color='header:#a6adc8,info:#a6adc8,prompt:#cba6f7,pointer:#cba6f7,query:#cdd6f4,spinner:#cba6f7,gutter:#1e1e2e'
)
say() { printf '  %s\n' "$*"; }
die() { printf '  %s✖%s %s\n' "$RED" "$N" "$*" >&2; exit 1; }

ago() { # seconds -> "5 dk önce"
	local s=$1
	if ((s < 60)); then echo "az önce"; else echo "$(span "$s") önce"; fi
}
span() { # seconds -> "1 sa 20 dk"
	local s=$1
	if ((s < 60)); then echo "$s sn"
	elif ((s < 3600)); then echo "$((s / 60)) dk"
	elif ((s < 86400)); then echo "$((s / 3600)) sa$( ((s % 3600 < 60)) || echo " $((s % 3600 / 60)) dk")"
	else echo "$((s / 86400)) gün"; fi
}

# ── What we know about the servers ───────────────────────────────────────────
hosts() { # host, user, address, port, gateways; tab separated. assh writes address and gateways as comments.
	awk '
		function out() { if (h != "" && u != "git" && h !~ /_base$/) printf "%s\t%s\t%s\t%s\t%s\n", h, u, a, p, g }
		tolower($1) == "host" { out(); h = ($2 ~ /[*?!]/) ? "" : $2; u = a = p = g = ""; next }
		tolower($1) == "user" { u = $2 }
		tolower($1) == "port" { p = $2 }
		tolower($1) == "hostname" || $2 == "HostName:" { a = $NF }
		$2 == "Gateways:" { sub(/^.*\[/, ""); sub(/\].*$/, ""); g = $0 }
		END { out() }' "$CONFIG" 2>/dev/null
}
about() { # host -> "user@address:port<TAB>gateways"
	hosts | awk -F'\t' -v q="$1" '
		BEGIN { n = split(q, x, "@"); h = x[n]; if (n > 1) u = x[1] }
		$1 == h { if (u == "") u = $2; print (u == "" ? "" : u "@") ($3 == "" ? h : $3) ($4 == "" || $4 == 22 ? "" : ":" $4) "\t" $5; exit }'
}
recent() { # newest first, each host and session once
	[[ -r $RECENT ]] || return 0
	tac "$RECENT" | awk 'NF == 3 && !seen[$2, $3]++'
}
remember() {
	mkdir -p "${RECENT%/*}"
	printf '%s %s %s\n' "$EPOCHSECONDS" "$1" "$2" >>"$RECENT"
	if (($(wc -l <"$RECENT") > 1000)); then tail -n 500 "$RECENT" >"$RECENT.new" && mv -f "$RECENT.new" "$RECENT"; fi
}
check_host() { [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._@:-]*$ ]] || die "sunucu adı olmaz: $1"; }
check_session() { [[ $1 =~ ^[[:alnum:]_][[:alnum:]_-]*$ ]] || die "oturum adında yalnız harf, rakam, - ve _ olabilir: $1"; }

# ── The part that runs over there: POSIX sh, and no single quote in it ───────
# shellcheck disable=SC2016
REMOTE='
mode=$1 s=$2 shared=$3 color=$4
PATH="$HOME/.local/bin:$PATH"
if [ -z "$shared" ] && [ -x "$HOME/.local/bin/kt" ]; then w=kt t="tmux -L kenan"
elif [ -d "$HOME/.byobu" ] && command -v byobu >/dev/null 2>&1; then w=byobu t=tmux
elif command -v tmux >/dev/null 2>&1; then w=tmux t=tmux
else exit 81; fi
if [ "$mode" = list ]; then
	echo "$w|$(date +%s)"
	$t list-sessions -F "#{session_windows}|#{session_attached}|#{session_activity}|#{session_name}" 2>/dev/null
	exit 0
fi
have() { $t list-sessions -F "#{session_name}" 2>/dev/null | grep -qxF -- "$s"; }
line() { # colour, mark, rest
	if [ -n "$color" ]; then printf "  \033[38;2;%sm%s\033[0m %s · \033[1m%s\033[0m  \033[38;2;166;173;200m%s\033[0m\n" "$1" "$2" "$w" "$s" "$3"
	else printf "  %s %s · %s  %s\n" "$2" "$w" "$s" "$3"; fi
}
if have; then line "166;227;161" "●" "açık, $(($($t list-windows -t "$s" | wc -l))) pencere"; else line "250;179;135" "○" "yeni oturum"; fi
infocmp "$TERM" >/dev/null 2>&1 || { TERM=xterm-256color; export TERM; }
case $w in
kt) kt "$s" ;;
byobu) byobu new-session -A -s "$s" ;;
*) tmux -u new-session -A -s "$s" ;;
esac
rc=$?
if have; then [ $rc -eq 0 ] && exit 0; exit 82; fi
exit 80
'
remote() { printf "sh -c '%s' skt '%s' '%s' '%s' '%s'" "$REMOTE" "$1" "$2" "$SHARED" "$COLOR"; }

# ── Connect ──────────────────────────────────────────────────────────────────
banner() {
	local info via
	IFS=$'\t' read -r info via < <(about "$1")
	printf '\n  %s󰣀 %s%s%s  %s%s%s%s\n' "$MAUVE" "$B" "$1" "$N" "$DIM" "$info" "${via:+  ← $via}" "$N"
}
connect() {
	local host=$1 session=$2 start rc took key what
	what="$B$host$N · $B$session$N"
	while :; do
		banner "$host"
		start=$EPOCHSECONDS
		# Job control gives ssh a process group of its own: the tmux here then sees ssh, not bash, and names the window
		# after the server. LocalCommand runs once the login has worked.
		set -m
		ssh -t -o PermitLocalCommand=yes -o "LocalCommand='$SELF' --connected '$host' '$session'" "$host" "$(remote attach "$session")"
		rc=$?
		set +m
		took=$(span $((EPOCHSECONDS - start)))
		case $rc in
		0) say "$GREEN●$N $what  $DIM$took · oturum orada açık$N"; return 0 ;;
		80) say "$DIM○$N $what  $DIM$took · oturum kapandı$N"; return 0 ;;
		81) say "$PEACH!$N orada tmux yok, düz kabuk açıyorum"; exec ssh -t "$host" ;;
		82) say "$RED✖$N $what  ${DIM}tmux orada hata verdi, sebebi yukarıda$N"; return 1 ;;
		255) ;;
		*) return $rc ;;
		esac
		# A lost connection leaves the terminal as the tmux over there had it: other screen, mouse reports, no cursor.
		if [[ -t 1 ]]; then
			printf '\e[?1049l\e[?1000l\e[?1002l\e[?1003l\e[?1004l\e[?1006l\e[?2004l\e[?1l\e>\e[>4m\e[?25h\e[0m'
			stty sane 2>/dev/null
		fi
		if recent | awk -v h="$host" -v s="$session" -v t="$start" '$2 == h && $3 == s && $1 >= t { f = 1 } END { exit !f }'; then
			say "$RED✖$N $what  ${DIM}bağlantı koptu ($took), oturum orada sürüyor$N"
		else
			say "$RED✖$N $B$host$N  ${DIM}bağlanamadım$N"
		fi
		[[ -t 0 ]] || return 255
		printf '    %sEnter%s yeniden dene   %sq%s çık ' "$MAUVE" "$N" "$MAUVE" "$N"
		while IFS= read -rsn1 key; do [[ -z $key || $key == [qQ] ]] && break; done
		printf '\n'
		[[ -z $key ]] || return 255
	done
}

# ── Sessions over there ──────────────────────────────────────────────────────
fetch() { # host -> its answer to "list" in LIST
	local out err pid i=0 marks=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏) rc
	out=$(mktemp) err=$(mktemp)
	ssh -n -o BatchMode=yes -o PermitLocalCommand=no "$1" "$(remote list "")" >"$out" 2>"$err" &
	pid=$!
	if [[ -t 2 ]]; then
		while kill -0 $pid 2>/dev/null; do
			printf '\r  %s%s%s %s%s soruluyor%s' "$MAUVE" "${marks[i++ % 10]}" "$N" "$DIM" "$1" "$N" >&2
			sleep 0.08
		done
		printf '\r\e[K' >&2
	fi
	wait $pid
	rc=$?
	LIST=$(<"$out")
	((rc == 0)) || ERROR=$(grep -v DEBUG "$err" | tail -n 1)
	rm -f "$out" "$err"
	return $rc
}
sessions() { # LIST -> one line per session: name, tab, what to show
	local now n on at name mark age pad width=0
	while IFS='|' read -r _ _ _ name; do ((${#name} <= width)) || width=${#name}; done <<<"$LIST"
	while IFS='|' read -r n on at name; do
		if [[ -z $name ]]; then now=$on; continue; fi
		if ((on)); then mark="$GREEN●$N"; else mark="$DIM○$N"; fi
		age=''
		[[ ! $at =~ ^[0-9]+$ ]] || age=$(ago $((now > at ? now - at : 0)))
		pad=$((width - ${#name}))
		printf '%s\t%s %s%s%s%*s  %s%2s pencere  %s%s%s\n' "$name" "$mark" "$B$TEXT" "$name" "$N" "$pad" '' \
			"$DIM" "$n" "$age" "$( ((on)) && echo " · şu an bağlı")" "$N"
	done <<<"$LIST"
}
list() {
	local rc
	fetch "$1"
	rc=$?
	((rc != 81)) || die "$1: orada tmux yok"
	((rc == 0)) || die "$1: ${ERROR:-bağlanamadım}"
	banner "$1"
	say "$DIM${LIST%%|*}$N"
	if [[ $LIST == *$'\n'* ]]; then sessions | cut -f2- | sed 's/^/  /'; else say "${DIM}açık oturum yok$N"; fi
}
pick_session() { # host -> connect to the one chosen, or to a new one with the typed name
	local rc got
	fetch "$1"
	rc=$?
	((rc == 0 || rc == 81)) || die "$1: ${ERROR:-bağlanamadım}"
	[[ $LIST == *$'\n'* ]] || { connect "$1" "$DEFAULT"; return; }
	got=$(sessions | fzf "${THEME[@]}" --height=50% --min-height=12 --delimiter='\t' --with-nth=2.. \
		--border-label=" 󰣀 $1 · ${LIST%%|*} " --header='Enter bağlan   yeni oturum için adını yazıp Enter' \
		--bind='enter:accept-or-print-query') || return 0
	got=${got%%$'\t'*}
	[[ -n $got ]] || return 0
	check_session "$got"
	connect "$1" "$got"
}

# ── The picker ───────────────────────────────────────────────────────────────
rows() { # host, session, tab, what to show: first what was used last, then every server
	awk -F'\t' -v now="$EPOCHSECONDS" -v def="$DEFAULT" -v n="$N" -v b="$B$TEXT" -v dim="$DIM" -v mauve="$MAUVE" -v teal="$TEAL" '
		function ago(s) {
			if (s < 60) return "az önce"
			if (s < 3600) return int(s / 60) " dk önce"
			if (s < 86400) return int(s / 3600) " sa önce"
			return int(s / 86400) " gün önce"
		}
		function pad(s, w) { while (length(s) < w) s = s " "; return s }
		function where(h,   x, k, u) {
			k = split(h, x, "@"); u = k > 1 ? x[1] : user[x[k]]
			return (u == "" ? "" : u "@") (addr[x[k]] == "" ? x[k] : addr[x[k]])
		}
		FNR == NR {
			host[++count] = $1; user[$1] = $2
			addr[$1] = $3 ($4 == "" || $4 == 22 ? "" : ":" $4); via[$1] = $5
			if (length($1) > w) w = length($1)
			next
		}
		FNR == 1 { if (w > 30) w = 30 }
		{ split($0, r, " "); if (++shown <= 12)
			printf "%s\t%s\t%s󰋚%s %s%s%s  %s%s%s  %s%s  %s%s\n", r[2], r[3], mauve, n, b, pad(r[2], w), n, teal, pad(r[3], 10), n, dim, pad(ago(now - r[1]), 12), where(r[2]), n }
		END {
			if (w > 30) w = 30
			for (i = 1; i <= count; i++)
				printf "%s\t%s\t  %s%s%s  %s%s%s%s\n", host[i], def, b, pad(host[i], w), n, dim, where(host[i]), via[host[i]] == "" ? "" : "  ← " via[host[i]], n
		}' <(hosts) <(recent)
}
preview() { # host: address, way, sessions used there
	local info via at host session any=''
	IFS=$'\t' read -r info via < <(about "$1")
	printf '\n %s󰣀 %s%s%s\n\n' "$MAUVE" "$B" "$1" "$N"
	printf ' %sadres%s   %s\n' "$DIM" "$N" "${info:-~/.ssh/config içinde yok}"
	[[ -z $via ]] || printf ' %sgeçit%s   %s\n' "$DIM" "$N" "$via"
	while read -r at host session; do
		[[ $host == "$1" ]] || continue
		[[ -n $any ]] || printf '\n %sson oturumlar%s\n' "$DIM" "$N"
		any=1
		printf ' %s󰋚%s %-14s %s%s%s\n' "$MAUVE" "$N" "$session" "$DIM" "$(ago $((EPOCHSECONDS - at)))" "$N"
	done < <(recent)
}
pick() {
	local out key host session
	command -v fzf >/dev/null || die "fzf kurulu değil; sunucuyu yaz: skt <sunucu>"
	out=$(rows | SKT_COLOR=1 fzf "${THEME[@]}" --delimiter='\t' --with-nth=3.. --border-label=' 󰣀 skt ' \
		--header='Enter bağlan   Ctrl-S oradaki oturumlar   Esc çık' \
		--preview="'$SELF' --preview {1}" --preview-window='right,38%,border-left,<38(hidden)' \
		--expect=ctrl-s --bind='enter:accept-or-print-query') || return 0
	key=${out%%$'\n'*} out=${out#*$'\n'}
	IFS=$'\t' read -r host session _ <<<"$out"
	[[ -n $host ]] || return 0
	check_host "$host" # may be typed: user@host
	if [[ $key == ctrl-s ]]; then pick_session "$host"; else connect "$host" "${session:-$DEFAULT}"; fi
}

usage() {
	local c=$MAUVE$B d=$DIM n=$N
	cat <<-E

		  ${MAUVE}󰣀 ${B}skt$n  ${d}sunucuya bağlan, kaldığın tmux oturumuna gir$n

		  ${c}skt$n                      sunucuyu listeden seç
		  ${c}skt$n <sunucu>             "$DEFAULT" oturumu: varsa bağlanır, yoksa açar
		  ${c}skt$n <sunucu> <oturum>    adını verdiğin oturum
		  ${c}skt -$n                    en son bağlandığın yer
		  ${c}skt -s$n <sunucu>          oradaki oturumlardan seç
		  ${c}skt -l$n <sunucu>          oradaki oturumları göster

		  ${c}-b$n   kt kurulu olsa da ortak tmux/byobu'ya bağlan

	E
}

main() {
	local mode=connect args=() last host session
	SHARED=''
	while (($#)); do
		case $1 in
		--connected) remember "$2" "$3"; return ;;
		--preview) preview "$2"; return ;;
		--hosts) hosts | awk -F'\t' '{ print $1 ":" ($2 == "" ? "" : $2 "@") ($3 == "" ? $1 : $3) }'; return ;;
		--sessions) { echo "$DEFAULT"; recent | awk -v h="${2:-}" '$2 == h { print $3 }'; } | awk '!s[$0]++'; return ;;
		-h | --help) usage; return ;;
		-l | --list) mode=list ;;
		-s | --select) mode=select ;;
		-b | --byobu) SHARED=1 ;;
		-) last=$(recent | head -n 1); [[ -n $last ]] || die "daha önce bir yere bağlanmadın"; read -r _ host session <<<"$last"; args=("$host" "$session") ;;
		-*) die "bilinmeyen seçenek: $1 (yardım: skt -h)" ;;
		*) args+=("$1") ;;
		esac
		shift
	done
	((${#args[@]} <= 2)) || die "en çok iki ad: skt <sunucu> <oturum>"
	if ((!${#args[@]})); then
		[[ $mode == connect ]] || die "hangi sunucu?"
		pick
		return
	fi
	check_host "${args[0]}"
	check_session "${args[1]:-$DEFAULT}"
	case $mode in
	list) list "${args[0]}" ;;
	select) pick_session "${args[0]}" ;;
	*) connect "${args[0]}" "${args[1]:-$DEFAULT}" ;;
	esac
}

main "$@"
