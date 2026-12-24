#!/usr/bin/env bash
# anotes - open anote in a terminal window of its own (Alt+N in margo). Usage: anotes -h
set -uo pipefail

for dir in /bin /usr/bin /usr/local/bin "$HOME/bin" "$HOME/.local/bin"; do
	[[ :${PATH:-}: == *:$dir:* ]] || PATH=$dir:${PATH:-}
done
export PATH

CLASS=anote # margo's window rule goes by it

usage() {
	cat <<-E

		  anotes [option]       open anote in a window of its own

		  -t                    one-line commands
		  -M                    files
		  -s                    search
		  -c                    edit or create a file
		  -S, -A                scratch page
		  -a <text>             add a note without opening a window
		  -r                    close the open window and open it again
		  -k                    close the open window
		  -d                    do not hold the terminal
		  Anything else goes to anote as it is (anote -h).

	E
}
terminal() { # -> TERMINAL, the command that opens a window
	if command -v kitty >/dev/null; then TERMINAL=(kitty --class "$CLASS" --instance-group "$CLASS" --single-instance -T Anote -e)
	elif command -v foot >/dev/null; then TERMINAL=(foot "--app-id=$CLASS" --title=Anote)
	elif command -v alacritty >/dev/null; then TERMINAL=(alacritty --class "$CLASS" -t Anote -e)
	else return 1; fi
}
close() { pkill -f -- "--(class|app-id)[ =]$CLASS( |\$)"; }

args=() detach=''
while (($#)); do
	case $1 in
	-h | --help) usage; exit ;;
	-a | --auto) shift; exec anote -a "$@" ;;
	-k | --kill) close; exit ;;
	-r | --restart) close; sleep 0.3 ;;
	-d | --daemon) detach=1 ;;
	-t | --single) args+=(-S) ;;
	-S | --scratch | -A | --audit) args+=(--scratch) ;;
	-c | --create) args+=(-e) ;;
	*) args+=("$1") ;;
	esac
	shift
done

terminal || exec anote "${args[@]}"
# The window closes with anote, so what was copied is said in a notification. It is not part of the tmux it may have been
# started from.
run=("${TERMINAL[@]}" env -u TMUX -u TMUX_PANE ANOTE_NOTIFY=1 anote "${args[@]}")
if [[ -n $detach ]]; then setsid -f "${run[@]}" >/dev/null 2>&1; else exec "${run[@]}"; fi
