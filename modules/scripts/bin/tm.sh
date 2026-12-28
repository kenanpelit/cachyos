#!/usr/bin/env bash
# ==============================================================================
# Script: tm.sh
# Description: Comprehensive Tmux management tool for sessions, layouts, buffers, and plugins
# Usage: tm.sh <module> [command] [parameters]
# ==============================================================================
#######################################
#
# tm.sh - Tmux manager
#
# Version: 2.0.0
# Date: 2025-10-30
# Author: Kenan Pelit
# Description: Comprehensive Tmux management, session, layouts, buffers, plugins, and more
#
# Several tmux helpers in one command line tool:
#
# - Sessions:
#   - Create, attach, end, list
#   - Names taken from the git repository or the directory
#   - Layout templates (1-5 panes)
#
# - Clipboard and buffers:
#   - Tmux buffers
#   - System clipboard
#   - Quick access to frequent commands
#
# - Plugins:
#   - Install and update
#   - TPM integration
#
# - Configuration:
#   - Back up and restore
#   - Terminal integration (kitty/alacritty)
#
# License: MIT
#
#######################################

# Strict error handling
set -euo pipefail

# Script metadata
readonly SCRIPT_NAME="${0##*/}"

# Resolve script path once (portable)
resolve_script_path() {
	local src="${BASH_SOURCE[0]:-$0}"
	if command -v realpath >/dev/null 2>&1; then
		realpath "$src"
	elif readlink -f "$src" >/dev/null 2>&1; then
		readlink -f "$src"
	else
		printf '%s\n' "$src"
	fi
}

cmd_exists() { command -v "$1" >/dev/null 2>&1; }

require_cmd() {
	local name="$1"
	if ! cmd_exists "$name"; then
		error "Command not found: $name"
		exit 1
	fi
}

# Global configuration
readonly VERSION="2.0.0"
readonly CONFIG_DIR="${HOME}/.config/tmux"
readonly PLUGIN_DIR="${CONFIG_DIR}/plugins"
readonly FZF_DIR="${CONFIG_DIR}/fzf"
readonly DEFAULT_SESSION="KENP"
readonly BACKUP_GLOB="tmux_backup_*.tar.gz"
readonly HISTORY_LIMIT=100
SCRIPT_PATH="$(resolve_script_path)"
TMUX_BIN="$(command -v tmux 2>/dev/null || true)"
readonly SCRIPT_PATH TMUX_BIN

tmux_cmd() {
	"${TMUX_BIN:-tmux}" "$@"
}

# Soft tmux call: a failure is logged with DEBUG=1 and does not stop the script.
# Under set -e a plain "|| true" swallowed it silently.
tmux_try() {
	if ! tmux_cmd "$@" 2>/dev/null; then
		debug "tmux failed: $*"
		return 1
	fi
}

# Directories are created when they are needed (a top-level mkdir used to
# write to the file system even for "tm.sh version" / "help"). Whoever
# uses one creates it with ensure_dir.
ensure_dir() {
	local d="$1"
	[[ -d "$d" ]] && return 0
	if ! mkdir -p "$d" 2>/dev/null; then
		error "Could not create directory: $d"
		return 1
	fi
}

# Colours: off without a TTY or with NO_COLOR.
# log() writes to stdout, error() to stderr; both have to be a TTY.
if [[ -t 1 && -t 2 && -z "${NO_COLOR:-}" ]]; then
	RED='\033[0;31m'
	GREEN='\033[0;32m'
	YELLOW='\033[1;33m'
	BLUE='\033[0;34m'
	MAGENTA='\033[0;35m'
	CYAN='\033[0;36m'
	NC='\033[0m'
else
	RED='' GREEN='' YELLOW='' BLUE='' MAGENTA='' CYAN='' NC=''
fi
readonly RED GREEN YELLOW BLUE MAGENTA CYAN NC

# Messages, with a timestamp
log() {
	local level="$1"
	local color="$2"
	shift 2 || true

	local ts
	if ! printf -v ts '%(%H:%M:%S)T' -1 2>/dev/null; then
		# Fallback (very old bash): external `date`.
		ts="$(date +%H:%M:%S)"
	fi

	printf '%b[%s]%b %b[%s]%b %s\n' "$color" "$ts" "$NC" "$color" "$level" "$NC" "$*"
}

info() {
	log "INFO" "$GREEN" "$*"
}

warn() {
	log "WARN" "$YELLOW" "$*"
}

error() {
	log "ERROR" "$RED" "$*" >&2
}

status() {
	log "STATUS" "$BLUE" "$*"
}

success() {
	log "SUCCESS" "$GREEN" "$*"
}

debug() {
	if [[ "${DEBUG:-0}" == "1" ]]; then
		log "DEBUG" "$MAGENTA" "$*" >&2
	fi
}

# Catppuccin Mocha arguments for fzf, scoped (exporting FZF_DEFAULT_OPTS
# overrode the user's own fzf settings while the script ran).
# Use them through fzf_themed().
_TM_FZF_THEME=(
	-e -i
	--info=inline
	--layout=reverse
	--border=rounded
	--margin=1
	--padding=1
	--ansi
	--pointer=▶
	--marker=✓
	--color='bg+:#313244,bg:#1e1e2e,spinner:#f5e0dc,hl:#f38ba8'
	--color='fg:#cdd6f4,header:#89b4fa,info:#cba6f7,pointer:#f5e0dc'
	--color='marker:#a6e3a1,fg+:#cdd6f4,prompt:#cba6f7,hl+:#f38ba8'
	--tiebreak=index
)
# Tokyo Night on every host but hay, as in tmux.conf (a later --color overrides an earlier one).
if [[ "$(uname -n)" != hay && "$(uname -n)" != hay.* ]]; then
	_TM_FZF_THEME+=(
		--color='bg+:#292e42,bg:#1a1b26,spinner:#bb9af7,hl:#f7768e'
		--color='fg:#c0caf5,header:#7aa2f7,info:#bb9af7,pointer:#ff9e64'
		--color='marker:#9ece6a,fg+:#c0caf5,prompt:#bb9af7,hl+:#f7768e'
	)
fi

# fzf with the theme. The theme comes first and the caller's arguments
# after it, so that a call can override --preview / --bind.
fzf_themed() {
	local prompt="${1:-Tmux} ❯ "
	local header="${2:-CTRL-R: Reload | ESC: Quit}"
	shift 2 || true
	fzf "${_TM_FZF_THEME[@]}" --prompt="$prompt" --header="$header" "$@"
}

#--------------------------------------
# HELPER FUNCTIONS
#--------------------------------------

# Is tmux installed
check_tmux() {
	if [[ -z "${TMUX_BIN:-}" ]]; then
		error "tmux is not installed. Install it first."
		exit 1
	fi
}

# Are we inside a tmux session
is_in_tmux() {
	[[ -n "${TMUX:-}" ]]
}

# Does the session exist (exact match)
has_session_exact() {
	check_tmux
	local name="${1:-}"
	[[ -z "$name" ]] && return 1

	# Prefer `has-session` (fast). Use `=name` for exact match when supported.
	if tmux_cmd has-session -t "=${name}" 2>/dev/null; then
		return 0
	fi

	# Fallback for older tmux: exact match via list + grep.
	tmux_cmd list-sessions -F "#{session_name}" 2>/dev/null | grep -Fxq -- "$name"
}

# Validate a session name
validate_session_name() {
	local name="$1"

	if [[ -z "$name" ]]; then
		error "The session name is empty."
		return 1
	fi

	if [[ "$name" =~ [^a-zA-Z0-9_.-] ]]; then
		error "Invalid session name: '$name'. Use letters, digits, dashes, underscores and dots only."
		return 1
	fi

	if [[ "${#name}" -gt 50 ]]; then
		error "The session name is too long (50 characters at most)."
		return 1
	fi

	return 0
}

# Session name from the git repository or the current directory
get_session_name() {
	local dir_name="${PWD##*/}"

	if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		local top
		top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
		if [[ -n "$top" ]]; then
			echo "${top##*/}"
			return 0
		fi
	fi

	echo "$dir_name"
}

# Attach to the session, or switch to it from inside tmux
attach_or_switch() {
	local session_name="$1"

	if ! has_session_exact "$session_name"; then
		error "No session named '$session_name'."
		return 1
	fi

	if is_in_tmux; then
		if ! tmux_cmd switch-client -t "=$session_name" 2>/dev/null; then
			error "Could not switch to session '$session_name'."
			return 1
		fi
	else
		if ! tmux_cmd attach-session -t "=$session_name" 2>/dev/null; then
			error "Could not attach to session '$session_name'."
			return 1
		fi
	fi

	success "Session '$session_name' is active."
}

# Check what a mode depends on
check_requirements() {
	local mode="$1"
	local req_failed=0

	case "$mode" in
	"session")
		check_tmux
		;;
	"buffer")
		check_tmux
		if ! is_in_tmux; then
			error "Not inside a tmux session. Run this from within tmux."
			req_failed=1
		fi
		;;
	"clipboard")
		# Clipboard backends:
		# - cliphist + wl-clipboard: pick from and delete in the history with fzf
		# - clipse: opens its own history screen (works without cliphist)
		#
		# Manual choice:
		#   TM_CLIPBOARD_BACKEND=cliphist tm.sh clip
		#   TM_CLIPBOARD_BACKEND=clipse   tm.sh clip
		local backend="${TM_CLIPBOARD_BACKEND:-auto}"

		# Auto-detect best available backend.
		if [[ "$backend" == "auto" ]]; then
			if command -v cliphist &>/dev/null && command -v wl-copy &>/dev/null; then
				backend="cliphist"
			elif command -v clipse &>/dev/null; then
				backend="clipse"
			else
				backend="cliphist"
			fi
		fi

		case "$backend" in
		cliphist)
			if ! command -v cliphist &>/dev/null; then
				error "cliphist is not installed!"
				info "Needed: cliphist + wl-clipboard (wl-copy/wl-paste)"
				req_failed=1
			fi
			if ! command -v wl-copy &>/dev/null; then
				error "wl-clipboard is not installed!"
				info "Needed: wl-clipboard (wl-copy/wl-paste)"
				req_failed=1
			fi
			;;
		clipse)
			if ! command -v clipse &>/dev/null; then
				error "clipse is not installed!"
				info "cliphist + wl-clipboard works as well."
				req_failed=1
			fi
			;;
		*)
			error "Unknown clipboard backend: $backend"
			req_failed=1
			;;
		esac

		if [[ "$req_failed" -ne 0 ]]; then
			info "Solutions:"
			info "  - (Recommended) cliphist + wl-clipboard (wl-copy/wl-paste)"
			info "  - Alternative: clipse"
			info "Choosing a backend:"
			info "  TM_CLIPBOARD_BACKEND=cliphist tm.sh clip"
			info "  TM_CLIPBOARD_BACKEND=clipse   tm.sh clip"
		fi
		;;
	"plugin")
		check_tmux
		if ! command -v git &>/dev/null; then
			error "git is not installed!"
			req_failed=1
		fi
		;;
	"speed")
		if ! command -v fzf >/dev/null 2>&1; then
			error "fzf is not installed!"
			req_failed=1
		fi
		if ! command -v find >/dev/null 2>&1; then
			error "find is missing (findutils)!"
			req_failed=1
		fi
		if [[ ! -d "$FZF_DIR" ]]; then
			warn "No command directory: $FZF_DIR"
			info "Creating it..."
			mkdir -p "$FZF_DIR"
		fi
		;;
	"all")
		check_tmux
		for cmd in fzf git; do
			if ! command -v "$cmd" &>/dev/null; then
				error "$cmd is not installed!"
				req_failed=1
			fi
		done
		;;
	esac

	return "$req_failed"
}

# Detect the terminal
detect_terminal() {
	if [[ -n "${KITTY_WINDOW_ID:-}" ]] || command -v kitty >/dev/null 2>&1; then
		echo "kitty"
	elif command -v alacritty >/dev/null 2>&1; then
		echo "alacritty"
	elif command -v foot >/dev/null 2>&1; then
		echo "foot"
	else
		echo "x-terminal-emulator"
	fi
}

# Check the tmux version
check_tmux_version() {
	local required_version="3.0"
	local current_version_str cur_major cur_minor req_major req_minor

	if ! command -v tmux_cmd >/dev/null 2>&1; then
		return 0
	fi

	current_version_str="$(tmux_cmd -V 2>/dev/null || true)"

	if [[ "$current_version_str" =~ ([0-9]+)\\.([0-9]+) ]]; then
		cur_major="${BASH_REMATCH[1]}"
		cur_minor="${BASH_REMATCH[2]}"
	else
		return 0
	fi

	# Simple version comparison (without bc)
	req_major="${required_version%%.*}"
	req_minor="${required_version##*.}"

	if [[ "$cur_major" -lt "$req_major" ]] ||
		[[ "$cur_major" -eq "$req_major" && "$cur_minor" -lt "$req_minor" ]]; then
		warn "tmux is old: ${cur_major}.${cur_minor} (recommended: $required_version+)"
	fi
}

#--------------------------------------
# SESSION MANAGEMENT
#--------------------------------------

# List all tmux sessions
list_sessions() {
	check_tmux

	local sessions
	if ! sessions="$(tmux_cmd list-sessions -F "#{session_name}: #{session_windows} windows, #{session_attached} attached#{?session_grouped, (grouped),}" 2>/dev/null)"; then
		warn "No active sessions"
		return 0
	fi

	info "Sessions:"
	while IFS= read -r line; do
		echo "  • $line"
	done <<<"$sessions"
}

# End a tmux session
kill_session() {
	local session_name="$1"

	if ! has_session_exact "$session_name"; then
		error "No session named '$session_name'"
		return 1
	fi

	# Warn when we are inside this session
	if is_in_tmux && [[ "$(current_session_id)" == "$(session_id_of "$session_name")" ]]; then
		warn "You are inside this session!"
		read -p "End it anyway? (y/N): " -n 1 -r
		echo
		if [[ ! $REPLY =~ ^[Yy]$ ]]; then
			info "Cancelled"
			return 0
		fi
	fi

	# The server also holds every other session: a failure is reported, never
	# answered by removing its sockets.
	if tmux_cmd kill-session -t "=$session_name" 2>/dev/null; then
		success "Session '$session_name' ended"
	else
		error "Could not end session '$session_name'"
		return 1
	fi
}

# Create a session, or attach to it if it exists
create_session() {
	local session_name="$1"
	local layout="${2:-}"

	if ! validate_session_name "$session_name"; then
		return 1
	fi

	if has_session_exact "$session_name"; then
		info "Session '$session_name' exists, attaching..."

		# Attached elsewhere and we are not inside tmux: create a new window
		if ! is_in_tmux && tmux_cmd list-sessions 2>/dev/null | grep -q "^${session_name}: .* (attached)$"; then
			warn "The session is attached elsewhere, creating a new window..."
			local window_count
			window_count=$(tmux_cmd list-windows -t "=$session_name" 2>/dev/null | wc -l)
			debug "Windows: $window_count"
			tmux_cmd new-window -t "=$session_name:" 2>/dev/null || warn "Could not create a new window"
		fi

		attach_or_switch "$session_name"
	else
		info "Creating session '$session_name'..."

		if ! tmux_cmd new-session -d -s "$session_name" 2>/dev/null; then
			error "Could not create session '$session_name'"
			return 1
		fi

		# Apply the layout, if one was given
		if [[ -n "$layout" ]]; then
			create_layout "$(session_id_of "$session_name")" "$layout"
		fi

		success "Session created, attaching..."
		attach_or_switch "$session_name"
	fi
}

# Open the session in a new terminal window
open_session_in_terminal() {
	local terminal_type="$1"
	local session_name="$2"
	local layout="${3:-1}"
	local class_name="tmux-$session_name"
	local title="Tmux: $session_name"
	local script_path

	script_path="${SCRIPT_PATH}"

	case "$terminal_type" in
	kitty)
		if ! cmd_exists kitty; then
			error "kitty is not installed!"
			return 1
		fi
		kitty --class="$class_name" \
			--title="$title" \
			--directory="$PWD" \
			-e bash -c "$script_path session create \"$session_name\" $layout" &
		;;
	alacritty)
		if ! cmd_exists alacritty; then
			error "alacritty is not installed!"
			return 1
		fi
		alacritty --class "$class_name" \
			--title "$title" \
			--working-directory "$PWD" \
			-e bash -c "$script_path session create \"$session_name\" $layout" &
		;;
	*)
		error "Unsupported terminal: $terminal_type"
		info "Supported terminals: kitty, alacritty"
		return 1
		;;
	esac

	success "Terminal started: '$session_name'"
}

#--------------------------------------
# LAYOUT FUNCTIONS
#--------------------------------------

# The id ($3) of the session this runs in. tmux sets no pane for a command run by
# a key, only the "socket,pid,session" in $TMUX, and asking without a target
# answers with whichever session was used last.
current_session_id() {
	local id=""
	if [[ -n "${TMUX_PANE:-}" ]]; then
		id="$(tmux_cmd display-message -p -t "$TMUX_PANE" '#{session_id}' 2>/dev/null || true)"
	fi
	if [[ -z "$id" && "${TMUX:-}" =~ ,([0-9]+)$ ]]; then
		id="\$${BASH_REMATCH[1]}"
	fi
	[[ -n "$id" ]] && printf '%s\n' "$id"
}

# The id of the session called exactly $1. Unlike a name, an id is never taken
# for a window.
session_id_of() {
	local id name
	while IFS=' ' read -r id name; do
		if [[ "$name" == "$1" ]]; then
			printf '%s\n' "$id"
			return 0
		fi
	done < <(tmux_cmd list-sessions -F '#{session_id} #{session_name}' 2>/dev/null)
	return 1
}

# Open a layout in a new window of the session with the id $1
create_layout() {
	local session_id="$1"
	local layout_num="$2"
	# Directory the layout windows start in; can be set through the environment.
	local cwd="${TM_LAYOUT_CWD:-$HOME}"
	# One split per word: pane that is split, direction, size of the new pane.
	# Panes count in the order they are made, the window's own is 0.
	local splits focus

	case "$layout_num" in
	1) splits="" focus=0 ;;
	2) splits="0:-v:80%" focus=1 ;;
	3) splits="0:-h:80% 1:-v:85%" focus=2 ;;
	4) splits="0:-h:80% 1:-v:80% 0:-v:80%" focus=2 ;;
	5) splits="0:-h:70% 1:-h:50% 0:-v:50% 3:-v:50%" focus=2 ;;
	*)
		error "Invalid layout number: $layout_num (1 to 5)"
		return 1
		;;
	esac

	# Every pane is addressed by its id: its index moves with each split, and
	# "the current pane" may be in another session. The window gets no name,
	# since `-n` turns off tmux's automatic one (icon + directory).
	local -a panes=()
	local pane split from axis size
	if ! pane="$(tmux_cmd new-window -t "$session_id:" -c "$cwd" -P -F '#{pane_id}')"; then
		error "Could not open a window"
		return 1
	fi
	panes+=("$pane")
	for split in $splits; do
		IFS=: read -r from axis size <<<"$split"
		if ! pane="$(tmux_cmd split-window "$axis" -l "$size" -t "${panes[from]}" -c "$cwd" -P -F '#{pane_id}')"; then
			error "Could not split the window"
			return 1
		fi
		panes+=("$pane")
	done
	tmux_try select-pane -t "${panes[focus]}" || true

	success "Layout $layout_num created"
}

#--------------------------------------
# BUFFER MANAGEMENT
#--------------------------------------

# Buffer mode
handle_buffer_mode() {
	if ! check_requirements "buffer"; then
		return 1
	fi

	local buffer_count
	buffer_count=$(tmux_cmd list-buffers 2>/dev/null | wc -l)

	if [[ "$buffer_count" -eq 0 ]]; then
		warn "No buffers"
		return 0
	fi

	info "Buffers: $buffer_count"

	local selected
	selected=$(tmux_cmd list-buffers -F "#{buffer_name}: #{buffer_sample}" 2>/dev/null |
		fzf_themed "Buffer" "ENTER: Copy | CTRL-D: Delete | ESC: Quit" \
			--delimiter=': ' \
			--preview 'tmux show-buffer -b {1}' \
			--preview-window=up:70%:wrap \
			--bind 'ctrl-d:execute(tmux delete-buffer -b {1})+reload(tmux list-buffers -F "#{buffer_name}: #{buffer_sample}")' \
			--header-lines=0)

	if [[ -n "$selected" ]]; then
		local buffer_name
		buffer_name="${selected%%:*}"

		if tmux_cmd show-buffer -b "$buffer_name" | wl-copy 2>/dev/null; then
			success "Buffer copied: $buffer_name"
		else
			error "Could not copy the buffer"
			return 1
		fi
	fi
}

#--------------------------------------
# CLIPBOARD MANAGEMENT
#--------------------------------------

# Clipboard mode
handle_clipboard_mode() {
	if ! check_requirements "clipboard"; then
		return 1
	fi

	local backend="${TM_CLIPBOARD_BACKEND:-auto}"
	if [[ "$backend" == "auto" ]]; then
		if command -v cliphist &>/dev/null && command -v wl-copy &>/dev/null; then
			backend="cliphist"
		elif command -v clipse &>/dev/null; then
			backend="clipse"
		else
			backend="cliphist"
		fi
	fi

	if [[ "$backend" == "cliphist" ]]; then
		local selected
		selected=$(cliphist list |
			fzf_themed "Clipboard" "ENTER: Copy | CTRL-D: Delete | ESC: Quit" \
				--preview 'echo {} | cliphist decode' \
				--preview-window=up:70%:wrap \
				--bind 'ctrl-d:execute(echo {} | cliphist delete)+reload(cliphist list)')

		if [[ -n "$selected" ]]; then
			if echo "$selected" | cliphist decode | wl-copy 2>/dev/null; then
				success "Copied to the clipboard"
			else
				error "Could not copy to the clipboard"
				return 1
			fi
		fi
		return 0
	fi

	if [[ "$backend" == "clipse" ]]; then
		# clipse lists, picks, pins and deletes by itself.
		# tm.sh only opens it.
		info "Opening clipse (clipboard history)..."
		clipse
		return $?
	fi

	error "Unknown clipboard backend: $backend"
	return 1
}

#--------------------------------------
# PLUGIN MANAGEMENT
#--------------------------------------

# Install a plugin
install_plugin() {
	local plugin_name="$1"
	local repo_url="$2"
	local plugin_path="${PLUGIN_DIR}/${plugin_name}"

	ensure_dir "$PLUGIN_DIR" || return 1

	if [[ -d "$plugin_path" ]]; then
		warn "Plugin is already installed: $plugin_name"
		read -p "Update it? (y/N): " -n 1 -r
		echo
		if [[ $REPLY =~ ^[Yy]$ ]]; then
			info "Updating plugin: $plugin_name"
			if git -C "$plugin_path" pull 2>/dev/null; then
				success "Plugin updated: $plugin_name"
			else
				error "Could not update plugin: $plugin_name"
				return 1
			fi
		fi
		return 0
	fi

	info "Installing plugin: $plugin_name"
	if git clone "$repo_url" "$plugin_path" 2>/dev/null; then
		success "Plugin installed: $plugin_name"
	else
		error "Could not install plugin: $plugin_name"
		return 1
	fi
}

# List the installed plugins
list_plugins() {
		if [[ ! -d "$PLUGIN_DIR" ]] || ! compgen -G "${PLUGIN_DIR}/*" >/dev/null; then
			warn "No plugins installed"
			return 0
		fi

		info "Installed plugins:"
		for plugin in "$PLUGIN_DIR"/*; do
			if [[ -d "$plugin" ]]; then
				local plugin_name
				plugin_name="${plugin##*/}"
				local last_update=""

			if [[ -d "$plugin/.git" ]]; then
				last_update=$(git -C "$plugin" log -1 --format="%ar" 2>/dev/null || echo "unknown")
				echo "  • $plugin_name (last update: $last_update)"
			else
				echo "  • $plugin_name"
			fi
		fi
	done
}

# Install all recommended plugins
install_all_plugins() {
	info "Installing the recommended plugins..."

	local plugins=(
		"tpm:https://github.com/tmux-plugins/tpm"
		"tmux-sensible:https://github.com/tmux-plugins/tmux-sensible"
		"tmux-resurrect:https://github.com/tmux-plugins/tmux-resurrect"
		"tmux-continuum:https://github.com/tmux-plugins/tmux-continuum"
		"tmux-yank:https://github.com/tmux-plugins/tmux-yank"
		"tmux-copycat:https://github.com/tmux-plugins/tmux-copycat"
	)

	local failed=0
	for plugin_info in "${plugins[@]}"; do
		local name="${plugin_info%%:*}"
		local url="${plugin_info##*:}"

		if ! install_plugin "$name" "$url"; then
			((failed++))
		fi
	done

	if [[ "$failed" -eq 0 ]]; then
		success "All plugins installed"
	else
		warn "$failed plugins could not be installed"
	fi
}

#--------------------------------------
# SPEED MODE (Command Shortcuts)
#--------------------------------------

# Speed mode v2 — category-aware launcher with pin + recency.
#
# State files (under $FZF_DIR):
#   .fzf_cache  — usage log (one base per execution, capped at HISTORY_LIMIT)
#   .fzf_pins   — pinned bases (rendered with ⭐ at top of list)
#
# In-picker hotkeys:
#   ↵      run selected script
#   ⌃p     toggle pin (rewrites .fzf_pins, list reloads in place)
#   ⌃e     edit script in $EDITOR
#   ⌃o     open $FZF_DIR in yazi
handle_speed_mode() {
	if ! check_requirements "speed"; then
		return 1
	fi

	ensure_dir "$FZF_DIR" || return 1
	local cache_file="${FZF_DIR}/.fzf_cache"
	local pins_file="${FZF_DIR}/.fzf_pins"
	touch "$cache_file" "$pins_file"

	local total ssh_count vpn_count
	total="$(find "$FZF_DIR" -maxdepth 1 -type f -name '_*' 2>/dev/null | wc -l | tr -d '[:space:]')"
	ssh_count="$(find "$FZF_DIR" -maxdepth 1 -type f -name '_ssh*' 2>/dev/null | wc -l | tr -d '[:space:]')"
	vpn_count="$(find "$FZF_DIR" -maxdepth 1 -type f -name '_ssh*vpn*' 2>/dev/null | wc -l | tr -d '[:space:]')"

	if [[ "$total" -eq 0 ]]; then
		warn "No speed commands"
		info "To create examples: $SCRIPT_NAME speed init"
		return 0
	fi

	debug "Total: $total | SSH: $ssh_count | VPN: $vpn_count"

	# Dump helpers to a temp file so they're callable from fzf --bind sub-shells.
	local helpers
	helpers="$(mktemp -t tm-speed.XXXXXX)"
	# RETURN trap fires after fzf exits, keeping helpers alive for binds.
	trap 'rm -f "$helpers"' RETURN

	{
		printf "FZF_DIR=%q\n" "$FZF_DIR"
		printf "cache_file=%q\n" "$cache_file"
		printf "pins_file=%q\n" "$pins_file"
		cat <<'BODY'

# Categorize by leading-_ stripped basename → "<icon> <LABEL>" (padded to 5).
speed_category() {
	case "$1" in
		ssh_*vpn*)              printf '%s' '󰒃 VPN  ' ;;
		ssh_*podman*)           printf '%s' ' POD  ' ;;
		ssh_*)                  printf '%s' '󰣀 SSH  ' ;;
		*-history)              printf '%s' '󰋖 HIST ' ;;
		translate_*)            printf '%s' '󰊿 I18N ' ;;
		emoji|compose|zinger|snippets)
								printf '%s' '󰅍 CLIP ' ;;
		ipwebtv|ytfzf)          printf '%s' '󰕧 MEDIA' ;;
		playerctl|pulseaudio|volume_mute)
								printf '%s' '󰕾 AUDIO' ;;
		anote|notes)            printf '%s' '󰠮 NOTE ' ;;
		yazi_locate)            printf '%s' '󰉋 FILE ' ;;
		wpaperctl)              printf '%s' '󰸉 WALL ' ;;
		*window-switcher)       printf '%s' '󰓩 TMUX ' ;;
		fman)                   printf '%s' '󰈙 DOCS ' ;;
		applauncher)            printf '%s' '󰀻 APP  ' ;;
		fkill)                  printf '%s' '󰜺 KILL ' ;;
		trash)                  printf '%s' '󰩹 TRASH' ;;
		calculator)             printf '%s' '󰪚 MATH ' ;;
		*)                      printf '%s' ' MISC ' ;;
	esac
}

# Strip "_" prefix; split "name,--.dotted.description" → "name|description".
speed_display_name() {
	local f="$1" base desc name d
	base="${f%%,*}"
	desc=""; [[ "$f" == *","* ]] && desc="${f#*,}"
	name="${base#_}"; name="${name//_/ }"; name="${name//./ }"
	d="${desc//./ }"; d="${d# }"; d="${d#-- }"
	printf '%s|%s' "$name" "$d"
}

resolve_script_for_base() {
	local base="$1" m
	shopt -s nullglob
	local -a matches=("$FZF_DIR/${base},"* "$FZF_DIR/${base}")
	shopt -u nullglob
	for m in "${matches[@]}"; do
		[[ -f "$m" ]] && { printf '%s' "${m##*/}"; return; }
	done
}

format_row() {
	local fname="$1" base cat name desc
	base="${fname%%,*}"
	cat="$(speed_category "${base#_}")"
	IFS='|' read -r name desc <<<"$(speed_display_name "$fname")"
	if [[ -n "$desc" ]]; then
		printf '%s  %-24s · %s' "$cat" "$name" "$desc"
	else
		printf '%s  %s' "$cat" "$name"
	fi
}

toggle_pin() {
	local base="${1%%,*}"
	if grep -Fxq -- "$base" "$pins_file" 2>/dev/null; then
		grep -Fxv -- "$base" "$pins_file" >"${pins_file}.tmp" 2>/dev/null || :
		mv "${pins_file}.tmp" "$pins_file" 2>/dev/null || :
	else
		printf '%s\n' "$base" >>"$pins_file"
	fi
}

# Score = frequency + recency bonus (latest cache lines weight more).
# Output: <filename>\t<icon> <CAT>  <name>  · <desc>
# Pinned first (alpha), then by score desc, then alpha.
build_speed_list() {
	local -A pinned=() score=()
	local p
	while IFS= read -r p; do
		[[ -n "$p" ]] && pinned["$p"]=1
	done <"$pins_file"

	local -a recent=()
	mapfile -t recent <"$cache_file"
	local n=${#recent[@]} i base bonus
	for ((i = 0; i < n; i++)); do
		base="${recent[$i]}"
		[[ -n "$base" ]] || continue
		bonus=$(((i + 1) * 10 / (n + 1))) # 0..10, newer entries higher
		score["$base"]=$((${score["$base"]:-0} + 1 + bonus))
	done

	# Pinned section (sorted alpha by base name)
	if ((${#pinned[@]} > 0)); then
		local b fname
		for b in "${!pinned[@]}"; do
			printf '%s\n' "$b"
		done | sort | while IFS= read -r b; do
			fname="$(resolve_script_for_base "$b")"
			[[ -n "$fname" ]] || continue
			printf '%s\t⭐ %s\n' "$fname" "$(format_row "$fname")"
		done
	fi

	# Non-pinned: score desc, then alpha
	local s fname
	while IFS= read -r fname; do
		base="${fname%%,*}"
		[[ -n "${pinned[$base]:-}" ]] && continue
		s="${score[$base]:-0}"
		# Pad score reversed so sort puts highest first; tie-break by filename.
		printf '%010d\t%s\n' "$((9999999999 - s))" "$fname"
	done < <(find "$FZF_DIR" -maxdepth 1 -type f -name '_*' -printf '%f\n' 2>/dev/null) \
		| sort \
		| while IFS=$'\t' read -r _ fname; do
			printf '%s\t  %s\n' "$fname" "$(format_row "$fname")"
		done
}
BODY
	} >"$helpers"

	local selection
	selection="$(
		bash -c ". '$helpers'; build_speed_list" \
			| fzf_themed "Speed" "Total $total · SSH $ssh_count · VPN $vpn_count │ ↵ run · ⌃p pin · ⌃e edit · ⌃o files · esc" \
				--delimiter=$'\t' \
				--with-nth=2.. \
				--no-sort \
				--bind "ctrl-p:execute-silent(bash -c \". '$helpers'; toggle_pin {1}\")+reload(bash -c \". '$helpers'; build_speed_list\")" \
				--bind "ctrl-e:execute(\${EDITOR:-nvim} '$FZF_DIR'/{1})+reload(bash -c \". '$helpers'; build_speed_list\")" \
				--bind "ctrl-o:execute(yazi '$FZF_DIR')"
	)" || {
		info "Cancelled"
		return 0
	}

	if [[ -z "$selection" ]]; then
		info "Cancelled"
		return 0
	fi

	local selected="${selection%%$'\t'*}"
	[[ -z "$selected" ]] && {
		info "Cancelled"
		return 0
	}

	# Record usage (base only, for stable scoring across renamed descriptions).
	local selected_base="${selected%%,*}"
	printf '%s\n' "$selected_base" >>"$cache_file"
	if [[ "$(wc -l <"$cache_file")" -gt "$HISTORY_LIMIT" ]]; then
		tail -n "$HISTORY_LIMIT" "$cache_file" >"${cache_file}.tmp" \
			&& mv "${cache_file}.tmp" "$cache_file"
	fi

	local script_path="${FZF_DIR}/${selected}"
	if [[ -f "$script_path" ]]; then
		success "Running: ${selected}"
		[[ -x "$script_path" ]] || chmod +x "$script_path" 2>/dev/null || true
		if "$script_path"; then
			success "Command finished"
		else
			error "Command failed"
			return 1
		fi
	else
		error "No such script: ${selected}"
		return 1
	fi
}

# Create example speed commands
create_sample_speed_commands() {
	local sample_dir="$FZF_DIR"
	ensure_dir "$sample_dir" || return 1

	info "Creating example speed commands: $sample_dir"

	# SSH commands
	cat >"${sample_dir}/_ssh.server1" <<'EOF'
#!/usr/bin/env bash
# SSH to server1
ssh user@server1.example.com
EOF

	cat >"${sample_dir}/_ssh.server2" <<'EOF'
#!/usr/bin/env bash
# SSH to server2
ssh user@server2.example.com
EOF

	# Tmux commands
	cat >"${sample_dir}/_tmux.list" <<'EOF'
#!/usr/bin/env bash
# List all tmux sessions
tmux list-sessions
EOF

	cat >"${sample_dir}/_tmux.kill-all" <<'EOF'
#!/usr/bin/env bash
# Kill all tmux sessions
read -p "End all tmux sessions? (y/N): " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    tmux kill-server
    echo "All sessions ended"
fi
EOF

	cat >"${sample_dir}/_tmux.attach" <<'EOF'
#!/usr/bin/env bash
# Attach to last tmux session
tmux attach || tmux new-session
EOF

	# Git commands
	cat >"${sample_dir}/_git.status" <<'EOF'
#!/usr/bin/env bash
# Git status with color
git status
EOF

	cat >"${sample_dir}/_git.pull" <<'EOF'
#!/usr/bin/env bash
# Git pull with rebase
git pull --rebase
EOF

	cat >"${sample_dir}/_git.push" <<'EOF'
#!/usr/bin/env bash
# Git push current branch
current_branch=$(git branch --show-current)
git push origin "$current_branch"
EOF

	# System commands
	cat >"${sample_dir}/_system.update" <<'EOF'
#!/usr/bin/env bash
# System update (Arch Linux)
if command -v yay &>/dev/null; then
    yay -Syu
elif command -v pacman &>/dev/null; then
    sudo pacman -Syu
fi
EOF

	cat >"${sample_dir}/_system.clean" <<'EOF'
#!/usr/bin/env bash
# Clean package cache
if command -v yay &>/dev/null; then
    yay -Sc
elif command -v pacman &>/dev/null; then
    sudo pacman -Sc
fi
EOF

	# Docker commands
	cat >"${sample_dir}/_docker.ps" <<'EOF'
#!/usr/bin/env bash
# List running containers
docker ps
EOF

	cat >"${sample_dir}/_docker.clean" <<'EOF'
#!/usr/bin/env bash
# Clean docker system
docker system prune -af
EOF

	# Make all of them executable
		chmod +x "${sample_dir}"/_* 2>/dev/null

		success "Examples created: $sample_dir"
		local sample_count=0
		shopt -s nullglob
		local -a sample_files=("${sample_dir}"/_*)
		sample_count="${#sample_files[@]}"
		shopt -u nullglob
		info "${sample_count} example commands"
	}

# List the speed commands
list_speed_commands() {
	if [[ ! -d "$FZF_DIR" ]]; then
		warn "No speed directory: $FZF_DIR"
		return 1
	fi

	local total
	total=$(find "$FZF_DIR" -maxdepth 1 -type f -name '_*' 2>/dev/null | wc -l)

		if [[ "$total" -eq 0 ]]; then
			warn "No speed commands"
			info "To create examples: $SCRIPT_NAME speed init"
			return 0
		fi

	info "Speed commands (total: $total)"
	echo

	# Group by category
	for category in ssh tmux git docker system; do
		local count
		count=$(find "$FZF_DIR" -maxdepth 1 -type f -name "_${category}*" 2>/dev/null | wc -l)

		if [[ "$count" -gt 0 ]]; then
				echo -e "${YELLOW}${category^^}:${NC} ($count commands)"
				find "$FZF_DIR" -maxdepth 1 -type f -name "_${category}*" 2>/dev/null |
					while read -r file; do
						local name desc
						name="${file##*/}"
						name="${name#_}"

						local -a header=()
						mapfile -t -n 2 header <"$file"
						desc="${header[1]#\# }"
						echo "  • $name - $desc"
					done
				echo
			fi
		done

		# The others
		local other_count
		other_count=$(find "$FZF_DIR" -maxdepth 1 -type f -name '_*' 2>/dev/null |
			grep -vcE '_(ssh|tmux|git|docker|system)')

	if [[ "$other_count" -gt 0 ]]; then
		echo -e "${YELLOW}OTHER:${NC} ($other_count commands)"
			find "$FZF_DIR" -maxdepth 1 -type f -name '_*' 2>/dev/null |
				grep -v -E '_(ssh|tmux|git|docker|system)' |
				while read -r file; do
					local name desc
					name="${file##*/}"
					name="${name#_}"

					local -a header=()
					mapfile -t -n 2 header <"$file"
					desc="${header[1]#\# }"
					echo "  • $name - $desc"
				done
			echo
		fi
	}

# Add a speed command
add_speed_command() {
	local name="$1"
	local command="$2"

	if [[ -z "$name" ]] || [[ -z "$command" ]]; then
		error "Usage: tm.sh speed add <name> <command>"
		return 1
	fi

	ensure_dir "$FZF_DIR" || return 1
	local file="${FZF_DIR}/_${name}"

	if [[ -f "$file" ]]; then
		warn "The command exists: $name"
		read -p "Overwrite it? (y/N): " -n 1 -r
		echo
		if [[ ! $REPLY =~ ^[Yy]$ ]]; then
			info "Cancelled"
			return 0
		fi
	fi

	cat >"$file" <<EOF
#!/usr/bin/env bash
# $name
$command
EOF

	chmod +x "$file"
	success "Speed command added: $name"
}

# Delete a speed command
remove_speed_command() {
	local name="$1"

	if [[ -z "$name" ]]; then
		error "Usage: tm.sh speed remove <name>"
		return 1
	fi

	local file
	file=$(find "$FZF_DIR" -maxdepth 1 -type f -name "_${name}*" 2>/dev/null | head -1)

	if [[ -z "$file" ]]; then
		error "Command not found: $name"
		return 1
	fi

		warn "About to delete: ${file##*/}"
		read -p "Are you sure? (y/N): " -n 1 -r
		echo

	if [[ $REPLY =~ ^[Yy]$ ]]; then
		rm -f "$file"
		success "Command deleted: $name"
	else
		info "Cancelled"
	fi
}

# Edit a speed command
edit_speed_command() {
	local name="$1"

	if [[ -z "$name" ]]; then
		error "Usage: tm.sh speed edit <name>"
		return 1
	fi

	local file
	file=$(find "$FZF_DIR" -maxdepth 1 -type f -name "_${name}*" 2>/dev/null | head -1)

	if [[ -z "$file" ]]; then
		error "Command not found: $name"
		return 1
	fi

	"${EDITOR:-vim}" "$file"
}

# Open the speed directory
open_speed_dir() {
	if [[ ! -d "$FZF_DIR" ]]; then
		warn "No speed directory, creating it..."
		mkdir -p "$FZF_DIR"
	fi

	cd "$FZF_DIR" || return 1
	info "Speed directory: $FZF_DIR"

	if [[ -n "$SHELL" ]]; then
		"$SHELL"
	else
		bash
	fi
}

#--------------------------------------
# CONFIGURATION BACKUP/RESTORE
#--------------------------------------

# Back up the configuration
backup_config() {
	local stamp
	if ! printf -v stamp '%(%Y%m%d_%H%M%S)T' -1 2>/dev/null; then
		stamp="$(date +%Y%m%d_%H%M%S)"
	fi

	local backup_path="${HOME}/tmux_backup_${stamp}.tar.gz"

	info "Backing up the tmux configuration..."

	# From inside the directory: it may be a link into a dotfiles repository,
	# and tar stores a link as a link. Plugin build output stays out.
	local -a cache=()
	[[ -d "$HOME/.cache/tmux-manager" ]] && cache=(-C "$HOME" ".cache/tmux-manager")

	if tar czf "$backup_path" \
		--transform 's,^\.\(/\|$\),.config/tmux\1,S' \
		--exclude './plugins/*/target' \
		-C "$HOME/.config/tmux/" . "${cache[@]}"; then
		success "Backup created: $backup_path"

		local size
		size=$(du -h "$backup_path" | cut -f1)
		info "Backup size: $size"
	else
		rm -f "$backup_path"
		error "Could not create the backup"
		return 1
	fi
}

# Restore the configuration
restore_config() {
	local backup_path="${1:-}"

	if [[ -z "$backup_path" ]]; then
		local -a backups=()
		mapfile -t backups < <(compgen -G "${HOME}/${BACKUP_GLOB}" || true)

		if [[ "${#backups[@]}" -eq 0 ]]; then
			backup_path=""
		else
			local latest=""
			local latest_mtime=0

			for f in "${backups[@]}"; do
				[[ -f "$f" ]] || continue

				local mtime
				mtime="$(stat -c %Y -- "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || printf '0')"

				if [[ -z "$latest" ]] || [[ "$mtime" -gt "$latest_mtime" ]]; then
					latest="$f"
					latest_mtime="$mtime"
				fi
			done

			backup_path="$latest"
		fi
	fi

	if [[ ! -f "$backup_path" ]]; then
		error "No such backup: ${backup_path:-"(none found)"}"
		info "Backups:"
		local -a backups=()
		mapfile -t backups < <(compgen -G "${HOME}/${BACKUP_GLOB}" || true)
		for f in "${backups[@]}"; do
			echo "  • ${f##*/}"
		done
		return 1
	fi

	warn "This overwrites the present configuration!"
	read -p "Continue? (y/N): " -n 1 -r
	echo

	if [[ ! $REPLY =~ ^[Yy]$ ]]; then
		info "Cancelled"
		return 0
	fi

	info "Restoring the configuration..."

	if tar xzf "$backup_path" --keep-directory-symlink -C "$HOME"; then
		success "Configuration restored"
	else
		error "Could not restore the configuration"
		return 1
	fi
}

#--------------------------------------
# KENP SESSION MODE
#--------------------------------------

# Will anka restore this session from its snapshot at start? "Yes", and we wait,
# only if all three hold:
#   1) @anka-restore-on-start is on (empty = anka's default, 'on'),
#   2) there is a 'last' snapshot,
#   3) the snapshot contains this session.
# Otherwise "no": with autorestore off we do NOT wait at all, and step 4 of
# kenp_session_mode creates KENP at once.
anka_restore_pending() {
	local session_name="$1"

	local ros
	ros="$(tmux_cmd show-options -gqv @anka-restore-on-start 2>/dev/null || true)"
	case "$ros" in
	"" | on | 1 | true | yes) ;; # on (empty = anka's default)
	*) return 1 ;;               # off → no waiting
	esac

	local dir
	dir="$(tmux_cmd show-options -gqv @anka-dir 2>/dev/null || true)"
	[[ -z "$dir" ]] && dir="${XDG_DATA_HOME:-$HOME/.local/share}/tmux/anka"
	dir="${dir/#\~/$HOME}"

	local snap="${dir}/snapshots/last/snapshot.json"
	[[ -f "$snap" ]] || return 1

	grep -Fq "\"name\": \"${session_name}\"" "$snap" 2>/dev/null
}

# KENP development session, with exactly one owner.
#
# KENP used to be created with `new-session -d -s KENP`. That command started the
# server, anka's restore-on-start began to build the SAME KENP in the background, the
# two collided with "duplicate session: KENP" and tm (and with it the kitty window)
# closed, while tmux lived on behind it and had to be started a second time.
# So KENP has one owner:
#   - autorestore ON and KENP in the snapshot → anka; we only wait and attach.
#   - autorestore OFF / no snapshot / no KENP in it → tm; we create it without waiting.
kenp_session_mode() {
	local session_name="${1:-$DEFAULT_SESSION}"

	if ! validate_session_name "$session_name"; then
		return 1
	fi

	info "Starting KENP session: $session_name"

	# 1) It exists (restored by anka, or from an earlier run): attach.
	if has_session_exact "$session_name"; then
		attach_or_switch "$session_name"
		return $?
	fi

	# 2) Otherwise start the server first. start-server is idempotent: it brings up a
	#    server that is down, which triggers anka's restore-on-start. KENP is NOT created
	#    here, so that autostart and new-session cannot race.
	tmux_cmd start-server 2>/dev/null || true

	# 3) If anka is going to restore this session, wait for it (about 5 s at most).
	#    With autorestore off anka_restore_pending says "no" and this block is
	#    skipped, so there is no delay.
	if anka_restore_pending "$session_name"; then
		info "Waiting for anka to restore '$session_name' from its snapshot..."
		local waited=0
		while ((waited < 50)); do
			has_session_exact "$session_name" && break
			sleep 0.1
			waited=$((waited + 1))
		done
	fi

	# 4) Still not there (restore off / not in the snapshot / timeout): create it.
	#    -A: no "duplicate session" error even if anka creates it at this very moment;
	#    it attaches to what exists and creates it otherwise.
	if ! has_session_exact "$session_name"; then
		if ! tmux_cmd new-session -A -d -s "$session_name" -n 'terminal' 2>/dev/null; then
			error "Could not create session '$session_name'"
			return 1
		fi
		success "Session '$session_name' is ready"
	fi

	# 5) Attach.
	# We only get here when the server has just started or anka has just restored
	# (the early return above aside). A freshly restored pane must NOT hold text
	# that was never sent; if it does (the source is still unknown, see
	# tm-stray-pane.log) it is logged first and then cleared, before anyone sees it.
	local stray_log="${XDG_CACHE_HOME:-$HOME/.cache}/tm-stray-pane.log"
	local stray
	stray="$(tmux_cmd capture-pane -p -t "=$session_name:" 2>/dev/null)"
	if [[ -n "$stray" ]]; then
		{
			printf '=== %s session=%s ===\n' "$(date '+%F %T')" "$session_name"
			printf '%s\n' "$stray"
			printf -- '---\n'
		} >>"$stray_log" 2>/dev/null
	fi
	tmux_cmd send-keys -t "=$session_name:" C-u 2>/dev/null || true
	attach_or_switch "$session_name"
}

#--------------------------------------
# HELP FUNCTIONS
#--------------------------------------

# Help: sessions
show_session_help() {
	cat <<EOF
$(echo -e "${GREEN}")Sessions$(echo -e "${NC}")

Usage: $SCRIPT_NAME session <command> [arguments]

Commands:
    create <name> [layout]  Create a session, or attach to it if it exists
    list                 List all sessions
    kill <name>          End the session
    attach <name>        Attach to the session
    layout <name> <no>   Apply a layout (1-5)
    term <type> <name> [layout]  Open the session in a new terminal (kitty/alacritty)

Layouts:
    1: One pane
    2: Two panes (vertical split, 80% top)
    3: Three panes (L shape)
    4: Four panes (grid)
    5: Five panes (custom)

Examples:
    $SCRIPT_NAME session create myproject 3
    $SCRIPT_NAME session list
    $SCRIPT_NAME session kill myproject
    $SCRIPT_NAME session term kitty dev 2
    $SCRIPT_NAME session term alacritty myproject 3

Notes:
    • Without a name the session is called after the current directory
    • Inside a git repository the name of the repository is used
    • Session names take letters, digits, dashes, dots and underscores only
EOF
}

# Help: buffers
show_buffer_help() {
	cat <<EOF
$(echo -e "${GREEN}")Buffers$(echo -e "${NC}")

Usage: $SCRIPT_NAME buffer [command]

Commands:
    show    Interactive buffer browser (default)
    list    List the buffers

Keys (in buffer mode):
    ENTER:   Copy the buffer to the clipboard
    CTRL-D:  Delete the buffer
    CTRL-J/K: Preview up/down
    ESC:     Quit

Note: buffer mode works inside a tmux session only
EOF
}

# Help: clipboard
show_clipboard_help() {
	cat <<EOF
$(echo -e "${GREEN}")Clipboard$(echo -e "${NC}")

Usage: $SCRIPT_NAME clip

Interactive browser of the clipboard history.

Keys:
    ENTER:   Copy the entry to the clipboard
    CTRL-D:  Delete the entry
    CTRL-J/K: Preview up/down
    ESC:     Quit

Backends:
    • cliphist + wl-clipboard  (default, fzf interface)
    • clipse                  (alternative, has its own TUI)

Choosing a backend:
    TM_CLIPBOARD_BACKEND=cliphist $SCRIPT_NAME clip
    TM_CLIPBOARD_BACKEND=clipse   $SCRIPT_NAME clip

Installation (Arch):
    yay -S cliphist wl-clipboard
EOF
}

# Help: plugins
show_plugin_help() {
	cat <<EOF
$(echo -e "${GREEN}")Plugins$(echo -e "${NC}")

Usage: $SCRIPT_NAME plugin <command> [arguments]

Commands:
    install <name> <url>  Install a plugin
    list                List the installed plugins
    all                 Install all recommended plugins

Recommended plugins:
    • tpm              - Tmux Plugin Manager
    • tmux-sensible    - Basic settings
    • tmux-resurrect   - Saving sessions
    • tmux-continuum   - Saving automatically
    • tmux-yank        - Better copying
    • tmux-copycat     - Regex search

Examples:
    $SCRIPT_NAME plugin all
    $SCRIPT_NAME plugin list
    $SCRIPT_NAME plugin install custom https://github.com/user/plugin

Note: with TPM the plugins have to be named in tmux.conf as well
EOF
}

# Help: speed mode
show_speed_help() {
	cat <<EOF
$(echo -e "${GREEN}")Quick commands (speed mode)$(echo -e "${NC}")

Usage: $SCRIPT_NAME speed [command] [arguments]

Commands:
    show              Interactive command picker (default)
    list              List all speed commands
    init              Create example speed commands
    add <name> <cmd>  Add a speed command
    remove <name>     Delete a speed command
    edit <name>       Edit a speed command
    dir               Open the speed directory

Format of a speed command:
    File name: _command or _command,description (e.g. _ssh_agu_hpc,--.create.new.window)
    Place: ~/.config/tmux/fzf/
    Content: an executable bash script

Features:
    • Pinned commands are marked with ⭐
    • Usage is recorded automatically
    • Grouped by category
    • Quick search and filtering

Categories:
    _ssh.*      SSH connections
    _tmux.*     Tmux commands
    _git.*      Git operations
    _docker.*   Docker commands
    _system.*   System commands

Examples:
	# Interactive mode
    $SCRIPT_NAME speed
    
	# List the commands
    $SCRIPT_NAME speed list
    
	# Create example commands
    $SCRIPT_NAME speed init
    
	# Add a command
    $SCRIPT_NAME speed add git.status "git status"
    
	# Edit a command
    $SCRIPT_NAME speed edit ssh.server1
    
	# Delete a command
    $SCRIPT_NAME speed remove git.status
    
	# Open the speed directory
    $SCRIPT_NAME speed dir

Creating a command by hand:
    1. Create the file:
       ~/.config/tmux/fzf/_category.name
    
    2. Write its content:
       #!/usr/bin/env bash
       # What the command does
       your command here
    
    3. Make it executable:
       chmod +x ~/.config/tmux/fzf/_category.name

Keys (in speed mode):
    ENTER:    Run the command
    ESC:      Quit

Hints:
    • Keep command names short and clear
    • Use the categories consistently
    • Add a confirmation to dangerous commands
    • Commands you use often move up by themselves
    • Cache file: ~/.config/tmux/fzf/.fzf_cache (compatible with fspeed)

Note: speed mode uses the _* files in ~/.config/tmux/fzf/
EOF
}

# Help: configuration
show_backup_help() {
	cat <<EOF
$(echo -e "${GREEN}")Configuration$(echo -e "${NC}")

Usage: $SCRIPT_NAME config <command>

Commands:
    backup   Back up the tmux configuration
    restore  Restore the configuration

Directories in the backup:
    • ~/.config/tmux
    • ~/.cache/tmux-manager

Backup file:
    ~/tmux_backup_YYYYMMDD_HHMMSS.tar.gz

Examples:
    $SCRIPT_NAME config backup
    $SCRIPT_NAME config restore

Note: restoring overwrites the present configuration
EOF
}

# Help: KENP
show_kenp_help() {
	cat <<EOF
$(echo -e "${GREEN}")KENP development session$(echo -e "${NC}")

Usage: $SCRIPT_NAME kenp [session_name]

Creates a simple tmux session quickly.

Window:
    terminal - One plain terminal window

Features:
    • Minimal - one window
    • Ready at once
    • Layouts can be added by hand
    • Quick start

Adding a layout:
    $SCRIPT_NAME s layout KENP 3    # Apply layout 3
    $SCRIPT_NAME s layout KENP 4    # Apply layout 4

Examples:
    $SCRIPT_NAME kenp          # Session named 'KENP'
    $SCRIPT_NAME kenp dev      # Session named 'dev'
    $SCRIPT_NAME               # KENP session (default)

Note: without an argument the session is named 'KENP'
EOF
}

# Help: TMX (legacy)
show_tmx_help() {
	cat <<EOF
$(echo -e "${GREEN}")TMX mode (legacy)$(echo -e "${NC}")

Usage: $SCRIPT_NAME tmx [option] [arguments]

Options:
    -h, --help              Show this help
    -l, --list              List the sessions
    -k, --kill <name>       End the session
    -n, --new <name>        Create a session
    -a, --attach <name>     Attach to the session
    -d, --detach            Detach from the session
    -t, --terminal <type> <name> [layout]  Open the session in a terminal
    --layout <no>           Apply a layout (1-5)

Examples:
    $SCRIPT_NAME tmx -l
    $SCRIPT_NAME tmx -n myproject
    $SCRIPT_NAME tmx -t kitty dev 3
    $SCRIPT_NAME tmx --layout 2

Note: use the 'session' mode for new projects
EOF
}

# Main help
show_help() {
	cat <<EOF
$(echo -e "${CYAN}")╔════════════════════════════════════════════════════════════════╗
║         tm.sh v${VERSION} - Tmux manager                            ║
╚════════════════════════════════════════════════════════════════╝$(echo -e "${NC}")

$(echo -e "${GREEN}")Usage:$(echo -e "${NC}") $SCRIPT_NAME <module> [command] [arguments]

$(echo -e "${GREEN}")Modules:$(echo -e "${NC}")
    $(echo -e "${YELLOW}")session$(echo -e "${NC}")    Sessions and layouts
    $(echo -e "${YELLOW}")buffer$(echo -e "${NC}")     Buffers
    $(echo -e "${YELLOW}")clip$(echo -e "${NC}")       Clipboard history
    $(echo -e "${YELLOW}")plugin$(echo -e "${NC}")     Installing and managing plugins
    $(echo -e "${YELLOW}")speed$(echo -e "${NC}")      Quick commands and favourites
    $(echo -e "${YELLOW}")config$(echo -e "${NC}")     Back up and restore the configuration
    $(echo -e "${YELLOW}")kenp$(echo -e "${NC}")       Start the KENP development session
    $(echo -e "${YELLOW}")tmx$(echo -e "${NC}")        Legacy tmux commands
    $(echo -e "${YELLOW}")help$(echo -e "${NC}")       Show help

$(echo -e "${GREEN}")Quick start:$(echo -e "${NC}")
    $SCRIPT_NAME                           # KENP session (default)
    $SCRIPT_NAME session create project 3  # Session with layout 3
    $SCRIPT_NAME buffer                    # Buffer browser
    $SCRIPT_NAME clip                      # Clipboard history
    $SCRIPT_NAME plugin all                # Install all plugins
    $SCRIPT_NAME speed                     # Quick command runner

$(echo -e "${GREEN}")Examples:$(echo -e "${NC}")
	# Sessions
    $SCRIPT_NAME s create myproject        # Create a session
    $SCRIPT_NAME s list                    # List the sessions
    $SCRIPT_NAME s kill myproject          # End a session
    
	# Layouts
    $SCRIPT_NAME s create dev 3            # Session with layout 3
    $SCRIPT_NAME s layout dev 4            # Apply layout 4 to an existing session
    
	# Terminals
    $SCRIPT_NAME s term kitty dev 2        # Session with layout 2 in kitty
    
	# Speed commands
    $SCRIPT_NAME speed                     # Interactive quick commands
    $SCRIPT_NAME speed init                # Create example commands
    $SCRIPT_NAME speed list                # List all commands

$(echo -e "${GREEN}")More help:$(echo -e "${NC}")
    $SCRIPT_NAME help <module>             # Help on one module

$(echo -e "${GREEN}")Environment:$(echo -e "${NC}")
    DEBUG=1                                    # Turn on debug output
    EDITOR=vim                                 # Default editor

$(echo -e "${GREEN}")Requirements:$(echo -e "${NC}")
    $(echo -e "${CYAN}")Basic:$(echo -e "${NC}") tmux, bash, fzf
    $(echo -e "${CYAN}")Optional:$(echo -e "${NC}") git, cliphist, wl-clipboard, kitty/alacritty

$(echo -e "${GREEN}")Configuration:$(echo -e "${NC}")
    $(echo -e "${CYAN}")Main directory:$(echo -e "${NC}")  ~/.config/tmux
    $(echo -e "${CYAN}")Plugins:$(echo -e "${NC}")         ~/.config/tmux/plugins
    $(echo -e "${CYAN}")Cache:$(echo -e "${NC}")           ~/.cache/tmux-manager
    $(echo -e "${CYAN}")Commands:$(echo -e "${NC}")        ~/.config/tmux/fzf/_*

$(echo -e "${GREEN}")Author:$(echo -e "${NC}") Kenan Pelit
$(echo -e "${GREEN}")License:$(echo -e "${NC}") MIT
$(echo -e "${GREEN}")Version:$(echo -e "${NC}") ${VERSION}

	More: $SCRIPT_NAME help <module>
EOF
}

# Help commands
process_help_commands() {
	local module="${1:-}"

	case "$module" in
	"session" | "s")
		show_session_help
		;;
	"buffer" | "b")
		show_buffer_help
		;;
	"clip" | "c")
		show_clipboard_help
		;;
	"plugin" | "p")
		show_plugin_help
		;;
	"speed" | "cmd")
		show_speed_help
		;;
	"config" | "cfg")
		show_backup_help
		;;
	"kenp" | "k")
		show_kenp_help
		;;
	"tmx")
		show_tmx_help
		;;
	*)
		show_help
		;;
	esac
}

#--------------------------------------
# COMMAND PROCESSORS
#--------------------------------------

# Session commands
process_session_commands() {
	local command="${1:-}"
	shift 2>/dev/null || true

	case "$command" in
	"create" | "c")
		local session_name="${1:-$(get_session_name)}"
		local layout="${2:-}"
		create_session "$session_name" "$layout"
		;;
	"list" | "l" | "ls")
		list_sessions
		;;
	"kill" | "k")
		if [[ -z "${1:-}" ]]; then
			error "No session name given"
			return 1
		fi
		kill_session "$1"
		;;
	"attach" | "a")
		if [[ -z "${1:-}" ]]; then
			error "No session name given"
			return 1
		fi
		if has_session_exact "$1"; then
			attach_or_switch "$1"
		else
			error "No session named '$1'"
			return 1
		fi
		;;
	"layout" | "lo")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "A session name and a layout number are needed"
			return 1
		fi
		local target_id
		if ! target_id="$(session_id_of "$1")"; then
			error "No session named '$1'"
			return 1
		fi
		create_layout "$target_id" "$2"
		;;
	"term" | "t")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "A terminal type and a session name are needed"
			info "Supported terminals: kitty, alacritty"
			return 1
		fi
		local layout="${3:-1}"
		open_session_in_terminal "$1" "$2" "$layout"
		;;
	*)
		error "Unknown session command: $command"
		show_session_help
		return 1
		;;
	esac
}

# Buffer commands
process_buffer_commands() {
	local command="${1:-show}"
	shift 2>/dev/null || true

	case "$command" in
	"list" | "l" | "ls")
		if ! check_requirements "buffer"; then
			return 1
		fi
		tmux_cmd list-buffers
		;;
	"show" | "s" | "")
		handle_buffer_mode
		;;
	*)
		error "Unknown buffer command: $command"
		show_buffer_help
		return 1
		;;
	esac
}

# Clipboard commands
process_clipboard_commands() {
	local command="${1:-show}"
	shift 2>/dev/null || true

	case "$command" in
	"show" | "s" | "")
		handle_clipboard_mode
		;;
	*)
		error "Unknown clipboard command: $command"
		show_clipboard_help
		return 1
		;;
	esac
}

# Plugin commands
process_plugin_commands() {
	local command="${1:-}"
	shift 2>/dev/null || true

	case "$command" in
	"install" | "i")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "A plugin name and a repository are needed"
			show_plugin_help
			return 1
		fi
		install_plugin "$1" "$2"
		;;
	"list" | "l" | "ls")
		list_plugins
		;;
	"all" | "a")
		install_all_plugins
		;;
	*)
		error "Unknown plugin command: $command"
		show_plugin_help
		return 1
		;;
	esac
}

# Speed commands
process_speed_commands() {
	local command="${1:-show}"
	shift 2>/dev/null || true

	case "$command" in
	"show" | "s" | "")
		handle_speed_mode
		;;
	"list" | "l" | "ls")
		list_speed_commands
		;;
	"init" | "i")
		create_sample_speed_commands
		;;
	"add" | "a")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "Usage: speed add <name> <command>"
			return 1
		fi
		add_speed_command "$1" "$2"
		;;
	"remove" | "rm" | "r")
		if [[ -z "${1:-}" ]]; then
			error "Usage: speed remove <name>"
			return 1
		fi
		remove_speed_command "$1"
		;;
	"edit" | "e")
		if [[ -z "${1:-}" ]]; then
			error "Usage: speed edit <name>"
			return 1
		fi
		edit_speed_command "$1"
		;;
	"dir" | "d" | "open" | "o")
		open_speed_dir
		;;
	*)
		error "Unknown speed command: $command"
		show_speed_help
		return 1
		;;
	esac
}

# Configuration commands
process_config_commands() {
	local command="${1:-}"
	shift 2>/dev/null || true

	case "$command" in
	"backup" | "b")
		backup_config
		;;
	"restore" | "r")
		restore_config
		;;
	*)
		error "Unknown config command: $command"
		show_backup_help
		return 1
		;;
	esac
}

# TMX commands (legacy)
process_tmx_commands() {
	local command="${1:-}"
	shift 2>/dev/null || true

	case "$command" in
	"-h" | "--help" | "help")
		show_tmx_help
		;;
	"-l" | "--list" | "list")
		list_sessions
		;;
	"-k" | "--kill" | "kill")
		if [[ -z "${1:-}" ]]; then
			error "No session name given"
			return 1
		fi
		kill_session "$1"
		;;
	"-n" | "--new" | "new")
		if [[ -z "${1:-}" ]]; then
			error "No session name given"
			return 1
		fi
		create_session "$1"
		;;
	"-t" | "--terminal" | "term")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "A terminal type and a session name are needed"
			return 1
		fi
		local layout="${3:-1}"
		open_session_in_terminal "$1" "$2" "$layout"
		;;
	"-d" | "--detach" | "detach")
		tmux_cmd detach-client
		;;
	"-a" | "--attach" | "attach")
		if [[ -z "${1:-}" ]]; then
			error "No session name given"
			return 1
		fi
		if has_session_exact "$1"; then
			attach_or_switch "$1"
		else
			error "No session named '$1'"
			return 1
		fi
		;;
	"--layout" | "layout")
		if [[ -z "${1:-}" ]]; then
			error "A layout number is needed"
			return 1
		fi

		local own_id
		if ! is_in_tmux || ! own_id="$(current_session_id)"; then
			error "Not inside a tmux session"
			return 1
		fi

		create_layout "$own_id" "$1"
		;;
		"")
			local session_name
			session_name="$(get_session_name)"
			create_session "$session_name"
			;;
	*)
		# Taken as a session name
		create_session "$command"
		;;
	esac
}

#--------------------------------------
# MAIN FUNCTION
#--------------------------------------

main() {
	local module="${1:-}"
	shift 2>/dev/null || true

	# Check the tmux version (once)
	check_tmux_version

	# Without arguments: the KENP session
	if [[ -z "$module" ]]; then
		kenp_session_mode
		return $?
	fi

	case "$module" in
	"session" | "s")
		process_session_commands "$@"
		;;
	"buffer" | "b")
		process_buffer_commands "$@"
		;;
	"clip" | "c")
		process_clipboard_commands "$@"
		;;
	"plugin" | "p")
		process_plugin_commands "$@"
		;;
	"speed" | "cmd")
		process_speed_commands "$@"
		;;
	"config" | "cfg")
		process_config_commands "$@"
		;;
	"help" | "h" | "-h" | "--help")
		process_help_commands "$@"
		;;
	"kenp" | "k")
		kenp_session_mode "$@"
		;;
	"tmx")
		process_tmx_commands "$@"
		;;
	"version" | "-v" | "--version")
		echo "tm.sh v${VERSION}"
		;;
	*)
		# Anything else is taken as a session name
		if validate_session_name "$module"; then
			create_session "$module"
		else
			error "Unknown command or invalid session name: $module"
				info "Help: $SCRIPT_NAME help"
				return 1
			fi
		;;
	esac
}

main "$@"
