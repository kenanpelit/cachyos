#!/usr/bin/env bash
# ==============================================================================
# Script: semsumo.sh
# Description: Unified Application Launcher & Generator (Margo / generic Wayland)
# Usage: semsumo.sh [options]
# ==============================================================================
#   Features:
#   - Automatic window manager detection (Margo, generic Wayland)
#   - Startup script generation for all profiles
#   - Multi-browser support (Helium, Brave, Firefox)
#   - VPN bypass/secure mode support
#   - Terminal session management
#   - Config-free operation (no external config files needed)
#
#===============================================================================

#-------------------------------------------------------------------------------
# Configuration and Constants
#-------------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_HELPER="${SCRIPT_DIR}/wayland-session-common.sh"
[[ -r "${COMMON_HELPER}" ]] || COMMON_HELPER="${SCRIPT_DIR}/wayland-session-common"
if [[ -r "${COMMON_HELPER}" ]]; then
  # shellcheck source=wayland-session-common.sh
  source "${COMMON_HELPER}"
  session_common_backfill_visual_env
fi

readonly SCRIPT_NAME=$(basename "$0")
readonly VERSION="8.0.0"
# Snowfall düzenine göre start scriptleri burada tutuluyor
readonly SCRIPTS_DIR="$HOME/.cachy/modules/scripts/start"
readonly LOG_DIR="$HOME/.logs/semsumo"
readonly LOG_FILE="$LOG_DIR/semsumo.log"
readonly STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}/semsumo"
readonly DEFAULT_FINAL_WORKSPACE="2"
readonly DEFAULT_WAIT_TIME=1
readonly DEFAULT_APP_TIMEOUT=4
readonly DEFAULT_CHECK_INTERVAL=1

# Colors
if [[ -t 1 ]]; then
  readonly RED='\033[0;31m'
  readonly GREEN='\033[0;32m'
  readonly YELLOW='\033[1;33m'
  readonly BLUE='\033[0;34m'
  readonly PURPLE='\033[0;35m'
  readonly CYAN='\033[0;36m'
  readonly BOLD='\033[1m'
  readonly NC='\033[0m'
else
  readonly RED='' GREEN='' YELLOW='' BLUE='' PURPLE='' CYAN='' BOLD='' NC=''
fi

# Operation modes
MODE_GENERATE=false
MODE_LAUNCH=false
MODE_LIST=false
MODE_CLEAN=false
RUN_TERMINALS=false
RUN_BROWSER=false
RUN_APPS=false
SINGLE_PROFILE=""
DEBUG_MODE=false
DRY_RUN=false
WAIT_TIME=$DEFAULT_WAIT_TIME
FINAL_WORKSPACE=$DEFAULT_FINAL_WORKSPACE
BROWSER_TYPE="helium"
LAUNCH_ALL=false
LAUNCH_TYPE=""
BROWSER_ONLY=false
LAUNCH_DAILY=false
LAUNCH_DAILY_ALL=false
APP_TIMEOUT=$DEFAULT_APP_TIMEOUT
CHECK_INTERVAL=$DEFAULT_CHECK_INTERVAL
NOTIFY_ENABLED=true
LOG_BACKEND_READY=""

# Window Manager Detection
WM_TYPE=""

# Daily/Essential profiles list - UPDATED
declare -A DAILY_PROFILES=(
  ["kkenp"]="TERMINALS"                 # Workspace 2
  ["helium-kenp"]="HELIUM_BROWSERS"     # Workspace 1
  ["helium-ai"]="HELIUM_BROWSERS"       # Workspace 3
  ["helium-compecta"]="HELIUM_BROWSERS" # Workspace 4
  ["webcord"]="APPS"                    # Workspace 5
  ["helium-youtube"]="HELIUM_BROWSERS"  # Workspace 7
  ["spotify"]="APPS"                    # Workspace 8
  ["ferdium"]="APPS"                    # Workspace 9
)

# Terminal Applications - UPDATED
declare -A TERMINALS=(
  ["kkenp"]="kitty|--class TmuxKenp -T Tmux --override background_opacity=1.0 -e mtm|2|secure|1|false"
  ["mkenp"]="kitty|--class TmuxKenp -T Tmux --override background_opacity=1.0 -e mtm|2|secure|1|false"
  ["kitty-single"]="kitty|--class kitty -T kitty --single-instance|2|secure|1|false"
  ["rmpc"]="kitty|--class rmpc -T rmpc -e rmpc|0|secure|1|false"
)

# Browser Applications - Helium
declare -A HELIUM_BROWSERS=(
  ["helium-kenp"]="profile_helium|kenp --separate --restore-last-session|1|secure|2|false"
  ["helium-nil"]="profile_helium|nil --separate --restore-last-session|1|secure|2|false"
  ["helium-ai"]="profile_helium|ai --separate --restore-last-session|3|secure|2|false"
  ["helium-compecta"]="profile_helium|compecta --separate --restore-last-session|4|secure|2|false"
  ["helium-whats"]="profile_helium|whats --separate --restore-last-session|9|secure|1|false"
  ["helium-exclude"]="profile_helium|kenp --separate --class=exclude --title=exclude --restore-last-session|6|bypass|1|false"
  ["helium-youtube"]="profile_helium|--youtube --separate --class helium-youtube.com__-Default|7|secure|1|false"
  ["helium-tiktok"]="profile_helium|--tiktok --separate --class tiktok --title tiktok|6|secure|1|true"
  ["helium-spotify"]="profile_helium|--spotify --separate --class spotify --title spotify|8|secure|1|true"
  ["helium-discord"]="profile_helium|--discord --separate --class discord --title discord|5|secure|1|true"
  ["helium-whatsapp"]="profile_helium|--whatsapp --separate --class whatsapp --title whatsapp|9|secure|1|true"
)

# Browser Applications - Brave - UPDATED
declare -A BRAVE_BROWSERS=(
  ["brave-kenp"]="profile_brave|kenp --separate --restore-last-session|1|secure|2|false"
  ["brave-nil"]="profile_brave|nil --separate --restore-last-session|1|secure|2|false"
  ["brave-ai"]="profile_brave|ai --separate --restore-last-session|3|secure|2|false"
  ["brave-compecta"]="profile_brave|compecta --separate --restore-last-session|4|secure|2|false"
  ["brave-block"]="profile_brave|block --separate --restore-last-session|1|secure|2|false"
  ["brave-whats"]="profile_brave|kenp --separate --app-id=hnpfjngllnobngcgfapefoaidbinmjnm|9|secure|1|false"
  ["brave-exclude"]="profile_brave|kenp --separate --class=exclude --title=exclude --restore-last-session|6|bypass|1|false"
  ["brave-youtube"]="profile_brave|kenp --separate --app=https://youtube.com/ --title youtube|7|secure|1|false"
  ["brave-tiktok"]="profile_brave|--tiktok --separate --class tiktok --title tiktok|6|secure|1|true"
  ["brave-spotify"]="profile_brave|kenp --separate --app=https://open.spotify.com/ --title spotify|8|secure|1|true"
  ["brave-discord"]="profile_brave|--discord --separate --class discord --title discord|5|secure|1|true"
  ["brave-proxy"]="profile_brave|proxy --separate --title proxy|6|bypass|1|false"
  ["brave-whatsapp"]="profile_brave|--whatsapp --separate --class whatsapp --title whatsapp|9|secure|1|true"
)

# Browser Applications - Google Chrome (fresh-isolated instances under ~/.chrome/<name>)
# Mirror of BRAVE_BROWSERS with COMMAND=profile_chrome. No profile seeding: each
# profile is a clean, independent Chrome user-data-dir (sign in once, persists).
declare -A CHROME_BROWSERS=(
  ["chrome-kenp"]="profile_chrome|kenp --separate --restore-last-session|1|secure|2|false"
  ["chrome-nil"]="profile_chrome|nil --separate --restore-last-session|1|secure|2|false"
  ["chrome-ai"]="profile_chrome|ai --separate --restore-last-session|3|secure|2|false"
  ["chrome-compecta"]="profile_chrome|compecta --separate --restore-last-session|4|secure|2|false"
  ["chrome-compecta-chat"]="profile_chrome|compecta --separate --app=https://chat.google.com/ --title GoogleChat|4|secure|1|false"
  ["chrome-block"]="profile_chrome|block --separate --restore-last-session|1|secure|2|false"
  ["chrome-whats"]="profile_chrome|kenp --separate --app-id=hnpfjngllnobngcgfapefoaidbinmjnm|9|secure|1|false"
  ["chrome-exclude"]="profile_chrome|kenp --separate --class=exclude --title=exclude --restore-last-session|6|bypass|1|false"
  ["chrome-youtube"]="profile_chrome|kenp --separate --app=https://youtube.com/ --title youtube|7|secure|1|false"
  ["chrome-tiktok"]="profile_chrome|--tiktok --separate --class tiktok --title tiktok|6|secure|1|true"
  ["chrome-spotify"]="profile_chrome|kenp --separate --app=https://open.spotify.com/ --title spotify|8|secure|1|true"
  ["chrome-discord"]="profile_chrome|--discord --separate --class discord --title discord|5|secure|1|true"
  ["chrome-proxy"]="profile_chrome|proxy --separate --title proxy|6|bypass|1|false"
  ["chrome-whatsapp"]="profile_chrome|--whatsapp --separate --class whatsapp --title whatsapp|9|secure|1|true"
)

# exclude + proxy run with VPN bypass; the rest go through the VPN (secure).
# Firefox profiles (lowercase classes) - profiles live in ~/.mozilla/firefox
declare -A FIREFOX_BROWSERS=(
  ["firefox-kenp"]="firefox|-P kenp --class kenp --name kenp --new-window --new-instance|1|secure|1|false"
  ["firefox-nil"]="firefox|-P nil --class nil --name nil --new-window --new-instance|1|secure|1|false"
  ["firefox-ai"]="firefox|-P ai --class ai --name ai --new-window --new-instance|3|secure|1|false"
  ["firefox-compecta"]="firefox|-P compecta --class compecta --name compecta --new-window --new-instance|4|secure|1|false"
  ["firefox-discord"]="firefox|-P discord --class discord --name discord --new-window --new-instance|5|secure|1|false"
  ["firefox-exclude"]="firefox|-P exclude --class exclude --name exclude --new-window --new-instance|6|bypass|1|false"
  ["firefox-proxy"]="firefox|-P proxy --class proxy --name proxy --new-window --new-instance|6|bypass|1|false"
  ["firefox-spotify"]="firefox|-P spotify --class spotify --name spotify --new-window --new-instance|8|secure|1|false"
  ["firefox-whats"]="firefox|-P whats --class whats --name whats --new-window --new-instance|9|secure|1|false"
  ["firefox-youtube"]="firefox|-P youtube --class youtube --name youtube --new-window --new-instance https://www.youtube.com|7|secure|1|false"
)

# Incognito / private-window variants — explicit, only profiles that need one.
# Chromium family (profile_helium / profile_brave) honor --incognito and launch an
# isolated instance whose window class gets a "_incognito" suffix (e.g. kenp_incognito),
# so it never touches the normal session. Firefox has no profile_* wrapper and uses
# --private-window (NOT --incognito); --new-instance is intentionally omitted because
# Firefox locks a profile to a single instance — if a normal firefox-kenp is already
# running, the private window opens inside it (sharing the kenp class).
declare -A INCOGNITO_BROWSERS=(
  ["helium-kenp-incognito"]="profile_helium|kenp --separate --restore-last-session --incognito|1|secure|2|false"
  ["brave-kenp-incognito"]="profile_brave|kenp --separate --restore-last-session --incognito|1|secure|2|false"
  ["chrome-kenp-incognito"]="profile_chrome|kenp --separate --restore-last-session --incognito|1|secure|2|false"
  ["firefox-kenp-incognito"]="firefox|-P kenp --class kenp_incognito --name kenp_incognito --new-window --private-window|1|secure|1|false"
)

# Applications - UPDATED
declare -A APPS=(
  ["gpt"]="chatgpt|--ozone-platform=wayland --force-device-scale-factor=1.25|3|secure|1|false"
  ["discord"]="discord|-m --class=discord --title=discord|5|secure|1|true"
  ["webcord"]="webcord|--class=WebCord --title=Webcord|5|secure|1|false"
  ["spotify"]="spotify|--class Spotify -T Spotify --enable-features=UseOzonePlatform --ozone-platform=wayland|8|bypass|1|false"
  ["mpv"]="mpv|--player-operation-mode=pseudo-gui --input-ipc-server=/tmp/mpvsocket|6|bypass|1|true"
  ["ferdium"]="ferdium||9|secure|1|false"
  ["telegram"]="Telegram||6|secure|1|false"
  ["zapzap"]="env|QT_QPA_PLATFORM=wayland XDG_SESSION_TYPE=wayland zapzap --wayland|9|secure|1|false"
)

#-------------------------------------------------------------------------------
# Window Manager Detection
#-------------------------------------------------------------------------------

detect_window_manager() {
  # The margo session sets XDG_CURRENT_DESKTOP=margo and exposes the `mctl`
  # IPC client (margo dispatches tags as `mctl tags <1 << (tag - 1)>`).
  # Anything else falls back to generic Wayland.
  if [[ "${XDG_CURRENT_DESKTOP:-}" == *margo* ]] || (command -v mctl &>/dev/null && mctl status &>/dev/null); then
    WM_TYPE="margo"
    log "INFO" "DETECT" "Detected Margo window manager"
  elif [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    WM_TYPE="wayland"
    log "INFO" "DETECT" "Detected generic Wayland session"
  else
    WM_TYPE="wayland"
    log "WARN" "DETECT" "No Wayland session detected; assuming generic Wayland"
  fi
}

#-------------------------------------------------------------------------------
# Helper Functions
#-------------------------------------------------------------------------------

init_log_backend() {
  if [[ -n "$LOG_BACKEND_READY" ]]; then
    [[ "$LOG_BACKEND_READY" == "true" ]]
    return
  fi

  if mkdir -p "$LOG_DIR" 2>/dev/null && touch "$LOG_FILE" 2>/dev/null; then
    LOG_BACKEND_READY="true"
  else
    LOG_BACKEND_READY="false"
  fi
}

replace_literal_token() {
  local file="$1"
  local token="$2"
  local value="$3"
  local content

  content=$(<"$file") || return 1
  content="${content//"$token"/$value}"
  printf '%s' "$content" >"$file"
}

is_non_negative_int() {
  [[ "$1" =~ ^[0-9]+$ ]]
}

is_positive_int() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

parse_args_to_array() {
  local raw_args="$1"
  local -n out_ref="$2"
  out_ref=()

  if [[ -n "$raw_args" ]]; then
    read -r -a out_ref <<<"$raw_args"
  fi
}

run_command_with_vpn() {
  local vpn_mode="$1"
  local command_name="$2"
  shift 2
  local -a command_args=("$@")

  case "$vpn_mode" in
  bypass)
    if command -v mullvad >/dev/null 2>&1 && mullvad status 2>/dev/null | grep -q "Connected"; then
      if command -v mullvad-exclude >/dev/null 2>&1; then
        log "INFO" "LAUNCH" "Starting with VPN bypass"
        mullvad-exclude "$command_name" "${command_args[@]}" &
      else
        log "WARN" "LAUNCH" "mullvad-exclude not found"
        "$command_name" "${command_args[@]}" &
      fi
    else
      "$command_name" "${command_args[@]}" &
    fi
    ;;
  secure | *)
    if command -v mullvad >/dev/null 2>&1 && mullvad status 2>/dev/null | grep -q "Connected"; then
      log "INFO" "LAUNCH" "Starting with VPN protection"
    else
      log "WARN" "LAUNCH" "VPN not connected!"
    fi
    "$command_name" "${command_args[@]}" &
    ;;
  esac
}

record_pid_state() {
  local profile="$1"
  local pid="$2"
  local command_name="$3"

  mkdir -p "$STATE_DIR"
  printf '%s\n' "$pid" >"$STATE_DIR/$profile.pid"
  printf '%s\n' "$command_name" >"$STATE_DIR/$profile.cmd"
}

pid_matches_expected_command() {
  local pid="$1"
  local expected_command="$2"
  local cmdline

  [[ -n "$expected_command" ]] || return 1
  [[ -r "/proc/$pid/cmdline" ]] || return 1

  cmdline=$(tr '\0' ' ' </proc/"$pid"/cmdline 2>/dev/null || true)
  [[ -n "$cmdline" ]] || return 1

  [[ "$cmdline" == *"$expected_command"* ]]
}

log() {
  local level="$1"
  local module="${2:-MAIN}"
  local message="$3"
  local notify="${4:-false}"
  local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  local color=""

  case "$level" in
  "INFO") color=$BLUE ;;
  "SUCCESS") color=$GREEN ;;
  "WARN") color=$YELLOW ;;
  "ERROR") color=$RED ;;
  "DEBUG") color=$PURPLE ;;
  esac

  echo -e "${color}${BOLD}[$level]${NC} ${PURPLE}[$module]${NC} $message"

  init_log_backend || true
  if [[ "$LOG_BACKEND_READY" == "true" ]]; then
    if ! printf '[%s] [%s] [%s] %s\n' "$timestamp" "$level" "$module" "$message" >>"$LOG_FILE" 2>/dev/null; then
      LOG_BACKEND_READY="false"
    fi
  fi

  if [[ "$notify" == "true" && "$NOTIFY_ENABLED" == "true" && -n "${DBUS_SESSION_BUS_ADDRESS:-}" && -x "$(command -v notify-send)" ]]; then
    notify-send -a "$SCRIPT_NAME" "$module: $message" >/dev/null 2>&1 || true
  fi

  return 0
}

setup_external_monitor() {
  return 0
}

switch_workspace() {
  local workspace="$1"

  if [[ -z "$workspace" || "$workspace" == "0" || "$DRY_RUN" == "true" ]]; then
    return 0
  fi

  case "$WM_TYPE" in
  margo)
    if command -v mctl >/dev/null 2>&1; then
      log "INFO" "WORKSPACE" "Switching to workspace $workspace (Margo)"
      # Margo `mctl tags` takes a tag bitmask (1<<(tag-1)).
      mctl tags $((1 << (workspace - 1))) || log "WARN" "WORKSPACE" "Margo workspace switch failed"
      sleep 1
    fi
    ;;
  wayland | *)
    log "INFO" "WORKSPACE" "Skipping workspace switch on generic Wayland session"
    ;;
  esac
}

focus_tmuxkenp_best_effort() {
  if [[ "$DRY_RUN" == "true" ]]; then
    return 0
  fi

  # Margo / generic Wayland: switching to the target workspace is enough
  # (the active window is focused automatically). No focus-by-class API used.
  true
}

is_app_running() {
  local profile="$1"
  local search_pattern="${2:-}"

  # margo / generic Wayland have no compositor-side window query wired up here,
  # so fall back to a process check.
  # TODO: margo equivalent (per-class window check via mctl, if it grows one)
  if [[ -n "$search_pattern" ]]; then
    pgrep -f "$search_pattern" &>/dev/null
  else
    pgrep -f "$profile" &>/dev/null
  fi
}

check_window_on_workspace() {
  local workspace="$1"
  local class_pattern="$2"

  if [[ "$DRY_RUN" == "true" ]]; then
    return 0
  fi

  # margo / generic Wayland have no window-query API wired up here, so just
  # wait for the app to settle.
  # TODO: margo equivalent (per-window verification via mctl, if available)
  sleep "$WAIT_TIME"
  return 0
}

get_class_pattern() {
  local profile="$1"
  local args="$2"

  if [[ "$args" =~ --class[=\ ]([^\ ]+) ]]; then
    echo "${BASH_REMATCH[1]}"
    return 0
  fi

  if [[ "$args" =~ (-T|--title)[=\ ]([^\ ]+) ]]; then
    echo "${BASH_REMATCH[2]}"
    return 0
  fi

  case "$profile" in
  helium-*)
    # If a profile name (first arg) is provided and not a flag, use it as class
    local first_arg="${args%% *}"
    if [[ -n "$first_arg" && "$first_arg" != -* ]]; then
      echo "$first_arg"
    else
      echo "helium|helium-browser"
    fi
    ;;
  brave-*)
    # If a profile name (first arg) is provided and not a flag, use it as class
    local first_arg="${args%% *}"
    if [[ -n "$first_arg" && "$first_arg" != -* ]]; then
      echo "$first_arg"
    else
      echo "brave|brave-browser"
    fi
    ;;
  discord) echo "discord|Discord" ;;
  spotify) echo "spotify|Spotify" ;;
  ferdium) echo "ferdium|Ferdium" ;;
  telegram) echo "Telegram|telegram-desktop|org.telegram.desktop" ;;
  zapzap) echo "zapzap|ZapZap|com.rtosta.zapzap" ;;
  kitty* | kkenp | mkenp) echo "kitty" ;;
  *) echo "$profile" ;;
  esac
}

make_fullscreen() {
  if [[ "$DRY_RUN" == "true" ]]; then
    return 0
  fi

  # No margo / generic Wayland fullscreen automation wired up here.
  # TODO: margo equivalent (fullscreen dispatch via mctl, if available)
  log "WARN" "FULLSCREEN" "Fullscreen not automated on $WM_TYPE - press F11 manually"
}

parse_config() {
  local config="$1"
  local field="$2"
  echo "$config" | cut -d'|' -f"$field"
}

get_browser_profiles() {
  case "$BROWSER_TYPE" in
  "helium") echo "HELIUM_BROWSERS" ;;
  "brave") echo "BRAVE_BROWSERS" ;;
  "chrome") echo "CHROME_BROWSERS" ;;
  "firefox") echo "FIREFOX_BROWSERS" ;;
  *)
    log "ERROR" "BROWSER" "Invalid browser type: $BROWSER_TYPE"
    return 1
    ;;
  esac
}

#-------------------------------------------------------------------------------
# Script Generation Functions
#-------------------------------------------------------------------------------

generate_script() {
  local profile="$1"
  local config="$2"
  local script_path="$SCRIPTS_DIR/start-${profile}.sh"

  local cmd=$(parse_config "$config" 1)
  local args=$(parse_config "$config" 2)
  local workspace=$(parse_config "$config" 3)
  local vpn=$(parse_config "$config" 4)
  local wait=$(parse_config "$config" 5)
  local fullscreen=$(parse_config "$config" 6)

  [[ -z "$workspace" ]] && workspace="0"
  [[ -z "$vpn" ]] && vpn="secure"
  [[ -z "$wait" ]] && wait="1"
  [[ -z "$fullscreen" ]] && fullscreen="false"

  mkdir -p "$SCRIPTS_DIR"

  cat >"$script_path" <<'SCRIPT_HEREDOC_START'
#!/usr/bin/env bash
# Profile: PROFILE_NAME
# Generated by Semsumo v8.0.0 (Unified Edition)
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_HELPER="$HOME/.local/bin/wayland-session-common"
[[ -r "${COMMON_HELPER}.sh" ]] && COMMON_HELPER="${COMMON_HELPER}.sh"
[[ -r "${COMMON_HELPER}" ]] || COMMON_HELPER="${SCRIPT_DIR}/../bin/wayland-session-common.sh"
[[ -r "${COMMON_HELPER}" ]] || COMMON_HELPER="${SCRIPT_DIR}/../bin/wayland-session-common"
if [[ -r "${COMMON_HELPER}" ]]; then
    # shellcheck source=/dev/null
    source "${COMMON_HELPER}"
    session_common_backfill_visual_env
fi

export PATH="$HOME/.local/bin:$HOME/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"

readonly APP_TIMEOUT=APP_TIMEOUT_VALUE
readonly CHECK_INTERVAL=CHECK_INTERVAL_VALUE
readonly WORKSPACE=WORKSPACE_VALUE
readonly VPN_MODE="VPN_VALUE"
readonly FULLSCREEN=FULLSCREEN_VALUE
readonly WAIT_TIME=WAIT_VALUE
readonly COMMAND="COMMAND_VALUE"
readonly ARGS_STR="ARGS_VALUE"
readonly STATE_DIR="STATE_DIR_VALUE"

# Detect window manager (margo or generic Wayland)
if [[ "${XDG_CURRENT_DESKTOP:-}" == *margo* ]] || (command -v mctl &>/dev/null && mctl status &>/dev/null); then
    WM_TYPE="margo"
else
    WM_TYPE="wayland"
fi

echo "Initializing PROFILE_NAME on $WM_TYPE..."

APP_ARGS=()
if [[ -n "$ARGS_STR" ]]; then
    read -r -a APP_ARGS <<<"$ARGS_STR"
fi
if [[ $# -gt 0 ]]; then
    APP_ARGS+=("$@")
fi

# Switch to workspace
if [[ "$WORKSPACE" != "0" ]]; then
    case "$WM_TYPE" in
    margo)
        if command -v mctl >/dev/null 2>&1; then
            echo "Switching to workspace $WORKSPACE..."
            mctl tags $((1 << (WORKSPACE - 1))) || echo "WARNING: Margo workspace switch failed"
            sleep 1
        fi
        ;;
    wayland|*)
        echo "Skipping workspace switch on generic Wayland session..."
        ;;
    esac
fi

echo "Starting application..."
echo "COMMAND: $COMMAND ${APP_ARGS[*]}"
echo "VPN MODE: $VPN_MODE"

# Start application with VPN mode
case "$VPN_MODE" in
    bypass)
        if command -v mullvad >/dev/null 2>&1 && mullvad status 2>/dev/null | grep -q "Connected"; then
            if command -v mullvad-exclude >/dev/null 2>&1; then
                echo "Starting with VPN bypass"
                mullvad-exclude "$COMMAND" "${APP_ARGS[@]}" &
            else
                echo "WARNING: mullvad-exclude not found"
                "$COMMAND" "${APP_ARGS[@]}" &
            fi
        else
            echo "VPN not connected"
            "$COMMAND" "${APP_ARGS[@]}" &
        fi
        ;;
    secure|*)
        if command -v mullvad >/dev/null 2>&1 && mullvad status 2>/dev/null | grep -q "Connected"; then
            echo "Starting with VPN protection"
        else
            echo "WARNING: VPN not connected!"
        fi
        "$COMMAND" "${APP_ARGS[@]}" &
        ;;
esac

APP_PID=$!
mkdir -p "$STATE_DIR"
echo "$APP_PID" > "$STATE_DIR/PROFILE_NAME.pid"
echo "$COMMAND" > "$STATE_DIR/PROFILE_NAME.cmd"
echo "Application started (PID: $APP_PID)"

# No window verification on margo / generic Wayland; just wait for the app to
# settle.
# TODO: margo equivalent (per-window verification via mctl, if available)
sleep $WAIT_TIME

# Make fullscreen if needed
if [[ "$FULLSCREEN" == "true" ]]; then
    # No margo / generic Wayland fullscreen automation; toggle manually (F11).
    # TODO: margo equivalent (fullscreen dispatch via mctl, if available)
    sleep $WAIT_TIME
fi

echo "PROFILE_NAME initialization complete"
exit 0
SCRIPT_HEREDOC_START

  # Replace placeholders safely (literal token replacement).
  replace_literal_token "$script_path" "PROFILE_NAME" "$profile"
  replace_literal_token "$script_path" "APP_TIMEOUT_VALUE" "$APP_TIMEOUT"
  replace_literal_token "$script_path" "CHECK_INTERVAL_VALUE" "$CHECK_INTERVAL"
  replace_literal_token "$script_path" "WORKSPACE_VALUE" "$workspace"
  replace_literal_token "$script_path" "VPN_VALUE" "$vpn"
  replace_literal_token "$script_path" "FULLSCREEN_VALUE" "$fullscreen"
  replace_literal_token "$script_path" "WAIT_VALUE" "$wait"
  replace_literal_token "$script_path" "COMMAND_VALUE" "$cmd"
  replace_literal_token "$script_path" "ARGS_VALUE" "$args"
  replace_literal_token "$script_path" "STATE_DIR_VALUE" "$STATE_DIR"

  chmod +x "$script_path"
  log "SUCCESS" "GENERATE" "Generated: start-${profile}.sh"
}

generate_all_scripts() {
  log "INFO" "GENERATE" "Generating scripts for ALL profiles..."
  local count=0

  for profile in "${!TERMINALS[@]}"; do
    generate_script "$profile" "${TERMINALS[$profile]}"
    ((count++))
  done

  for profile in "${!HELIUM_BROWSERS[@]}"; do
    generate_script "$profile" "${HELIUM_BROWSERS[$profile]}"
    ((count++))
  done

  for profile in "${!BRAVE_BROWSERS[@]}"; do
    generate_script "$profile" "${BRAVE_BROWSERS[$profile]}"
    ((count++))
  done

  for profile in "${!CHROME_BROWSERS[@]}"; do
    generate_script "$profile" "${CHROME_BROWSERS[$profile]}"
    ((count++))
  done

  for profile in "${!FIREFOX_BROWSERS[@]}"; do
    generate_script "$profile" "${FIREFOX_BROWSERS[$profile]}"
    ((count++))
  done

  for profile in "${!INCOGNITO_BROWSERS[@]}"; do
    generate_script "$profile" "${INCOGNITO_BROWSERS[$profile]}"
    ((count++))
  done

  for profile in "${!APPS[@]}"; do
    generate_script "$profile" "${APPS[$profile]}"
    ((count++))
  done

  log "SUCCESS" "GENERATE" "Generated $count unified scripts in $SCRIPTS_DIR"
}

generate_daily_scripts() {
  log "INFO" "GENERATE" "Generating daily/essential profiles..."
  local count=0

  for profile in "${!DAILY_PROFILES[@]}"; do
    local profile_type="${DAILY_PROFILES[$profile]}"
    local config=""

    case "$profile_type" in
    "TERMINALS") config="${TERMINALS[$profile]}" ;;
    "HELIUM_BROWSERS") config="${HELIUM_BROWSERS[$profile]}" ;;
    "BRAVE_BROWSERS") config="${BRAVE_BROWSERS[$profile]}" ;;
    "APPS") config="${APPS[$profile]}" ;;
    esac

    if [[ -n "$config" ]]; then
      generate_script "$profile" "$config"
      ((count++))
    fi
  done

  log "SUCCESS" "GENERATE" "Generated $count daily scripts"
}

# Resolve a profile's pipe-delimited config from whichever array defines it.
resolve_profile_config() {
  local profile="$1"
  if [[ -v TERMINALS["$profile"] ]]; then echo "${TERMINALS[$profile]}"
  elif [[ -v HELIUM_BROWSERS["$profile"] ]]; then echo "${HELIUM_BROWSERS[$profile]}"
  elif [[ -v BRAVE_BROWSERS["$profile"] ]]; then echo "${BRAVE_BROWSERS[$profile]}"
  elif [[ -v CHROME_BROWSERS["$profile"] ]]; then echo "${CHROME_BROWSERS[$profile]}"
  elif [[ -v FIREFOX_BROWSERS["$profile"] ]]; then echo "${FIREFOX_BROWSERS[$profile]}"
  elif [[ -v INCOGNITO_BROWSERS["$profile"] ]]; then echo "${INCOGNITO_BROWSERS[$profile]}"
  elif [[ -v APPS["$profile"] ]]; then echo "${APPS[$profile]}"
  else return 1
  fi
}

generate_single_profile() {
  local profile="$1"
  local config
  if ! config=$(resolve_profile_config "$profile"); then
    log "ERROR" "GENERATE" "Profile not found: $profile"
    return 1
  fi
  generate_script "$profile" "$config"
  log "SUCCESS" "GENERATE" "Generated single profile: $profile"
}

clean_scripts() {
  log "INFO" "GENERATE" "Removing all generated scripts..."
  if [[ -d "$SCRIPTS_DIR" ]]; then
    rm -f "$SCRIPTS_DIR"/start-*.sh
    log "SUCCESS" "GENERATE" "All scripts removed"
  fi
}

#-------------------------------------------------------------------------------
# Launch Functions
#-------------------------------------------------------------------------------

# NOTE: no window-to-workspace correction is wired up. On margo/generic
# Wayland, windows land on the workspace that was active when the app was
# launched.
# TODO: margo equivalent (move-window-to-tag via mctl, if available)

launch_application() {
  local profile="$1"
  local config="$2"
  local type="${3:-app}"

  local cmd=$(parse_config "$config" 1)
  local args=$(parse_config "$config" 2)
  local workspace=$(parse_config "$config" 3)
  local vpn=$(parse_config "$config" 4)
  local wait=$(parse_config "$config" 5)
  local fullscreen=$(parse_config "$config" 6)
  local -a cmd_args=()

  [[ -z "$workspace" ]] && workspace="0"
  [[ -z "$vpn" ]] && vpn="secure"
  [[ -z "$wait" ]] && wait="1"
  [[ -z "$fullscreen" ]] && fullscreen="false"

  if is_app_running "$profile"; then
    log "WARN" "LAUNCH" "$profile is already running"
    return 0
  fi

  setup_external_monitor
  switch_workspace "$workspace"
  log "INFO" "LAUNCH" "Starting $profile ($type, $WM_TYPE, workspace: $workspace)"
  parse_args_to_array "$args" cmd_args

  if [[ "$DRY_RUN" == "true" ]]; then
    log "DEBUG" "LAUNCH" "Dry run: would start $profile"
    return 0
  fi

  run_command_with_vpn "$vpn" "$cmd" "${cmd_args[@]}"

  local app_pid=$!
  record_pid_state "$profile" "$app_pid" "$cmd"

  if [[ "$workspace" != "0" ]]; then
    local class_pattern=$(get_class_pattern "$profile" "$args")
    check_window_on_workspace "$workspace" "$class_pattern" "$APP_TIMEOUT" "$CHECK_INTERVAL"
  else
    sleep "$wait"
  fi

  [[ "$fullscreen" == "true" ]] && make_fullscreen

  log "SUCCESS" "LAUNCH" "$profile started (PID: $app_pid)"
}

launch_application_background() {
  local profile="$1"
  local config="$2"
  local type="${3:-app}"

  local cmd=$(parse_config "$config" 1)
  local args=$(parse_config "$config" 2)
  local workspace=$(parse_config "$config" 3)
  local vpn=$(parse_config "$config" 4)
  local -a cmd_args=()

  [[ -z "$workspace" ]] && workspace="0"
  [[ -z "$vpn" ]] && vpn="secure"

  if is_app_running "$profile"; then
    log "WARN" "LAUNCH" "$profile is already running"
    return 0
  fi

  log "INFO" "LAUNCH" "Starting $profile ($type, $WM_TYPE, workspace: $workspace, mode: concurrent)"
  parse_args_to_array "$args" cmd_args

  if [[ "$DRY_RUN" == "true" ]]; then
    log "DEBUG" "LAUNCH" "Dry run: would start $profile"
    return 0
  fi

  run_command_with_vpn "$vpn" "$cmd" "${cmd_args[@]}"

  local app_pid=$!
  record_pid_state "$profile" "$app_pid" "$cmd"

  log "SUCCESS" "LAUNCH" "$profile started (PID: $app_pid)"
}

launch_profile() {
  local profile="$1"

  if [[ -v TERMINALS["$profile"] ]]; then
    launch_application "$profile" "${TERMINALS[$profile]}" "terminal"
  elif [[ -v HELIUM_BROWSERS["$profile"] && "$BROWSER_TYPE" == "helium" ]]; then
    launch_application "$profile" "${HELIUM_BROWSERS[$profile]}" "helium"
  elif [[ -v BRAVE_BROWSERS["$profile"] && "$BROWSER_TYPE" == "brave" ]]; then
    launch_application "$profile" "${BRAVE_BROWSERS[$profile]}" "brave"
  elif [[ -v CHROME_BROWSERS["$profile"] && "$BROWSER_TYPE" == "chrome" ]]; then
    launch_application "$profile" "${CHROME_BROWSERS[$profile]}" "chrome"
  elif [[ -v FIREFOX_BROWSERS["$profile"] && "$BROWSER_TYPE" == "firefox" ]]; then
    launch_application "$profile" "${FIREFOX_BROWSERS[$profile]}" "firefox"
  elif [[ -v INCOGNITO_BROWSERS["$profile"] ]]; then
    launch_application "$profile" "${INCOGNITO_BROWSERS[$profile]}" "incognito"
  elif [[ -v APPS["$profile"] ]]; then
    launch_application "$profile" "${APPS[$profile]}" "app"
  else
    log "ERROR" "LAUNCH" "Profile not found: $profile"
    return 1
  fi
}

# Launch order for daily profiles - OPTIMIZED
# This ensures applications start in the correct order to appear on their designated workspaces
launch_daily_profiles() {
  log "INFO" "LAUNCH" "Starting daily/essential profiles on $WM_TYPE..."

  # Launch in optimized order:
  # 1. Terminals first (workspace 2 - default on primary monitor)
  # 2. Main browser (workspace 1)
  # 3. AI browser (workspace 3)
  # 4. Work browser (workspace 4)
  # 5. WebCord (workspace 5)
  # 6. YouTube (workspace 7 - default on secondary monitor)
  # 7. Spotify (workspace 8)
  # 8. Ferdium/WhatsApp (workspace 9)

  local daily_order=(
    "kkenp"          # WS 2: Terminal
    "helium-kenp"    # WS 1: Main browser
    "helium-ai"      # WS 3: AI workspace
    "helium-compecta" # WS 4: Work
    "webcord"        # WS 5: WebCord
    "helium-youtube" # WS 7: YouTube
    "spotify"        # WS 8: Spotify
    "ferdium"        # WS 9: WhatsApp/Ferdium
  )

  if [[ "$LAUNCH_DAILY_ALL" == "true" ]]; then
    log "INFO" "LAUNCH" "Launching daily profiles concurrently (--concurrent)"
    setup_external_monitor

    for profile in "${daily_order[@]}"; do
      if [[ -v DAILY_PROFILES["$profile"] ]]; then
        local profile_type="${DAILY_PROFILES[$profile]}"
        local config=""

        case "$profile_type" in
        "TERMINALS") config="${TERMINALS[$profile]}" ;;
        "HELIUM_BROWSERS") config="${HELIUM_BROWSERS[$profile]}" ;;
        "BRAVE_BROWSERS") config="${BRAVE_BROWSERS[$profile]}" ;;
        "APPS") config="${APPS[$profile]}" ;;
        esac

        if [[ -n "$config" ]]; then
          case "$profile_type" in
          "TERMINALS") launch_application_background "$profile" "$config" "terminal" ;;
          "HELIUM_BROWSERS") launch_application_background "$profile" "$config" "helium" ;;
          "BRAVE_BROWSERS") launch_application_background "$profile" "$config" "brave" ;;
          "APPS") launch_application_background "$profile" "$config" "app" ;;
          esac
        fi
      fi
    done

    log "INFO" "WORKSPACE" "Switching to default workspace 2"
    switch_workspace "2"
    focus_tmuxkenp_best_effort

    log "SUCCESS" "LAUNCH" "Daily profiles launched successfully"
    return 0
  fi

  for profile in "${daily_order[@]}"; do
    if [[ -v DAILY_PROFILES["$profile"] ]]; then
      local profile_type="${DAILY_PROFILES[$profile]}"
      local config=""

      case "$profile_type" in
      "TERMINALS")
        config="${TERMINALS[$profile]}"
        launch_application "$profile" "$config" "terminal"
        ;;
      "HELIUM_BROWSERS")
        config="${HELIUM_BROWSERS[$profile]}"
        launch_application "$profile" "$config" "helium"
        ;;
      "BRAVE_BROWSERS")
        config="${BRAVE_BROWSERS[$profile]}"
        launch_application "$profile" "$config" "brave"
        ;;
      "APPS")
        config="${APPS[$profile]}"
        launch_application "$profile" "$config" "app"
        ;;
      esac

      # Small delay between launches to ensure proper workspace assignment
      sleep 0.5
    fi
  done

  # Switch to default workspace (2 - Terminal on primary monitor)
  log "INFO" "WORKSPACE" "Switching to default workspace 2"
  switch_workspace "2"
  focus_tmuxkenp_best_effort

  log "SUCCESS" "LAUNCH" "Daily profiles launched successfully"
}

#-------------------------------------------------------------------------------
# Nix Expression Generator
#-------------------------------------------------------------------------------

generate_nix_expressions() {
  log "INFO" "NIX-GEN" "Generating Nix expressions for script directories..."

  declare -A NIX_DIRECTORIES=(
    ["bin"]="$HOME/.nixosc/modules/home/scripts/bin"
    ["start"]="$HOME/.nixosc/modules/home/scripts/start"
  )

  local total_generated=0

  for dir_name in "${!NIX_DIRECTORIES[@]}"; do
    local script_dir="${NIX_DIRECTORIES[$dir_name]}"
    local output_file="$HOME/.nixosc/modules/home/scripts/${dir_name}.nix"

    log "INFO" "NIX-GEN" "Processing directory: $dir_name"

    # Header
    cat >"$output_file" <<'EOF'
{ pkgs, ... }:
let
EOF

    local script_count=0

    # Process scripts
    for script in "$script_dir"/*.sh "$script_dir"/t[1-9] "$script_dir"/tm; do
      [[ -f "$script" ]] || continue

      local filename=$(basename "$script")
      [[ $filename == _* ]] && continue

      local varname="${filename%.sh}"
      varname="${varname// /-}"
      varname="${varname//./-}"

      cat >>"$output_file" <<EOF
  ${varname} = pkgs.writeShellScriptBin "${varname}" (
    builtins.readFile ./${dir_name}/${filename}
  );
EOF
      ((script_count++))
    done

    # Footer
    cat >>"$output_file" <<'EOF'
in {
  home.packages = with pkgs; [
EOF

    # Package list
    for script in "$script_dir"/*.sh "$script_dir"/t[1-9] "$script_dir"/tm; do
      [[ -f "$script" ]] || continue

      local filename=$(basename "$script")
      [[ $filename == _* ]] && continue

      local varname="${filename%.sh}"
      varname="${varname// /-}"
      varname="${varname//./-}"

      echo "    ${varname}" >>"$output_file"
    done

    cat >>"$output_file" <<'EOF'
  ];
}
EOF

    log "SUCCESS" "NIX-GEN" "Generated: ${dir_name}.nix ($script_count scripts)"
    ((total_generated++))
  done

  log "SUCCESS" "NIX-GEN" "All Nix expressions generated ($total_generated files)"
}

#-------------------------------------------------------------------------------
# List and Status Functions
#-------------------------------------------------------------------------------

list_profiles() {
  echo -e "${BOLD}${CYAN}Available Profiles (Browser: $BROWSER_TYPE, WM: $WM_TYPE):${NC}\n"

  echo -e "${BOLD}${GREEN}Terminals:${NC}"
  for profile in "${!TERMINALS[@]}"; do
    local config="${TERMINALS[$profile]}"
    local cmd=$(parse_config "$config" 1)
    local workspace=$(parse_config "$config" 3)
    local vpn=$(parse_config "$config" 4)
    printf "  %-20s %s (workspace: %s, vpn: %s)\n" "$profile" "$cmd" "$workspace" "$vpn"
  done

  echo -e "\n${BOLD}${GREEN}Browsers ($BROWSER_TYPE):${NC}"
  local browsers_var=$(get_browser_profiles)
  local -n browsers_ref=$browsers_var
  for profile in "${!browsers_ref[@]}"; do
    local config="${browsers_ref[$profile]}"
    local cmd=$(parse_config "$config" 1)
    local workspace=$(parse_config "$config" 3)
    local vpn=$(parse_config "$config" 4)
    printf "  %-20s %s (workspace: %s, vpn: %s)\n" "$profile" "$cmd" "$workspace" "$vpn"
  done

  echo -e "\n${BOLD}${GREEN}Applications:${NC}"
  for profile in "${!APPS[@]}"; do
    local config="${APPS[$profile]}"
    local cmd=$(parse_config "$config" 1)
    local workspace=$(parse_config "$config" 3)
    local vpn=$(parse_config "$config" 4)
    printf "  %-20s %s (workspace: %s, vpn: %s)\n" "$profile" "$cmd" "$workspace" "$vpn"
  done

  echo -e "\n${BOLD}${GREEN}Incognito / private:${NC}"
  for profile in "${!INCOGNITO_BROWSERS[@]}"; do
    local config="${INCOGNITO_BROWSERS[$profile]}"
    local cmd=$(parse_config "$config" 1)
    local workspace=$(parse_config "$config" 3)
    local vpn=$(parse_config "$config" 4)
    printf "  %-24s %s (workspace: %s, vpn: %s)\n" "$profile" "$cmd" "$workspace" "$vpn"
  done
}

check_status() {
  echo -e "${BOLD}${CYAN}Application Status (WM: $WM_TYPE):${NC}\n"

  local running_count=0
  local total_count=0

  echo -e "${BOLD}${GREEN}Terminals:${NC}"
  for profile in "${!TERMINALS[@]}"; do
    ((total_count++))
    if is_app_running "$profile"; then
      echo -e "  ${GREEN}✓${NC} $profile (running)"
      ((running_count++))
    else
      echo -e "  ${RED}✗${NC} $profile (stopped)"
    fi
  done

  echo -e "\n${BOLD}${GREEN}Browsers ($BROWSER_TYPE):${NC}"
  local browsers_var=$(get_browser_profiles)
  local -n browsers_ref=$browsers_var
  for profile in "${!browsers_ref[@]}"; do
    ((total_count++))
    if is_app_running "$profile"; then
      echo -e "  ${GREEN}✓${NC} $profile (running)"
      ((running_count++))
    else
      echo -e "  ${RED}✗${NC} $profile (stopped)"
    fi
  done

  echo -e "\n${BOLD}${GREEN}Applications:${NC}"
  for profile in "${!APPS[@]}"; do
    ((total_count++))
    if is_app_running "$profile"; then
      echo -e "  ${GREEN}✓${NC} $profile (running)"
      ((running_count++))
    else
      echo -e "  ${RED}✗${NC} $profile (stopped)"
    fi
  done

  echo -e "\n${BOLD}Summary:${NC} $running_count/$total_count applications running"
}

kill_all() {
  log "INFO" "KILL" "Stopping all managed applications..."
  local killed_count=0

  if [[ -d "$STATE_DIR" ]]; then
    for pid_file in "$STATE_DIR"/*.pid; do
      if [[ -f "$pid_file" ]]; then
        local pid=$(cat "$pid_file")
        local profile=$(basename "$pid_file" .pid)
        local cmd_file="$STATE_DIR/$profile.cmd"
        local expected_command=""
        [[ -f "$cmd_file" ]] && expected_command=$(cat "$cmd_file")

        if kill -0 "$pid" 2>/dev/null; then
          if [[ -z "$expected_command" ]] || pid_matches_expected_command "$pid" "$expected_command"; then
            log "INFO" "KILL" "Stopping $profile (PID: $pid)"
            kill "$pid" 2>/dev/null && ((killed_count++))
          else
            log "WARN" "KILL" "Skipping $profile (PID reused or command mismatch)"
          fi
        fi
        rm -f "$pid_file"
        rm -f "$cmd_file"
      fi
    done
  fi

  log "SUCCESS" "KILL" "Stopped $killed_count applications"
}

#-------------------------------------------------------------------------------
# Help Function
#-------------------------------------------------------------------------------

show_help() {
  echo -e "${BOLD}${GREEN}Semsumo v$VERSION - Unified Application Launcher${NC}"
  echo
  echo -e "${BOLD}Usage:${NC}"
  echo "    $0 [BROWSER] <command> [options]"
  echo
  echo -e "${BOLD}Browser Types:${NC}"
  echo "    helium                Use Helium Browser profiles (default)"
  echo "    brave                 Use Brave Browser profiles"
  echo "    firefox               Use Firefox Browser profiles (~/.mozilla)"
  echo
  echo -e "${BOLD}Commands:${NC}"
  echo "    generate [profile]    Generate startup script(s)"
  echo "    launch [profile]      Launch application(s) directly"
  echo "    list                  List all available profiles"
  echo "    clean                 Remove all generated scripts"
  echo "    status                Show running applications status"
  echo "    kill                  Stop all managed applications"
  echo "    help                  Show this help"
  echo
  echo -e "${BOLD}Generate Options:${NC}"
  echo "    --all                 Generate scripts for ALL profiles (all browsers)"
  echo "    --daily               Generate scripts for daily/essential profiles"
  echo
  echo -e "${BOLD}Launch Options:${NC}"
  echo "    --daily               Launch only daily/essential profiles"
  echo "    --concurrent          With --daily: launch daily profiles concurrently"
  echo "    -all                  Legacy alias for --concurrent"
  echo "    --workspace NUM       Final workspace (default: $DEFAULT_FINAL_WORKSPACE)"
  echo "    --timeout NUM         App verification timeout (default: $DEFAULT_APP_TIMEOUT)"
  echo
  echo -e "${BOLD}Global Options:${NC}"
  echo "    --dry-run             Test mode (don't actually run anything)"
  echo "    --debug               Enable debug output"
  echo "    --no-notify           Disable desktop notifications"
  echo
  echo -e "${BOLD}Features:${NC}"
  echo "    - Auto-detects window manager (Margo / generic Wayland)"
  echo "    - VPN bypass/secure mode support (Mullvad)"
  echo "    - Multi-browser profile support"
  echo "    - Nix expression generator for home-manager integration"
  echo
  echo -e "${BOLD}Examples:${NC}"
  echo "    $0 generate --all                   # Generate ALL scripts"
  echo "    $0 generate --daily                 # Generate daily scripts only"
  echo "    $0 generate brave-kenp-incognito    # Generate a single profile"
  echo "    $0 launch --daily                   # Launch daily profiles"
  echo "    $0 helium launch helium-kenp        # Launch specific profile"
  echo "    $0 list                             # List all profiles"
  echo "    $0 status                           # Check running apps"
  echo
  echo -e "${BOLD}Detected:${NC} Window Manager = $WM_TYPE"
  echo -e "${BOLD}Locations:${NC}"
  echo "    Scripts: $SCRIPTS_DIR"
  echo "    Logs:    $LOG_FILE"
}

#-------------------------------------------------------------------------------
# Argument Parsing
#-------------------------------------------------------------------------------

parse_args() {
  if [[ $# -gt 0 && ("$1" == "helium" || "$1" == "brave" || "$1" == "firefox") ]]; then
    BROWSER_TYPE="$1"
    shift
  fi

  case "${1:-help}" in
  generate)
    MODE_GENERATE=true
    shift
    ;;
  launch)
    MODE_LAUNCH=true
    shift
    ;;
  list)
    MODE_LIST=true
    shift
    ;;
  clean)
    MODE_CLEAN=true
    shift
    ;;
  status)
    check_status
    exit 0
    ;;
  kill)
    kill_all
    exit 0
    ;;
  help | --help | -h)
    show_help
    exit 0
    ;;
  version | --version | -v)
    echo "Semsumo v$VERSION"
    exit 0
    ;;
  *)
    log "ERROR" "ARGS" "Unknown command: $1"
    show_help
    exit 1
    ;;
  esac

  while [[ $# -gt 0 ]]; do
    case "$1" in
    --all)
      if [[ "$MODE_GENERATE" == "true" ]]; then
        LAUNCH_ALL=true
      elif [[ "$MODE_LAUNCH" == "true" ]]; then
        RUN_TERMINALS=true
        RUN_BROWSER=true
        RUN_APPS=true
      fi
      shift
      ;;
    --daily)
      LAUNCH_DAILY=true
      shift
      ;;
    --concurrent | -all)
      LAUNCH_DAILY_ALL=true
      shift
      ;;
    --workspace)
      if [[ -z "${2:-}" ]]; then
        log "ERROR" "ARGS" "--workspace requires a numeric value"
        exit 1
      fi
      if ! is_non_negative_int "$2"; then
        log "ERROR" "ARGS" "Invalid workspace value: $2 (expected 0 or positive integer)"
        exit 1
      fi
      FINAL_WORKSPACE="$2"
      shift 2
      ;;
    --timeout)
      if [[ -z "${2:-}" ]]; then
        log "ERROR" "ARGS" "--timeout requires a numeric value"
        exit 1
      fi
      if ! is_positive_int "$2"; then
        log "ERROR" "ARGS" "Invalid timeout value: $2 (expected positive integer)"
        exit 1
      fi
      APP_TIMEOUT="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --debug)
      DEBUG_MODE=true
      shift
      ;;
    --no-notify)
      NOTIFY_ENABLED=false
      shift
      ;;
    "") break ;;
    *)
      SINGLE_PROFILE="$1"
      shift
      ;;
    esac
  done
}

#-------------------------------------------------------------------------------
# Main Function
#-------------------------------------------------------------------------------

main() {
  local start_time=$(date +%s)

  detect_window_manager
  parse_args "$@"
  check_dependencies

  log "INFO" "START" "Semsumo v$VERSION started ($WM_TYPE, $BROWSER_TYPE)" "true"

  if [[ "$MODE_GENERATE" == "true" ]]; then
    if [[ "$LAUNCH_ALL" == "true" ]]; then
      generate_all_scripts
    elif [[ "$LAUNCH_DAILY" == "true" ]]; then
      generate_daily_scripts
    elif [[ -n "$SINGLE_PROFILE" ]]; then
      generate_single_profile "$SINGLE_PROFILE"
    else
      log "ERROR" "GENERATE" "Profile name or option required"
      show_help
      exit 1
    fi

  elif [[ "$MODE_LAUNCH" == "true" ]]; then
    if [[ "$LAUNCH_DAILY" == "true" ]]; then
      launch_daily_profiles
    elif [[ -n "$SINGLE_PROFILE" ]]; then
      launch_profile "$SINGLE_PROFILE"
    else
      log "ERROR" "LAUNCH" "Please specify --daily or profile name"
      exit 1
    fi

    if [[ -n "$FINAL_WORKSPACE" ]]; then
      log "INFO" "WORKSPACE" "Switching to final workspace $FINAL_WORKSPACE"
      switch_workspace "$FINAL_WORKSPACE"
    fi

  elif [[ "$MODE_LIST" == "true" ]]; then
    list_profiles

  elif [[ "$MODE_CLEAN" == "true" ]]; then
    clean_scripts

  else
    show_help
    exit 1
  fi

  local end_time=$(date +%s)
  local total_time=$((end_time - start_time))

  log "SUCCESS" "DONE" "Completed ($WM_TYPE, $BROWSER_TYPE) - Time: ${total_time}s" "true"
}

# Check dependencies
check_dependencies() {
  local missing_deps=()

  case "$BROWSER_TYPE" in
  helium) command -v profile_helium >/dev/null 2>&1 || missing_deps+=("profile_helium") ;;
  brave) command -v profile_brave >/dev/null 2>&1 || missing_deps+=("profile_brave") ;;
  esac

  if [[ ${#missing_deps[@]} -gt 0 ]]; then
    log "WARN" "DEPS" "Missing: ${missing_deps[*]}"
  fi
}

trap 'log "ERROR" "TRAP" "Script interrupted"; exit 1' ERR INT TERM

main "$@"
