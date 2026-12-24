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
die() { printf '%sOLMADI:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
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
	((${#need[@]})) || { ok "hepsi kurulu"; return; }
	if [[ -n $DRY || -z $PACKAGES ]]; then warn "eksik: ${need[*]}"; return; fi
	if [[ -z $(manager) ]] || { ((EUID)) && ! have sudo; }; then warn "eksik, paket kuramıyorum (root/sudo yok): ${need[*]}"; return; fi
	((EUID == 0)) || sudo -v || { warn "sudo olmadı, eksik kalanlar: ${need[*]}"; return; }
	case $(manager) in
	apt-get) as_root apt-get update -qq >/dev/null 2>&1 || true ;;
	pacman) [[ -n $(ls -A /var/lib/pacman/sync 2>/dev/null) ]] || as_root pacman -Sy >/dev/null 2>&1 || true ;;
	esac
	for c in "${need[@]}"; do
		if pkg_install "$(pkg_name "$c")"; then ok "$c kuruldu"; else warn "$c kurulamadı (paket: $(pkg_name "$c"))"; fi
	done
	for p in fd:fdfind bat:batcat; do
		if ! have "${p%:*}" && have "${p#*:}"; then link_name "$p"; fi
	done
}
link_name() {
	[[ -z $DRY ]] || return 0
	mkdir -p "$BIN" && ln -sf "$(command -v "${1#*:}")" "$BIN/${1%:*}" && ok "${1%:*} → ${1#*:}"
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
	*) warn "fzf ve sesh için hazır paket yok: $(uname -m)"; return ;;
	esac
	v=$(fzf --version 2>/dev/null | awk '{print $1}') || true
	if [[ -n $v ]] && at_least "$v" $MIN_FZF; then ok "fzf $v"
	elif [[ -n $DRY ]]; then warn "fzf ${v:-yok}, $FZF_VERSION kurulacak"
	elif release_binary fzf "https://github.com/junegunn/fzf/releases/download/v$FZF_VERSION" \
		"fzf-$FZF_VERSION-linux_$go.tar.gz" "fzf_${FZF_VERSION}_checksums.txt"; then ok "fzf $FZF_VERSION kuruldu ($BIN)"
	else warn "fzf indirilemedi: prefix Ctrl-t, B ve V çalışmaz"; fi
	# The popup wrapper is not in fzf's release archive and not in every package.
	if have fzf-tmux; then ok "fzf-tmux"
	elif [[ -n $DRY ]]; then warn "fzf-tmux yok, kurulacak"
	elif fzf_tmux; then ok "fzf-tmux kuruldu ($BIN)"
	else warn "fzf-tmux indirilemedi: prefix Ctrl-t çalışmaz"; fi
	if have sesh; then ok "sesh"
	elif [[ -n $DRY ]]; then warn "sesh yok, $SESH_VERSION kurulacak"
	elif release_binary sesh "https://github.com/joshmedeski/sesh/releases/download/v$SESH_VERSION" \
		"sesh_Linux_$rust.tar.gz" "sesh_${SESH_VERSION}_checksums.txt"; then ok "sesh $SESH_VERSION kuruldu ($BIN)"
	else warn "sesh indirilemedi: prefix Tab ve Ctrl-t çalışmaz"; fi
}

# ── A server of its own, where others use the same account with byobu ─────────
OWN_CONF=.config/tmux/kenan.conf
own_server() {
	[[ -n $OWN || -e $HOME/$OWN_CONF || -d $HOME/.byobu ]] || [[ $(tmux display-message -p '#{config_files}' 2>/dev/null) == *byobu* ]]
}
kt() {
	cat <<'E'
#!/usr/bin/env bash
# kt [session] - Kenan's tmux on a server of its own (socket "kenan"), next to the byobu others use here.
# kt ls | kill-session ... | kill-server - these go to that server too. Written by tmux-setup.sh.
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
			if [[ -z $DRY ]] && same "$new" "$HOME/$path"; then keep "$path" && ok "~/$path kaldırıldı: notlar yalnız hay'da"; fi
			rm -f "$new"
			continue
		fi
		[[ -z $OWN || $src != .config/tmux/tmux.conf ]] || path=$OWN_CONF
		if [[ -L $HOME/$path ]]; then warn "~/$path bir bağlantı, başka yerden yönetiliyor: dokunmadım"; continue; fi
		new=$(mktemp)
		if [[ $src == kt ]]; then path=.local/bin/kt && kt >"$new"; else content "$src" >"$new"; fi
		[[ -s $new ]] || die "bu dosyanın içindeki $src boş; script eksik kopyalanmış olabilir"
		if same "$new" "$HOME/$path"; then ok "~/$path güncel"
		elif [[ -n $DRY ]]; then ok "~/$path yazılacak"
		else
			mkdir -p "$(dirname "$HOME/$path")"
			[[ ! -e $HOME/$path ]] || keep "$path"
			install -m"$mode" "$new" "$HOME/$path.new" && mv -f "$HOME/$path.new" "$HOME/$path"
			ok "~/$path yazıldı"
		fi
		rm -f "$new"
	done < <(entries; [[ -z $OWN ]] || echo "755 kt")
	if [[ -n $OWN ]]; then # ~/.tmux.conf is not ours to move; an earlier install's tmux.conf is
		if grep -qs 'github.com/kenanpelit' "$CONF/tmux.conf"; then
			if [[ -n $DRY ]]; then ok "~/.config/tmux/tmux.conf yedeğe alınacak"
			else keep .config/tmux/tmux.conf && ok "~/.config/tmux/tmux.conf yedeğe alındı; burada $OWN_CONF kullanılıyor"; fi
		fi
		return
	fi
	# tmux would read this one instead of ~/.config/tmux/tmux.conf.
	if [[ -e $HOME/.tmux.conf || -L $HOME/.tmux.conf ]]; then
		if [[ -n $DRY ]]; then warn "~/.tmux.conf yedeğe alınacak, yoksa tmux onu okur"
		else keep .tmux.conf && ok "~/.tmux.conf yedeğe alındı, yoksa tmux onu okurdu"; fi
	fi
}

# ── Plugins, each at the commit this script was made with ────────────────────
plugins() {
	local name url sha label dir
	for name in "${PLUGINS[@]}"; do
		read -r url sha label < <(pin "$name") || true
		dir=$CONF/plugins/$name
		if [[ $(git -C "$dir" rev-parse HEAD 2>/dev/null) == "$sha" ]]; then ok "$name $label"
		elif [[ -n $DRY ]]; then ok "$name $label indirilecek"; continue
		elif [[ -e $dir && ! -e $dir/.git ]]; then warn "$dir bir git kopyası değil: dokunmadım"; continue
		elif [[ -e $dir && -n $(git -C "$dir" status --porcelain 2>/dev/null) ]]; then warn "$name üzerinde elle değişiklik var: dokunmadım"; continue
		else
			[[ -e $dir ]] || git clone -q "$url" "$dir" || { warn "$name indirilemedi"; continue; }
			git -C "$dir" cat-file -e "$sha^{commit}" 2>/dev/null || git -C "$dir" fetch -q origin || true
			git -C "$dir" checkout -q --detach "$sha" || { warn "$name $label bulunamadı"; continue; }
			ok "$name $label"
		fi
		[[ -z $DRY && -f $dir/scripts/install-binary.sh ]] || continue
		local bin=$dir/bin/${name#tmux-} want
		want=$(sed -nE 's/^version = "(.*)"/\1/p' "$dir/Cargo.toml" | head -n1)
		[[ $("$bin" --version 2>/dev/null | awk '{print $2}') == "$want" ]] || bash "$dir/scripts/install-binary.sh" >/dev/null 2>&1 || true
		[[ $("$bin" --version 2>/dev/null | awk '{print $2}') == "$want" ]] || warn "$name programı kurulamadı: $dir/scripts/install-binary.sh"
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
	) || out="${out:-tmux başlamadı}"
	tmux -L "$s" kill-server 2>/dev/null || true
	rm -f "$c" "${TMUX_TMPDIR:-/tmp}/tmux-$EUID/$s"
	if [[ -z $out ]]; then ok "tmux.conf, tmux $(tmux_version) ile hatasız yüklendi"; else warn "tmux.conf şikâyet etti: $out"; fi
}

notes() {
	[[ $(locale charmap 2>/dev/null) == UTF-8 ]] || warn "dil ayarı UTF-8 değil, simgeler bozuk çıkar (ör. LANG=C.UTF-8)"
	[[ ":${LOGIN_PATH:-$PATH}:" == *":$BIN:"* ]] || ok "$BIN PATH'inde yok; tmux içinde sorun olmaz, dışarıda ${OWN:+kt, }tm ve fzf için ekle"
	desktop && ! have clipse && warn "clipse yok: prefix Ctrl-v (pano geçmişi) çalışmaz"
	ok "simgeler, baktığın terminalde bir Nerd Font ister (hay'da Maple Mono NF)"
}

install_all() {
	local l
	for l in "$CONF" "$CONF/tmux.conf"; do
		[[ ! -L $l ]] || die "$l bir bağlantı (→ $(readlink -f "$l")): bu makinede ayar başka yerden yönetiliyor, üzerine yazmam"
	done
	step "Paketler"
	packages
	if ! have tmux; then [[ -n $DRY ]] || die "tmux kurulu değil"
	elif ! at_least "$(tmux_version)" $MIN_TMUX; then die "tmux $(tmux_version) çok eski, en az $MIN_TMUX gerekir"; fi
	step "Yardımcı programlar"
	tools
	step "Ayar dosyaları"
	files
	step "Eklentiler"
	if have git; then plugins; else warn "git yok, eklentiler kurulamadı"; fi
	step "Deneme"
	if [[ -z $DRY ]]; then try_conf; fi
	notes
	step "Bitti$([[ -z $DRY ]] || echo ' (deneme: hiçbir şey değişmedi)')$( ((WARNED)) && echo ", $WARNED uyarı var")"
	[[ -n $DRY ]] && return
	[[ ! -d $BACKUP ]] || printf '  Eski dosyalar: %s\n  Geri almak için: cp -a %q/. ~/\n' "$BACKUP" "$BACKUP"
	if [[ -n $OWN ]]; then
		echo "  Başlat: kt    Kısayollar: Ctrl-a ?"
		echo "  Burada byobu da var: tmux ve byobu komutlarına, açık oturumlarına dokunmadım."
	elif tmux ls >/dev/null 2>&1; then echo "  Açık tmux'a almak için: tmux source-file ~/.config/tmux/tmux.conf"; else echo "  Başlat: tmux    Kısayollar: Ctrl-a ?"; fi
}

check() {
	step "Durum"
	if have tmux; then
		if at_least "$(tmux_version)" $MIN_TMUX; then ok "tmux $(tmux_version)"; else warn "tmux $(tmux_version) çok eski, en az $MIN_TMUX gerekir"; fi
	fi
	DRY=1
	[[ ! -L $CONF ]] || { ok "$CONF → $(readlink -f "$CONF"), başka yerden yönetiliyor"; return; }
	packages; tools; files; plugins; notes
}

refresh() {
	local e path name dir url sha label new=$SELF.new
	for name in "${PLUGINS[@]}"; do
		dir=$CONF/plugins/$name
		[[ -n $(git -C "$dir" branch -r --contains HEAD 2>/dev/null) ]] || die "$name sürümü GitHub'da yok, önce gönder"
	done
	for e in "${EMBED[@]}"; do
		path=$HOME/${e#* }
		[[ $(tail -c1 "$path" | wc -l) == 1 ]] || die "$path satır sonuyla bitmiyor"
		! grep -q '^#@@ ' "$path" || die "$path içinde '#@@ ' var"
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
		cmp -s <(SELF=$new; content "${e#* }") "$HOME/${e#* }" || { rm -f "$new"; die "${e#* } geri okunamadı"; }
	done
	if cmp -s <(grep -v '^#@@ PAYLOAD' "$new") <(grep -v '^#@@ PAYLOAD' "$SELF"); then rm -f "$new"; ok "zaten güncel"; return; fi
	chmod 755 "$new" && mv -f "$new" "$SELF"
	ok "$SELF yenilendi: ${#EMBED[@]} dosya, ${#PLUGINS[@]} eklenti"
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
		*) die "bilinmeyen seçenek: $a (yardım: -h)" ;;
		esac
	done
	[[ -f $SELF ]] || die "bu script bir dosya olarak çalışmalı (içindeki ayarları kendinden okur): önce indir, sonra bash tmux-setup.sh"
	LOGIN_PATH=$PATH PATH=$BIN:$PATH
	[[ $cmd == refresh ]] || [[ $(tail -n1 "$SELF") == "#@@ EOF" ]] || die "bu dosya eksik (yarım inmiş olabilir), yeniden kopyala"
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
#@@ PAYLOAD 2026-12-24, written by 'refresh': do not edit below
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

# Window-tab states. Only two are filled: the active tab (mauve, the colour of the active
# pane's border) and the bell = something waits for you (peach, with ⚠). Last window =
# soft sky text. Activity = only a grey dot; most windows have it, so it must not compete.
set -gF @theme_wcur_l    '#[fg=#{@cat_base},bg=#{@cat_mauve}]'
set -gF @theme_wcur_txt  '#[fg=#{@cat_base},bg=#{@cat_mauve},bold]'
set -gF @theme_wcur_r    '#[fg=#{@cat_mauve},bg=#{@cat_base}]'
set -gF @theme_wbell_l   '#[fg=#{@cat_base},bg=#{@cat_peach}]'
set -gF @theme_wbell_txt '#[fg=#{@cat_base},bg=#{@cat_peach},bold]'
set -gF @theme_wbell_r   '#[fg=#{@cat_peach},bg=#{@cat_base}]'
set -gF @theme_wlast_txt '#[fg=#{@cat_sky_soft},bg=#{@cat_base},bold]'
set -gF @theme_wdot      '#[fg=#{@cat_overlay0}]'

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
bind c      run-shell -b "~/.local/bin/tm tmx --layout 1 >/dev/null 2>&1"
bind 0      run-shell -b "~/.local/bin/tm tmx --layout 3 >/dev/null 2>&1"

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

# ── Popups (anote / tm / large terminal)
bind 'e' display-popup -w 60% -h 60% -E "~/.local/bin/anote -t"
bind 'E' display-popup -w 60% -h 60% -E "~/.local/bin/anote -Ms"
bind 'i' display-popup -w 60% -h 60% -E "~/.local/bin/anote -S"
# These four used to be root-table Alt-m/h/b/k, which stole the keys from every
# app (Alt-b is backward-word in zsh/readline, Alt-h/k are common nvim maps).
bind 'N' display-popup -w 60% -h 60% -E "~/.local/bin/anote"
bind 'B' display-popup -w 60% -h 60% -E "~/.local/bin/tm buffer"
bind 'V' display-popup -w 60% -h 60% -E "~/.local/bin/tm clip"
bind 'G' display-popup -w 60% -h 60% -E "~/.local/bin/tm speed"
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
set  -g  @wtab_last '#{@theme_wlast_txt}#{E:@wtab_text}#{E:@wtab_dot} '
setw -g  window-status-format         "#{?window_bell_flag,#{E:@wtab_bell},#{?window_last_flag,#{E:@wtab_last},#{E:@wtab_text}#{E:@wtab_dot} }}"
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
   prefix + c        New window (tm tmx layout 1)
   prefix + 0        New window (tm tmx layout 3, multi-pane)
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
   prefix + e        Anote text note (on hay only)
   prefix + E        Anote markdown (on hay only)
   prefix + i        Anote snippet (on hay only)
   prefix + N        Anote (general) (on hay only)
   prefix + T        Large terminal popup (current directory)
   prefix + Shift-Tab Floating pane (persistent, bottom-centre; tmux 3.8)
   prefix + B        tm buffer
   prefix + V        tm clip
   prefix + G        tm speed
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
# tm.sh - Birleşik Tmux Yönetim Aracı
#
# Version: 2.0.0
# Date: 2025-10-30
# Author: Kenan Pelit
# Description: Comprehensive Tmux management, session, layouts, buffers, plugins, and more
#
# Bu script birçok tmux yardımcı programını tek bir komut satırı aracında birleştirir:
#
# - Oturum Yönetimi:
#   - Oturum oluştur, bağlan, sonlandır, listele
#   - Akıllı oturum adlandırma (git/dizin tabanlı)
#   - Layout şablonları (1-5 panel düzeni)
#
# - Pano ve Buffer Yönetimi:
#   - Tmux buffer yönetimi
#   - Sistem panosu entegrasyonu
#   - Sık kullanılan komutlar için hızlandırma
#
# - Eklenti Yönetimi:
#   - Eklenti kurulumu ve güncelleme
#   - TPM entegrasyonu
#
# - Yapılandırma:
#   - Yapılandırma yedekleme ve geri yükleme
#   - Terminal entegrasyonu (kitty/alacritty)
#
# License: MIT
#
#######################################

# Katı hata yönetimi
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
		error "Komut bulunamadı: $name"
		exit 1
	fi
}

# Global yapılandırma
readonly VERSION="2.0.0"
readonly CONFIG_DIR="${HOME}/.config/tmux"
readonly PLUGIN_DIR="${CONFIG_DIR}/plugins"
readonly FZF_DIR="${CONFIG_DIR}/fzf"
readonly DEFAULT_SESSION="KENP"
readonly BACKUP_GLOB="tmux_backup_*.tar.gz"
readonly HISTORY_LIMIT=100
readonly SOCKET_DIR="/tmp/tmux-${UID}"
SCRIPT_PATH="$(resolve_script_path)"
TMUX_BIN="$(command -v tmux 2>/dev/null || true)"
readonly SCRIPT_PATH TMUX_BIN

tmux_cmd() {
	"${TMUX_BIN:-tmux}" "$@"
}

# Soft tmux çağrısı — başarısız olursa DEBUG=1 modunda log'lar, ama
# script'i durdurmaz. set -e altında "|| true" sessizce yutuyordu.
tmux_try() {
	if ! tmux_cmd "$@" 2>/dev/null; then
		debug "tmux başarısız: $*"
		return 1
	fi
}

# Dizinler gerekli olduğunda lazy oluşturulur (eskiden tepe-seviye
# mkdir vardı; "tm.sh version" / "help" çağrılarında bile dosya
# sistemine yazıyordu). Use-site'lar ensure_dir ile yaratır.
ensure_dir() {
	local d="$1"
	[[ -d "$d" ]] && return 0
	if ! mkdir -p "$d" 2>/dev/null; then
		error "Dizin oluşturulamadı: $d"
		return 1
	fi
}

# Renk tanımlamaları — TTY değilse veya NO_COLOR set ise devre dışı.
# log() stdout, error() stderr'e yazıyor; her ikisi de TTY ise renk aç.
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

# Mesaj fonksiyonları - timestamp eklendi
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

# Catppuccin Mocha fzf tema argümanları — scope'lu (eskiden global
# FZF_DEFAULT_OPTS export ediliyordu, kullanıcının normal fzf
# ayarlarını script ömrünce eziyordu). fzf_themed() üzerinden kullan.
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
# hay dışındaki makinelerde Tokyo Night, tmux.conf'taki gibi (sonraki --color öncekini ezer).
if [[ "$(uname -n)" != hay && "$(uname -n)" != hay.* ]]; then
	_TM_FZF_THEME+=(
		--color='bg+:#292e42,bg:#1a1b26,spinner:#bb9af7,hl:#f7768e'
		--color='fg:#c0caf5,header:#7aa2f7,info:#bb9af7,pointer:#ff9e64'
		--color='marker:#9ece6a,fg+:#c0caf5,prompt:#bb9af7,hl+:#f7768e'
	)
fi

# Tema-aware fzf çağrı yardımcısı. Tema önce, kullanıcı argümanları
# sonra — böylece site-spesifik --preview / --bind override edebilir.
fzf_themed() {
	local prompt="${1:-Tmux} ❯ "
	local header="${2:-CTRL-R: Yenile | ESC: Çık}"
	shift 2 || true
	fzf "${_TM_FZF_THEME[@]}" --prompt="$prompt" --header="$header" "$@"
}

#--------------------------------------
# HELPER FUNCTIONS
#--------------------------------------

# Tmux kurulu mu kontrol et
check_tmux() {
	if [[ -z "${TMUX_BIN:-}" ]]; then
		error "Tmux kurulu değil. Lütfen önce tmux'u kurun."
		exit 1
	fi
}

# Tmux oturumu içinde miyiz
is_in_tmux() {
	[[ -n "${TMUX:-}" ]]
}

# Oturum var mı kontrolü (tam eşleşme)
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

# Oturum adı doğrulaması - daha geniş karakter desteği
validate_session_name() {
	local name="$1"

	if [[ -z "$name" ]]; then
		error "Oturum adı boş olamaz."
		return 1
	fi

	if [[ "$name" =~ [^a-zA-Z0-9_.-] ]]; then
		error "Geçersiz oturum adı: '$name'. Sadece harf, rakam, tire, alt çizgi ve nokta kullanabilirsiniz."
		return 1
	fi

	if [[ "${#name}" -gt 50 ]]; then
		error "Oturum adı çok uzun (maksimum 50 karakter)."
		return 1
	fi

	return 0
}

# Mevcut dizin veya git reposuna göre oturum adı al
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

# Oturuma bağlan veya zaten bağlıysa değiştir
attach_or_switch() {
	local session_name="$1"

	if ! has_session_exact "$session_name"; then
		error "Oturum '$session_name' bulunamadı."
		return 1
	fi

	if is_in_tmux; then
		if ! tmux_cmd switch-client -t "$session_name" 2>/dev/null; then
			error "'$session_name' oturumuna geçilemedi."
			return 1
		fi
	else
		if ! tmux_cmd attach-session -t "$session_name" 2>/dev/null; then
			error "'$session_name' oturumuna bağlanılamadı."
			return 1
		fi
	fi

	success "Oturum '$session_name' aktif."
}

# Belirli bir mod için gerekli bağımlılıkları kontrol et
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
			error "Tmux oturumunda değilsiniz. Lütfen tmux içinde çalıştırın."
			req_failed=1
		fi
		;;
	"clipboard")
		# Clipboard backends:
		# - cliphist + wl-clipboard: fzf üzerinden geçmiş seçimi + silme
		# - clipse: kendi TUI/clipboard history ekranını açar (cliphist olmadan da çalışır)
		#
		# Manuel seçim:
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
				error "cliphist kurulu değil!"
				info "Gerekli: cliphist + wl-clipboard (wl-copy/wl-paste)"
				req_failed=1
			fi
			if ! command -v wl-copy &>/dev/null; then
				error "wl-clipboard kurulu değil!"
				info "Gerekli: wl-clipboard (wl-copy/wl-paste)"
				req_failed=1
			fi
			;;
		clipse)
			if ! command -v clipse &>/dev/null; then
				error "clipse kurulu değil!"
				info "Alternatif olarak cliphist + wl-clipboard kullanabilirsin."
				req_failed=1
			fi
			;;
		*)
			error "Bilinmeyen clipboard backend: $backend"
			req_failed=1
			;;
		esac

		if [[ "$req_failed" -ne 0 ]]; then
			info "Çözümler:"
			info "  - (Önerilen) cliphist + wl-clipboard (wl-copy/wl-paste)"
			info "  - Alternatif: clipse"
			info "Backend seçimi:"
			info "  TM_CLIPBOARD_BACKEND=cliphist tm.sh clip"
			info "  TM_CLIPBOARD_BACKEND=clipse   tm.sh clip"
		fi
		;;
	"plugin")
		check_tmux
		if ! command -v git &>/dev/null; then
			error "git kurulu değil!"
			req_failed=1
		fi
		;;
	"speed")
		if ! command -v fzf >/dev/null 2>&1; then
			error "fzf kurulu değil!"
			req_failed=1
		fi
		if ! command -v find >/dev/null 2>&1; then
			error "find komutu bulunamadı (coreutils/findutils)!"
			req_failed=1
		fi
		if [[ ! -d "$FZF_DIR" ]]; then
			warn "Komut dizini bulunamadı: $FZF_DIR"
			info "Dizin oluşturuluyor..."
			mkdir -p "$FZF_DIR"
		fi
		;;
	"all")
		check_tmux
		for cmd in fzf git; do
			if ! command -v "$cmd" &>/dev/null; then
				error "$cmd kurulu değil!"
				req_failed=1
			fi
		done
		;;
	esac

	return "$req_failed"
}

# Terminal tespiti - genişletilmiş destek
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

# Tmux soket dosyalarını temizle
clean_sockets() {
	warn "Soket dosyaları temizleniyor..."

	if [[ -d "$SOCKET_DIR" ]]; then
		for socket in "$SOCKET_DIR"/*; do
			if [[ -S "$socket" ]]; then
				rm -f "$socket" 2>/dev/null || true
				debug "Soket silindi: $socket"
			fi
		done
	fi

	tmux_cmd kill-server >/dev/null 2>&1 || true
	sleep 1
	success "Soketler temizlendi"
}

# Tmux sürüm kontrolü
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

	# Basit sürüm karşılaştırması (bc gerektirmeyen)
	req_major="${required_version%%.*}"
	req_minor="${required_version##*.}"

	if [[ "$cur_major" -lt "$req_major" ]] ||
		[[ "$cur_major" -eq "$req_major" && "$cur_minor" -lt "$req_minor" ]]; then
		warn "Tmux sürümü eski: ${cur_major}.${cur_minor} (Önerilen: $required_version+)"
	fi
}

#--------------------------------------
# SESSION MANAGEMENT
#--------------------------------------

# Tüm tmux oturumlarını listele - gelişmiş format
list_sessions() {
	check_tmux

	local sessions
	if ! sessions="$(tmux_cmd list-sessions -F "#{session_name}: #{session_windows} pencere, #{session_attached} bağlı#{?session_grouped, (gruplu),}" 2>/dev/null)"; then
		warn "Aktif oturum yok"
		return 0
	fi

	info "Mevcut oturumlar:"
	while IFS= read -r line; do
		echo "  • $line"
	done <<<"$sessions"
}

# Tmux oturumunu sonlandır
kill_session() {
	local session_name="$1"

	if ! has_session_exact "$session_name"; then
		error "Oturum '$session_name' bulunamadı"
		return 1
	fi

	# Eğer şu an bu oturumun içindeysek uyar
	if is_in_tmux && [[ "$(tmux_cmd display-message -p '#S')" == "$session_name" ]]; then
		warn "Şu anda bu oturumun içindesiniz!"
		read -p "Yine de sonlandırmak istiyor musunuz? (e/H): " -n 1 -r
		echo
		if [[ ! $REPLY =~ ^[Ee]$ ]]; then
			info "İptal edildi"
			return 0
		fi
	fi

	if tmux_cmd kill-session -t "$session_name" 2>/dev/null; then
		success "Oturum '$session_name' sonlandırıldı"
	else
		warn "İlk denemede sonlandırılamadı; soket temizliği deneniyor..."
		clean_sockets
		if tmux_cmd kill-session -t "$session_name" 2>/dev/null; then
			success "Oturum '$session_name' sonlandırıldı (soket temizliği sonrası)"
		else
			error "Oturum '$session_name' sonlandırılamadı"
			return 1
		fi
	fi
}

# Yeni oturum oluştur veya mevcut oturuma bağlan
create_session() {
	local session_name="$1"
	local layout="${2:-}"

	if ! validate_session_name "$session_name"; then
		return 1
	fi

	if has_session_exact "$session_name"; then
		info "Oturum '$session_name' zaten var, bağlanıyor..."

		# Oturum zaten başka yerde bağlıysa ve biz tmux içinde değilsek yeni pencere oluştur
		if ! is_in_tmux && tmux_cmd list-sessions 2>/dev/null | grep -q "^${session_name}: .* (attached)$"; then
			warn "Oturum başka yerde bağlı, yeni pencere oluşturuluyor..."
			local window_count
			window_count=$(tmux_cmd list-windows -t "$session_name" 2>/dev/null | wc -l)
			debug "Mevcut pencere sayısı: $window_count"
			tmux_cmd new-window -t "$session_name" 2>/dev/null || warn "Yeni pencere oluşturulamadı"
		fi

		attach_or_switch "$session_name"
	else
		info "Yeni oturum oluşturuluyor: '$session_name'..."

		if ! tmux_cmd new-session -d -s "$session_name" 2>/dev/null; then
			warn "Oturum oluşturulamadı, soket temizliği deneniyor..."
			clean_sockets

			if ! tmux_cmd new-session -d -s "$session_name" 2>/dev/null; then
				error "Temizlikten sonra bile oturum oluşturulamadı!"
				return 1
			fi
		fi

		# Layout belirtilmişse uygula
		if [[ -n "$layout" ]]; then
			create_layout "$session_name" "$layout"
		fi

		success "Oturum oluşturuldu, bağlanıyor..."
		attach_or_switch "$session_name"
	fi
}

# Yeni terminal penceresinde oturum aç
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
			error "Kitty terminal kurulu değil!"
			return 1
		fi
		kitty --class="$class_name" \
			--title="$title" \
			--directory="$PWD" \
			-e bash -c "$script_path session create \"$session_name\" $layout" &
		;;
	alacritty)
		if ! cmd_exists alacritty; then
			error "Alacritty terminal kurulu değil!"
			return 1
		fi
		alacritty --class "$class_name" \
			--title "$title" \
			--working-directory "$PWD" \
			-e bash -c "$script_path session create \"$session_name\" $layout" &
		;;
	*)
		error "Desteklenmeyen terminal türü: $terminal_type"
		info "Desteklenen terminaller: kitty, alacritty"
		return 1
		;;
	esac

	success "Terminal başlatıldı: '$session_name'"
}

#--------------------------------------
# LAYOUT FUNCTIONS
#--------------------------------------

# Çeşitli tmux düzenleri oluştur
create_layout() {
	local session_name="$1"
	local layout_num="$2"
	local shell_cmd="${SHELL:-/bin/zsh} -l"
	# Layout pencerelerinin başlangıç dizini — env ile override edilebilir.
	local cwd="${TM_LAYOUT_CWD:-$HOME}"
	# Pencerelere ad verilmez: `-n` tmux'ın otomatik adlandırmasını (simge + dizin) kapatır.

	if ! has_session_exact "$session_name"; then
		error "Oturum '$session_name' bulunamadı."
		return 1
	fi

	info "Oturum '$session_name' için düzen $layout_num oluşturuluyor..."

	case "$layout_num" in
	1)
		# Tek panel düzeni (sadece yeni pencere, split yok — placeholder)
		tmux_try new-window -t "$session_name" -c "$cwd"
		tmux_try select-pane -t 1
		;;
	2)
		# İki panel düzeni (dikey bölme - %80 üst)
		tmux_try new-window -t "$session_name" -c "$cwd"
		tmux_try split-window -v -l 80% -c "$cwd"
		tmux_try select-pane -t 2
		;;
	3)
		# Üç panel L-şekilli düzen
		tmux_try new-window -t "$session_name" -c "$cwd"
		tmux_try split-window -h -l 80% -c "$cwd"
		tmux_try select-pane -t 2
		tmux_try split-window -v -l 85% -c "$cwd"
		tmux_try select-pane -t 3
		;;
	4)
		# Dört panel grid düzeni
		tmux_try new-window -t "$session_name" -c "$cwd"
		tmux_try split-window -h -l 80% -c "$cwd"
		tmux_try split-window -v -l 80% -c "$cwd"
		tmux_try select-pane -t 1
		tmux_try split-window -v -l 80% -c "$cwd"
		tmux_try select-pane -t 4
		;;
	5)
		# Beş panel düzeni
		tmux_try new-window -t "$session_name" -c "$cwd"
		tmux_try split-window -h -l 70% -c "$cwd"
		tmux_try split-window -h -l 50% -c "$cwd"
		tmux_try select-pane -t 1
		tmux_try split-window -v -l 50% -c "$cwd"
		tmux_try select-pane -t 2
		tmux_try split-window -v -l 50% -c "$cwd"
		tmux_try select-pane -t 5
		;;
	*)
		error "Geçersiz düzen numarası: $layout_num (1-5 arası olmalı)"
		return 1
		;;
	esac

	success "Düzen $layout_num oluşturuldu"
}

#--------------------------------------
# BUFFER MANAGEMENT
#--------------------------------------

# Buffer modunu işle - geliştirilmiş
handle_buffer_mode() {
	if ! check_requirements "buffer"; then
		return 1
	fi

	local buffer_count
	buffer_count=$(tmux_cmd list-buffers 2>/dev/null | wc -l)

	if [[ "$buffer_count" -eq 0 ]]; then
		warn "Hiç buffer yok"
		return 0
	fi

	info "Buffer sayısı: $buffer_count"

	local selected
	selected=$(tmux_cmd list-buffers -F "#{buffer_name}: #{buffer_sample}" 2>/dev/null |
		fzf_themed "Buffer" "ENTER: Kopyala | CTRL-D: Sil | ESC: Çık" \
			--delimiter=': ' \
			--preview 'tmux show-buffer -b {1}' \
			--preview-window=up:70%:wrap \
			--bind 'ctrl-d:execute(tmux delete-buffer -b {1})+reload(tmux list-buffers -F "#{buffer_name}: #{buffer_sample}")' \
			--header-lines=0)

	if [[ -n "$selected" ]]; then
		local buffer_name
		buffer_name="${selected%%:*}"

		if tmux_cmd show-buffer -b "$buffer_name" | wl-copy 2>/dev/null; then
			success "Buffer kopyalandı: $buffer_name"
		else
			error "Buffer kopyalanamadı"
			return 1
		fi
	fi
}

#--------------------------------------
# CLIPBOARD MANAGEMENT
#--------------------------------------

# Pano modunu işle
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
			fzf_themed "Clipboard" "ENTER: Yapıştır | CTRL-D: Sil | ESC: Çık" \
				--preview 'echo {} | cliphist decode' \
				--preview-window=up:70%:wrap \
				--bind 'ctrl-d:execute(echo {} | cliphist delete)+reload(cliphist list)')

		if [[ -n "$selected" ]]; then
			if echo "$selected" | cliphist decode | wl-copy 2>/dev/null; then
				success "Panoya kopyalandı"
			else
				error "Panoya kopyalanamadı"
				return 1
			fi
		fi
		return 0
	fi

	if [[ "$backend" == "clipse" ]]; then
		# Clipse kendi içinde geçmişi listeler, seçer, pin/sil işlemlerini yapar.
		# tm.sh sadece bu arayüzü açar.
		info "Clipse açılıyor (clipboard history)..."
		clipse
		return $?
	fi

	error "Bilinmeyen clipboard backend: $backend"
	return 1
}

#--------------------------------------
# PLUGIN MANAGEMENT
#--------------------------------------

# Eklenti kur
install_plugin() {
	local plugin_name="$1"
	local repo_url="$2"
	local plugin_path="${PLUGIN_DIR}/${plugin_name}"

	ensure_dir "$PLUGIN_DIR" || return 1

	if [[ -d "$plugin_path" ]]; then
		warn "Eklenti zaten kurulu: $plugin_name"
		read -p "Güncelleme yapmak ister misiniz? (e/H): " -n 1 -r
		echo
		if [[ $REPLY =~ ^[Ee]$ ]]; then
			info "Eklenti güncelleniyor: $plugin_name"
			if git -C "$plugin_path" pull 2>/dev/null; then
				success "Eklenti güncellendi: $plugin_name"
			else
				error "Eklenti güncellenemedi: $plugin_name"
				return 1
			fi
		fi
		return 0
	fi

	info "Eklenti kuruluyor: $plugin_name"
	if git clone "$repo_url" "$plugin_path" 2>/dev/null; then
		success "Eklenti kuruldu: $plugin_name"
	else
		error "Eklenti kurulamadı: $plugin_name"
		return 1
	fi
}

# Kurulu eklentileri listele
list_plugins() {
		if [[ ! -d "$PLUGIN_DIR" ]] || ! compgen -G "${PLUGIN_DIR}/*" >/dev/null; then
			warn "Kurulu eklenti yok"
			return 0
		fi

		info "Kurulu eklentiler:"
		for plugin in "$PLUGIN_DIR"/*; do
			if [[ -d "$plugin" ]]; then
				local plugin_name
				plugin_name="${plugin##*/}"
				local last_update=""

			if [[ -d "$plugin/.git" ]]; then
				last_update=$(git -C "$plugin" log -1 --format="%ar" 2>/dev/null || echo "bilinmiyor")
				echo "  • $plugin_name (son güncelleme: $last_update)"
			else
				echo "  • $plugin_name"
			fi
		fi
	done
}

# Tüm önerilen eklentileri kur
install_all_plugins() {
	info "Önerilen eklentiler kuruluyor..."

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
		success "Tüm eklentiler başarıyla kuruldu"
	else
		warn "$failed eklenti kurulamadı"
	fi
}

#--------------------------------------
# SPEED MODE (Command Shortcuts)
#--------------------------------------

# Hız modunu işle - hızlı komut çalıştırma için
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
		warn "Hiç speed komutu bulunamadı"
		info "Örnek komutlar oluşturmak için: $SCRIPT_NAME speed init"
		return 0
	fi

	debug "Toplam: $total | SSH: $ssh_count | VPN: $vpn_count"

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
		info "İptal edildi"
		return 0
	}

	if [[ -z "$selection" ]]; then
		info "İptal edildi"
		return 0
	fi

	local selected="${selection%%$'\t'*}"
	[[ -z "$selected" ]] && {
		info "İptal edildi"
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
		success "Çalıştırılıyor: ${selected}"
		[[ -x "$script_path" ]] || chmod +x "$script_path" 2>/dev/null || true
		if "$script_path"; then
			success "Komut tamamlandı"
		else
			error "Komut hatası"
			return 1
		fi
	else
		error "Script bulunamadı: ${selected}"
		return 1
	fi
}

# Örnek speed komut dosyası oluştur
create_sample_speed_commands() {
	local sample_dir="$FZF_DIR"

	info "Örnek speed komutları oluşturuluyor: $sample_dir"

	# SSH komutları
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

	# Tmux komutları
	cat >"${sample_dir}/_tmux.list" <<'EOF'
#!/usr/bin/env bash
# List all tmux sessions
tmux list-sessions
EOF

	cat >"${sample_dir}/_tmux.kill-all" <<'EOF'
#!/usr/bin/env bash
# Kill all tmux sessions
read -p "Tüm tmux oturumlarını sonlandırmak istediğinize emin misiniz? (e/H): " -n 1 -r
echo
if [[ $REPLY =~ ^[Ee]$ ]]; then
    tmux kill-server
    echo "Tüm oturumlar sonlandırıldı"
fi
EOF

	cat >"${sample_dir}/_tmux.attach" <<'EOF'
#!/usr/bin/env bash
# Attach to last tmux session
tmux attach || tmux new-session
EOF

	# Git komutları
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

	# System komutları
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

	# Docker komutları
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

	# Tüm dosyaları çalıştırılabilir yap
		chmod +x "${sample_dir}"/_* 2>/dev/null

		success "Örnek komutlar oluşturuldu: $sample_dir"
		local sample_count=0
		shopt -s nullglob
		local -a sample_files=("${sample_dir}"/_*)
		sample_count="${#sample_files[@]}"
		shopt -u nullglob
		info "Toplam ${sample_count} örnek komut"
	}

# Speed komutlarını listele
list_speed_commands() {
	if [[ ! -d "$FZF_DIR" ]]; then
		warn "Speed komut dizini bulunamadı: $FZF_DIR"
		return 1
	fi

	local total
	total=$(find "$FZF_DIR" -maxdepth 1 -type f -name '_*' 2>/dev/null | wc -l)

		if [[ "$total" -eq 0 ]]; then
			warn "Hiç speed komutu bulunamadı"
			info "Örnek komutlar oluşturmak için: $SCRIPT_NAME speed init"
			return 0
		fi

	info "Speed Komutları (Toplam: $total)"
	echo

	# Kategorilere göre grupla
	for category in ssh tmux git docker system; do
		local count
		count=$(find "$FZF_DIR" -maxdepth 1 -type f -name "_${category}*" 2>/dev/null | wc -l)

		if [[ "$count" -gt 0 ]]; then
				echo -e "${YELLOW}${category^^}:${NC} ($count komut)"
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

		# Diğer komutlar
		local other_count
		other_count=$(find "$FZF_DIR" -maxdepth 1 -type f -name '_*' 2>/dev/null |
			grep -vcE '_(ssh|tmux|git|docker|system)')

	if [[ "$other_count" -gt 0 ]]; then
		echo -e "${YELLOW}DİĞER:${NC} ($other_count komut)"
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

# Speed komutu ekle
add_speed_command() {
	local name="$1"
	local command="$2"

	if [[ -z "$name" ]] || [[ -z "$command" ]]; then
		error "Kullanım: tm.sh speed add <isim> <komut>"
		return 1
	fi

	local file="${FZF_DIR}/_${name}"

	if [[ -f "$file" ]]; then
		warn "Komut zaten var: $name"
		read -p "Üzerine yazmak ister misiniz? (e/H): " -n 1 -r
		echo
		if [[ ! $REPLY =~ ^[Ee]$ ]]; then
			info "İptal edildi"
			return 0
		fi
	fi

	cat >"$file" <<EOF
#!/usr/bin/env bash
# $name
$command
EOF

	chmod +x "$file"
	success "Speed komutu eklendi: $name"
}

# Speed komutu sil
remove_speed_command() {
	local name="$1"

	if [[ -z "$name" ]]; then
		error "Kullanım: tm.sh speed remove <isim>"
		return 1
	fi

	local file
	file=$(find "$FZF_DIR" -maxdepth 1 -type f -name "_${name}*" 2>/dev/null | head -1)

	if [[ -z "$file" ]]; then
		error "Komut bulunamadı: $name"
		return 1
	fi

		warn "Komut silinecek: ${file##*/}"
		read -p "Emin misiniz? (e/H): " -n 1 -r
		echo

	if [[ $REPLY =~ ^[Ee]$ ]]; then
		rm -f "$file"
		success "Komut silindi: $name"
	else
		info "İptal edildi"
	fi
}

# Speed komutu düzenle
edit_speed_command() {
	local name="$1"

	if [[ -z "$name" ]]; then
		error "Kullanım: tm.sh speed edit <isim>"
		return 1
	fi

	local file
	file=$(find "$FZF_DIR" -maxdepth 1 -type f -name "_${name}*" 2>/dev/null | head -1)

	if [[ -z "$file" ]]; then
		error "Komut bulunamadı: $name"
		return 1
	fi

	"${EDITOR:-vim}" "$file"
}

# Speed dizinini aç
open_speed_dir() {
	if [[ ! -d "$FZF_DIR" ]]; then
		warn "Speed dizini bulunamadı, oluşturuluyor..."
		mkdir -p "$FZF_DIR"
	fi

	cd "$FZF_DIR" || return 1
	info "Speed dizini: $FZF_DIR"

	if [[ -n "$SHELL" ]]; then
		"$SHELL"
	else
		bash
	fi
}

#--------------------------------------
# CONFIGURATION BACKUP/RESTORE
#--------------------------------------

# Yapılandırmayı yedekle
backup_config() {
	local stamp
	if ! printf -v stamp '%(%Y%m%d_%H%M%S)T' -1 2>/dev/null; then
		stamp="$(date +%Y%m%d_%H%M%S)"
	fi

	local backup_path="${HOME}/tmux_backup_${stamp}.tar.gz"

	info "Tmux yapılandırması yedekleniyor..."

	if tar czf "$backup_path" -C "$HOME" \
		".config/tmux" \
		".cache/tmux-manager" 2>/dev/null; then
		success "Yedek oluşturuldu: $backup_path"

		local size
		size=$(du -h "$backup_path" | cut -f1)
		info "Yedek boyutu: $size"
	else
		error "Yedek oluşturulamadı"
		return 1
	fi
}

# Yapılandırmayı geri yükle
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
		error "Yedek dosyası bulunamadı: ${backup_path:-"(bulunamadı)"}"
		info "Mevcut yedekler:"
		local -a backups=()
		mapfile -t backups < <(compgen -G "${HOME}/${BACKUP_GLOB}" || true)
		for f in "${backups[@]}"; do
			echo "  • ${f##*/}"
		done
		return 1
	fi

	warn "Mevcut yapılandırma üzerine yazılacak!"
	read -p "Devam etmek istiyor musunuz? (e/H): " -n 1 -r
	echo

	if [[ ! $REPLY =~ ^[Ee]$ ]]; then
		info "İptal edildi"
		return 0
	fi

	info "Yapılandırma geri yükleniyor..."

	if tar xzf "$backup_path" -C "$HOME" 2>/dev/null; then
		success "Yapılandırma geri yüklendi"
	else
		error "Yapılandırma geri yüklenemedi"
		return 1
	fi
}

#--------------------------------------
# KENP SESSION MODE
#--------------------------------------

# anka, açılışta bu oturumu snapshot'tan geri yükleyecek mi? Yalnızca şu üç koşul
# birden sağlanırsa "evet" döner ve bekleriz:
#   1) @anka-restore-on-start açık (boş değer = anka varsayılanı 'on'),
#   2) bir 'last' snapshot mevcut,
#   3) snapshot bu oturumu içeriyor.
# Aksi halde (restore kapalı / snapshot yok / oturum snapshot'ta yok) "hayır"
# döner; böylece autorestore OFF senaryosunda HİÇ beklemeyiz, KENP'i kenp_session_mode
# 4. adımda anında kendimiz kurarız.
anka_restore_pending() {
	local session_name="$1"

	local ros
	ros="$(tmux_cmd show-options -gqv @anka-restore-on-start 2>/dev/null || true)"
	case "$ros" in
	"" | on | 1 | true | yes) ;; # açık (boş = anka varsayılanı)
	*) return 1 ;;               # kapalı → bekleme yok
	esac

	local dir
	dir="$(tmux_cmd show-options -gqv @anka-dir 2>/dev/null || true)"
	[[ -z "$dir" ]] && dir="${XDG_DATA_HOME:-$HOME/.local/share}/tmux/anka"
	dir="${dir/#\~/$HOME}"

	local snap="${dir}/snapshots/last/snapshot.json"
	[[ -f "$snap" ]] || return 1

	grep -Fq "\"name\": \"${session_name}\"" "$snap" 2>/dev/null
}

# KENP geliştirme oturumu (tek-sahip kurgu).
#
# Eski hâl KENP'i doğrudan `new-session -d -s KENP` ile yaratıyordu; bu komut
# server'ı başlatınca anka'nın restore-on-start'ı arka planda AYNI KENP'i kurmaya
# başlıyor, ikisi çakışıp "duplicate session: KENP" hatası veriyor ve tm (dolayısıyla
# kitty penceresi) kapanıyordu — tmux ise arkada yaşamaya devam ettiği için kullanıcı
# 2. kez başlatmak zorunda kalıyordu. Çözüm: KENP'in tek sahibi belli olsun.
#   - autorestore AÇIK + snapshot'ta KENP varsa → sahibi anka; biz sadece bekleyip bağlanırız.
#   - autorestore KAPALI / snapshot yok / KENP yoksa → sahibi tm; beklemeden kendimiz kurarız.
kenp_session_mode() {
	local session_name="${1:-$DEFAULT_SESSION}"

	if ! validate_session_name "$session_name"; then
		return 1
	fi

	info "KENP oturumu başlatılıyor: $session_name"

	# 1) Zaten varsa (server açık + anka restore etmiş ya da önceki çalışmadan) bağlan.
	if has_session_exact "$session_name"; then
		attach_or_switch "$session_name"
		return $?
	fi

	# 2) Yoksa önce server'ı başlat. start-server idempotenttir: server kapalıysa onu
	#    ayağa kaldırır ve böylece anka restore-on-start'ı tetikler. KENP'i burada
	#    YARATMIYORUZ — autostart ile new-session yarışını baştan ortadan kaldırmak için.
	tmux_cmd start-server 2>/dev/null || true

	# 3) anka bu oturumu snapshot'tan getirecekse, gelmesini bekle (en fazla ~5 sn).
	#    Bekleme yalnızca restore gerçekten beklenirken yapılır; OFF senaryosunda
	#    anka_restore_pending "hayır" döndüğü için bu blok tümüyle atlanır (gecikme yok).
	if anka_restore_pending "$session_name"; then
		info "anka snapshot'tan '$session_name' geri yükleniyor, bekleniyor..."
		local waited=0
		while ((waited < 50)); do
			has_session_exact "$session_name" && break
			sleep 0.1
			waited=$((waited + 1))
		done
	fi

	# 4) Hâlâ yoksa (restore kapalı / snapshot'ta yok / zaman aşımı) kendimiz kuralım.
	#    -A: anka tam bu an oturumu kurmuş olsa bile "duplicate session" hatası vermez;
	#    var olana bağlanır, yoksa oluşturur. Çakışma artık imkânsız.
	if ! has_session_exact "$session_name"; then
		if ! tmux_cmd new-session -A -d -s "$session_name" -n 'terminal' 2>/dev/null; then
			error "'$session_name' oturumu oluşturulamadı"
			return 1
		fi
		success "'$session_name' oturumu hazır"
	fi

	# 5) Bağlan.
	# Savunma: buraya sadece "server az önce soğuktan kalktı / anka restore
	# etti" yolundan gelinir (üstteki has_session_exact erken-dönüşü hariç).
	# Taze restore edilmiş bir pane'de asla gönderilmemiş metin OLMAMALI;
	# olduysa (kaynağı hâlâ tespit edilemedi — bkz. tm-stray-pane.log) önce
	# adli kayıt için loglayıp sonra temizliyoruz, kullanıcı görmeden.
	local stray_log="${XDG_CACHE_HOME:-$HOME/.cache}/tm-stray-pane.log"
	local stray
	stray="$(tmux_cmd capture-pane -p -t "$session_name" 2>/dev/null)"
	if [[ -n "$stray" ]]; then
		{
			printf '=== %s session=%s ===\n' "$(date '+%F %T')" "$session_name"
			printf '%s\n' "$stray"
			printf -- '---\n'
		} >>"$stray_log" 2>/dev/null
	fi
	tmux_cmd send-keys -t "$session_name" C-u 2>/dev/null || true
	attach_or_switch "$session_name"
}

#--------------------------------------
# HELP FUNCTIONS
#--------------------------------------

# Oturum yardımı
show_session_help() {
	cat <<EOF
$(echo -e "${GREEN}")Oturum Yönetimi$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME session <komut> [parametreler]

Komutlar:
    create <ad> [düzen]  Yeni oturum oluştur veya mevcut oturuma bağlan
    list                 Tüm oturumları listele
    kill <ad>            Oturumu sonlandır
    attach <ad>          Oturuma bağlan
    layout <ad> <no>     Belirtilen düzeni uygula (1-5)
    term <tip> <ad> [düzen]  Yeni terminalde oturum aç (kitty/alacritty)

Düzenler:
    1: Tek panel
    2: İki panel (dikey bölme, %80 üst)
    3: Üç panel (L-şekilli düzen)
    4: Dört panel (grid düzeni)
    5: Beş panel (özel düzen)

Örnekler:
    $SCRIPT_NAME session create myproject 3
    $SCRIPT_NAME session list
    $SCRIPT_NAME session kill myproject
    $SCRIPT_NAME session term kitty dev 2
    $SCRIPT_NAME session term alacritty myproject 3

Notlar:
    • Parametre verilmezse, mevcut dizin adıyla oturum oluşturulur
    • Git repo'dayken, repo adı oturum adı olarak kullanılır
    • Oturum adları sadece harf, rakam, tire, nokta ve alt çizgi içerebilir
EOF
}

# Buffer yardımı
show_buffer_help() {
	cat <<EOF
$(echo -e "${GREEN}")Buffer Yönetimi$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME buffer [komut]

Komutlar:
    show    İnteraktif buffer tarayıcısı (varsayılan)
    list    Buffer'ları listele

Kısayollar (buffer modunda):
    ENTER:   Buffer'ı panoya kopyala
    CTRL-D:  Buffer'ı sil
    CTRL-J/K: Preview yukarı/aşağı
    ESC:     Çık

Not: Buffer modu sadece tmux oturumu içinde çalışır
EOF
}

# Pano yardımı
show_clipboard_help() {
	cat <<EOF
$(echo -e "${GREEN}")Pano Yönetimi$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME clip

İnteraktif pano geçmişi tarayıcısı.

Kısayollar:
    ENTER:   Öğeyi panoya kopyala
    CTRL-D:  Öğeyi sil
    CTRL-J/K: Preview yukarı/aşağı
    ESC:     Çık

Backend'ler:
    • cliphist + wl-clipboard  (varsayılan, fzf arayüzü)
    • clipse                  (alternatif, kendi TUI arayüzü)

Backend seçimi:
    TM_CLIPBOARD_BACKEND=cliphist $SCRIPT_NAME clip
    TM_CLIPBOARD_BACKEND=clipse   $SCRIPT_NAME clip

Kurulum (Arch):
    yay -S cliphist wl-clipboard
EOF
}

# Eklenti yardımı
show_plugin_help() {
	cat <<EOF
$(echo -e "${GREEN}")Eklenti Yönetimi$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME plugin <komut> [parametreler]

Komutlar:
    install <ad> <url>  Eklenti kur
    list                Kurulu eklentileri listele
    all                 Tüm önerilen eklentileri kur

Önerilen Eklentiler:
    • tpm              - Tmux Plugin Manager
    • tmux-sensible    - Temel ayarlar
    • tmux-resurrect   - Oturum kaydetme
    • tmux-continuum   - Otomatik kaydetme
    • tmux-yank        - Gelişmiş kopyalama
    • tmux-copycat     - Regex arama

Örnekler:
    $SCRIPT_NAME plugin all
    $SCRIPT_NAME plugin list
    $SCRIPT_NAME plugin install custom https://github.com/user/plugin

Not: TPM kullanıyorsanız, eklentileri tmux.conf'da da tanımlamalısınız
EOF
}

# Hız modu yardımı
show_speed_help() {
	cat <<EOF
$(echo -e "${GREEN}")Komut Hızlandırma (Speed Mode)$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME speed [komut] [parametreler]

Komutlar:
    show              İnteraktif komut seçici (varsayılan)
    list              Tüm speed komutlarını listele
    init              Örnek speed komutları oluştur
    add <isim> <cmd>  Yeni speed komutu ekle
    remove <isim>     Speed komutunu sil
    edit <isim>       Speed komutunu düzenle
    dir               Speed dizinini aç

Speed Komut Formatı:
    Dosya adı: _komut veya _komut,açıklama (örn: _ssh_agu_hpc,--.create.new.window)
    Konum: ~/.config/tmux/fzf/
    İçerik: Çalıştırılabilir bash scripti

Özellikler:
    • Sık kullanılan komutlar ⭐ ile işaretlenir
    • Kullanım geçmişi otomatik kaydedilir
    • Kategorilere göre gruplandırma
    • Hızlı arama ve filtreleme

Kategoriler:
    _ssh.*      SSH bağlantıları
    _tmux.*     Tmux komutları
    _git.*      Git işlemleri
    _docker.*   Docker komutları
    _system.*   Sistem komutları

Örnekler:
	# İnteraktif mod
    $SCRIPT_NAME speed
    
	# Komutları listele
    $SCRIPT_NAME speed list
    
	# Örnek komutlar oluştur
    $SCRIPT_NAME speed init
    
	# Yeni komut ekle
    $SCRIPT_NAME speed add git.status "git status"
    
	# Komut düzenle
    $SCRIPT_NAME speed edit ssh.server1
    
	# Komut sil
    $SCRIPT_NAME speed remove git.status
    
	# Speed dizinini aç
    $SCRIPT_NAME speed dir

Manuel Komut Oluşturma:
    1. Dosya oluştur:
       ~/.config/tmux/fzf/_kategori.isim
    
    2. İçeriğini yaz:
       #!/usr/bin/env bash
       # Komut açıklaması
       komutunuz buraya
    
    3. Çalıştırılabilir yap:
       chmod +x ~/.config/tmux/fzf/_kategori.isim

Kısayollar (speed modunda):
    ENTER:    Komutu çalıştır
    ESC:      Çık

İpuçları:
    • Komut adları kısa ve açıklayıcı olmalı
    • Kategorileri tutarlı kullanın
    • Tehlikeli komutlar için onay ekleyin
    • Sık kullanılan komutlar otomatik öne çıkar
    • Cache dosyası: ~/.config/tmux/fzf/.fzf_cache (fspeed ile uyumlu)

Not: Speed modu ~/.config/tmux/fzf/ dizinindeki _* dosyalarını kullanır
EOF
}

# Yapılandırma yardımı
show_backup_help() {
	cat <<EOF
$(echo -e "${GREEN}")Yapılandırma Yönetimi$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME config <komut>

Komutlar:
    backup   Tmux yapılandırmasını yedekle
    restore  Yapılandırmayı geri yükle

Yedeklenen Dizinler:
    • ~/.config/tmux
    • ~/.cache/tmux-manager

Yedek Dosyası:
    ~/tmux_backup_YYYYMMDD_HHMMSS.tar.gz

Örnekler:
    $SCRIPT_NAME config backup
    $SCRIPT_NAME config restore

Not: Geri yükleme işlemi mevcut yapılandırmanın üzerine yazar
EOF
}

# KENP yardımı
show_kenp_help() {
	cat <<EOF
$(echo -e "${GREEN}")KENP Geliştirme Oturumu$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME kenp [oturum_adı]

Basit ve hızlı tmux oturumu oluşturur.

Pencere:
    terminal - Tek basit terminal penceresi

Özellikler:
    • Minimalist yaklaşım - tek pencere
    • Anında kullanıma hazır
    • Layout'ları manuel oluşturabilirsiniz
    • Hızlı başlangıç

Layout Oluşturma:
    $SCRIPT_NAME s layout KENP 3    # Layout 3 uygula
    $SCRIPT_NAME s layout KENP 4    # Layout 4 uygula

Örnekler:
    $SCRIPT_NAME kenp          # 'KENP' adıyla oturum
    $SCRIPT_NAME kenp dev      # 'dev' adıyla oturum
    $SCRIPT_NAME               # KENP oturumu (varsayılan)

Not: Parametre verilmezse 'KENP' adıyla oturum oluşturulur
EOF
}

# TMX yardımı (legacy uyumluluk)
show_tmx_help() {
	cat <<EOF
$(echo -e "${GREEN}")TMX Modu (Legacy Uyumluluk)$(echo -e "${NC}")

Kullanım: $SCRIPT_NAME tmx [seçenek] [parametreler]

Seçenekler:
    -h, --help              Bu yardımı göster
    -l, --list              Oturumları listele
    -k, --kill <ad>         Oturumu sonlandır
    -n, --new <ad>          Yeni oturum oluştur
    -a, --attach <ad>       Oturuma bağlan
    -d, --detach            Oturumdan ayrıl
    -t, --terminal <tip> <ad> [düzen]  Terminalde oturum aç
    --layout <no>           Düzen uygula (1-5)

Örnekler:
    $SCRIPT_NAME tmx -l
    $SCRIPT_NAME tmx -n myproject
    $SCRIPT_NAME tmx -t kitty dev 3
    $SCRIPT_NAME tmx --layout 2

Not: Yeni projeler için 'session' modunu kullanın
EOF
}

# Ana yardım
show_help() {
	cat <<EOF
$(echo -e "${CYAN}")╔════════════════════════════════════════════════════════════════╗
║         tm.sh v${VERSION} - Tmux Yönetim Aracı               ║
╚════════════════════════════════════════════════════════════════╝$(echo -e "${NC}")

$(echo -e "${GREEN}")Kullanım:$(echo -e "${NC}") $SCRIPT_NAME <modül> [komut] [parametreler]

$(echo -e "${GREEN}")Modüller:$(echo -e "${NC}")
    $(echo -e "${YELLOW}")session$(echo -e "${NC}")    Oturum ve düzen yönetimi
    $(echo -e "${YELLOW}")buffer$(echo -e "${NC}")     Buffer yönetimi ve navigasyon
    $(echo -e "${YELLOW}")clip$(echo -e "${NC}")       Pano geçmişi ve yönetimi
    $(echo -e "${YELLOW}")plugin$(echo -e "${NC}")     Eklenti kurulumu ve yönetimi
    $(echo -e "${YELLOW}")speed$(echo -e "${NC}")      Komut hızlandırma ve favoriler
    $(echo -e "${YELLOW}")config$(echo -e "${NC}")     Yapılandırma yedekleme ve geri yükleme
    $(echo -e "${YELLOW}")kenp$(echo -e "${NC}")       KENP geliştirme oturumu başlat
    $(echo -e "${YELLOW}")tmx$(echo -e "${NC}")        Legacy tmux komutları (eski uyumluluk)
    $(echo -e "${YELLOW}")help$(echo -e "${NC}")       Yardım mesajlarını göster

$(echo -e "${GREEN}")Hızlı Başlangıç:$(echo -e "${NC}")
    $SCRIPT_NAME                           # KENP oturumu (varsayılan)
    $SCRIPT_NAME session create proje 3    # 3 nolu düzenle oturum
    $SCRIPT_NAME buffer                    # Buffer tarayıcı
    $SCRIPT_NAME clip                      # Pano geçmişi
    $SCRIPT_NAME plugin all                # Tüm eklentileri kur
    $SCRIPT_NAME speed                     # Hızlı komut çalıştırıcı

$(echo -e "${GREEN}")Örnekler:$(echo -e "${NC}")
	# Oturum yönetimi
    $SCRIPT_NAME s create myproject        # Oturum oluştur
    $SCRIPT_NAME s list                    # Oturumları listele
    $SCRIPT_NAME s kill myproject          # Oturumu sonlandır
    
	# Düzen kullanımı
    $SCRIPT_NAME s create dev 3            # 3 nolu düzenle oturum
    $SCRIPT_NAME s layout dev 4            # Mevcut oturuma düzen 4 uygula
    
	# Terminal entegrasyonu
    $SCRIPT_NAME s term kitty dev 2        # Kitty'de 2 nolu düzenle oturum
    
	# Speed komutları
    $SCRIPT_NAME speed                     # İnteraktif hızlı komutlar
    $SCRIPT_NAME speed init                # Örnek komutlar oluştur
    $SCRIPT_NAME speed list                # Tüm komutları listele

$(echo -e "${GREEN}")Detaylı Yardım:$(echo -e "${NC}")
    $SCRIPT_NAME help <modül>              # Modül-spesifik yardım

$(echo -e "${GREEN}")Ortam Değişkenleri:$(echo -e "${NC}")
    DEBUG=1                                    # Debug modunu etkinleştir
    EDITOR=vim                                 # Varsayılan editör

$(echo -e "${GREEN}")Gereksinimler:$(echo -e "${NC}")
    $(echo -e "${CYAN}")Temel:$(echo -e "${NC}") tmux, bash, fzf
    $(echo -e "${CYAN}")İsteğe Bağlı:$(echo -e "${NC}") git, cliphist, wl-clipboard, kitty/alacritty

$(echo -e "${GREEN}")Yapılandırma:$(echo -e "${NC}")
    $(echo -e "${CYAN}")Ana Dizin:$(echo -e "${NC}")       ~/.config/tmux
    $(echo -e "${CYAN}")Eklentiler:$(echo -e "${NC}")      ~/.config/tmux/plugins
    $(echo -e "${CYAN}")Önbellek:$(echo -e "${NC}")        ~/.cache/tmux-manager
    $(echo -e "${CYAN}")Komutlar:$(echo -e "${NC}")        ~/.config/tmux/fzf/_*

$(echo -e "${GREEN}")Yazar:$(echo -e "${NC}") Kenan Pelit
$(echo -e "${GREEN}")Lisans:$(echo -e "${NC}") MIT
$(echo -e "${GREEN}")Sürüm:$(echo -e "${NC}") ${VERSION}

	Daha fazla bilgi: $SCRIPT_NAME help <modül>
EOF
}

# Yardım komutlarını işle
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

# Oturum komutlarını işle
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
			error "Oturum adı belirtilmedi"
			return 1
		fi
		kill_session "$1"
		;;
	"attach" | "a")
		if [[ -z "${1:-}" ]]; then
			error "Oturum adı belirtilmedi"
			return 1
		fi
		if has_session_exact "$1"; then
			attach_or_switch "$1"
		else
			error "Oturum '$1' bulunamadı"
			return 1
		fi
		;;
	"layout" | "lo")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "Oturum adı ve düzen numarası gerekli"
			return 1
		fi
		create_layout "$1" "$2"
		;;
	"term" | "t")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "Terminal türü ve oturum adı gerekli"
			info "Desteklenen terminaller: kitty, alacritty"
			return 1
		fi
		local layout="${3:-1}"
		open_session_in_terminal "$1" "$2" "$layout"
		;;
	*)
		error "Bilinmeyen oturum komutu: $command"
		show_session_help
		return 1
		;;
	esac
}

# Buffer komutlarını işle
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
		error "Bilinmeyen buffer komutu: $command"
		show_buffer_help
		return 1
		;;
	esac
}

# Pano komutlarını işle
process_clipboard_commands() {
	local command="${1:-show}"
	shift 2>/dev/null || true

	case "$command" in
	"show" | "s" | "")
		handle_clipboard_mode
		;;
	*)
		error "Bilinmeyen pano komutu: $command"
		show_clipboard_help
		return 1
		;;
	esac
}

# Eklenti komutlarını işle
process_plugin_commands() {
	local command="${1:-}"
	shift 2>/dev/null || true

	case "$command" in
	"install" | "i")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "Eklenti adı ve repository gerekli"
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
		error "Bilinmeyen eklenti komutu: $command"
		show_plugin_help
		return 1
		;;
	esac
}

# Hız komutlarını işle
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
			error "Kullanım: speed add <isim> <komut>"
			return 1
		fi
		add_speed_command "$1" "$2"
		;;
	"remove" | "rm" | "r")
		if [[ -z "${1:-}" ]]; then
			error "Kullanım: speed remove <isim>"
			return 1
		fi
		remove_speed_command "$1"
		;;
	"edit" | "e")
		if [[ -z "${1:-}" ]]; then
			error "Kullanım: speed edit <isim>"
			return 1
		fi
		edit_speed_command "$1"
		;;
	"dir" | "d" | "open" | "o")
		open_speed_dir
		;;
	*)
		error "Bilinmeyen hız komutu: $command"
		show_speed_help
		return 1
		;;
	esac
}

# Yapılandırma komutlarını işle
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
		error "Bilinmeyen config komutu: $command"
		show_backup_help
		return 1
		;;
	esac
}

# TMX komutlarını işle (legacy uyumluluk)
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
			error "Oturum adı belirtilmedi"
			return 1
		fi
		kill_session "$1"
		;;
	"-n" | "--new" | "new")
		if [[ -z "${1:-}" ]]; then
			error "Oturum adı belirtilmedi"
			return 1
		fi
		create_session "$1"
		;;
	"-t" | "--terminal" | "term")
		if [[ -z "${1:-}" ]] || [[ -z "${2:-}" ]]; then
			error "Terminal türü ve oturum adı belirtilmelidir"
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
			error "Oturum adı belirtilmedi"
			return 1
		fi
		if has_session_exact "$1"; then
			attach_or_switch "$1"
		else
			error "Oturum '$1' bulunamadı"
			return 1
		fi
		;;
	"--layout" | "layout")
		if [[ -z "${1:-}" ]]; then
			error "Düzen numarası belirtilmelidir"
			return 1
		fi

		if ! is_in_tmux; then
			error "Tmux oturumunda değilsiniz"
			return 1
		fi

		create_layout "$(tmux_cmd display-message -p '#S')" "$1"
		;;
		"")
			local session_name
			session_name="$(get_session_name)"
			create_session "$session_name"
			;;
	*)
		# Oturum adı olarak yorumla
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

	# Tmux sürüm kontrolü (sadece bir kere)
	check_tmux_version

	# Hiçbir parametre verilmezse KENP oturumu başlat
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
		# Varsayılan davranış - oturum adı olarak yorumla
		if validate_session_name "$module"; then
			create_session "$module"
		else
			error "Bilinmeyen komut veya geçersiz oturum adı: $module"
				info "Yardım için: $SCRIPT_NAME help"
				return 1
			fi
		;;
	esac
}

# Ana fonksiyonu tüm parametrelerle çalıştır
main "$@"
#@@ END .local/bin/tm
#@@ BEGIN 755 .local/bin/anote
#!/usr/bin/env bash
# ==============================================================================
# Script: anote.sh
# Description: Terminal-based note and snippet management system using fzf and bat.
# Usage: anote.sh [options]
# ==============================================================================
# Authorship: Kenan Pelit
# Repository: github.com/kenanpelit
# Version: 3.2 (Optimized)
# License: GPLv3

# Katı mod - hataları daha iyi yakalamak için.
# `nounset` config yüklendikten sonra açılır; böylece eski config dosyaları
# tanımsız değişken kullanıyorsa net hata verir ama varsayılanlar önce oluşur.
set -eo pipefail

# DM/UWSM/tmux popup gibi minimal ortamlarda ~/.local/bin görünmeyebiliyor.
for path_entry in "$HOME/.local/bin" "$HOME/bin" /usr/local/bin /usr/bin /bin; do
  case ":${PATH:-}:" in
  *":$path_entry:"*) ;;
  *) PATH="$path_entry:${PATH:-}" ;;
  esac
done
export PATH

# =================================================================
# KONFİGÜRASYON DEĞİŞKENLERİ
# =================================================================

# Temel varsayılanlar. Config dosyası bunları override edebilir.
ANOTE_DIR="${ANOTE_DIR:-$HOME/.anote}"
CACHE_DIR="${ANOTE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/anote}"
CONFIG_FILE="${ANOTE_CONFIG_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/anote/config}"
EDITOR="${EDITOR:-nvim}"
DATE_FORMAT="${DATE_FORMAT:-%Y-%m-%d %H:%M:%S}"
CLEANUP_INTERVAL="${CLEANUP_INTERVAL:-604800}"
FORCE_FULLSCREEN_FZF_IN_TMUX="${ANOTE_FORCE_FULLSCREEN_FZF_IN_TMUX:-true}"

# Varsa konfigürasyon dosyasını yükle. Burada ANOTE_DIR, EDITOR,
# FZF_DEFAULT_OPTS, DATE_FORMAT gibi değerler güvenli şekilde override edilir.
[[ -f "$CONFIG_FILE" ]] && source "$CONFIG_FILE"

set -u

# Türetilmiş dizinler
readonly ANOTE_DIR
readonly CACHE_DIR
readonly CONFIG_FILE
readonly CHEAT_DIR="$ANOTE_DIR/cheats"
readonly SNIPPETS_DIR="$ANOTE_DIR/snippets"
readonly SCRATCH_DIR="$ANOTE_DIR/scratch"

# Runtime dosyaları
readonly TIMESTAMP="$(date "+$DATE_FORMAT")"
readonly SCRATCH_FILE="$SCRATCH_DIR/$(date +%Y-%m).txt"
readonly HISTORY_FILE="$CACHE_DIR/history.json"
readonly NAV_FILE="$CACHE_DIR/nav.$$"
readonly CLEANUP_INTERVAL
# tmux popup'larında fzf'nin tekrar bölünmemesi ve tam alanı kullanması için
readonly FORCE_FULLSCREEN_FZF_IN_TMUX

# FZF listelerinin yukarıdan aşağı görünmesi için varsayılan yerleşim
: "${FZF_DEFAULT_OPTS:=--layout=reverse}"
export FZF_DEFAULT_OPTS

cleanup_runtime_files() {
  rm -f "$NAV_FILE"
}
trap cleanup_runtime_files EXIT

# =================================================================
# YARDIMCI FONKSİYONLAR
# =================================================================

# Yardım menüsü
show_anote_help() {
  cat <<'EOF'
┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓
┃                        ANOTE - Terminal Not Yöneticisi                        ┃
┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛

  AÇIKLAMA:   Terminal üzerinde basit cheatsheet, snippet, karalama ve not alma
              yöneticisi.

  BAĞIMLILIKLAR:  fzf, bat, grep, sed, awk ve bir clipboard aracı
                  (wl-copy, xclip, clipse veya tmux)

KULLANIM: anote.sh <seçenekler>

SEÇENEKLER:
  Seçenek olmadan çalıştır  → İnteraktif menüyü başlatır
  -a, --auto <metin>        → Not defterine otomatik giriş ekler
  -A, --audit               → Not defterini metin editöründe açar
  -e, --edit [dosya]        → Dosya düzenler veya oluşturur
  -l, --list                → Tüm dosyaları listeler
  -d, --dir                 → Tüm dizinleri listeler
  -p, --print [dosya]       → Dosya içeriğini gösterir
  -s, --search [kelime]     → Tüm dosyalarda arar
  -t, --snippet             → Snippet'i panoya kopyalar ve gösterir
  -i, --info                → Bu bilgi sayfasını gösterir
      --doctor              → Dizin, bağımlılık ve clipboard durumunu denetler
      --version             → Sürüm bilgisini gösterir
  -h, --help                → Bu yardım sayfasını gösterir
  -S, --single-snippet      → Tek satır snippet modunu başlatır
  -M, --multi-snippet       → Çok satırlı snippet modunu başlatır
  -c, --config              → Konfigürasyon dosyasını düzenler
      --scratch             → Karalama defterini açar

TUŞ KISAYOLLARI (FZF içinde):
  Tab / Shift+Tab          → Aşağı/yukarı gezinme
  Ctrl+K / Ctrl+J          → Önizleme sayfası yukarı/aşağı
  Ctrl+E                   → Seçili dosyayı düzenle
  Ctrl+F                   → Dosyayı düzenle
  Ctrl+R                   → Listeyi yenile
  Esc                      → Geri/Çıkış
  Enter                    → Seç/Uygula

ÖRNEKLER:
  anote.sh                          → İnteraktif menü
  anote.sh -e notlar/linux/awk.sh   → Belirli bir dosyayı düzenle
  anote.sh -a "Bugün yapılacaklar"  → Not defterine hızlıca not ekle
  anote.sh -s "regexp"              → "regexp" kelimesini ara
  anote.sh -t                       → Snippet kopyalama modunu başlat

KAYIT DİZİNİ: ~/.anote
EOF
}

show_version() {
  echo "anote 3.3"
}

page_output() {
  if [[ -t 1 ]] && command -v less >/dev/null 2>&1; then
    less -R
  else
    cat
  fi
}

clipboard_status() {
  local available=()
  command -v wl-copy >/dev/null 2>&1 && available+=("wl-copy")
  if command -v xclip >/dev/null 2>&1 && [[ -n "${DISPLAY:-}" ]]; then
    available+=("xclip")
  fi
  command -v clipse >/dev/null 2>&1 && available+=("clipse")
  if command -v tmux >/dev/null 2>&1 &&
    [[ "${TERM_PROGRAM:-}" == "tmux" || -n "${TMUX:-}" ]]; then
    available+=("tmux-buffer")
  fi

  if [[ ${#available[@]} -eq 0 ]]; then
    echo "yok"
  else
    printf '%s\n' "${available[*]}"
  fi
}

doctor_mode() {
  create_required_directories

  cat <<EOF
anote doctor

ANOTE_DIR:      $ANOTE_DIR
SNIPPETS_DIR:   $SNIPPETS_DIR
CHEAT_DIR:      $CHEAT_DIR
SCRATCH_DIR:    $SCRATCH_DIR
CACHE_DIR:      $CACHE_DIR
CONFIG_FILE:    $CONFIG_FILE
EDITOR:         $EDITOR
FZF:            $(command -v fzf 2>/dev/null || echo "bulunamadı")
BAT:            $(command -v bat 2>/dev/null || command -v batcat 2>/dev/null || echo "opsiyonel/yok")
CLIPBOARD:      $(clipboard_status)
EOF
}

# Bilgi menüsü (snippet formatları hakkında)
show_snippet_info() {
  cat <<'EOF'
┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓
┃                         ANOTE - Snippet Formatları                            ┃
┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛

SNIPPET FORMATLARI:

1. Tek-satır snippetler (snippetrc dosyası içinde):
   komut_adı;; komut açıklaması

   Örnek:
   ls -la;; Tüm dosyaları detaylı göster
   find . -name "*.txt";; Metin dosyalarını bul

2. Çok-satırlı snippetler (ayrı dosyalarda):
   ####; Snippet Başlığı

   Snippet içeriği buraya gelir.
   Birden fazla satır olabilir.

   ###; Açıklama (opsiyonel)
   Snippet hakkında açıklama yazabilirsiniz.

   ##; Kullanım Örnekleri (opsiyonel)
   Örnek kullanımlar burada gösterilebilir.

NOTLAR:
- ####; ile başlayan satırlar snippet başlığını belirtir
- ###; ile başlayan satırlar açıklama bölümünü belirtir
- ##; ile başlayan satırlar örnek kullanım bölümünü belirtir
- Bu işaretleyiciler panoya kopyalanmaz, sadece içerik kopyalanır

ÖNERİLER:
- Her snippet için anlamlı başlıklar kullanın
- Karmaşık komutlar için açıklama ekleyin
- Örneklerle kullanımı gösterin
EOF
}

# tmux içindeysek (özellikle display-popup'ta) fzf'nin tmux split/popup açmasını
# engelleyip mevcut terminal alanını tam kullanmasını sağla
configure_fzf_for_tmux() {
  if [[ "$FORCE_FULLSCREEN_FZF_IN_TMUX" == "true" ]] &&
    [[ "${TERM_PROGRAM:-}" == "tmux" || -n "${TMUX:-}" ]]; then
    export FZF_TMUX=0
    if [[ -n "${FZF_DEFAULT_OPTS:-}" ]]; then
      export FZF_DEFAULT_OPTS="$FZF_DEFAULT_OPTS --height=100%"
    else
      export FZF_DEFAULT_OPTS="--height=100%"
    fi
  fi
}

# Bağımlılık kontrolü
check_dependencies() {
  local missing_deps=()
  local mode="${1:-}"
  local next_arg="${2:-}"
  local required_deps=("grep" "sed" "awk" "find")

  case "$mode" in
  -h | --help | -i | --info | --doctor | --version | -a | --auto | -d | --dir | -l | --list | -A | --audit | --scratch | -c | --config)
    ;;
  -p | --print)
    [[ -z "$next_arg" ]] && required_deps+=("fzf")
    ;;
  -s | --search)
    [[ -z "$next_arg" ]] && required_deps+=("fzf")
    ;;
  -e | --edit | "")
    required_deps+=("fzf")
    ;;
  *)
    required_deps+=("fzf")
    ;;
  esac

  for dep in "${required_deps[@]}"; do
    command -v "$dep" &>/dev/null || missing_deps+=("$dep")
  done

  if [[ ${#missing_deps[@]} -gt 0 ]]; then
    echo "HATA: Aşağıdaki bağımlılıklar eksik:" >&2
    printf "  - %s\n" "${missing_deps[@]}" >&2
    echo "Lütfen bu paketleri yükleyin ve tekrar deneyin." >&2
    exit 1
  fi
}

# Dizinleri oluştur
create_required_directories() {
  mkdir -p "$ANOTE_DIR" "$CHEAT_DIR" "$SNIPPETS_DIR" "$SCRATCH_DIR" "$CACHE_DIR"

  # Dizinler boş ise örnek dosyalar oluştur
  if [[ ! "$(ls -A "$SNIPPETS_DIR" 2>/dev/null)" ]]; then
    cat >"$SNIPPETS_DIR/ornek.sh" <<'EOF'
####; Örnek Bash Komutu

echo "Merhaba, dünya!"

###; Açıklama
Bu basit bir bash komutu örneğidir.
EOF
  fi

  if [[ ! "$(ls -A "$CHEAT_DIR" 2>/dev/null)" ]]; then
    cat >"$CHEAT_DIR/snippetrc" <<'EOF'
ls -la;; Dizin içeriğini ayrıntılı listele
cd -;; Önceki dizine git
mkdir -p;; İç içe dizinler oluştur
EOF
  fi
}

# Basit ve sağlam geçmiş güncelleme fonksiyonu
update_history() {
  local dir="$1" file="$2"
  [[ -z "$dir" || -z "$file" ]] && return 1

  mkdir -p "$CACHE_DIR"
  local timestamp
  timestamp=$(date +%s)
  local tmp_history
  tmp_history="$(mktemp "$CACHE_DIR/history.XXXXXX")"

  # Format: "epoch<TAB>absolute_file_path"
  {
    printf '%s\t%s\n' "$timestamp" "$file"
    if [[ -f "$HISTORY_FILE" ]]; then
      cat "$HISTORY_FILE"
    fi
  } | awk -F'\t' 'NF == 2 { if (!seen[$2]++) print }' \
    | sort -r -n -k1,1 \
    | head -n 200 >"$tmp_history" 2>/dev/null

  mv "$tmp_history" "$HISTORY_FILE"
}

# Geçmiş dosyasını basitçe temizle / daralt
clean_history() {
  [[ -f "$HISTORY_FILE" ]] || return 0

  local tmp_history
  tmp_history="$(mktemp "$CACHE_DIR/history.XXXXXX")"

  awk -F'\t' 'NF == 2 && $1 ~ /^[0-9]+$/ { if (!seen[$2]++) print }' "$HISTORY_FILE" 2>/dev/null \
    | sort -r -n -k1,1 \
    | head -n 200 >"$tmp_history" 2>/dev/null || {
    rm -f "$tmp_history"
    return 0
  }

  mv "$tmp_history" "$HISTORY_FILE"
}

# Önbellek bakımı (geçmişi makul boyutta tut)
maintain_cache() {
  mkdir -p "$CACHE_DIR"
  clean_history
}

# Önbellek güncelleme (snippet kullanım geçmişi için)
update_cache() {
  local item="$1" cache_file="$2"
  local tmp_cache

  [[ ! -f "$cache_file" ]] && touch "$cache_file"
  tmp_cache="$(mktemp "$CACHE_DIR/cache.XXXXXX")"

  echo "$item" | cat - "$cache_file" | awk '!seen[$0]++' | head -n 100 >"$tmp_cache"
  mv "$tmp_cache" "$cache_file"
}

# Panoya kopyalama fonksiyonu - Optimize edilmiş + sadeleştirilmiş
copy_to_clipboard() {
  local content="$1"
  [[ -z "$content" ]] && {
    echo "⚠️ Kopyalanacak içerik boş!"
    return 1
  }

  mkdir -p "$CACHE_DIR"
  local tmp_file
  tmp_file="$(mktemp "$CACHE_DIR/clipboard_content.XXXXXX")"
  printf '%s' "$content" >"$tmp_file"

  local clipboard_tools="" success=false

  # Sadece wl-copy, xclip ve clipse
  declare -A clipboard_commands=(
    ["wl-copy"]="wl-copy"
    ["xclip"]="xclip -selection clipboard"
    ["clipse"]="clipse -c"
  )

  for tool in wl-copy xclip clipse; do
    if command -v "$tool" &>/dev/null; then
      # xclip X oturumu yoksa atla
      if [[ "$tool" == "xclip" && -z "$DISPLAY" ]]; then
        continue
      fi

      if printf '%s' "$content" | ${clipboard_commands[$tool]} 2>/dev/null; then
        success=true
        clipboard_tools="$tool"
        break
      fi
    fi
  done

  # tmux buffer (sadece tmux çalışıyorsa ve tmux binary varsa)
  if command -v tmux &>/dev/null &&
    [[ "${TERM_PROGRAM:-}" == "tmux" || -n "${TMUX:-}" ]]; then
    if printf '%s' "$content" | tmux load-buffer - 2>/dev/null; then
      if [[ "$success" == true ]]; then
        clipboard_tools+=", tmux buffer"
      else
        clipboard_tools="tmux buffer"
        success=true
      fi
    fi
  fi

  if [[ "$success" != true ]]; then
    # tmp_file'ı sakla, kullanıcı isterse oradan bakabilsin
    mv "$tmp_file" "$CACHE_DIR/clipboard_content" 2>/dev/null || true
    echo "⚠️ Panoya kopyalama başarısız! İçerik: $CACHE_DIR/clipboard_content"
    return 1
  fi

  # Başarılıysa geçici dosya gereksiz
  rm -f "$tmp_file"

  # Başarı mesajı
  local preview
  if [[ ${#content} -gt 100 ]]; then
    preview="$(printf '%s' "${content:0:50}...${content: -30}" | tr -d '\n')"
  else
    preview="$(printf '%s' "$content" | tr -d '\n')"
  fi

  echo "✓ İçerik başarıyla panoya kopyalandı (${clipboard_tools})"
  if command -v tput >/dev/null 2>&1 && [[ -t 1 ]]; then
    printf '%s\n' "$(tput setaf 8)Önizleme: ${preview}$(tput sgr0)"
  else
    echo "Önizleme: ${preview}"
  fi
  return 0
}

# =================================================================
# YARDIMCI FONKSİYONLAR - GENEL
# =================================================================

show_file_content() {
  local file="$1"
  if command -v bat &>/dev/null; then
    bat --color=always -pp "$file" 2>/dev/null || cat "$file"
  elif command -v batcat &>/dev/null; then
    batcat --color=always -pp "$file" 2>/dev/null || cat "$file"
  else
    cat "$file"
  fi
}

open_in_editor() {
  local file="$1"
  local line="${2:-}"

  if [[ "${TERM_PROGRAM:-}" == "tmux" || -n "${TMUX:-}" ]]; then
    local filename
    filename=$(basename "$file")
    if [[ -n "$line" ]]; then
      tmux new-window -n "$filename" "$EDITOR +$line $file"
    else
      tmux new-window -n "$filename" "$EDITOR $file"
    fi
  else
    if [[ -n "$line" ]]; then
      "$EDITOR" +"$line" "$file"
    else
      "$EDITOR" "$file"
    fi
  fi
}

ask_continue() {
  local prompt="${1:-Başka bir seçim yapmak ister misiniz? (e/h) [h]: }"
  local yn
  read -n 1 -p "$prompt" yn
  echo
  [[ -z "$yn" ]] && yn="h"
  [[ "$yn" == "e" || "$yn" == "E" ]]
}

check_navigation() {
  if [[ -f "$NAV_FILE" ]]; then
    rm -f "$NAV_FILE"
    return 0
  fi
  return 1
}

# =================================================================
# SNIPPET İŞLEME FONKSİYONLARI
# =================================================================

extract_snippet_content() {
  local file="$1" title="$2"

  local content
  content=$(awk -v title="$title" '
    BEGIN { RS=""; found=0 }
    $0 ~ title && /^####;/ {
      found=1;
      gsub(/^####;[^\n]*\n?/, "");
      gsub(/\n###;[^\n]*/, "");
      gsub(/\n##;[^\n]*/, "");
      gsub(/^\n+/, "");
      gsub(/\n+$/, "");
      print;
      exit
    }
  ' "$file")

  if [[ -z "$content" ]]; then
    content=$(sed -n "/^####; *$title/,/^####;/p" "$file" |
      sed '1d;$d' |
      sed '/^###;/d; /^##;/d')
  fi

  echo "$content"
}

process_snippet_selection() {
  local selected="$1"

  if [[ ! "$selected" =~ ^[^:]+:[0-9]+:####\;[[:space:]]*.+ ]]; then
    echo "⚠️ Hatalı seçim formatı: $selected"
    return 1
  fi

  local file_name line_num snippet_title
  file_name=$(echo "$selected" | cut -d: -f1)
  line_num=$(echo "$selected" | cut -d: -f2)
  snippet_title=$(echo "$selected" | cut -d: -f3- | sed 's/^####; *//')

  [[ ! -f "$file_name" ]] && {
    echo "⚠️ Dosya bulunamadı: $file_name"
    return 1
  }
  [[ -z "$snippet_title" ]] && {
    echo "⚠️ Snippet başlığı boş"
    return 1
  }

  echo "🔍 İşleniyor: $snippet_title (dosya: $file_name)"

  local dir
  dir=$(dirname "$file_name")
  update_history "$dir" "$file_name"

  local snippet_content
  snippet_content=$(extract_snippet_content "$file_name" "$snippet_title")

  [[ -z "$snippet_content" ]] && {
    echo "❌ Snippet içeriği alınamadı!"
    read -n 1 -p "Devam etmek için bir tuşa basın..."
    echo
    return 1
  }

  echo "📋 Panoya kopyalanıyor..."
  if copy_to_clipboard "$snippet_content"; then
    echo "✅ Başarıyla kopyalandı!"
    echo -e "\n--- Kopyalanan Snippet ---"
    echo "$snippet_content" | show_file_content /dev/stdin
    echo -e "\n"
  else
    echo "❌ Kopyalama başarısız!"
  fi

  return 0
}

# =================================================================
# KULLANICI ARAYÜZÜ FONKSİYONLARI
# =================================================================

list_anote_options() {
  cat <<EOF
snippet| -- snippets'ten panoya kopyala
single| -- tek satır snippet modunu başlat
multi| -- çok satırlı snippet modunu başlat (tüm dizinler)
multi-cheats| -- çok satırlı snippet modunu başlat (sadece cheats)
cheats| -- cheats'ten panoya kopyala
copy| -- dosya içeriğini panoya kopyala
edit| -- dosyayı düzenle
create| -- yeni dosya oluştur
search| -- tümünde ara
scratch| -- karalama kağıdı
info| -- bilgi sayfası
EOF
}

show_anote_tui() {
  local selected
  selected=$(list_anote_options | column -s '|' -t |
    fzf --header 'Esc:çıkış C-n/p:aşağı/yukarı Enter:seç' \
      --prompt="anote > " | cut -d ' ' -f1)

  [[ -z "$selected" ]] && exit 0

  case $selected in
  snippet) snippet_mode ;;
  single) single_mode ;;
  multi) multi_mode "$ANOTE_DIR" "Tüm Dizinler" ;;
  multi-cheats) multi_mode "$CHEAT_DIR" "Sadece Cheats" ;;
  cheats) cheats_mode ;;
  copy) copy_mode ;;
  edit) edit_mode ;;
  create) create_mode ;;
  search) search_mode ;;
  scratch) scratch_mode ;;
  info) show_snippet_info | page_output ;;
  esac
}

snippet_mode() {
  while true; do
    local selected
    selected=$(grep -nrH '^####; ' "$SNIPPETS_DIR"/* 2>/dev/null | sort -t: -k1,1 |
      fzf -d ' ' --with-nth 2.. \
        --prompt="anote > snippet: " \
        --bind "ctrl-f:execute:$EDITOR \$(echo {} | cut -d: -f1)" \
        --bind "ctrl-e:execute:$EDITOR +\$(echo {} | cut -d: -f2) \$(echo {} | cut -d: -f1)" \
        --bind "ctrl-r:reload(grep -nrH '^####; ' $SNIPPETS_DIR/*)" \
        --bind "esc:execute-silent(echo 'back' > $NAV_FILE)+abort" \
        --header 'ESC:Geri C-e:satır-düzenle C-f:dosya-düzenle' \
        --preview-window 'down' \
        --preview '
          file=$(echo {} | cut -d: -f1)
          title=$(echo {} | cut -d " " -f2-)
          ext=${file##*.}
          awk -v title="$title" "BEGIN{RS=\"\"} \$0 ~ title" "$file" |
            bat --color=always -pp -l "$ext" 2>/dev/null ||
          awk -v title="$title" "BEGIN{RS=\"\"} \$0 ~ title" "$file"
        ')

    check_navigation && {
      show_anote_tui
      break
    }
    [[ -z "$selected" ]] && exit 0

    process_snippet_selection "$selected" || continue
    ask_continue || break
  done
}

single_mode() {
  local SNIPPET_CACHE="$CACHE_DIR/snippetrc"
  local SNIPPET_FILE="$CHEAT_DIR/snippetrc"
  touch "$SNIPPET_FILE" "$SNIPPET_CACHE"

  local selected
  selected=$(
    cat "$SNIPPET_CACHE" "$SNIPPET_FILE" 2>/dev/null | awk '!seen[$0]++' |
      sed '/^$/d' |
      fzf \
        --prompt="Snippet > " \
        --info=default \
        --layout=reverse \
        --tiebreak=index \
        --header="CTRL+E: Düzenle | ESC: Çıkış | ENTER: Kopyala" \
        --bind "ctrl-e:execute($EDITOR $SNIPPET_FILE < /dev/tty > /dev/tty)" |
      sed -e 's/;;.*$//' |
      sed 's/^[ \t]*//;s/[ \t]*$//' |
      tr -d '\n'
  )

  [[ -z "$selected" ]] && exit 0

  update_cache "$selected" "$SNIPPET_CACHE"
  copy_to_clipboard "$selected"
  echo -e "\nPanoya kopyalanan: $selected"
  sleep 1
}

multi_mode() {
  local base_dir="${1:-$ANOTE_DIR}"
  local mode_label="${2:-Tüm Dizinler}"
  local MULTI_CACHE="$CACHE_DIR/multi"
  mkdir -p "$CACHE_DIR"
  touch "$MULTI_CACHE"

  while true; do
    local selected
    selected=$(
      {
        cat "$MULTI_CACHE" 2>/dev/null
        find "$base_dir" -type f -not -name ".*" -not -path "*/backups/*" 2>/dev/null
      } |
        awk '!seen[$0]++' |
        sort |
        fzf \
          --delimiter / \
          --with-nth -2,-1 \
          --preview 'bat --color=always -pp {} 2>/dev/null || cat {}' \
          --preview-window='right:60%:wrap' \
          --prompt="Metin bloğu ($mode_label) > " \
          --header="ESC: Çıkış | ENTER: Kopyala | CTRL+E: Düzenle" \
          --bind "esc:execute-silent(echo 'back' > $NAV_FILE)+abort" \
          --bind "ctrl-e:execute($EDITOR {} < /dev/tty > /dev/tty)"
    )

    check_navigation && {
      show_anote_tui
      break
    }
    [[ -z "$selected" ]] && exit 0

    local dir
    dir=$(dirname "$selected")
    update_history "$dir" "$selected"
    update_cache "$selected" "$MULTI_CACHE"

    local content
    content=$(cat "$selected")
    copy_to_clipboard "$content"

    echo -e "\n--- Kopyalanan İçerik ---"
    show_file_content "$selected"
    echo -e "\n"

    ask_continue || break
  done
}

cheats_mode() {
  while true; do
    local selected
    selected=$(grep -nrH '^####; ' "$CHEAT_DIR"/* 2>/dev/null | sort -t: -k1,1 |
      fzf -d ' ' --with-nth 2.. \
        --prompt="anote > cheat: " \
        --bind "ctrl-f:execute:$EDITOR \$(echo {} | cut -d: -f1)" \
        --bind "ctrl-e:execute:$EDITOR +\$(echo {} | cut -d: -f2) \$(echo {} | cut -d: -f1)" \
        --bind "ctrl-r:reload(grep -nrH '^####; ' $CHEAT_DIR/*)" \
        --bind "esc:execute-silent(echo 'back' > $NAV_FILE)+abort" \
        --header 'ESC:Geri C-e:satır-düzenle C-f:dosya-düzenle' \
        --preview-window 'down' \
        --preview '
          file=$(echo {} | cut -d: -f1)
          title=$(echo {} | cut -d " " -f2-)
          ext=${file##*.}
          awk -v title="$title" "BEGIN{RS=\"\"} \$0 ~ title" "$file" |
            bat --color=always -pp -l "$ext" 2>/dev/null ||
          awk -v title="$title" "BEGIN{RS=\"\"} \$0 ~ title" "$file"
        ')

    check_navigation && {
      show_anote_tui
      break
    }
    [[ -z "$selected" ]] && exit 0

    process_snippet_selection "$selected" || continue
    ask_continue || break
  done
}

copy_mode() {
  while true; do
    local selected
    selected=$(find "$ANOTE_DIR"/ -type f -not -path "*/backups/*" 2>/dev/null | sort |
      fzf -d / --with-nth -2.. \
        --preview 'bat --color=always -pp {} 2>/dev/null || cat {}' \
        --bind "esc:execute-silent(echo 'back' > $NAV_FILE)+abort" \
        --header 'ESC:Geri ENTER:Kopyala' \
        --prompt="anote > kopyala: ")

    check_navigation && {
      show_anote_tui
      break
    }
    [[ -z "$selected" ]] && exit 0

    local dir
    dir=$(dirname "$selected")
    update_history "$dir" "$selected"

    local content
    content=$(cat "$selected")
    copy_to_clipboard "$content"

    echo -e "\n--- Kopyalanan İçerik ---"
    show_file_content "$selected"
    echo -e "\n"

    ask_continue || break
  done
}

edit_mode() {
  while true; do
    if [[ "${TERM_PROGRAM:-}" == "tmux" || -n "${TMUX:-}" ]]; then
      local selected
      selected=$(find "$ANOTE_DIR"/ -type f -not -path "*/backups/*" 2>/dev/null | sort |
        fzf -m -d / --with-nth -2.. \
          --bind "tab:down,shift-tab:up" \
          --bind "shift-delete:execute:rm -i {} >/dev/tty" \
          --bind "ctrl-v:execute:qmv -f do {} >/dev/tty 2>/dev/null || echo 'qmv bulunamadı'" \
          --bind "ctrl-r:reload:find '$ANOTE_DIR'/ -type f | sort" \
          --bind "esc:execute-silent(echo 'back' > $NAV_FILE)+abort" \
          --header 'ESC:Geri C-v:yeniden-adlandır C-r:yenile S-del:sil' \
          --preview 'bat --color=always -pp {} 2>/dev/null || cat {}' \
          --prompt="anote > düzenle: ")

      check_navigation && {
        show_anote_tui
        break
      }
      [[ -z "$selected" ]] && exit 0

      while IFS= read -r line; do
        local filename
        filename=$(basename "$line")
        tmux new-window -n "$filename" "$EDITOR $line"
      done < <(echo "$selected")
    else
      read -e -p "Dosya yolu (tab ile tamamlayabilirsiniz): " -i "$ANOTE_DIR/" file_path

      local selected
      if [[ -d "$file_path" ]]; then
        selected=$(find "$file_path" -type f 2>/dev/null | sort |
          fzf -d / --with-nth -2.. \
            --preview 'bat --color=always -pp {} 2>/dev/null || cat {}' \
            --bind "esc:execute-silent(echo 'back' > $NAV_FILE)+abort" \
            --header 'ESC:Geri ENTER:Düzenle' \
            --prompt="anote > düzenle: ")
      elif [[ -f "$file_path" ]]; then
        selected="$file_path"
      else
        [[ ! -e "$(dirname "$file_path")" ]] && mkdir -p "$(dirname "$file_path")"
        selected="$file_path"
      fi

      check_navigation && {
        show_anote_tui
        break
      }
      [[ -z "$selected" ]] && exit 0

      local dir
      dir=$(dirname "$selected")
      update_history "$dir" "$selected"
      "$EDITOR" "$selected"
    fi
    break
  done
}

search_mode() {
  while true; do
    local selected
    selected=$(grep -rnv '^[[:space:]]*$' --exclude-dir=backups "$ANOTE_DIR"/* 2>/dev/null |
      fzf -d : --with-nth 1,2,3 \
        --prompt="anote > ara: " \
        --bind "esc:execute-silent(echo 'back' > $NAV_FILE)+abort" \
        --header "ESC:Geri ENTER:Seç" \
        --preview '
          file=$(echo {} | cut -d: -f1)
          line=$(echo {} | cut -d: -f2)
          bat --color=always --highlight-line "$line" "$file" 2>/dev/null ||
          cat "$file" | nl -w4 -s": " | grep -A 5 -B 5 "^[ ]*$line:"
        ')

    check_navigation && {
      show_anote_tui
      break
    }
    [[ -z "$selected" ]] && exit 0

    local file_name file_num dir
    file_name=$(echo "$selected" | cut -d ':' -f1)
    file_num=$(echo "$selected" | cut -d ':' -f2)
    dir=$(dirname "$file_name")

    update_history "$dir" "$file_name"
    open_in_editor "$file_name" "$file_num"
    break
  done
}

create_mode() {
  while true; do
    clear
    cat <<'EOF'
┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓
┃                             YENİ DOSYA OLUŞTUR                               ┃
┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛

  1) Tam dosya yolu gir (tab ile tamamlanabilir)
  2) Önce dizin seç, sonra dosya adı gir
  3) Sık kullanılan dizinleri göster
  4) Son oluşturulan dosyaları göster
  5) Ana Menüye Dön

EOF
    read -p "  Seçiminiz (1-5): " choice

    case $choice in
    1)
      create_file_by_path
      return
      ;;
    2)
      create_file_by_dir
      return
      ;;
    3) show_frequent_dirs ;;
    4) show_recent_files ;;
    5)
      show_anote_tui
      return
      ;;
    *)
      echo -e "\n⚠️ Geçersiz seçim! Lütfen 1-5 arası bir sayı girin."
      sleep 1
      ;;
    esac
  done
}

create_file_by_path() {
  echo
  echo "Dosya yolu girin (Tab tuşu ile tamamlanabilir):"
  read -e -p "  > " -i "$ANOTE_DIR/" file_path

  [[ -z "$file_path" ]] && return

  local dir_path
  dir_path=$(dirname "$file_path")

  if [[ ! -d "$dir_path" ]]; then
    read -p "  Dizin '$dir_path' mevcut değil. Oluşturulsun mu? (e/h): " confirm
    [[ "$confirm" != "e" && "$confirm" != "E" ]] && return
    mkdir -p "$dir_path"
    echo "  ✓ Dizin oluşturuldu: $dir_path"
  fi

  check_file_extension "$file_path" || return
  update_history "$dir_path" "$file_path"
  open_in_editor "$file_path"
}

create_file_by_dir() {
  echo
  echo "Önce dizin seçin (Tab tuşu ile tamamlanabilir):"
  read -e -p "  > " -i "$ANOTE_DIR/" dir_path

  [[ -z "$dir_path" ]] && return

  if [[ ! -d "$dir_path" ]]; then
    read -p "  Dizin '$dir_path' mevcut değil. Oluşturulsun mu? (e/h): " confirm
    [[ "$confirm" != "e" && "$confirm" != "E" ]] && return
    mkdir -p "$dir_path"
    echo "  ✓ Dizin oluşturuldu: $dir_path"
  fi

  if [[ "$(ls -A "$dir_path" 2>/dev/null)" ]]; then
    echo -e "\n  Dizindeki mevcut dosyalar:"
    ls -1 "$dir_path" | while read -r line; do
      echo "    - $line"
    done
    echo
  fi

  echo "Şimdi dosya adını girin:"
  read -p "  > " file_name
  [[ -z "$file_name" ]] && return

  local file_path="${dir_path%/}/$file_name"
  check_file_extension "$file_path" || return
  update_history "$dir_path" "$file_path"
  open_in_editor "$file_path"
}

check_file_extension() {
  local file_path="$1"
  local file_ext="${file_path##*.}"

  if [[ "$file_path" == "$file_ext" ]]; then
    echo "  ⚠️ Dosya uzantısı belirtilmedi. Önerilen uzantılar: .md, .txt, .sh"
    read -p "  Devam etmek istiyor musunuz? (e/h): " confirm
    [[ "$confirm" != "e" && "$confirm" != "E" ]] && return 1
  fi
  return 0
}

show_frequent_dirs() {
  echo -e "\nSık kullanılan dizinler:\n"
  find "$ANOTE_DIR" -maxdepth 2 -type d | sort | while read -r dir; do
    echo "  - $dir"
  done
  echo
  read -p "Devam etmek için Enter'a basın..." dummy
}

show_recent_files() {
  echo
  if [[ -f "$HISTORY_FILE" ]]; then
    echo "Son oluşturulan dosyalar:"
    echo
    while read -r ts file; do
      [[ -f "$file" ]] || continue
      local date_str
      date_str=$(date -d "@$ts" +%Y-%m-%d 2>/dev/null || echo "?")
      echo "  - $file ($date_str)"
    done < <(
      awk -F'\t' 'NF == 2 && $1 ~ /^[0-9]+$/ { print $1, $2 }' "$HISTORY_FILE" 2>/dev/null \
        | sort -r -n -k1,1 \
        | head -n 10
    )
  else
    echo "Henüz kayıtlı geçmiş bulunmuyor."
  fi
  echo
  read -p "Devam etmek için Enter'a basın..." dummy
}

scratch_mode() {
  mkdir -p "$(dirname "$SCRATCH_FILE")"
  touch "$SCRATCH_FILE"

  local first_line=""
  [[ -s "$SCRATCH_FILE" ]] && {
    first_line=$(head -n 1 "$SCRATCH_FILE")
    [[ "$(tail -c 1 "$SCRATCH_FILE")" != "" ]] && echo "" >>"$SCRATCH_FILE"
  }

  if [[ -z "$first_line" || "$first_line" != "# Scratch Notes - $USER" ]]; then
    local scratch_tmp
    scratch_tmp="$(mktemp "$SCRATCH_DIR/.scratch.XXXXXX")"
    {
      echo "# Scratch Notes - $USER"
      echo "# Bu dosya $ANOTE_DIR içinde otomatik olarak oluşturulmuş karalama notları içerir."
      echo "# Her yeni giriş bir tarih/saat başlığı ile ayrılır."
      echo ""
    } >"$scratch_tmp"

    [[ -s "$SCRATCH_FILE" ]] && cat "$SCRATCH_FILE" >>"$scratch_tmp"
    mv "$scratch_tmp" "$SCRATCH_FILE"
  fi

  printf "\n#### %s\n\n" "$(date "+$DATE_FORMAT")" >>"$SCRATCH_FILE"

  local backup_dir="$ANOTE_DIR/backups"
  local today
  today=$(date +%Y%m%d)
  local backup_file="$backup_dir/scratch_$today.bak"

  mkdir -p "$backup_dir"
  [[ ! -f "$backup_file" ]] && cp "$SCRATCH_FILE" "$backup_file"

  if [[ "${TERM_PROGRAM:-}" == "tmux" || -n "${TMUX:-}" ]]; then
    tmux new-window -n "scratch" "$EDITOR \"+normal G$\" $SCRATCH_FILE"
  else
    if [[ "$EDITOR" == *"nvim"* || "$EDITOR" == *"vim"* ]]; then
      $EDITOR "+normal G$" "$SCRATCH_FILE"
    else
      $EDITOR "+$" "$SCRATCH_FILE"
    fi
  fi

  [[ "${1:-}" != "direct" ]] && {
    sleep 0.5
    show_anote_tui
  }
}

# =================================================================
# ANA PROGRAM
# =================================================================

main() {
  case "${1:-}" in
  -h | --help)
    show_anote_help
    exit 0
    ;;
  -i | --info)
    show_snippet_info | page_output
    exit 0
    ;;
  --doctor)
    doctor_mode
    exit 0
    ;;
  --version)
    show_version
    exit 0
    ;;
  esac

  check_dependencies "${1:-}" "${2:-}"
  create_required_directories
  maintain_cache
  configure_fzf_for_tmux

  case "${1:-}" in
  -A | --audit | --scratch)
    scratch_mode "direct"
    ;;
  -a | --auto)
    [[ -z "${2:-}" ]] && {
      echo 'HATA: Not girişi eksik!' >&2
      exit 1
    }
    mkdir -p "$(dirname "$SCRATCH_FILE")"
    touch "$SCRATCH_FILE"
    shift
    local input="$*"
    [[ -s "$SCRATCH_FILE" ]] && echo "" >>"$SCRATCH_FILE"
    printf "%s\n" "#### $TIMESTAMP" >>"$SCRATCH_FILE"
    printf "%s\n" "$input" >>"$SCRATCH_FILE"
    echo "Not eklendi: $SCRATCH_FILE"
    ;;
  -d | --dir)
    cd "$ANOTE_DIR" || exit 1
    find . -type d -not -path "*/\.*" -printf "%P\n" | sort
    ;;
  -l | --list)
    cd "$ANOTE_DIR" || exit 1
    find . -type f -not -path "*/\.*" -not -path "*/backups/*" -printf "%P\n" | sort
    ;;
  -e | --edit)
    if [[ -z "${2:-}" ]]; then
      cd "$ANOTE_DIR" || exit 1
      local selected
      selected=$(find . -type f -not -path "*/\.*" | sort |
        fzf -e -i --prompt="anote > düzenle: " \
          --preview 'bat --color=always -pp {} 2>/dev/null || cat {}' \
          --info=hidden --layout=reverse --scroll-off=5 \
          --bind 'home:first,end:last,ctrl-k:preview-page-up,ctrl-j:preview-page-down')
      [[ -z "$selected" ]] && exit 0
      "$EDITOR" "$selected"
    elif [[ -f "$ANOTE_DIR/$2" ]]; then
      "$EDITOR" "$ANOTE_DIR/$2"
    elif [[ -d "$(dirname "$ANOTE_DIR/$2")" ]]; then
      "$EDITOR" "$ANOTE_DIR/$2"
    elif [[ ! -d "$(dirname "$ANOTE_DIR/$2")" ]]; then
      read -rp "Dizin '$ANOTE_DIR/$(dirname "$2")' mevcut değil. Oluşturulsun mu? [e/h]: " answer
      printf '\n'
      if [[ $answer =~ ^[Ee]$ ]]; then
        mkdir -p "$(dirname "$ANOTE_DIR/$2")"
        "$EDITOR" "$ANOTE_DIR/$2"
      fi
    fi
    ;;
  -s | --search)
    if [[ -z "${2:-}" ]]; then
      local selected
      selected=$(grep -rnv '^[[:space:]]*$' --exclude-dir=backups "$ANOTE_DIR"/* 2>/dev/null |
        fzf -d : --with-nth 1,2,3 --prompt="anote > ara: " \
          --preview '
              file=$(echo {} | cut -d: -f1)
              line=$(echo {} | cut -d: -f2)
              bat --color=always --highlight-line "$line" "$file" 2>/dev/null ||
              cat "$file" | nl -w4 -s": " | grep -A 5 -B 5 "^[ ]*$line:"
            ')
      [[ -z "$selected" ]] && exit 0
      local file_name file_num dir
      file_name=$(echo "$selected" | cut -d ':' -f1)
      file_num=$(echo "$selected" | cut -d ':' -f2)
      dir=$(dirname "$file_name")
      update_history "$dir" "$file_name"
      open_in_editor "$file_name" "$file_num"
    else
      cd "$ANOTE_DIR" || exit 1
      shift
      grep --color=auto -rnH "$*" . 2>/dev/null || echo "Sonuç bulunamadı."
    fi
    ;;
  -p | --print)
    if [[ -z "${2:-}" ]]; then
      local selected
      selected=$(find "$ANOTE_DIR"/ -type f -not -path "*/\.*" -not -path "*/backups/*" 2>/dev/null | sort |
        fzf -d / --with-nth -2.. \
          --preview 'bat --color=always -pp {} 2>/dev/null || cat {}' \
          --prompt="anote > görüntüle: ")
      [[ -z "$selected" ]] && exit 0
      show_file_content "$selected"
    else
      if [[ -f "$ANOTE_DIR/$2" ]]; then
        show_file_content "$ANOTE_DIR/$2"
      else
        echo "HATA: Dosya bulunamadı: $ANOTE_DIR/$2" >&2
        exit 1
      fi
    fi
    ;;
  -t | --snippet)
    snippet_mode
    ;;
  -S | --single-snippet)
    single_mode
    ;;
  -M | --multi-snippet)
    multi_mode "$ANOTE_DIR" "Tüm Dizinler"
    ;;
  -Ms | --multi-snippet-cheats)
    multi_mode "$CHEAT_DIR" "Sadece Cheats"
    ;;
  -c | --config)
    mkdir -p "$(dirname "$CONFIG_FILE")"
    if [[ ! -f "$CONFIG_FILE" ]]; then
      cat >"$CONFIG_FILE" <<EOF
# anote.sh konfigürasyon dosyası

# Ana dizin
ANOTE_DIR="$HOME/.anote"

# Editör
EDITOR="nvim"

# Tarih formatı
DATE_FORMAT="%Y-%m-%d %H:%M:%S"

# Önbellek temizleme aralığı (saniye)
CLEANUP_INTERVAL=604800  # 7 gün

# fzf ayarları (opsiyonel override)
# FZF_DEFAULT_OPTS="-e -i --info=hidden --layout=reverse --scroll-off=5"
EOF
    fi
    "$EDITOR" "$CONFIG_FILE"
    ;;
  "")
    show_anote_tui
    ;;
  *)
    if [[ -f "$ANOTE_DIR/$1" ]]; then
      show_file_content "$ANOTE_DIR/$1"
    else
      echo "HATA: Dosya bulunamadı: $ANOTE_DIR/$1" >&2
      exit 1
    fi
    ;;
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
