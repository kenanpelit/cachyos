#!/usr/bin/env bash
# skt - ssh to a server and land in a tmux session there: attach if it exists, create it if not.
#
# Over there it takes the first of: kt (Kenan's tmux on a server of its own, see tmux-setup.sh), byobu where the
# account uses it, plain tmux. Without any of them it opens a normal shell. Servers come from ~/.ssh/config, what was
# used last from ~/.local/state/skt. Usage: skt -h
#
# Tunnels take ssh's own letters. With a session they live as long as the connection (-L ...), alone (-N -L ...) they are
# an ssh in the background with a control socket, watched by a small screen that says what answers at the other end.
set -uo pipefail

SELF=$(readlink -f "${BASH_SOURCE[0]}")
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/skt
RECENT=$STATE/recent      # "<epoch> <host> <session> [options]" per connection
TUNNELS=$STATE/tunnels    # "<epoch>|<host>|<options>|<description>" per tunnel opened
RUN=${XDG_RUNTIME_DIR:-/tmp/skt-$UID}/skt # open tunnels: <id> says what it is, <id>.sock controls it
CONFIG=$HOME/.ssh/config
DEFAULT=kenan
SOCKS=4999 # -D without a port
WAY=()     # -J, -p, -v: how to get there
FWD=()     # -L, -R, -D: the tunnels, always "<letter> <spec>"
DESC=''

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

ago() { # seconds -> "5 min ago"
	local s=$1
	if ((s < 60)); then echo "just now"; else echo "$(span "$s") ago"; fi
}
span() { # seconds -> "1 h 20 min"
	local s=$1
	if ((s < 60)); then echo "$s s"
	elif ((s < 3600)); then echo "$((s / 60)) min"
	elif ((s < 86400)); then echo "$((s / 3600)) h$( ((s % 3600 < 60)) || echo " $((s % 3600 / 60)) min")"
	elif ((s < 172800)); then echo "1 day"
	else echo "$((s / 86400)) days"; fi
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
		$1 == h { found = 1; if (u == "") u = $2; print (u == "" ? "" : u "@") ($3 == "" ? h : $3) ($4 == "" || $4 == 22 ? "" : ":" $4) "\t" $5; exit }
		END { if (!found) print q "\t" }'
}
recent() { # newest first, each host, session and set of options once
	[[ -r $RECENT ]] || return 0
	tac "$RECENT" | awk 'NF >= 3 { k = $0; sub(/^[0-9]+ /, "", k); if (!seen[k]++) print }'
}
remember() {
	mkdir -p "$STATE"
	printf '%s %s %s%s\n' "$EPOCHSECONDS" "$1" "$2" "${3:+ $3}" >>"$RECENT"
	if (($(wc -l <"$RECENT") > 1000)); then tail -n 500 "$RECENT" >"$RECENT.new" && mv -f "$RECENT.new" "$RECENT"; fi
}
check_host() { [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._@:-]*$ ]] || die "not a server name: $1"; }
check_session() { [[ $1 =~ ^[[:alnum:]_][[:alnum:]_-]*$ ]] || die "a session name takes letters, digits, - and _ only: $1"; }

# ── ssh options ──────────────────────────────────────────────────────────────
option() { # letter, value
	case $1 in
	-J) [[ $2 =~ ^[A-Za-z0-9_][A-Za-z0-9._@:,-]*$ ]] || die "not a jump host: $2"; WAY+=(-J "$2") ;;
	-p) [[ $2 =~ ^[0-9]+$ ]] || die "the port must be a number: $2"; WAY+=(-p "$2") ;;
	-v) WAY+=(-v) ;;
	-D) [[ $2 =~ ^([A-Za-z0-9.*-]+:)?[0-9]+$ ]] || die "-D takes a port: $2"; FWD+=(-D "$2") ;;
	-L | -R) FWD+=("$1" "$(spec "$1" "$2")") || exit 1 ;;
	esac
}
options() { # "-J x -L y" as kept in our files
	local o v
	while read -r o v; do option "$o" "$v"; done < <(sed -E 's/ (-[A-Za-z])/\n\1/g' <<<"$1")
}
reach() { # host -> VIA, the options to get there. With -J assh is out of the way: give ssh the address and key name it knows.
	local a
	VIA=("${WAY[@]}")
	[[ " ${WAY[*]} " == *" -J "* ]] || return 0
	a=$(hosts | awk -F'\t' -v h="${1##*@}" '$1 == h { print $3; exit }')
	[[ -z $a ]] || VIA+=(-o "HostName=$a" -o "HostKeyAlias=${1##*@}")
}
kept() { # the options as one line, for our files
	local all=("${WAY[@]}" "${FWD[@]}")
	echo "${all[*]}" | sed -E 's/(^| )-v//g; s/^ //'
}
spec() { # letter, what was typed -> what ssh wants. 8787 | cn04:8787 | 8080:80 | 8787:cn04:49171 | address:8787:cn04:49171
	local f
	[[ $2 =~ ^[][A-Za-z0-9._:/*-]+$ ]] || die "not a tunnel: $2"
	if [[ $2 == *[][/]* ]]; then echo "$2"; return; fi
	IFS=: read -ra f <<<"$2"
	case ${#f[@]} in
	1) f=("$(free "$1" "$2")" localhost "$2") ;;
	2) if [[ ${f[0]} =~ ^[0-9]+$ ]]; then f=("${f[0]}" localhost "${f[1]}"); else f=("$(free "$1" "${f[1]}")" "${f[0]}" "${f[1]}"); fi ;;
	esac
	[[ ${#f[@]} -le 4 && ${f[-1]} =~ ^[0-9]+$ && ${f[-3]} =~ ^[0-9]+$ ]] || die "not a tunnel: $2 (e.g. 8787, cn04:8787, 8787:cn04:49171)"
	(IFS=:; echo "${f[*]}")
}
free() { # ports below 1024 are root's here: 443 becomes 10443
	if [[ $1 == -L && $2 =~ ^[0-9]+$ ]] && (($2 < 1024)); then echo $(($2 + 10000)); else echo "$2"; fi
}
port_of() { # -L or -D and its spec -> the port that opens here
	local s=$2
	[[ $1 != -L ]] || s=${s%:*:*}
	echo "${s##*:}"
}
busy() { # port -> who has it, or nothing
	local l
	l=$(ss -ltnpH "sport = :$1" 2>/dev/null | head -n 1)
	[[ -n $l ]] || return 1
	if [[ $l =~ \(\(\"([^\"]+)\" ]]; then echo "${BASH_REMATCH[1]}"; else echo "another program"; fi
}
arrow() { # letter, spec, host -> what the tunnel does, in words
	local s=$2 h=${3##*@} at to near
	at=localhost:$(port_of "$1" "$2")
	case $1 in
	-D) echo "$TEAL$at$N  →  $B$h$N network ${DIM}(SOCKS proxy)$N" ;;
	-L | -R)
		if [[ $s == *[][/]* ]]; then echo "$TEAL$1 $s$N"; return; fi
		to=${s##*:}; s=${s%:*}; near=${s##*:}; s=${s%:*}
		if [[ $1 == -R ]]; then echo "$B$h$N:${s##*:}  →  $TEAL$near:$to$N ${DIM}(here)$N"
		elif [[ $near == localhost || $near == 127.0.0.1 || $near == "$h" ]]; then echo "$TEAL$at$N  →  $B$h$N:$to"
		else echo "$TEAL$at$N  →  $B$near$N:$to ${DIM}(via $h)$N"; fi
		;;
	esac
}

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
if have; then c=$(($($t list-windows -t "$s" | wc -l))); line "166;227;161" "●" "open, $c window$([ $c -eq 1 ] || echo s)"; else line "250;179;135" "○" "new session"; fi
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
	local info via i
	IFS=$'\t' read -r info via < <(about "$1")
	for ((i = 0; i < ${#WAY[@]}; i++)); do
		[[ ${WAY[i]} != -J ]] || via=${WAY[i + 1]}
		[[ ${WAY[i]} != -p ]] || info="${info%:*}:${WAY[i + 1]}"
	done
	printf '\n  %s󰣀 %s%s%s  %s%s%s%s\n' "$MAUVE" "$B" "$1" "$N" "$DIM" "$info" "${via:+  ← $via}" "$N"
}
connect() {
	local host=$1 session=$2 start rc took key what keep i who tunnels
	what="$B$host$N · $B$session$N"
	keep=$(kept)
	reach "$host"
	while :; do
		banner "$host"
		tunnels=()
		for ((i = 0; i < ${#FWD[@]}; i += 2)); do
			if [[ ${FWD[i]} != -R ]] && who=$(busy "$(port_of "${FWD[@]:i:2}")"); then
				say "$PEACH!$N $(port_of "${FWD[@]:i:2}") is in use here ($who), skipping that tunnel"
			else
				tunnels+=("${FWD[@]:i:2}")
				say "$MAUVE⇄$N $(arrow "${FWD[@]:i:2}" "$host")"
			fi
		done
		if ((${#tunnels[@]})); then
			ID=$EPOCHSECONDS-$$
			(umask 077 && mkdir -p "$RUN")
			printf '%s\n' "$EPOCHSECONDS|$host|$session|$$" "${tunnels[*]}" "$DESC" >"$RUN/$ID"
		fi
		start=$EPOCHSECONDS
		# Job control gives ssh a process group of its own: the tmux here then sees ssh, not bash, and names the window
		# after the server. LocalCommand runs once the login has worked.
		set -m
		ssh -t -o PermitLocalCommand=yes -o "LocalCommand='$SELF' --connected '$host' '$session' '$keep'" \
			"${VIA[@]}" "${tunnels[@]}" "$host" "$(remote attach "$session")"
		rc=$?
		set +m
		((!${#tunnels[@]})) || rm -f "$RUN/$ID"
		took=$(span $((EPOCHSECONDS - start)))
		case $rc in
		0) say "$GREEN●$N $what  $DIM$took · session still open there$N"; return 0 ;;
		80) say "$DIM○$N $what  $DIM$took · session closed$N"; return 0 ;;
		81) say "$PEACH!$N no tmux there, opening a plain shell"; exec ssh -t "${VIA[@]}" "${tunnels[@]}" "$host" ;;
		82) say "$RED✖$N $what  ${DIM}tmux failed there, the reason is above$N"; return 1 ;;
		255) ;;
		*) return $rc ;;
		esac
		# A lost connection leaves the terminal as the tmux over there had it: other screen, mouse reports, no cursor.
		if [[ -t 1 ]]; then
			printf '\e[?1049l\e[?1000l\e[?1002l\e[?1003l\e[?1004l\e[?1006l\e[?2004l\e[?1l\e>\e[>4m\e[?25h\e[0m'
			stty sane 2>/dev/null
		fi
		if recent | awk -v h="$host" -v s="$session" -v t="$start" '$2 == h && $3 == s && $1 >= t { f = 1 } END { exit !f }'; then
			say "$RED✖$N $what  ${DIM}connection lost ($took), the session goes on there$N"
		else
			say "$RED✖$N $B$host$N  ${DIM}could not connect$N"
		fi
		again || return 255
	done
}
again() {
	local key
	[[ -t 0 ]] || return 1
	printf '    %sEnter%s try again   %sq%s quit ' "$MAUVE" "$N" "$MAUVE" "$N"
	while IFS= read -rsn1 key; do [[ -z $key || $key == [qQ] ]] && break; done
	printf '\n'
	[[ -z ${key:-} ]]
}

# ── Tunnels on their own ─────────────────────────────────────────────────────
clean() { local t=${1//[[:cntrl:]|]/ }; echo "${t:0:60}"; } # text from the other end, or typed: one short line
probe() { # port here, port there -> what answers|its address in a browser
	local got rc out code title
	# shellcheck disable=SC2016
	got=$(timeout 4 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$0" || exit 9
		IFS= read -r -t 2 -n 80 l <&3; echo "$?|$l"' "$1" 2>/dev/null | tr -d '\0')
	rc=${got%%|*} got=${got#*|}
	case $got in
	RFB*) echo "VNC screen|"; return ;;
	SSH-*) echo "SSH server|"; return ;;
	*mysql* | *MariaDB*) echo "MySQL / MariaDB|"; return ;;
	?*) echo "$(clean "$got")|"; return ;;
	esac
	if [[ $rc == 1 ]]; then echo "!nothing listens on that port over there|"; return; fi
	for title in http https; do
		out=$(curl -skL --max-redirs 3 -m 5 -w '\n%{http_code}' "$title://localhost:$1/" 2>/dev/null | tr -d '\0')
		code=${out##*$'\n'}
		[[ $code =~ ^[1-5][0-9][0-9]$ && ! ($code == 400 && $title == http) ]] || continue
		got=$(tr '\n' ' ' <<<"$out" | grep -oiP '<title[^>]*>\s*\K[^<]+' | head -n 1)
		echo "$(clean "${got:-web page}")|$title://localhost:$1"
		return
	done
	case $2 in
	3389) echo "probably remote desktop|" ;;
	5432) echo "probably PostgreSQL|" ;;
	6379) echo "probably Redis|" ;;
	*) echo "connects, but does not say what it is|" ;;
	esac
}
load() { # id -> T_*, the options and the labels of an open tunnel
	local i
	mapfile -t i <"$RUN/$1" 2>/dev/null
	((${#i[@]} >= 3)) || return 1
	IFS='|' read -r T_START T_HOST T_SESSION T_PID <<<"${i[0]}"
	T_OPTIONS=${i[1]} T_DESC=${i[2]} T_LABELS=("${i[@]:3}")
}
alive() { # id, after load
	if [[ -n $T_SESSION ]]; then kill -0 "$T_PID" 2>/dev/null
	else ssh -S "$RUN/$1.sock" -O check "$T_HOST" 2>/dev/null; fi
}
save() { printf '%s\n' "$T_START|$T_HOST||" "$T_OPTIONS" "$T_DESC" "${T_LABELS[@]}" >"$RUN/$1"; }
note() { # keep it for the list of tunnels
	mkdir -p "$STATE"
	printf '%s|%s|%s|%s\n' "$EPOCHSECONDS" "$T_HOST" "$T_OPTIONS" "$T_DESC" >>"$TUNNELS"
}
used() { # newest first, each tunnel once
	[[ -r $TUNNELS ]] || return 0
	tac "$TUNNELS" | awk -F'|' 'NF == 4 && !seen[$2, $3]++'
}
close() { ssh -S "$RUN/$1.sock" -O exit "$T_HOST" >/dev/null 2>&1; rm -f "$RUN/$1" "$RUN/$1.sock"; }
raise() { # id, host: ssh asks what it has to ask, then goes to the background when every tunnel stands
	local err rc
	err=$(mktemp)
	reach "$2"
	(umask 077 && mkdir -p "$RUN")
	set -m # a Ctrl-C on our screen must not reach it
	ssh -f -N -M -S "$RUN/$1.sock" -o ExitOnForwardFailure=yes -o PermitLocalCommand=no -o ServerAliveInterval=15 \
		-o ServerAliveCountMax=3 "${VIA[@]}" "${FWD[@]}" "$2" 2>"$err" >/dev/null
	rc=$?
	set +m
	((rc == 0)) || ERROR=$(grep -v DEBUG "$err" | tail -n 1)
	rm -f "$err"
	return $rc
}
ask() { # what stands behind each tunnel -> T_LABELS
	local i
	T_LABELS=()
	for ((i = 0; i < ${#FWD[@]}; i += 2)); do
		case ${FWD[i]} in
		-L) T_LABELS+=("$(probe "$(port_of "${FWD[@]:i:2}")" "${FWD[i + 1]##*:}")") ;;
		-D) T_LABELS+=("proxy for the browser: socks5h://localhost:$(port_of "${FWD[@]:i:2}")|") ;;
		*) T_LABELS+=("|") ;;
		esac
	done
}
screen() { # the still part
	local i label url mark
	banner "$T_HOST"
	[[ -z $T_DESC ]] || say "$T_DESC"
	printf '\n'
	for ((i = 0; i < ${#FWD[@]}; i += 2)); do
		IFS='|' read -r label url <<<"${T_LABELS[i / 2]:-}"
		mark="$MAUVE⇄$N"
		[[ $label != !* ]] || mark="$PEACH!$N"
		say "$mark $(arrow "${FWD[@]:i:2}" "$T_HOST")"
		[[ -z $label$url ]] || say "   $DIM${label#!}$N${url:+  $url}"
	done
	printf '\n'
}
watch_tunnel() { # id -> 0 closed or left alone, 1 lost
	local i ports='' key url='' stop='' count keys
	k() { printf '%s%s%s %s   ' "$MAUVE" "$1" "$N" "$2"; }
	for ((i = 0; i < ${#FWD[@]}; i += 2)); do [[ ${FWD[i]} == -R ]] || ports+="${ports:+ or }sport = :$(port_of "${FWD[@]:i:2}")"; done
	for i in "${T_LABELS[@]}"; do [[ -n $url || $i != *\|http* ]] || url=${i#*|}; done
	keys="${url:+$(k o "open in browser")}$(k a describe)$(k b "leave in background")$(k Ctrl-C close)"
	trap 'stop=1' INT
	while [[ -z $stop ]]; do
		alive "$1" || { trap - INT; printf '\r\e[K'; return 1; }
		count=0
		[[ -z $ports ]] || count=$(ss -tnH state established "( $ports )" 2>/dev/null | wc -l)
		printf '\r\e[K  %s●%s open  %s%s · %s connection%s%s     %s' "$GREEN" "$N" "$DIM" "$(span $((EPOCHSECONDS - T_START)))" "$count" "$( ((count == 1)) || echo s)" "$N" "$keys"
		key=''
		IFS= read -rsn1 -t 1 key
		case $key in
		o) [[ -z $url ]] || (setsid -f xdg-open "$url" >/dev/null 2>&1) ;;
		a)
			trap - INT
			printf '\r\e[K'
			IFS= read -rep '  description: ' T_DESC
			T_DESC=$(clean "$T_DESC")
			save "$1"; note
			screen
			trap 'stop=1' INT
			;;
		b) trap - INT; printf '\r\e[K'; say "$GREEN●$N open in the background  ${DIM}to see or close it: skt -t$N"; return 0 ;;
		esac
	done
	trap - INT
	close "$1"
	printf '\r\e[K'
	say "$DIM○$N tunnel closed  $DIM$(span $((EPOCHSECONDS - T_START)))$N"
}
tunnel() { # host: open FWD and watch it
	local i who id=$EPOCHSECONDS-$$ tries=0
	((${#FWD[@]})) || die "-N needs a tunnel: -L, -R or -D"
	for ((i = 0; i < ${#FWD[@]}; i += 2)); do
		[[ ${FWD[i]} != -R ]] || continue
		! who=$(busy "$(port_of "${FWD[@]:i:2}")") || die "$(port_of "${FWD[@]:i:2}") is in use here ($who). Open tunnels: skt -t"
	done
	T_HOST=$1 T_OPTIONS=$(kept) T_DESC=$DESC T_SESSION='' T_LABELS=()
	[[ -n $T_DESC ]] || T_DESC=$(used | awk -F'|' -v h="$1" -v o="$T_OPTIONS" '$2 == h && $3 == o { print $4; exit }')
	while :; do
		if [[ -t 1 ]]; then
			((tries)) || banner "$1"
			printf '  %sconnecting%s' "$DIM" "$N"
		fi
		if raise "$id" "$1"; then
			T_START=$EPOCHSECONDS
			[[ ! -t 1 ]] || printf '\r\e[K  %slooking at the other end%s' "$DIM" "$N"
			ask
			save "$id"; note
			if [[ -t 1 ]]; then ((tries)) && printf '\r\e[K' || printf '\r\e[K\e[2A\e[J'; fi
			screen
			if [[ ! -t 0 || ! -t 1 ]]; then say "open in the background, to close it: skt -t"; return 0; fi
			tries=0
			watch_tunnel "$id" && return
			say "$PEACH!$N connection lost, connecting again"
			tries=1
		elif ((!tries)); then
			printf '\r\e[K'
			say "$RED✖$N $B$1$N  $DIM${ERROR:-could not connect}$N"
			again || return 255
		else
			printf '\r\e[K  %s!%s %s  %sagain in %s s, Ctrl-C gives up%s' "$PEACH" "$N" "${ERROR:-could not connect}" "$DIM" $((tries * 5)) "$N"
			sleep $((tries * 5)) || return 255
			((tries >= 6)) || tries=$((tries + 1))
			printf '\r\e[K'
		fi
	done
}
short() { # options, host -> its tunnels on one line
	local FWD=() WAY=() i out
	options "$1"
	out=$(arrow "${FWD[@]:0:2}" "$2")
	for ((i = 2; i < ${#FWD[@]}; i += 2)); do out+="$([[ $i == 2 ]] && echo "  $DIM+$N" || echo "$DIM,$N") $TEAL$(port_of "${FWD[@]:i:2}")$N"; done
	echo "$out"
}
tunnel_rows() { # kind, reference, what to show: the open ones, then what was opened before
	local f id seen=$'\n' at host opts desc label
	for f in "$RUN"/*; do
		[[ -f $f && $f != *.sock ]] || continue
		id=${f##*/}
		load "$id" || continue
		alive "$id" || { rm -f "$f" "$f.sock"; continue; }
		label=${T_DESC:-${T_LABELS[0]:-}}; label=${label%%|*} label=${label#!}
		seen+="$T_HOST|$T_OPTIONS"$'\n'
		printf 'open\t%s\t%s●%s %s%s%s  %s%s%s\n' "$id" "$GREEN" "$N" "${label:+$B$TEXT$label$N  }" "$(short "$T_OPTIONS" "$T_HOST")" '' \
			"$DIM" "open $(span $((EPOCHSECONDS - T_START)))${T_SESSION:+, with session $T_SESSION}" "$N"
	done
	while IFS='|' read -r at host opts desc; do
		[[ $seen != *$'\n'"$host|$opts"$'\n'* ]] || continue
		printf 'used\t%s|%s\t%s󰋚%s %s%s%s%s%s\n' "$host" "$opts" "$MAUVE" "$N" "${desc:+$B$TEXT$desc$N  }" "$(short "$opts" "$host")" "  $DIM" "$(ago $((EPOCHSECONDS - at)))" "$N"
	done < <(used | head -n 30)
}
tunnels() { # what to look for, may be empty
	local list out key kind ref one=()
	[[ -z $1 ]] || one=(--select-1)
	while :; do
		list=$(tunnel_rows)
		[[ -n $list ]] || die "no tunnels yet. Example: skt -N -L 8787 <host>"
		if [[ ! -t 0 || ! -t 1 ]] || ! command -v fzf >/dev/null; then cut -f3- <<<"$list"; return; fi
		out=$(SKT_COLOR=1 fzf "${THEME[@]}" --height=60% --min-height=14 --delimiter='\t' --with-nth=3.. --query="$1" "${one[@]}" \
			--border-label=' ⇄ tunnels ' --header='Enter open, or back to its screen   Ctrl-X close, or drop from the list   Esc quit' \
			--expect=ctrl-x <<<"$list") || return 0
		key=${out%%$'\n'*} out=${out#*$'\n'}
		IFS=$'\t' read -r kind ref _ <<<"$out"
		if [[ $kind == open ]]; then
			load "$ref" || continue
			if [[ -n $T_SESSION ]]; then say "this tunnel belongs to session $T_SESSION on $T_HOST and closes when you leave it"; return; fi
			if [[ $key == ctrl-x ]]; then close "$ref"; one=(); continue; fi
			options "$T_OPTIONS"
			screen
			watch_tunnel "$ref" || { rm -f "$RUN/$ref" "$RUN/$ref.sock"; say "$PEACH!$N connection lost, connecting again"; tunnel "$T_HOST"; }
			return
		fi
		if [[ $key == ctrl-x ]]; then
			awk -F'|' -v k="$ref" '$2 "|" $3 != k' "$TUNNELS" >"$TUNNELS.new" && mv -f "$TUNNELS.new" "$TUNNELS"
			one=()
			continue
		fi
		options "${ref#*|}"
		tunnel "${ref%%|*}"
		return
	done
}

# ── Sessions over there ──────────────────────────────────────────────────────
fetch() { # host -> its answer to "list" in LIST
	local out err pid i=0 marks=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏) rc
	out=$(mktemp) err=$(mktemp)
	reach "$1"
	ssh -n -o BatchMode=yes -o PermitLocalCommand=no "${VIA[@]}" "$1" "$(remote list "")" >"$out" 2>"$err" &
	pid=$!
	if [[ -t 2 ]]; then
		while kill -0 $pid 2>/dev/null; do
			printf '\r  %s%s%s %sasking %s%s' "$MAUVE" "${marks[i++ % 10]}" "$N" "$DIM" "$1" "$N" >&2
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
		printf '%s\t%s %s%s%s%*s  %s%2s %-7s  %s%s%s\n' "$name" "$mark" "$B$TEXT" "$name" "$N" "$pad" '' \
			"$DIM" "$n" "$( ((n == 1)) && echo window || echo windows)" "$age" "$( ((on)) && echo " · attached")" "$N"
	done <<<"$LIST"
}
list() {
	local rc
	fetch "$1"
	rc=$?
	((rc != 81)) || die "$1: no tmux there"
	((rc == 0)) || die "$1: ${ERROR:-could not connect}"
	banner "$1"
	say "$DIM${LIST%%|*}$N"
	if [[ $LIST == *$'\n'* ]]; then sessions | cut -f2- | sed 's/^/  /'; else say "${DIM}no open sessions$N"; fi
}
pick_session() { # host -> connect to the one chosen, or to a new one with the typed name
	local rc got
	fetch "$1"
	rc=$?
	((rc == 0 || rc == 81)) || die "$1: ${ERROR:-could not connect}"
	[[ $LIST == *$'\n'* ]] || { connect "$1" "$DEFAULT"; return; }
	got=$(sessions | fzf "${THEME[@]}" --height=50% --min-height=12 --delimiter='\t' --with-nth=2.. \
		--border-label=" 󰣀 $1 · ${LIST%%|*} " --header='Enter attach   type a new name and Enter for a new session' \
		--bind='enter:accept-or-print-query') || return 0
	got=${got%%$'\t'*}
	[[ -n $got ]] || return 0
	check_session "$got"
	connect "$1" "$got"
}

# ── The picker ───────────────────────────────────────────────────────────────
rows() { # host, session, options or "-", what to show: first what was used last, then every server
	awk -F'\t' -v now="$EPOCHSECONDS" -v def="$DEFAULT" -v n="$N" -v b="$B$TEXT" -v dim="$DIM" -v mauve="$MAUVE" -v teal="$TEAL" '
		function ago(s) {
			if (s < 60) return "just now"
			if (s < 3600) return int(s / 60) " min ago"
			if (s < 86400) return int(s / 3600) " h ago"
			return int(s / 86400) (s < 172800 ? " day ago" : " days ago")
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
		{
			split($0, r, " ")
			opts = extra = $0; if (!sub(/^[^ ]+ [^ ]+ [^ ]+ /, "", opts)) opts = extra = ""
			else { 
				extra = opts; gsub(/-J /, "← ", extra); gsub(/-[LRD] /, "⇄ ", extra); gsub(/:localhost:/, ":", extra)
				k = split(extra, x, " "); extra = ""
				for (i = 1; i <= k; i++) { if (split(x[i], q, ":") == 2 && q[1] == q[2]) x[i] = q[1]; extra = extra (i > 1 ? " " : "") x[i] }
			}
			if (++shown <= 12) printf "%s\t%s\t%s\t%s󰋚%s %s%s%s  %s%s%s  %s%s  %s%s\n", r[2], r[3], opts == "" ? "-" : opts, mauve, n, b, pad(r[2], w), n, teal, pad(r[3], 10), n, dim, pad(ago(now - r[1]), 12), where(r[2]) (extra == "" ? "" : "  " extra), n
		}
		END {
			if (w > 30) w = 30
			for (i = 1; i <= count; i++)
				printf "%s\t%s\t-\t  %s%s%s  %s%s%s%s\n", host[i], def, b, pad(host[i], w), n, dim, where(host[i]), via[host[i]] == "" ? "" : "  ← " via[host[i]], n
		}' <(hosts) <(recent)
}
preview() { # host: address, way, sessions used there
	local info via at host session any=''
	IFS=$'\t' read -r info via < <(about "$1")
	printf '\n %s󰣀 %s%s%s\n\n' "$MAUVE" "$B" "$1" "$N"
	printf ' %saddress%s  %s\n' "$DIM" "$N" "$info"
	[[ -z $via ]] || printf ' %svia%s      %s\n' "$DIM" "$N" "$via"
	while read -r at host session _; do
		[[ $host == "$1" ]] || continue
		[[ -n $any ]] || printf '\n %slast sessions%s\n' "$DIM" "$N"
		any=1
		printf ' %s󰋚%s %-14s %s%s%s\n' "$MAUVE" "$N" "$session" "$DIM" "$(ago $((EPOCHSECONDS - at)))" "$N"
	done < <(recent)
}
pick() {
	local out key host session opts
	command -v fzf >/dev/null || die "fzf is not installed; name the server: skt <host>"
	out=$(rows | SKT_COLOR=1 fzf "${THEME[@]}" --delimiter='\t' --with-nth=4.. --border-label=' 󰣀 skt ' \
		--header='Enter connect   Ctrl-S sessions there   Ctrl-T tunnels   Esc quit' \
		--preview="'$SELF' --preview {1}" --preview-window='right,38%,border-left,<38(hidden)' \
		--expect=ctrl-s,ctrl-t --bind='enter:accept-or-print-query') || return 0
	key=${out%%$'\n'*} out=${out#*$'\n'}
	if [[ $key == ctrl-t ]]; then tunnels ''; return; fi
	IFS=$'\t' read -r host session opts _ <<<"$out"
	[[ ${opts:--} == - ]] || options "$opts"
	[[ -n $host ]] || return 0
	check_host "$host" # may be typed: user@host
	if [[ $key == ctrl-s ]]; then pick_session "$host"; else connect "$host" "${session:-$DEFAULT}"; fi
}

usage() {
	local c=$MAUVE$B d=$DIM n=$N
	cat <<-E

		  ${MAUVE}󰣀 ${B}skt$n  ${d}ssh to a server, into the tmux session you left there$n

		  ${c}skt$n                       pick a server from the list
		  ${c}skt$n <host>                session "$DEFAULT": attach, or create it
		  ${c}skt$n <host> <session>      the session you name
		  ${c}skt -$n                     the last one again, same way and tunnels
		  ${c}skt -s$n <host>             pick one of the sessions there
		  ${c}skt -l$n <host>             list the sessions there

		  ${B}Way$n
		  ${c}-J$n <jump>                 through this host first
		  ${c}-p$n <port>                 ssh port; host:port works too
		  ${c}-b$n                        the shared tmux/byobu, even where kt is installed

		  ${B}Tunnels$n  ${d}open with the session and close with the connection$n
		  ${c}-L$n 8787                   8787 here → 8787 on the server
		  ${c}-L$n cn04:8787              8787 here → cn04:8787, reached from the server
		  ${c}-L$n 8787:cn04:49171        the long form of ssh
		  ${c}-D$n [port]                 SOCKS proxy: browse from the server's network (default port $SOCKS)
		  ${c}-R$n 8080:80                the other way: 8080 on the server → 80 here
		  ${c}-N$n                        no session, only the tunnel, with a status screen
		  ${c}-m$n "text"                 describe the tunnel
		  ${c}skt -t$n [search]           tunnels: the open ones and those you used before

	E
}

main() {
	local mode=connect args=() last host session opts word flag value
	SHARED=''
	while (($#)); do
		case $1 in
		--connected) remember "$2" "$3" "${4:-}"; return ;;
		--preview) preview "$2"; return ;;
		--hosts) hosts | awk -F'\t' '{ print $1 ":" ($2 == "" ? "" : $2 "@") ($3 == "" ? $1 : $3) }'; return ;;
		--sessions) { echo "$DEFAULT"; recent | awk -v h="${2:-}" '$2 == h { print $3 }'; } | awk '!s[$0]++'; return ;;
		-) last=$(recent | head -n 1); [[ -n $last ]] || die "no earlier connection"
			read -r _ host session opts <<<"$last"; args=("$host" "$session"); [[ -z $opts ]] || options "$opts" ;;
		--help) usage; return ;;
		--*) die "unknown option: $1 (help: skt -h)" ;;
		-*) # as with ssh: letters may stick together, and so may a letter and its value (-ND4999)
			word=${1#-}
			while [[ -n $word ]]; do
				flag=${word:0:1} word=${word:1}
				case $flag in
				h) usage; return ;;
				l) mode=list ;;
				s) mode=select ;;
				t) mode=tunnels ;;
				N) mode=tunnel ;;
				b) SHARED=1 ;;
				v) option -v '' ;;
				[LRDJpm])
					if [[ -n $word ]]; then value=$word word=''
					elif [[ $flag == D && ! ${2:-} =~ ^([A-Za-z0-9.*-]+:)?[0-9]+$ ]]; then value=$SOCKS
					elif (($# > 1)); then shift; value=$1
					else die "-$flag takes a value (help: skt -h)"; fi
					if [[ $flag == m ]]; then DESC=$(clean "$value"); else option "-$flag" "$value"; fi
					;;
				*) die "unknown option: -$flag (help: skt -h)" ;;
				esac
			done
			;;
		*) args+=("$1") ;;
		esac
		shift
	done
	((${#args[@]} <= 2)) || die "two names at most: skt <host> <session>"
	if [[ $mode == tunnels ]]; then tunnels "${args[*]:-}"; return; fi
	if ((!${#args[@]})); then
		[[ $mode == connect && ${#WAY[@]} == 0 && ${#FWD[@]} == 0 ]] || die "which server?"
		pick
		return
	fi
	if [[ ${args[0]} =~ ^([^:]+):([0-9]+)$ ]]; then args[0]=${BASH_REMATCH[1]}; option -p "${BASH_REMATCH[2]}"; fi
	check_host "${args[0]}"
	check_session "${args[1]:-$DEFAULT}"
	case $mode in
	list) list "${args[0]}" ;;
	select) pick_session "${args[0]}" ;;
	tunnel) tunnel "${args[0]}" ;;
	*) connect "${args[0]}" "${args[1]:-$DEFAULT}" ;;
	esac
}

main "$@"
