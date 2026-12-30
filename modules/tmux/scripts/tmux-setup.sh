#!/usr/bin/env bash
# shellcheck disable=SC2088,SC2317  # "~/..." below is text for the reader; the data at the end is never run
# tmux-setup - Kenan's tmux on any Linux machine, from this one file.
#
#   tmux-setup.sh [install] [-n] [--no-packages] [--own-server]
#                         install or update: packages, tmux.conf, cheatsheet, helper commands, plugins
#                         -n only says what it would do; --no-packages leaves the package manager alone
#                         --own-server see below
#   tmux-setup.sh check   what is there, what is missing; changes nothing
#   tmux-setup.sh files   the files inside this script
#   tmux-setup.sh refresh on the machine the setup is maintained on: embed its current files and plugin versions
#
# Needs bash and an internet connection; root or sudo only for packages. Replaced files are kept in
# ~/.local/state/tmux/setup-backup/<time>/. A running tmux is never restarted or reloaded.
# On a host named hay: Catppuccin, bar on top, player and kripto. Anywhere else: Tokyo Night, bar at the bottom,
# neither of the two, no anote, Ctrl-b as a second prefix. Settings of one machine go into ~/.config/tmux/local.conf, which
# this script never touches.
# Where this account also runs byobu (which is a tmux), or with --own-server: the config becomes kenan.conf, which plain
# tmux and byobu do not read, and the command `kt` starts it on a tmux server of its own. The others notice nothing.
# Where the distribution's tmux is too old, a new one is built from source (a C compiler and make, a minute or two) into
# ~/.local/lib/tmux. Only `kt` uses it: the tmux of the system, byobu and their open sessions stay as they are.
# Not inside: notes (anote), sesh sessions and the fzf launchers. They are personal and stay where they are.
set -euo pipefail

SELF=$(readlink -f "${BASH_SOURCE[0]:-/dev/null}")
CONF=$HOME/.config/tmux
BIN=$HOME/.local/bin
MIN_TMUX=3.2
MIN_FZF=0.53 # older ones are replaced by the version below, in ~/.local/bin
FZF_VERSION=0.76.0
FZF_TMUX_SHA256=c4f40653bd1e22e744b3c8bdd77a113695e873c0387442e28df5dfb90b4327bc
SESH_VERSION=2.39.0
# Our own build, where the distribution's tmux is older than MIN_TMUX: name, sha256, address.
TMUX_VERSION=3.8a
OWN_TMUX=$HOME/.local/lib/tmux # the directory has nothing but tmux in it, `kt` puts it into PATH
SOURCES=(
	"ncurses-6.6 355b4cbbed880b0381a04c46617b7656e362585d52e9cf84a67e2009b749ff11 https://ftp.gnu.org/gnu/ncurses/ncurses-6.6.tar.gz"
	"libevent-2.1.13-stable f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c https://github.com/libevent/libevent/releases/download/release-2.1.13-stable/libevent-2.1.13-stable.tar.gz"
	"tmux-$TMUX_VERSION fabf29af2d69e2760f3d07aed912f281907290a25ec4459e31e4b8cff154d0c9 https://github.com/tmux/tmux/releases/download/$TMUX_VERSION/tmux-$TMUX_VERSION.tar.gz"
)
# What `refresh` embeds: mode, path below $HOME.
EMBED=(
	"644 .config/tmux/tmux.conf"
	"644 .config/tmux/cheatsheet.txt"
	"755 .local/bin/tm"
	"755 .local/bin/anote"
	"755 .local/bin/url-open"
)
PLUGINS=(tpm tmux-anka tmux-huma)

DRY='' PACKAGES=1 WARNED=0 OWN=''
if [[ -t 1 ]]; then B=$'\e[1m' G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' N=$'\e[0m'; else B='' G='' Y='' R='' N=''; fi
step() { printf '\n%s%s%s\n' "$B" "$*" "$N"; }
ok() { printf '  %s✔%s %s\n' "$G" "$N" "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$N" "$*"; WARNED=$((WARNED + 1)); }
die() { printf '%sFAILED:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
at_least() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" == "$2" ]]; } # at_least <have> <want>
tmux_version() { tmux -V 2>/dev/null | sed -E 's/^tmux (next-)?//'; }
same() { [[ -f $1 && -f $2 && "$(sha256sum <"$1")" == "$(sha256sum <"$2")" ]]; } # cmp is not everywhere
on_hay() { [[ $(uname -n) == hay || $(uname -n) == hay.* ]]; }
desktop() { [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" && -z "${SSH_CONNECTION:-}" ]]; }

# ── The files at the end of this script ──────────────────────────────────────
entries() { sed -nE 's/^#@@ BEGIN ([0-7]{3} .+)$/\1/p' "$SELF"; }
content() { awk -v p="$1" '$0 ~ /^#@@ BEGIN / && substr($0, 15) == p { f = 1; next } $0 == "#@@ END " p { exit } f' "$SELF"; }
pin() { awk -v p="$1" '$1 == "#@@" && $2 == "PIN" && $3 == p { print $4, $5, $6; exit }' "$SELF"; }

# ── Packages ─────────────────────────────────────────────────────────────────
as_root() {
	if ((EUID == 0)); then "$@"; elif have sudo; then sudo "$@"; else return 1; fi
}
manager() {
	local m
	for m in pacman apt-get dnf zypper; do have "$m" && { echo "$m"; return; }; done
}
pkg_install() {
	case $(manager) in
	pacman) as_root pacman -S --needed --noconfirm "$1" ;;
	# needrestart would restart services that only wait for older updates
	apt-get) as_root env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get install -y -qq "$1" ;;
	dnf) as_root dnf install -y -q "$1" ;;
	zypper) as_root zypper -n -q install "$1" ;;
	*) return 1 ;;
	esac >/dev/null 2>&1
}
pkg_name() { # command -> package
	case "$1:$(manager)" in
	fd:apt-get | fd:dnf) echo fd-find ;;
	awk:*) echo gawk ;;
	wl-copy:*) echo wl-clipboard ;;
	*) echo "$1" ;;
	esac
}
packages() {
	local c p need=() want=(less fd zoxide)
	! on_hay || want+=(playerctl bat) # the player widget and anote, whose previews bat colours
	desktop && want+=("$([[ -n "${WAYLAND_DISPLAY:-}" ]] && echo wl-copy || echo xclip)")
	for c in tmux git curl tar awk; do have "$c" || need+=("$c"); done
	# Debian and Ubuntu install fd and bat under other names.
	for p in fd:fdfind bat:batcat; do
		if ! have "${p%:*}" && have "${p#*:}"; then link_name "$p"; fi
	done
	for c in "${want[@]}"; do have "$c" || need+=("$c"); done
	((${#need[@]})) || { ok "all installed"; return; }
	if [[ -n $DRY || -z $PACKAGES ]]; then warn "missing: ${need[*]}"; return; fi
	if [[ -z $(manager) ]] || { ((EUID)) && ! have sudo; }; then warn "missing, cannot install packages (no root/sudo): ${need[*]}"; return; fi
	((EUID == 0)) || sudo -v || { warn "sudo failed, still missing: ${need[*]}"; return; }
	case $(manager) in
	apt-get) as_root apt-get update -qq >/dev/null 2>&1 || true ;;
	pacman) [[ -n $(ls -A /var/lib/pacman/sync 2>/dev/null) ]] || as_root pacman -Sy >/dev/null 2>&1 || true ;;
	esac
	for c in "${need[@]}"; do
		if pkg_install "$(pkg_name "$c")"; then ok "$c installed"; else warn "could not install $c (package: $(pkg_name "$c"))"; fi
	done
	for p in fd:fdfind bat:batcat; do
		if ! have "${p%:*}" && have "${p#*:}"; then link_name "$p"; fi
	done
}
link_name() {
	[[ -z $DRY ]] || return 0
	mkdir -p "$BIN" && ln -sf "$(command -v "${1#*:}")" "$BIN/${1%:*}" && ok "${1%:*} → ${1#*:}"
}

# ── A tmux of our own, where the one of the distribution is too old ──────────
build_tmux() ( # in the current directory; ncurses and libevent go into the program, so no -dev packages are needed
	local s name sum url lib=$PWD/lib jobs
	jobs=$(nproc 2>/dev/null || echo 2)
	((jobs <= 4)) || jobs=4 # other people work on these machines
	mk() { nice make -s -j"$jobs" "$@"; }
	for s in "${SOURCES[@]}"; do
		read -r name sum url <<<"$s"
		curl -fsSL -o "$name.tar.gz" "$url" && [[ $(sha256sum <"$name.tar.gz") == "$sum "* ]] || { echo "$name: download or checksum failed"; return 1; }
		tar -xzf "$name.tar.gz" && mv "$name" "${name%%-*}" || return 1
	done
	unset CFLAGS CPPFLAGS LDFLAGS LIBS PKG_CONFIG_PATH
	# The terminal descriptions of the system, in every place a distribution keeps them.
	(cd ncurses && ./configure -q --prefix="$lib" --enable-widec --without-shared --without-debug --without-ada --without-cxx \
		--without-cxx-binding --without-manpages --without-tests --without-progs --disable-db-install \
		--with-default-terminfo-dir=/usr/share/terminfo \
		--with-terminfo-dirs=/etc/terminfo:/lib/terminfo:/usr/lib/terminfo:/usr/share/terminfo && mk && mk install) &&
		(cd libevent && ./configure -q --prefix="$lib" --disable-shared --disable-openssl --disable-samples \
			--disable-libevent-regress && mk && mk install) &&
		# The release brings the parser that yacc would write; configure only wants to see some yacc.
		(cd tmux && touch cmd-parse.c && YACC=true ./configure -q LIBEVENT_CORE_CFLAGS="-I$lib/include" LIBEVENT_CORE_LIBS="$(ls "$lib"/lib*/libevent_core.a)" \
			LIBTINFO_CFLAGS="-I$lib/include -I$lib/include/ncursesw" LIBTINFO_LIBS="$(ls "$lib"/lib*/libncursesw.a)" && mk)
)
compiles() { # a program that needs the C library
	local o rc=0
	have cc || have gcc || return 1
	o=$(mktemp) && echo 'int main(void){return puts("")<0;}' | "$(command -v cc || command -v gcc)" -include stdio.h -x c -o "$o" - >/dev/null 2>&1 || rc=1
	rm -f "$o"
	return $rc
}
own_tmux() { # build it, or use the one built before
	local v dir c log
	v=$("$OWN_TMUX/tmux" -V 2>/dev/null | awk '{print $2}') || true
	OWN=1 # whatever else runs here keeps the tmux it knows
	if [[ $v == "$TMUX_VERSION" ]]; then PATH=$OWN_TMUX:$PATH && ok "tmux $v of our own ($OWN_TMUX), for kt"; return; fi
	if [[ -n $DRY ]]; then warn "tmux $(tmux_version) is too old, $TMUX_VERSION would be built for kt"; return; fi
	# gcc alone is not enough: without the headers of the C library it cannot build anything.
	for c in make gcc "$([[ $(manager) == apt-get ]] && echo libc6-dev || echo glibc-devel)"; do
		if [[ $c == make ]]; then ! have make || continue; else ! compiles || break; fi
		if [[ -n $PACKAGES ]] && pkg_install "$c"; then ok "$c installed"; fi
	done
	have make && compiles || die "tmux $(tmux_version) is too old, and building a new one needs a C compiler and make"
	# Not in /tmp, where servers often forbid running programs.
	mkdir -p "$HOME/.local/state/tmux" && dir=$(mktemp -d "$HOME/.local/state/tmux/build.XXXXXX") && log=$HOME/.local/state/tmux/build.log
	printf '  … tmux %s is too old, building %s (a minute or two)\n' "$(tmux_version)" "$TMUX_VERSION"
	if (cd "$dir" && build_tmux) >|"$log" 2>&1 && v=$("$dir/tmux/tmux" -V 2>>"$log") && [[ $v == "tmux $TMUX_VERSION" ]]; then
		mkdir -p "$OWN_TMUX" && install -m755 "$dir/tmux/tmux" "$OWN_TMUX/.tmux.new" && mv -f "$OWN_TMUX/.tmux.new" "$OWN_TMUX/tmux"
		rm -rf "$dir" "$log"
	else
		rm -rf "$dir"
		tail -n 15 "$log" >&2
		die "could not build tmux, all of it: $log"
	fi
	PATH=$OWN_TMUX:$PATH
	ok "tmux $TMUX_VERSION built ($OWN_TMUX), for kt; $(command -v -p tmux || echo "the system's tmux") is unchanged"
}

# ── Single binaries from their GitHub release, checksum verified ─────────────
release_binary() { # name, url of the release, asset, checksum file
	local tmp rc=0
	tmp=$(mktemp -d)
	(
		cd "$tmp" && curl -fsSL -O "$2/$3" && curl -fsSL -o sums "$2/$4" &&
			awk -v a="$3" '$2 == a || $2 == "*" a' sums >one && [[ -s one ]] && sha256sum -c --status one &&
			tar -xzf "$3" "$1" && mkdir -p "$BIN" && install -m755 "$1" "$BIN/.$1.new" && mv -f "$BIN/.$1.new" "$BIN/$1"
	) || rc=1
	rm -rf "$tmp"
	return $rc
}
fzf_tmux() {
	local f=$BIN/.fzf-tmux.new
	mkdir -p "$BIN" && curl -fsSL -o "$f" "https://raw.githubusercontent.com/junegunn/fzf/v$FZF_VERSION/bin/fzf-tmux" &&
		[[ $(sha256sum <"$f") == "$FZF_TMUX_SHA256 "* ]] && chmod 755 "$f" && mv -f "$f" "$BIN/fzf-tmux" && return
	rm -f "$f"
	return 1
}
tools() {
	local go rust v
	case $(uname -m) in
	x86_64) go=amd64 rust=x86_64 ;;
	aarch64 | arm64) go=arm64 rust=arm64 ;;
	*) warn "no ready-made fzf and sesh for $(uname -m)"; return ;;
	esac
	v=$(fzf --version 2>/dev/null | awk '{print $1}') || true
	if [[ -n $v ]] && at_least "$v" $MIN_FZF; then ok "fzf $v"
	elif [[ -n $DRY ]]; then warn "fzf ${v:-missing}, $FZF_VERSION would be installed"
	elif release_binary fzf "https://github.com/junegunn/fzf/releases/download/v$FZF_VERSION" \
		"fzf-$FZF_VERSION-linux_$go.tar.gz" "fzf_${FZF_VERSION}_checksums.txt"; then ok "fzf $FZF_VERSION installed ($BIN)"
	else warn "could not download fzf: prefix Ctrl-t, B and V will not work"; fi
	# The popup wrapper is not in fzf's release archive and not in every package.
	if have fzf-tmux; then ok "fzf-tmux"
	elif [[ -n $DRY ]]; then warn "fzf-tmux missing, would be installed"
	elif fzf_tmux; then ok "fzf-tmux installed ($BIN)"
	else warn "could not download fzf-tmux: prefix Ctrl-t will not work"; fi
	if have sesh; then ok "sesh"
	elif [[ -n $DRY ]]; then warn "sesh missing, $SESH_VERSION would be installed"
	elif release_binary sesh "https://github.com/joshmedeski/sesh/releases/download/v$SESH_VERSION" \
		"sesh_Linux_$rust.tar.gz" "sesh_${SESH_VERSION}_checksums.txt"; then ok "sesh $SESH_VERSION installed ($BIN)"
	else warn "could not download sesh: prefix Tab and Ctrl-t will not work"; fi
}

# ── A server of its own, where others use the same account with byobu ─────────
OWN_CONF=.config/tmux/kenan.conf
own_server() {
	[[ -z $OWN && ! -e $HOME/$OWN_CONF && ! -d $HOME/.byobu ]] || return 0
	# A newer byobu keeps its files here. Where this setup already is the account's plain tmux, it stays that.
	[[ ! -d ${XDG_CONFIG_HOME:-$HOME/.config}/byobu ]] || grep -qs 'github.com/kenanpelit' "$CONF/tmux.conf" || return 0
	[[ $(tmux display-message -p '#{config_files}' 2>/dev/null) == *byobu* ]]
}
kt() {
	cat <<'E'
#!/usr/bin/env bash
# kt [session] - Kenan's tmux on a server of its own (socket "kenan"), next to the byobu others use here.
# kt ls | kill-session ... | kill-server - these go to that server too. Written by tmux-setup.sh.
[[ ! -x $HOME/.local/lib/tmux/tmux ]] || PATH=$HOME/.local/lib/tmux:$PATH # built where the system's tmux is too old
t=(tmux -L kenan -f "$HOME/.config/tmux/kenan.conf")
case ${1:-} in ls | kill-session | kill-server) exec "${t[@]}" "$@" ;; esac
case ${TMUX:-} in */kenan,*) exec tmux switch-client -t "=${1:-main}" ;; esac
unset TMUX TMUX_PANE # inside byobu: nested, Ctrl-b is the prefix that gets through
exec "${t[@]}" new-session -A -s "${1:-main}"
E
}

# ── Files ────────────────────────────────────────────────────────────────────
BACKUP=$HOME/.local/state/tmux/setup-backup/$(date +%Y%m%d-%H%M%S)
keep() { # move a file below $HOME into the backup
	mkdir -p "$BACKUP/$(dirname "$1")" && mv "$HOME/$1" "$BACKUP/$1"
}
files() {
	local mode path new src
	[[ -n $DRY ]] || mkdir -p "$HOME/.local/state/tmux" # ':' prompt history
	while read -r mode src; do
		path=$src
		if [[ $src == .local/bin/anote ]] && ! on_hay; then
			new=$(mktemp) && content "$src" >"$new"
			if [[ -z $DRY ]] && same "$new" "$HOME/$path"; then keep "$path" && ok "~/$path removed: notes are on hay only"; fi
			rm -f "$new"
			continue
		fi
		[[ -z $OWN || $src != .config/tmux/tmux.conf ]] || path=$OWN_CONF
		if [[ -L $HOME/$path ]]; then warn "~/$path is a link, managed from elsewhere: left alone"; continue; fi
		new=$(mktemp)
		if [[ $src == kt ]]; then path=.local/bin/kt && kt >"$new"; else content "$src" >"$new"; fi
		[[ -s $new ]] || die "$src inside this file is empty; the script may be an incomplete copy"
		if same "$new" "$HOME/$path"; then ok "~/$path up to date"
		elif [[ -n $DRY ]]; then ok "~/$path would be written"
		else
			mkdir -p "$(dirname "$HOME/$path")"
			[[ ! -e $HOME/$path ]] || keep "$path"
			install -m"$mode" "$new" "$HOME/$path.new" && mv -f "$HOME/$path.new" "$HOME/$path"
			ok "~/$path written"
		fi
		rm -f "$new"
	done < <(entries; [[ -z $OWN ]] || echo "755 kt")
	if [[ -n $OWN ]]; then # ~/.tmux.conf is not ours to move; an earlier install's tmux.conf is
		if grep -qs 'github.com/kenanpelit' "$CONF/tmux.conf"; then
			if [[ -n $DRY ]]; then ok "~/.config/tmux/tmux.conf would move to the backup"
			else keep .config/tmux/tmux.conf && ok "~/.config/tmux/tmux.conf moved to the backup; $OWN_CONF is used here"; fi
		fi
		return
	fi
	# tmux would read this one instead of ~/.config/tmux/tmux.conf.
	if [[ -e $HOME/.tmux.conf || -L $HOME/.tmux.conf ]]; then
		if [[ -n $DRY ]]; then warn "~/.tmux.conf would move to the backup, tmux would read it instead"
		else keep .tmux.conf && ok "~/.tmux.conf moved to the backup, tmux would have read it instead"; fi
	fi
}

# ── Plugins, each at the commit this script was made with ────────────────────
plugins() {
	local name url sha label dir
	for name in "${PLUGINS[@]}"; do
		read -r url sha label < <(pin "$name") || true
		dir=$CONF/plugins/$name
		if [[ $(git -C "$dir" rev-parse HEAD 2>/dev/null) == "$sha" ]]; then ok "$name $label"
		elif [[ -n $DRY ]]; then ok "$name $label would be downloaded"; continue
		elif [[ -e $dir && ! -e $dir/.git ]]; then warn "$dir is not a git clone: left alone"; continue
		elif [[ -e $dir && -n $(git -C "$dir" status --porcelain 2>/dev/null) ]]; then warn "$name has local changes: left alone"; continue
		else
			[[ -e $dir ]] || git clone -q "$url" "$dir" || { warn "could not download $name"; continue; }
			git -C "$dir" cat-file -e "$sha^{commit}" 2>/dev/null || git -C "$dir" fetch -q origin || true
			git -C "$dir" checkout -q --detach "$sha" || { warn "$name $label not found"; continue; }
			ok "$name $label"
		fi
		[[ -z $DRY && -f $dir/scripts/install-binary.sh ]] || continue
		local bin=$dir/bin/${name#tmux-} want
		want=$(sed -nE 's/^version = "(.*)"/\1/p' "$dir/Cargo.toml" | head -n1)
		[[ $("$bin" --version 2>/dev/null | awk '{print $2}') == "$want" ]] || bash "$dir/scripts/install-binary.sh" >/dev/null 2>&1 || true
		[[ $("$bin" --version 2>/dev/null | awk '{print $2}') == "$want" ]] || warn "could not install the $name program: $dir/scripts/install-binary.sh"
	done
}

# ── Try the configuration on a server of its own ─────────────────────────────
try_conf() {
	local s=tmux-setup-$$ c out
	c=$(mktemp)
	# Without the plugins (they would restore sessions) and the history file (the server writes it on exit).
	sed -e '/^run .*tpm\/tpm/d' -e '/history-file/d' "$HOME/$([[ -n $OWN ]] && echo $OWN_CONF || echo .config/tmux/tmux.conf)" >"$c"
	out=$(
		exec 2>&1
		unset TMUX TMUX_PANE
		tmux -L "$s" -f /dev/null new-session -d 'sleep 30' && tmux -L "$s" source-file "$c" && tmux -L "$s" display-message -p '#{E:status-left}#{E:status-right}' >/dev/null
	) || out="${out:-tmux did not start}"
	tmux -L "$s" kill-server 2>/dev/null || true
	rm -f "$c" "${TMUX_TMPDIR:-/tmp}/tmux-$EUID/$s"
	if [[ -z $out ]]; then ok "tmux.conf loads without errors in tmux $(tmux_version)"; else warn "tmux.conf complained: $out"; fi
}

notes() {
	[[ $(locale charmap 2>/dev/null) == UTF-8 ]] || warn "the locale is not UTF-8, icons will look broken (try LANG=C.UTF-8)"
	[[ ":${LOGIN_PATH:-$PATH}:" == *":$BIN:"* ]] || ok "$BIN is not in your PATH; fine inside tmux, add it for ${OWN:+kt, }tm and fzf outside"
	desktop && ! have clipse && warn "clipse missing: prefix Ctrl-v (clipboard history) will not work"
	ok "the icons need a Nerd Font in the terminal you look at (Maple Mono NF on hay)"
}

install_all() {
	local l
	for l in "$CONF" "$CONF/tmux.conf"; do
		[[ ! -L $l ]] || die "$l is a link (→ $(readlink -f "$l")): the config is managed from elsewhere on this machine, not overwriting it"
	done
	step "Packages"
	packages
	if ! have tmux; then [[ -n $DRY ]] || die "tmux is not installed"
	elif ! at_least "$(tmux_version)" $MIN_TMUX; then own_tmux; fi
	step "Helper programs"
	tools
	step "Config files"
	files
	step "Plugins"
	if have git; then plugins; else warn "no git, plugins not installed"; fi
	step "Test"
	if [[ -z $DRY ]]; then try_conf; fi
	notes
	step "Done$([[ -z $DRY ]] || echo ' (dry run: nothing changed)')$( ((WARNED)) && echo ", warnings: $WARNED")"
	[[ -n $DRY ]] && return
	[[ ! -d $BACKUP ]] || printf '  Old files: %s\n  To go back: cp -a %q/. ~/\n' "$BACKUP" "$BACKUP"
	if [[ -n $OWN ]]; then
		echo "  Start: kt    Keys: Ctrl-a ?"
		echo "  Plain tmux, byobu and their open sessions are untouched, and do not have this setup."
	elif tmux ls >/dev/null 2>&1; then echo "  To load it into the running tmux: tmux source-file ~/.config/tmux/tmux.conf"; else echo "  Start: tmux    Keys: Ctrl-a ?"; fi
}

check() {
	step "State"
	if have tmux; then
		if at_least "$(tmux_version)" $MIN_TMUX; then ok "tmux $(tmux_version)"; else DRY=1 own_tmux; fi
	fi
	DRY=1
	[[ ! -L $CONF ]] || { ok "$CONF → $(readlink -f "$CONF"), managed from elsewhere"; return; }
	packages; tools; files; plugins; notes
}

refresh() {
	local e path name dir url sha label new=$SELF.new
	for name in "${PLUGINS[@]}"; do
		dir=$CONF/plugins/$name
		[[ -n $(git -C "$dir" branch -r --contains HEAD 2>/dev/null) ]] || die "this version of $name is not on GitHub, push it first"
	done
	for e in "${EMBED[@]}"; do
		path=$HOME/${e#* }
		[[ $(tail -c1 "$path" | wc -l) == 1 ]] || die "$path does not end with a newline"
		! grep -q '^#@@ ' "$path" || die "$path contains '#@@ '"
	done
	{
		sed '/^#@@ PAYLOAD/,$d' "$SELF"
		echo "#@@ PAYLOAD $(date +%F), written by 'refresh': do not edit below"
		for name in "${PLUGINS[@]}"; do
			dir=$CONF/plugins/$name
			sha=$(git -C "$dir" rev-parse HEAD)
			url=$(git -C "$dir" remote get-url origin | sed -E 's#^git@github.com:#https://github.com/#')
			label=$(git -C "$dir" describe --tags --exact-match "$sha" 2>/dev/null || echo "${sha:0:8}")
			echo "#@@ PIN $name $url $sha $label"
		done
		for e in "${EMBED[@]}"; do
			echo "#@@ BEGIN $e"
			cat "$HOME/${e#* }"
			echo "#@@ END ${e#* }"
		done
		echo "#@@ EOF"
	} >"$new"
	for e in "${EMBED[@]}"; do
		cmp -s <(SELF=$new; content "${e#* }") "$HOME/${e#* }" || { rm -f "$new"; die "${e#* } could not be read back"; }
	done
	if cmp -s <(grep -v '^#@@ PAYLOAD' "$new") <(grep -v '^#@@ PAYLOAD' "$SELF"); then rm -f "$new"; ok "already up to date"; return; fi
	chmod 755 "$new" && mv -f "$new" "$SELF"
	ok "$SELF refreshed: ${#EMBED[@]} files, ${#PLUGINS[@]} plugins"
}

main() {
	local cmd=install a
	for a in "$@"; do
		case $a in
		install | check | files | refresh) cmd=$a ;;
		-n | --dry-run) DRY=1 ;;
		--no-packages) PACKAGES='' ;;
		--own-server) OWN=1 ;;
		-h | --help) sed -n '3,/^set -e/{/^set -e/d;s/^# \{0,1\}//p;}' "$SELF"; return ;;
		*) die "unknown option: $a (help: -h)" ;;
		esac
	done
	[[ -f $SELF ]] || die "this script has to run from a file (it reads the config out of itself): download it first, then bash tmux-setup.sh"
	LOGIN_PATH=$PATH PATH=$BIN:$PATH
	[[ $cmd == refresh ]] || [[ $(tail -n1 "$SELF") == "#@@ EOF" ]] || die "this file is incomplete (a broken download?), copy it again"
	if [[ $cmd != refresh ]] && own_server; then OWN=1; fi
	case $cmd in
	install) install_all ;;
	check) check ;;
	files) entries ;;
	refresh) refresh ;;
	esac
}

main "$@"
exit
# Data from here on. Never run: `exit` above; the here-document only keeps `bash -n` and shellcheck happy.
: <<'#@@ EOF'
#@@ PAYLOAD 2026-12-30, written by 'refresh': do not edit below
#@@ PIN tpm https://github.com/tmux-plugins/tpm 99469c4a9b1ccf77fade25842dc7bafbc8ce9946 99469c4a
#@@ PIN tmux-anka https://github.com/kenanpelit/tmux-anka.git 148b5c00b8bf5b53f597ef866d84e70b739ac333 v0.13.5
#@@ PIN tmux-huma https://github.com/kenanpelit/tmux-huma.git 4adb8164dd6202eb5b8fbc24f4b96239f1109d19 4adb8164
#@@ BEGIN 644 .config/tmux/tmux.conf
# ╭─────────────────────────────────────────────────────────────────────────────╮
# │  tmux · Catppuccin Mocha · Powerline · TPM                           ʕ•ᴥ•ʔ  │
# │  Kenan Pelit · github.com/kenanpelit · MIT License · © 2025                 │
# ╰─────────────────────────────────────────────────────────────────────────────╯
#
#  Single file, everything lives here. Sections:
#    1) Server, terminal, palette   4) Status bar
#    2) Window / pane / session     5) Plugin list
#    3) Key bindings                6) Plugin settings
#                                   7) TPM init (must be last)
#  Written for tmux 3.8, works from 3.2 on: newer options are set with -q, which skips
#  them silently where they do not exist.
#  On hay: Catppuccin Mocha, bar on top. On any other host: Tokyo Night, bar at the bottom,
#  no player and kripto (two %if blocks, sections 1 and 6), C-b as a second prefix, no anote.
#  Prefix: C-a  ·  Reload: prefix R  ·  Cheatsheet: prefix ?
# ═══════════════════════════════════════════════════════════════════════════════


# ─── 1) SERVER & TERMINAL ──────────────────────────────────────────────────────

# True-color + modern terminal capabilities.
# tmux-256color: rich terminfo (extended-keys, invisible mode, status line).
# terminal-features passes through the capabilities modern apps rely on:
#   RGB           — 24-bit truecolor
#   usstyle       — curly/dotted/dashed underlines (Claude Code, vim/nvim)
#   hyperlinks    — OSC 8 clickable hyperlinks
#   sync          — synchronized output (flicker-free render in yazi, nvim)
#   strikethrough — strikethrough text
#   overline      — overline text
#   focus         — focus-in/out events
#   title         — set window title
#   clipboard     — OSC 52 clipboard
#   ccolour       — change cursor color
#   cstyle        — change cursor style
#   sixel         — sixel graphics (foot, wezterm only — kitty & ghostty use KGP, not sixel)
#   extkeys       — CSI-u extended keys (kitty; also xterm-256color, which is kitty's TERM here)
set  -g  default-terminal "tmux-256color"
# Both arrays are appended to below, so reset them to tmux's defaults first —
# otherwise every reload (prefix R, huma autoreload) stacks another copy.
set  -su terminal-overrides
set  -su terminal-features
set  -as terminal-overrides ",*:E3=@"   # E3=@: 'clear' must not wipe the outer terminal's scrollback (RGB lives in terminal-features, 3.2+)
# The shared set lives in @term_common; each line only adds its terminal's extras.
set  -g  @term_common "RGB:usstyle:hyperlinks:sync:strikethrough:overline:focus:title:clipboard"
set  -asF terminal-features ",alacritty:#{@term_common}:ccolour:cstyle"
set  -asF terminal-features ",xterm-kitty:#{@term_common}:ccolour:cstyle:extkeys"
set  -asF terminal-features ",xterm-ghostty:#{@term_common}:ccolour:cstyle"
set  -asF terminal-features ",foot:#{@term_common}:ccolour:cstyle:sixel"
set  -asF terminal-features ",wezterm:#{@term_common}:ccolour:cstyle:sixel"
set  -asF terminal-features ",xterm-256color:#{@term_common}:ccolour:cstyle:extkeys"
set  -asF terminal-features ",tmux-256color:#{@term_common}"

# Let DCS passthrough sequences reach the outer terminal. Required for the Kitty
# graphics protocol / Sixel image preview in yazi (kitty, ghostty, foot, wezterm) —
# without it tmux eats the escapes and images render cut/garbled. Off by default
# since tmux 3.4. `all` (vs `on`) also lets non-visible panes pass through, so
# yazi can pre-render images from background windows.
%if "#{>=:#{version},3.4}"
set  -g  allow-passthrough all
%endif

# Refresh the server's environment from the client on attach (Wayland/X11/Qt/SSH drift).
# `set -g` replaces tmux's built-in list, so the defaults worth keeping (XAUTHORITY,
# SSH_*, WINDOWID, XDG_SESSION_TYPE) are spelled out. The compositor sockets
# (NIRI_SOCKET, HYPRLAND_INSTANCE_SIGNATURE) change per compositor start — without
# them `niri msg` / `hyprctl` in new panes would talk to a dead socket.
set  -g  update-environment "DISPLAY WAYLAND_DISPLAY XAUTHORITY WINDOWID XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS SSH_AUTH_SOCK SSH_AGENT_PID SSH_ASKPASS SSH_CONNECTION BROWSER DESKTOP_SESSION XDG_SESSION_TYPE XDG_SESSION_DESKTOP XDG_CURRENT_DESKTOP QT_QPA_PLATFORMTHEME QT_QPA_PLATFORMTHEME_QT6 QT_STYLE_OVERRIDE XCURSOR_THEME HYPRCURSOR_THEME NIRI_SOCKET HYPRLAND_INSTANCE_SIGNATURE"

# TPM and plugins live under the XDG layout. This env var lets TPM find the plugin
# directory; it propagates to child shells.
set-environment -g TMUX_PLUGIN_MANAGER_PATH "$HOME/.config/tmux/plugins/"

# sesh, fzf and friends may live in ~/.local/bin; run-shell and popups need it on PATH.
if-shell -b 'case ":$PATH:" in *":$HOME/.local/bin:"*) exit 1 ;; esac' 'set-environment -g PATH "$HOME/.local/bin:$PATH"'

# Performance / responsiveness
set  -g  repeat-time 300         # session option (-g); the old -s was silently ignored
set  -s  escape-time 10          # 0 risks mis-split ESC sequences over ssh/slow ptys
set  -s  extended-keys on        # CSI-u extended keys for apps that request them (nvim on kitty)
set  -sq extended-keys-format csi-u  # send them as CSI-u (S-Enter, C-i vs Tab); drop this line to go back to xterm format
set  -s  set-clipboard on        # inner apps' OSC 52 (nvim yank) reaches the system clipboard
set  -s  copy-command "~/.config/tmux/plugins/tmux-anka/bin/anka clip"  # argument-less copy-pipe* pipes here (auto wayland/X/OSC52)
set  -s  history-file "$HOME/.local/state/tmux/history"  # ':' prompt history survives restarts
set  -g  focus-events on
set  -g  aggressive-resize on
set  -g  history-limit 100000
set  -g  display-panes-time 5000
set  -g  display-time 2000       # status messages; the 750 ms default vanished too fast
set  -g  status-keys emacs       # ':' prompt in emacs mode — no vi normal-mode trap


# ─── Palette · Catppuccin Mocha ────────────────────────────────────────────────
# Referenced from format/style lines via `#{@cat_<name>}`. To re-theme, just edit
# the hex values below — the theme blocks and status bar follow automatically.

# Backgrounds (dark → light)
set -g @cat_base     "#1e1e2e"
set -g @cat_surface0 "#313244"
set -g @cat_surface1 "#45475a"
# Greys / text (dim → bright)
set -g @cat_overlay0 "#6c7086"
set -g @cat_overlay2 "#9399b2"
set -g @cat_subtext0 "#a6adc8"
set -g @cat_subtext1 "#bac2de"
set -g @cat_text     "#cdd6f4"
# Accents
set -g @cat_accent   "#50AAA7"   # primary — session
set -g @cat_blue     "#89b4fa"
set -g @cat_mauve    "#cba6f7"
set -g @cat_lavender "#b4befe"
set -g @cat_green    "#a6e3a1"
set -g @cat_peach    "#fab387"
set -g @cat_yellow   "#f9e2af"
set -g @cat_pink     "#f38ba8"
set -g @cat_teal     "#94e2d5"
# Soft text of the last-window tab.
set -g @cat_sky_soft  "#82b2d2"
# Fill of the tabs that are not active: the mauve above, faded into the background.
set -g @cat_mauve_dim "#443c5a"

# Every other machine: Tokyo Night (night), so that a tmux on a server inside this one
# is told apart at a glance. Same roles, hence the same names. The bar's place and its
# widgets there: "Every other machine" in section 6.
%if "#{!=:#{host_short},hay}"
set -g @cat_base     "#1a1b26"
set -g @cat_surface0 "#292e42"
set -g @cat_surface1 "#3b4261"
set -g @cat_overlay0 "#737aa2"
set -g @cat_overlay2 "#9aa5ce"
set -g @cat_subtext0 "#a9b1d6"
set -g @cat_subtext1 "#c0caf5"
set -g @cat_text     "#c0caf5"
set -g @cat_accent   "#7aa2f7"
set -g @cat_blue     "#2ac3de"
set -g @cat_mauve    "#bb9af7"
set -g @cat_lavender "#c0caf5"
set -g @cat_green    "#9ece6a"
set -g @cat_peach    "#ff9e64"
set -g @cat_yellow   "#e0af68"
set -g @cat_pink     "#f7768e"
set -g @cat_teal     "#73daca"
set -g @cat_sky_soft "#7dcfff"
set -g @cat_mauve_dim "#3d3754"
%endif

# tmux's own theme colours (3.8): pane numbers, choose-tree borders and previews,
# copy-mode line numbers... everything not styled below takes its colour from here.
set -sqF dark-theme-black      '#{@cat_base}'
set -sqF dark-theme-white      '#{@cat_text}'
set -sqF dark-theme-light-grey '#{@cat_overlay2}'
set -sqF dark-theme-dark-grey  '#{@cat_surface0}'
set -sqF dark-theme-green      '#{@cat_green}'
set -sqF dark-theme-yellow     '#{@cat_yellow}'
set -sqF dark-theme-red        '#{@cat_pink}'
set -sqF dark-theme-blue       '#{@cat_blue}'
set -sqF dark-theme-cyan       '#{@cat_teal}'
set -sqF dark-theme-magenta    '#{@cat_mauve}'

# Theme style blocks — each unique #[fg=...,bg=...] combo gets its own user-option.
# Format options reference these via `#{@theme_bN}`; to recolor, only update the
# @cat_ palette above.
set -gF @theme_b4 '#[fg=#{@cat_base},bg=#{@cat_accent},bold]'
set -gF @theme_b7 '#[fg=#{@cat_subtext1},bg=#{@cat_surface0}]'
set -gF @theme_b12 '#[fg=#{@cat_surface0},bg=#{@cat_base}]'
set -gF @theme_b13 '#[fg=#{@cat_subtext0},bg=#{@cat_surface0}]'
set -gF @theme_b14 '#[fg=#{@cat_base},bg=#{@cat_surface0}]'
set -gF @theme_b15 '#[fg=#{@cat_overlay2},bg=#{@cat_base}]'
set -gF @theme_b16 '#[fg=#{@cat_subtext1},bg=#{@cat_surface1}]'
set -gF @theme_b17 '#[fg=#{@cat_surface1},bg=#{@cat_base}]'
set -gF @theme_b19 '#[fg=#{@cat_base},bg=#{@cat_blue},bold]'

# Window-tab states. Bright are only two: the active tab (mauve, the colour of the active
# pane's border) and the bell = something waits for you (peach, with ⚠). All others have the
# same mauve faded; the last window among them has soft sky text. Activity = only a grey dot;
# most windows have it, so it must not compete.
set -gF @theme_wcur_l    '#[fg=#{@cat_base},bg=#{@cat_mauve}]'
set -gF @theme_wcur_txt  '#[fg=#{@cat_base},bg=#{@cat_mauve},bold]'
set -gF @theme_wcur_r    '#[fg=#{@cat_mauve},bg=#{@cat_base}]'
set -gF @theme_wbell_l   '#[fg=#{@cat_base},bg=#{@cat_peach}]'
set -gF @theme_wbell_txt '#[fg=#{@cat_base},bg=#{@cat_peach},bold]'
set -gF @theme_wbell_r   '#[fg=#{@cat_peach},bg=#{@cat_base}]'
set -gF @theme_wtab_l    '#[fg=#{@cat_base},bg=#{@cat_mauve_dim}]'
set -gF @theme_wtab_txt  '#[fg=#{@cat_subtext1},bg=#{@cat_mauve_dim},nobold]'
set -gF @theme_wtab_r    '#[fg=#{@cat_mauve_dim},bg=#{@cat_base}]'
set -gF @theme_wlast_txt '#[fg=#{@cat_sky_soft},bg=#{@cat_mauve_dim},bold]'
set -gF @theme_wdot      '#[fg=#{@cat_overlay2}]'

# Foreground-only blocks (for choose-tree -F formats, etc.)
set -gF @theme_fg_green '#[fg=#{@cat_green}]'

# ─── 2) WINDOW / PANE / SESSION ────────────────────────────────────────────────

set  -g  base-index 1
set  -g  pane-base-index 1
set  -g  renumber-windows on
# allow-rename off: a program (or remote ssh output) renaming the window via
# an escape sequence would silently disable automatic-rename for that window —
# the classic reason the names below "randomly" stop updating.
set  -g  allow-rename off
set  -g  automatic-rename on
# Icon + directory (~ for home); agents by name, ssh by the title the remote end sets,
# any other program by its command. All in tmux: with a #(huma icon) here the name was
# written before the job had answered and kept the previous icon until the next output.
# Hermes runs as python3, so it is recognised by its pane title.
set  -g  @wname_dir   '#{?#{==:#{pane_current_path},#{HOME}},~,#{=/20/…:#{b:pane_current_path}}}'
set  -g  @wname_agent '#{?#{m/r:^(claude|codex|agy|hermes)$,#{pane_current_command}},#{pane_current_command},#{?#{&&:#{m/r:^python,#{pane_current_command}},#{m/r:^hermes,#{pane_title}}},hermes,}}'
set  -g  @wname_prog  '#{?#{m/r:^(zsh|bash|fish|sh)$,#{pane_current_command}},,#{?#{m/r:^(n?vim?)$,#{pane_current_command}},,#{?#{==:#{pane_current_command},yazi},,#{pane_current_command}}}}'
set  -g  @wname_local '#{?#{E:@wname_agent},󰚩 #{E:@wname_agent},#{E:@wname_prog}} #{E:@wname_dir}'
set  -g  automatic-rename-format '#{?#{==:#{pane_current_command},ssh},󰣀 #{=/20/…:pane_title},#{E:@wname_local}}'
set  -g  set-titles on
set  -g  set-titles-string '#h ❐ #S ❙ #I ❙ #W'
set  -g  detach-on-destroy off
set  -g  mouse on
setw -g  mode-keys vi

# Activity / bell — drives the flags (window-status-{activity,bell}-style apply here)
setw -g  monitor-activity on
setw -g  monitor-bell     on
set  -g  visual-activity  off
set  -g  visual-bell      off
set  -g  bell-action      any

# Pane borders + optional header (running command + directory per pane)
set  -g  pane-border-lines single
set  -gF  pane-border-style       'fg=#{@cat_overlay0},bg=default'
# Pink while synchronize-panes is on: what you type goes to every pane.
set  -g   pane-active-border-style 'fg=#{?pane_synchronized,#{@cat_pink},#{@cat_mauve}},bg=default'
# Pane border title (disabled — uncomment to enable; shows the running command +
# directory along each pane's top edge)
#set  -g  pane-border-status top
#set  -g  pane-border-format ' #[fg=#{?pane_active,#{@cat_mauve},#{@cat_subtext0}},bold]#{pane_current_command} #[fg=#{@cat_overlay0},italics,nobold]· #{b:pane_current_path}#[default] '

# Pane scrollbars (tmux 3.6+). `modal` shows the bar only while a pane is in
# copy mode — a position hint when scrolling back, invisible otherwise. The
# built-in style uses themedarkgrey/themelightgrey, so recolour it to the palette.
set  -gq pane-scrollbars modal
set  -gqF pane-scrollbars-style 'bg=#{@cat_surface0},fg=#{@cat_overlay0},width=1,pad=0'

# Floating panes (tmux 3.8): the built-in prefix S-Tab (BTab) opens one —
# a real pane that floats bottom-centre over the layout and stays until closed
# (unlike prefix T's popup, which dies with its command). Left at the default.


# ─── 3) KEY BINDINGS ───────────────────────────────────────────────────────────

# Prefix → C-a (screen-compatible, easy to reach)
unbind C-b
set  -g  prefix C-a
bind a   send-prefix     # C-a a   → send a literal C-a to the inner app (screen-style)
bind C-a last-window     # C-a C-a → toggle last window (screen-style)

# Reload config
# (this file, under whatever name it was loaded: next to a byobu it is kenan.conf, see tmux-setup.sh)
set -gF @conf '#{?current_file,#{current_file},~/.config/tmux/tmux.conf}'
bind R run-shell 'tmux source-file "#{@conf}" && tmux display-message "Config reloaded!"'

# ── Window
bind A      command-prompt -I "#W" "rename-window '%%'"
bind q      confirm-before -p "Kill window #W? (y/n)" kill-window
# An idle shell closes at once; anything else (ssh, an agent, an editor) asks first.
bind x      if -F '#{m/r:^(zsh|bash|fish|sh)$,#{pane_current_command}}' { kill-pane } { confirm-before -p "Kill pane running #{pane_current_command}? (y/n)" kill-pane }
bind C-n    next-window
bind C-p    previous-window
bind Tab    run-shell "sesh last"
# mtm comes with margo; the servers have its older brother tm (tmux-setup.sh).
%if "#{==:#{host_short},hay}"
bind c      run-shell -b "mtm session layout 1 >/dev/null 2>&1"
bind 0      run-shell -b "mtm session layout 3 >/dev/null 2>&1"
%else
bind c      run-shell -b "~/.local/bin/tm tmx --layout 1 >/dev/null 2>&1"
bind 0      run-shell -b "~/.local/bin/tm tmx --layout 3 >/dev/null 2>&1"
%endif

# Pane number indicator (Turkish keyboard 'ü')
bind -T prefix ü display-panes -d 0
# Jump to a window with a bell, in any session — an agent (Hermes, Claude Code) rings it
# when it waits for an answer (Turkish 'ö'). Visiting the window clears its bell, so
# pressing it again goes on to the next one. Plain activity does not count.
bind -T prefix ö run-shell 'p=$(tmux list-windows -a -f "##{window_bell_flag}" -F "##{pane_id}" | head -1); if [ -n "$p" ]; then tmux switch-client -c "#{client_name}" -t "$p"; else tmux display-message -c "#{client_name}" "No window is waiting"; fi'

# ── Pane navigation (vim-style)
bind h select-pane -L
bind j select-pane -D
bind k select-pane -U
bind l select-pane -R

# ── Pane resize (repeatable)
bind -r H resize-pane -L 5
bind -r J resize-pane -D 5
bind -r K resize-pane -U 5
bind -r L resize-pane -R 5

# ── Pane split (open in the current directory)
bind _ split-window -h -c "#{pane_current_path}"
bind - split-window -v -c "#{pane_current_path}"

# ── Pane controls
bind z resize-pane -Z
bind Y set-window-option synchronize-panes \; display-message "synchronize-panes: #{?pane_synchronized,on,off}"

# ── Pane swap (reorder within a window)
bind -r '{'     swap-pane -U                                   # swap with the previous pane
bind -r '}'     swap-pane -D                                   # swap with the next pane
bind -r S-Left  swap-pane -U
bind -r S-Right swap-pane -D

# (prefix + 1-9 → window N: tmux's own defaults already do exactly this)

# ── Vim/nvim-aware pane navigation (Ctrl + h/j/k)
#   If vim/nvim is running in the pane, the key is forwarded to vim (navigates
#   vim windows). Otherwise it navigates tmux panes.
#   Zero-spawn: a format regex on #{pane_current_command} replaces the old
#   ps|grep pipeline that forked two processes on every keypress. Bonus: a
#   Ctrl-Z'd vim reports the shell as the pane command, so keys correctly
#   fall back to tmux while vim is suspended.
#   fzf is matched too: there C-j/C-k move the selection, so in a split
#   pane they must reach fzf instead of jumping to the neighbouring pane.
#   So are the agents, where C-j is a new line in the prompt (Hermes runs as
#   python3). Leave such a pane with prefix+h/j/k.
#   C-l is deliberately unbound: it stays clear-screen in the shell (and vim's
#   own redraw inside vim) — go right with prefix+l.
#   The key also passes through when there is nowhere to navigate (a single
#   pane, or a zoomed one) — so C-k stays kill-line and C-j newline there
#   instead of being swallowed by a no-op select-pane.
set  -g  @nav_passthru '#{||:#{m/ri:^(g?(view|n?vim?x?)(diff)?|fzf|claude|codex|agy|hermes|python[0-9.]*)$,#{pane_current_command}},#{||:#{==:#{window_panes},1},#{window_zoomed_flag}}}'
bind -n C-h if -F "#{E:@nav_passthru}" 'send-keys C-h' 'select-pane -L'
bind -n C-j if -F "#{E:@nav_passthru}" 'send-keys C-j' 'select-pane -D'
bind -n C-k if -F "#{E:@nav_passthru}" 'send-keys C-k' 'select-pane -U'

# ── Copy mode
bind Enter copy-mode
bind -T copy-mode-vi v   send-keys -X begin-selection
bind -T copy-mode-vi C-v send-keys -X rectangle-toggle
bind -T copy-mode-vi h   send-keys -X cursor-left
bind -T copy-mode-vi l   send-keys -X cursor-right
bind -T copy-mode-vi k   send-keys -X cursor-up
bind -T copy-mode-vi j   send-keys -X cursor-down
bind -T copy-mode-vi e   send-keys -X next-word-end
bind -T copy-mode-vi H   send-keys -X start-of-line
bind -T copy-mode-vi L   send-keys -X end-of-line
bind -T copy-mode-vi K   send-keys -N 5 -X cursor-up
bind -T copy-mode-vi J   send-keys -N 5 -X cursor-down

# ── Clipboard: copy via `anka clip` (the copy-command option in section 1 — replaces tmux-yank)
# Enter copies and exits (and-cancel); y and mouse selection keep it (no-clear, old @yank_action).
bind -T copy-mode-vi Enter             send-keys -X copy-pipe-and-cancel
bind -T copy-mode-vi y                 send-keys -X copy-pipe-no-clear
bind -T copy-mode-vi MouseDragEnd1Pane send-keys -X copy-pipe-no-clear
# Double/triple click: copy word/line. Inside copy mode the selection stays
# visible (no-clear); from the root table it copies and returns to the shell.
# The root binds keep tmux's own guard: an app that asked for the mouse (nvim,
# yazi, htop) gets the click instead of being dropped into copy mode.
bind -T copy-mode-vi DoubleClick1Pane select-pane \; send-keys -X select-word \; send-keys -X copy-pipe-no-clear
bind -T copy-mode-vi TripleClick1Pane select-pane \; send-keys -X select-line \; send-keys -X copy-pipe-no-clear
bind -n DoubleClick1Pane select-pane -t = \; if -F "#{||:#{pane_in_mode},#{mouse_any_flag}}" { send-keys -M } { copy-mode -M ; send-keys -X select-word ; send-keys -X copy-pipe-and-cancel }
bind -n TripleClick1Pane select-pane -t = \; if -F "#{||:#{pane_in_mode},#{mouse_any_flag}}" { send-keys -M } { copy-mode -M ; send-keys -X select-line ; send-keys -X copy-pipe-and-cancel }
# Paste: clipboard → tmux (<), buffer → clipboard (>); when wl-copy/xclip exist (anka clip is copy-only).
# `<` goes through a named scratch buffer: -p = bracketed paste (multi-line text
# is not executed line by line), -d = drop the buffer afterwards.
if-shell 'command -v wl-copy >/dev/null 2>&1' {
    bind > choose-buffer 'run "tmux save-buffer -b %% - | wl-copy"'
    bind < run 'wl-paste | tmux load-buffer -b _clip - && tmux paste-buffer -p -d -b _clip'
} {
    if-shell 'command -v xclip >/dev/null 2>&1' {
        bind > choose-buffer 'run "tmux save-buffer -b %% - | xclip -selection clipboard"'
        bind < run 'xclip -selection clipboard -o | tmux load-buffer -b _clip - && tmux paste-buffer -p -d -b _clip'
    }
}

# ── Clipse (clipboard history popup)
bind C-v display-popup -E -w 80% -h 70% clipse

# ── Buffer
bind b choose-buffer
bind + choose-buffer 'delete-buffer -b %%'

# ── Cheatsheet popup (prefix + ?) — the text lives in cheatsheet.txt next to this
# file; update it there when a binding changes.
bind '?' display-popup -E -w 80% -h 80% "less -R ~/.config/tmux/cheatsheet.txt"
# Live keybinding dump (the quoted-heredoc form never expanded $(...) — it
# printed the literal command instead of the list).
bind -n M-'?' display-popup -E -w 80% -h 80% "tmux list-keys | grep -v '^bind-key -T copy-mode-vi' | less -R"

# ── Choose-tree (window + session picker) — prefix + w
#   window: ⚠ if it waits, name, command, directory · pane: command, directory
#   session: window count, green ● if attached
set  -g @tree_pane    '#{pane_current_command}  #{s|^#{HOME}|~|:pane_current_path}'
set  -g @tree_window  '#{?window_bell_flag,⚠ ,}#{window_name}  #{E:@tree_pane}#{?window_zoomed_flag,  zoomed,}'
set  -g @tree_session '#{session_windows} windows#{?session_attached, #{@theme_fg_green}●,}'
bind w choose-tree -Zw -F '#{?pane_format,#{E:@tree_pane},#{?window_format,#{E:@tree_window},#{E:@tree_session}}}'

# ── Session picker — prefix + s. Static, name-sorted (no usage-based reshuffle).
# In the menu: O cycles the sort field, r reverses.
bind s choose-tree -Zs -O name

# ── Popups (anote / mtm / large terminal)
bind 'e' display-popup -w 80% -h 75% -E "~/.local/bin/anote -t"
bind 'E' display-popup -w 80% -h 75% -E "~/.local/bin/anote -M"
bind 'i' display-popup -w 80% -h 75% -E "~/.local/bin/anote -S"
# These four used to be root-table Alt-m/h/b/k, which stole the keys from every
# app (Alt-b is backward-word in zsh/readline, Alt-h/k are common nvim maps).
bind 'N' display-popup -w 80% -h 75% -E "~/.local/bin/anote"
%if "#{==:#{host_short},hay}"
bind 'B' display-popup -w 60% -h 60% -E "mtm buffer"
bind 'V' display-popup -w 60% -h 60% -E "mtm clip"
# turna: servers, VPNs and commands (~/.config/turna); not on the servers.
bind 'G' display-popup -w 80% -h 75% -E "turna"
%else
bind 'B' display-popup -w 60% -h 60% -E "~/.local/bin/tm buffer"
bind 'V' display-popup -w 60% -h 60% -E "~/.local/bin/tm clip"
%endif
bind T display-popup -E -d "#{pane_current_path}" -w 80% -h 80%

# ── Session: new / rename / sesh switcher
# New session starts in the current pane's directory and is switched to
# (%1, not %%: only the first %% in a template is substituted).
bind S command-prompt -p "New session:" "new-session -d -s '%1' -c '#{pane_current_path}' ; switch-client -t '=%1'"
# Rename session: tmux's built-in prefix $ — no custom bind. A `bind K` here
# used to silently override `bind -r K resize-pane -U` above (resize-up lost).
# NOTE: --hide-duplicates intentionally omitted — sesh 2.26.2's path-keyed
# dedup is buggy (drops config entries sharing a path, e.g. 6 Podman VPNs all
# under ~/.podman/vpn). Fix landed upstream in aa8cc11 but isn't in 2.26.2.
bind C-t run-shell "sesh connect \"$(
  sesh list --icons --hide-attached | fzf-tmux -p 80%,70% \
    --no-sort --ansi --border-label ' sesh ' --prompt '⚡  ' \
    --header '  ^a all ^t tmux ^g configs ^x zoxide ^d tmux kill ^f find ^r refresh' \
    --bind 'tab:down,btab:up' \
    --bind 'ctrl-a:change-prompt(⚡  )+reload(sesh list --icons --hide-attached)' \
    --bind 'ctrl-t:change-prompt(🪟  )+reload(sesh list -t --icons --hide-attached)' \
    --bind 'ctrl-g:change-prompt(⚙️  )+reload(sesh list -c --icons)' \
    --bind 'ctrl-x:change-prompt(📁  )+reload(sesh list -z --icons)' \
    --bind 'ctrl-f:change-prompt(🔎  )+reload(fd -H -d 2 -t d -E .Trash . ~)' \
    --bind 'ctrl-d:execute-silent(tmux kill-session -t {2..})+change-prompt(🪟  )+reload(sesh list -t --icons --hide-attached)' \
    --bind 'ctrl-r:reload(sesh list --icons --hide-attached)' \
    --preview-window 'right:55%,wrap' \
    --preview 'sesh preview {}'
)\""


# ─── 4) STATUS BAR ─────────────────────────────────────────────────────────────

set  -g  status              on
set  -g  status-position     top
set  -g  status-interval     5
set  -g  status-justify      left
set  -g  status-left-length  1000
set  -g  status-right-length 1000

# Global status style (empty-space color)
set  -gF  status-style         'fg=#{@cat_subtext0},bg=#{@cat_base},none'
set  -gF  status-left-style    'fg=#{@cat_subtext0},bg=#{@cat_base},none'
set  -gF  status-right-style   'fg=#{@cat_subtext0},bg=#{@cat_base},none'

# Message / command / mode (selection) styles
set  -gF  message-style         'fg=#{@cat_base},bg=#{@cat_lavender},bold'
set  -gF  message-command-style 'fg=#{@cat_yellow},bg=#{@cat_base},bold'
set  -gqF prompt-cursor-colour  '#{@cat_accent}'   # ':' prompt cursor (empty = terminal default)
setw -gF  mode-style            'fg=#{@cat_base},bg=#{@cat_mauve},bold'
# Copy-mode "[12/3400]" position indicator. Defaults to mode-style, which made
# it the same loud mauve block as the selection — a calm grey keeps them apart.
setw -gqF copy-mode-position-style 'fg=#{@cat_base},bg=#{@cat_overlay2}'

# Popup / menu frames (display-popup, anka menus) — themed like the rest
set  -gq  popup-border-lines rounded
set  -gqF popup-border-style 'fg=#{@cat_mauve}'
set  -gqF popup-style        'bg=#{@cat_base}'
set  -gq  menu-border-lines  rounded
set  -gqF menu-border-style  'fg=#{@cat_mauve}'
set  -gqF menu-style         'fg=#{@cat_subtext1},bg=#{@cat_base}'
set  -gqF menu-selected-style 'fg=#{@cat_base},bg=#{@cat_accent},bold'

# Copy-mode search / mark highlights ('/' search, anka search jump)
set  -gF  copy-mode-match-style         'fg=#{@cat_yellow},bg=#{@cat_surface1}'
set  -gF  copy-mode-current-match-style 'fg=#{@cat_base},bg=#{@cat_peach},bold'
set  -gF  copy-mode-mark-style          'fg=#{@cat_base},bg=#{@cat_mauve}'

# Clock mode
setw -gF clock-mode-colour '#{@cat_accent}'
setw -g  clock-mode-style  24

# Window status (per-window slot)
setw -gF  window-status-style          'fg=#{@cat_subtext0},bg=#{@cat_base},none'
setw -gF  window-status-current-style  'fg=#{@cat_base},bg=#{@cat_mauve},bold'
# activity/bell styles must stay set: tmux's defaults are `reverse`, which would invert
# the tabs below. The formats carry their own colours.
setw -gF  window-status-activity-style 'fg=#{@cat_subtext0},bg=default'
setw -gF  window-status-bell-style     'fg=#{@cat_peach},bg=default'

# window-status-format is state-aware (colours: "Window-tab states" above). The bell is
# tested first: output that rings the bell sets the activity flag too, so an earlier
# activity test would hide it.
set  -g  @wtab_text ' #I #W#{?window_zoomed_flag,  ,}'
set  -g  @wtab_dot  '#{?window_activity_flag, #{@theme_wdot}·,}'
set  -g  @wtab_bell '#{@theme_wbell_l}#{@sep_l_main}#{@theme_wbell_txt} ⚠#{E:@wtab_text} #{@theme_wbell_r}#{@sep_l_main}'
set  -g  @wtab_idle '#{@theme_wtab_l}#{@sep_l_main}#{?window_last_flag,#{@theme_wlast_txt},#{@theme_wtab_txt}}#{E:@wtab_text}#{E:@wtab_dot} #{@theme_wtab_r}#{@sep_l_main}'
setw -g  window-status-format         "#{?window_bell_flag,#{E:@wtab_bell},#{E:@wtab_idle}}"
setw -g  window-status-current-format "#{@theme_wcur_l}#{@sep_l_main}#{@theme_wcur_txt}#{E:@wtab_text} #{@theme_wcur_r}#{@sep_l_main}"
setw -g  window-status-separator      ""

# ── Powerline separator glyphs (Nerd Font) factored into variables
#   current: round, a solid half-circle (left E0B4, right E0B6)
#   change a value to restyle: triangle E0B0/E0B2 · flame E0C0/E0C2
set  -g  @sep_l_main ''
set  -g  @sep_r_main ''

# ── Status-left: session → sessions that wait → online
#   The session block turns yellow while the prefix is active; ⚇ = more than one client.
#   Other sessions with a bell follow in peach ("⚠ AGY", go there with prefix+ö);
#   without one the block is not drawn, so each cap takes the colour of what follows.
#   (Written without #{S:other,current} and session_bell_flag: before 3.8 the first crashes a
#   server without a client or prints a comma, the second does not exist.)
set  -g  @waiting   '#{S:#{?#{&&:#{m:*!*,#{session_alerts}},#{!=:#{session_name},#{client_session}}},⚠ #{session_name} ,}}'
set  -g  @sess_bg   '#{?client_prefix,#{@cat_yellow},#{@cat_accent}}'
set  -g  @sl_sess   '#[fg=#{@cat_base}]#[bg=#{E:@sess_bg}]#[bold] ◉ #S #{?session_many_attached,⚇ ,}'
set  -g  @sl_wait   '#[fg=#{E:@sess_bg}]#[bg=#{@cat_peach}]#{@sep_l_main}#[fg=#{@cat_base}] #{E:@waiting}#[fg=#{@cat_peach}]#[bg=#{@cat_surface1}]#{@sep_l_main}'
set  -g  @sl_nowait '#[fg=#{E:@sess_bg}]#[bg=#{@cat_surface1}]#{@sep_l_main}'
set  -g  status-left  "#{E:@status_left}"
set  -g  @status_left "#{E:@sl_sess}#{?#{E:@waiting},#{E:@sl_wait},#{E:@sl_nowait}}#{@theme_b16}#[bold] #{@huma_online} #{@theme_b17}#{@sep_l_main} "

# ── Status-right: extra → mode → anka → player → kripto → ssh → host
#   Mode, player and ssh are drawn only when they have something to say; player and
#   kripto also give way to the window tabs on a client narrower than 130 columns.
#   The cap between two blocks has the next block's colour on the previous one's, so
#   @sr_bg_* give the background a block is drawn on.
#   @status_extra is empty here; a machine's local.conf can fill it.
#   Own mode badge instead of @huma_mode: that one also marks "mouse on", which is always.
#   The host is quiet on purpose: the accent colour marks where you are, the host never changes.
#   The prefix shows in the session block. ❐ copy mode · ⚏ synchronize · 󰒲 suspended (F12)
set  -g  @status_extra ''
set  -g  @mode_badge   '#{?pane_in_mode,❐ ,}#{?pane_synchronized,⚏ ,}#{?#{==:#{client_key_table},suspended},󰒲 ,}'
set  -g  @wide         '#{e|>=:#{client_width},130}'
set  -g  @show_player  '#{&&:#{!=:#{@huma_player},},#{E:@wide}}'
set  -g  @show_kripto  '#{&&:#{!=:#{@huma_kripto},},#{E:@wide}}'
set  -g  @sr_bg_kripto '#{?#{E:@show_player},#{@cat_surface0},#{@cat_base}}'
set  -g  @sr_bg_ssh    '#{?#{E:@show_kripto},#{@cat_surface1},#{E:@sr_bg_kripto}}'
set  -g  @sr_bg_host   '#{?@huma_ssh,#{@cat_blue},#{E:@sr_bg_ssh}}'
set  -g  @sr_mode   '#{@theme_b12}#{@sep_r_main}#{@theme_b13} #{E:@mode_badge}#{@theme_b14}#{@sep_r_main}'
set  -g  @sr_player '#{@theme_b12}#{@sep_r_main}#{@theme_b13} ♪ #{@huma_player} '
set  -g  @sr_kripto '#[fg=#{@cat_surface1}]#[bg=#{E:@sr_bg_kripto}]#{@sep_r_main}#{@theme_b16} #{@huma_kripto} '
set  -g  @sr_ssh    '#[fg=#{@cat_blue}]#[bg=#{E:@sr_bg_ssh}]#{@sep_r_main}#{@theme_b19} ⚿ #{@huma_ssh} '
set  -g  @sr_host   '#[fg=#{@cat_surface0}]#[bg=#{E:@sr_bg_host}]#[nobold]#{@sep_r_main}#{@theme_b7} ⌘ #h '
set  -g  status-right  "#{E:@status_right}"
set  -g  @status_right "#{T:@status_extra}#{?#{E:@mode_badge},#{E:@sr_mode},}#{@theme_b15} ◉ #{@anka_status} #{?#{E:@show_player},#{E:@sr_player},}#{?#{E:@show_kripto},#{E:@sr_kripto},}#{?@huma_ssh,#{E:@sr_ssh},}#{E:@sr_host}"


# ─── 5) PLUGIN LIST ────────────────────────────────────────────────────────────

set -g @plugin 'tmux-plugins/tpm'                      # plugin manager (itself)
set -g @plugin 'kenanpelit/tmux-anka'                  # session save/restore + switcher + sessionist (replaces resurrect + continuum + sessionx + sessionist)
set -g @plugin 'kenanpelit/tmux-huma'                  # status + window-icon + sane defaults (replaces online-status, prefix-highlight, ssh-status, kripto, playerctl, nerd-font-window-name, sensible)
# TPM looks for the lines above in tmux.conf only; under another name (see tmux-setup.sh) it is told here.
if-shell -F '#{==:#{b:@conf},kenan.conf}' "set -g @tpm_plugins 'tmux-plugins/tpm kenanpelit/tmux-anka kenanpelit/tmux-huma'"


# ─── 6) PLUGIN SETTINGS ────────────────────────────────────────────────────────

# tmux-huma (online + mode + battery + load + ssh + kripto + player)
# Widgets: #{@huma_online} #{E:@huma_mode} #{@huma_battery} #{@huma_load}
#          #{@huma_ssh} #{@huma_kripto} #{@huma_player}
set -g @huma-online-host    '1.1.1.1:443'   # TCP probe (53 is blocked on some networks)
set -g @huma-online-latency 'on'
# kripto (replaces tmux-kripto — daemon with a TTL-cached CoinGecko fetch)
set -g @huma-kripto-coins    'bitcoin,ethereum'  # comma-separated; each coin gets its glyph (₿ Ξ …)
set -g @huma-kripto-currency 'usd'
set -g @huma-kripto-symbol   '$'            # prefixes the price: $62,487
set -g @huma-kripto-ttl      '300'          # the API is hit at most this often
# player (replaces tmux-plugin-playerctl — daemon playerctl wrapper)
set -g @huma-player-max     '40'
set -g @huma-player-playing '▶'
set -g @huma-player-paused  '■'

# prefix+u: dedicated URL picker → open in browser (anka url, native picker).
# Open URL: capture the pane → anka url, which runs `@anka-url-browser <url>`.
# $BROWSER points at heavy Semsumo launchers (start-<engine>-<profile>) that
# ignore the URL arg, so we use `url-open`: it follows $BROWSER and opens the URL
# as a new tab in the already-running default-browser instance (brave/helium via
# profile_<engine>, firefox/others directly, else xdg-open). Engine-agnostic, so
# changing the default browser needs no edit here. Source: modules/scripts/bin/url-open.sh
set -g @anka-url-browser 'url-open'
bind u run-shell -b "~/.config/tmux/plugins/tmux-anka/bin/anka url --pane '#{pane_id}'"

# anka menu: prefix+F → command/keybinding/process/window/pane (replaces tmux-fzf)
# (bound via @anka-menu-key='F' inside anka.tmux; no separate setting needed)

# anka search: prefix+m → fuzzy-search the scrollback → jump to line (replaces tmux-fuzzback)
# (bound via @anka-search-key='m' inside anka.tmux)

# tmux-anka (replaces resurrect + continuum — a single Rust binary)
set -g @anka-capture-pane-contents 'on'
set -g @anka-restore-processes     'ssh psql mysql sqlite3 npm yarn nvim yazi lazygit btop claude ai-claude codex ai-codex agy hermes'
set -g @anka-strategy-nvim         'session'
set -g @anka-save-interval         '60'   # 10s + pane contents meant constant disk writes; the detach hook already covers the critical moments
set -g @anka-restore-on-start      'on'
set -g @anka-pick-key              'P'    # leave C-p for previous-window

# anka session management (replaces sessionx + sessionist, native)
# Switcher on prefix+o (so prefix+s stays tmux choose-tree). Keep my own prefix+S=new
# and prefix+K=rename, so disable anka's conflicting new + last.
set -g @anka-new-key       'none'   # prefix+S is already new session (bind S)
set -g @anka-last-key      'none'   # prefix+Tab is already last session (sesh last)
set -g @anka-switch-preview 'on'    # framed, colored live preview (v0.8.2)
# The rest stay at anka defaults: switcher=o, kill=X, promote=@, switch-by-name=g

# Switcher/pick popup size (prefix+o and prefix+P). Default 80%/75%.
set -g @anka-popup-width  '90%'
set -g @anka-popup-height '80%'

# huma suspend (replaces tmux-suspend): F12 disables the prefix so keys pass
# through to a nested ssh/byobu session; F12 again resumes (badge in @huma_mode).
# @huma-suspend-key 'none' disables it. Bound from huma.tmux on root+suspended.
# huma autoreload (replaces tmux-autoreload): the daemon re-sources the config on
# save (5s mtime poll, no entr). Off by default upstream; enabled here.
set -g @huma-autoreload on
set -g @huma-suspend-key  'F12'   # suspend/resume toggle key ('none'/'off' = disable)
set -g @huma-interval     5       # daemon tick (s) — aligned with status-interval 5 (a 3s tick just fed a 5s redraw)

# anka grab: prefix+Space → extract tokens from the screen (url/path/word/line, Tab=filter)
# → Enter=copy / ^v=paste / ^o=open (replaces extrakto; anka.tmux @anka-grab-key='Space')

# (clipboard is now anka clip + the copy-mode binds — see the Clipboard section above)


# Every other machine: bar at the bottom, no player and no kripto. An empty coin list also
# stops huma from asking for prices. (Colours: section 1.)
%if "#{!=:#{host_short},hay}"
set -g status-position bottom
set -g @huma-kripto-coins ''
set -g @show_kripto 0
set -g @show_player 0
# Reached from inside hay's tmux, which keeps C-a for itself: C-b is a prefix there too.
set -g prefix2 C-b
bind C-b send-prefix -2
# No notes there, so no anote: its keys go back to tmux's own use, if they have one.
unbind e
unbind N
bind E select-layout -E
bind i display-message
# G was `tm speed` here once: a running server drops the key at the next reload.
unbind G
%endif

# Settings of one machine only, if it has any (tmux-setup.sh never touches the file), e.g.
#   set -g @status_extra '#(~/.local/bin/some-status) %H:%M '
source-file -q ~/.config/tmux/local.conf


# ─── 7) TPM INIT ───────────────────────────────────────────────────────────────
#  Must be the last line. Scans the @plugin declarations and installs/loads them.
#  First-time setup: prefix + I (install), prefix + U (update).

run '~/.config/tmux/plugins/tpm/tpm'
#@@ END .config/tmux/tmux.conf
#@@ BEGIN 644 .config/tmux/cheatsheet.txt
╔════════════════════════════════════════════════════════════════════════════╗
║                  TMUX KEYBINDING REFERENCE · Prefix: Ctrl-a                 ║
╚════════════════════════════════════════════════════════════════════════════╝

 On every machine but hay Ctrl-b is a prefix too: inside hay's tmux, Ctrl-a stays there.

 SESSION
   prefix + S        New session (in the current directory, and switch to it)
   prefix + $        Rename session
   prefix + Tab      Last session (sesh last)
   prefix + Ctrl-t   Sesh switcher (fzf, preview)
   prefix + s        tmux choose-tree (session tree, with preview)
   prefix + o        anka switcher (live + snapshot + zoxide, 1-9 jump)
   prefix + P        anka switcher (pick alias)
   prefix + Ctrl-s   Save snapshot now (anka)
   prefix + Ctrl-r   Restore snapshot (anka)
   prefix + X        Kill session (anka)
   prefix + @        Promote pane to a new session (anka)
   prefix + g        Switch to session by name (anka)

 WINDOW
   prefix + c        New window
   prefix + 0        New window with three panes
   prefix + 1-9      Switch to window N
   prefix + Ctrl-n   Next window
   prefix + Ctrl-p   Previous window
   prefix + A        Rename window
   prefix + q        Kill window (confirm)
   prefix + R        Reload config
   prefix + w        Choose-tree (all windows: name, command, directory)
   prefix + Ctrl-a   Last window
   prefix + a        Send a literal Ctrl-a to the app

 STATUS BAR
   ⚠ tab (peach)     Window rang the bell: something waits for you
   ⚠ NAME (left)     Another session has such a window (prefix + ö goes there)
   ·                 Output since the last visit
   yellow session    Prefix is active
   ❐ / ⚏ / 󰒲         Copy mode / synchronize-panes / suspended (F12)

 PANE NAVIGATION
   Ctrl + h/j/k      Vim/tmux-aware pane navigation (C-l = clear screen);
                     passes through to the app in a single or zoomed pane,
                     and always to vim, fzf and the agents (C-j = new line there)
   prefix + h/j/k/l  Move to left/down/up/right pane
   prefix + ü        Show pane numbers (until a key is pressed)
   prefix + ö        Next window that waits for you (⚠), in any session

 PANE RESIZE & SWAP
   prefix + H/J/K/L  Resize pane (repeatable)
   prefix + {        Swap with the previous pane
   prefix + }        Swap with the next pane
   prefix + Shift+◀  Swap pane backward
   prefix + Shift+▶  Swap pane forward

 PANE CONTROLS
   prefix + _        Vertical split (current directory)
   prefix + -        Horizontal split (current directory)
   prefix + z        Toggle zoom
   prefix + x        Kill pane (asks unless it is an idle shell)
   prefix + Y        Toggle synchronize-panes (pink border while on)
   (copy mode)       Scrollbar appears while scrolling back

 COPY MODE
   prefix + Enter    Enter copy mode
   v                 Begin selection (vi)
   Ctrl-v            Rectangle selection
   y / Enter         Copy (Wayland/X11 clipboard)
   e/H/L/K/J         Word-end / line-start / line-end / 5 up / 5 down
   2×/3× click       Copy word / line (also outside copy mode; mouse apps get the click)

 BUFFER & CLIPBOARD
   prefix + b        Buffer list
   prefix + +        Delete buffer
   prefix + Ctrl-v   Clipse (clipboard history popup)
   prefix + > / <    Buffer to clipboard / paste from clipboard

 POPUPS
   prefix + e        Anote: snippets (on hay only)
   prefix + E        Anote: all files (on hay only)
   prefix + i        Anote: one-line commands (on hay only)
   prefix + N        Anote: everything (on hay only)
   prefix + T        Large terminal popup (current directory)
   prefix + Shift-Tab Floating pane (persistent, bottom-centre; tmux 3.8)
   prefix + B        Pick a tmux buffer
   prefix + V        Clipboard history
   prefix + G        turna: servers, VPNs, tunnels, commands (on hay only)
   Alt-?             Live keybinding dump

 PLUGIN BINDINGS
   prefix + u        URL picker → open in browser (anka url)
   prefix + F        anka menu (command/keybinding/process/window/pane)
   prefix + m        anka search (search scrollback → jump to line)
   prefix + Space    anka grab (extract tokens → copy/paste/open)
   prefix + I        TPM install
   prefix + U        TPM update
   F12               Suspend/Resume — pass keys to nested session (huma)

╔════════════════════════════════════════════════════════════════════════════╗
║                    q to quit  ·  /pattern to search                        ║
╚════════════════════════════════════════════════════════════════════════════╝
#@@ END .config/tmux/cheatsheet.txt
#@@ BEGIN 755 .local/bin/tm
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
#@@ END .local/bin/tm
#@@ BEGIN 755 .local/bin/anote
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
#@@ END .local/bin/anote
#@@ BEGIN 755 .local/bin/url-open
#!/usr/bin/env bash
# url-open — open URL(s) as a new TAB in the running *default* browser instance.
#
# Follows $BROWSER, so it keeps working when the default browser changes
# (brave → helium → firefox → …). For the Semsumo session launchers
# (start-<engine>-<profile>) it hands the URL to the already-running isolated
# instance by replaying that instance's --user-data-dir/--profile-directory with
# a freshly-resolved engine binary — chromium then opens the link as a tab in the
# existing window instead of a new window. If nothing is running it starts the
# browser; non-chromium engines (firefox) and plain commands open directly; the
# last resort is xdg-open.
#
# Resolution order ($BROWSER = start-<engine>-<profile>):
#   1) running chromium instance for <profile> → replay its data-dir/profile  (TAB)
#   2) profile_<engine> <profile> --separate <url>                            (start it)
#   3) <engine> <url>                                                         (e.g. firefox)
# $BROWSER = <command>  → <command> <url>      ·  nothing → xdg-open <url>
set -euo pipefail

# exec the command if it exists; otherwise return 0 to fall through.
try() { command -v "$1" >/dev/null 2>&1 && exec "$@"; return 0; }

# Resolve a chromium-family browser binary for <engine> (brave/helium/…).
resolve_bin() {
	local engine="$1" c
	for c in "${engine}-origin-beta" "${engine}-browser" "${engine}-origin" "${engine}-bin" "${engine}"; do
		if command -v "$c" >/dev/null 2>&1; then
			command -v "$c"
			return 0
		fi
	done
	return 1
}

# If a chromium-family browser is already running for this isolated profile,
# replay its --user-data-dir/--profile-directory (read from `ps`) with a resolved
# engine binary and the URL appended, so it opens as a tab in that window.
# Returns 1 if no such instance is running. NOTE: the binary is resolved from the
# engine name, NOT taken from ps argv[0] — the launcher there is a shell wrapper
# (e.g. `/bin/bash …/brave-origin`), so argv[0] is the shell, not the browser.
open_existing_tab() {
	local engine="$1" profile="$2"
	shift 2
	local line udd pdir bin
	line="$(ps -eo args= 2>/dev/null \
		| grep -E -- "--user-data-dir=[^ ]*/${profile}([ ]|\$)" \
		| grep -v -- '--type=' \
		| head -n1 || true)"
	[ -n "$line" ] || return 1
	udd="$(printf '%s\n' "$line" | grep -oE -- '--user-data-dir=[^ ]+' | head -n1)"
	pdir="$(printf '%s\n' "$line" | grep -oE -- '--profile-directory=[^ ]+' | head -n1 || true)"
	[ -n "$udd" ] || return 1
	bin="$(resolve_bin "$engine")" || return 1
	exec "$bin" "$udd" ${pdir:+"$pdir"} "$@"
}

browser="${BROWSER:-}"

case "$browser" in
	start-*-*)
		rest="${browser#start-}" # <engine>-<profile…>
		engine="${rest%%-*}"     # brave | helium | firefox | …
		profile="${rest#*-}"     # kenp | ai | …
		open_existing_tab "$engine" "$profile" "$@" || true
		try "profile_${engine}" "$profile" --separate "$@"
		try "$engine" "$@"
		;;
	?*)
		try "$browser" "$@"
		;;
esac

exec xdg-open "$@"
#@@ END .local/bin/url-open
#@@ EOF
