#!/usr/bin/env sh
#
# name    : ipwebtv
# desc    : Browse and play IPTV channels with mpv via fzf: favorites, recent,
#           Turkish, English, news and sports collections
# usage   : ipwebtv   (also in tm speed / Ctrl+a G, and the sesh "ipwebtv" session)
# deps    : fzf, mpv, wget, awk, coreutils, util-linux, m3u2csv
# author  : Kenan Pelit  (orig: gotbletu)
# ref     : https://github.com/iptv-org/iptv
# updated : 2026-12-16
#

mydir="$HOME/.config/ipwebtv"
# Download to a temp file and replace the list only on success. (`wget -c` never
# refreshed an existing list: the server answers 416 "already fully retrieved".)
fetch() {
  if wget -q --show-progress -O "$1.part" "$2" && [ -s "$1.part" ]; then
    mv -f "$1.part" "$1"
  else
    rm -f "$1.part"
    echo "failed: $2" >&2
  fi
}

# {{{ extra lists
# Topic lists for `channels`: Turkish and English only, no shopping, religion,
# parliament or adult lists, no far-off countries or regions.
#   name (file iptvorg-/freetv-/freetuxtv-NAME.m3u) <TAB> url
EXTRA_LISTS='
iptvorg-category-news	https://iptv-org.github.io/iptv/categories/news.m3u
iptvorg-category-documentary	https://iptv-org.github.io/iptv/categories/documentary.m3u
iptvorg-category-education	https://iptv-org.github.io/iptv/categories/education.m3u
iptvorg-category-science	https://iptv-org.github.io/iptv/categories/science.m3u
iptvorg-category-sports	https://iptv-org.github.io/iptv/categories/sports.m3u
iptvorg-category-movies	https://iptv-org.github.io/iptv/categories/movies.m3u
iptvorg-category-series	https://iptv-org.github.io/iptv/categories/series.m3u
iptvorg-category-music	https://iptv-org.github.io/iptv/categories/music.m3u
iptvorg-category-kids	https://iptv-org.github.io/iptv/categories/kids.m3u
iptvorg-category-business	https://iptv-org.github.io/iptv/categories/business.m3u
iptvorg-category-travel	https://iptv-org.github.io/iptv/categories/travel.m3u
iptvorg-category-cooking	https://iptv-org.github.io/iptv/categories/cooking.m3u
iptvorg-category-culture	https://iptv-org.github.io/iptv/categories/culture.m3u
iptvorg-category-comedy	https://iptv-org.github.io/iptv/categories/comedy.m3u
iptvorg-category-classic	https://iptv-org.github.io/iptv/categories/classic.m3u
iptvorg-category-outdoor	https://iptv-org.github.io/iptv/categories/outdoor.m3u
iptvorg-category-relax	https://iptv-org.github.io/iptv/categories/relax.m3u
iptvorg-country-turkey	https://iptv-org.github.io/iptv/countries/tr.m3u
iptvorg-country-united-kingdom	https://iptv-org.github.io/iptv/countries/uk.m3u
iptvorg-country-united-states	https://iptv-org.github.io/iptv/countries/us.m3u
iptvorg-country-canada	https://iptv-org.github.io/iptv/countries/ca.m3u
iptvorg-country-australia	https://iptv-org.github.io/iptv/countries/au.m3u
iptvorg-country-ireland	https://iptv-org.github.io/iptv/countries/ie.m3u
iptvorg-country-azerbaijan	https://iptv-org.github.io/iptv/countries/az.m3u
iptvorg-country-cyprus	https://iptv-org.github.io/iptv/countries/cy.m3u
iptvorg-country-international	https://iptv-org.github.io/iptv/countries/int.m3u
freetv-turkey	https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_turkey.m3u8
freetv-uk	https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_uk.m3u8
freetv-usa	https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_usa.m3u8
freetv-zz-news-en	https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_zz_news_en.m3u8
'

refresh_extra() {
  printf '%s\n' "$EXTRA_LISTS" | while IFS="$(printf '\t')" read -r name url; do
    [ -n "$url" ] && fetch "$mydir/$name.m3u" "$url"
  done
}

# Lists the old update-iptvorg / -freetv / -freetuxtv put here (hundreds of
# countries and languages): remove them, keeping main, extra and user data.
prune_lists() {
  keep="iptvorg-main-safe-only-all
freetv-all
freetuxtv-all
iptvorg-language-english
iptvorg-language-turkish
$(printf '%s\n' "$EXTRA_LISTS" | cut -f1)"
  n=0
  for f in "$mydir"/iptvorg-*.m3u "$mydir"/freetv-*.m3u "$mydir"/freetuxtv-*.m3u "$mydir"/*.part; do
    [ -e "$f" ] || continue
    b="$(basename "$f")"; b="${b%.part}"; b="${b%.m3u}"
    printf '%s\n' "$keep" | grep -qxF "$b" && continue
    rm -f "$f" "$mydir/$b.csv"; n=$((n + 1))
  done
  echo "removed $n old lists"
}
# }}}
# {{{ main m3u only
refresh_main() {
  fetch "$mydir"/iptvorg-main-safe-only-all.m3u 'https://iptv-org.github.io/iptv/index.m3u'
  fetch "$mydir"/freetuxtv-all.m3u 'https://database.freetuxtv.net/WebStreamExport/index?format=m3u&type=1&status=2&isp=all'
  fetch "$mydir"/freetv-all.m3u 'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8'
  fetch "$mydir"/iptvorg-language-english.m3u 'https://iptv-org.github.io/iptv/languages/eng.m3u'
  fetch "$mydir"/iptvorg-language-turkish.m3u 'https://iptv-org.github.io/iptv/languages/tur.m3u'
}
# }}}

convert2csv() {
  cd "$mydir" || exit
  echo "Please wait... converting m3u to csv"
  for file in *.m3u; do
    m3u2csv "$file" "${file%.*}.csv"
  done
}

favs="$mydir/favorites.csv"
recent="$mydir/recent.csv"
coll="$mydir/collections"
self="$(readlink -f "$0")"

# Lines are TSV: name <TAB> group <TAB> url (see m3u2csv). Lists from the m3u
# files end in CR; strip it so URLs and duplicate checks are clean.
clean() { tr -d '\r' | awk -F'\t' 'NF >= 3 && $3 ~ /^(https?|rtmp|rtsp):/'; }

# Big international news feeds in English, matched on the channel name without
# its "(1080p)" / " HD" suffix.
# English for study, best first: learner channels and slow, visual
# programmes, then clear US news, narrated documentary, then harder talk
# (stand-up, lectures) and nature. Each stream answered when the list was
# picked (2026-12-16); dead ones (Docurama, BBC Four, English Class, …) and
# partisan or off-topic channels were left out.
EDU_NAMES='English Club TV|BBC Food|BBC Home|PBS Kids|ABC News Live|NBC News NOW|CBS News 24/7|Reuters TV|PBS America|BBC Earth US|National Geographic (United States)|Smithsonian Channel Selects|NASA TV Media|World Channel|PBS KQED|Create|History Hit|Curiosity NOW EN|Documentary+|Drybar Comedy|UCTV|CNA Originals|Bloomberg Originals|History (United States)|WeatherNation|Wonder|Love The Planet|NatureTime UK|WaterBear|WildEarth'

# Sports, Turkish first, then Europe-wide, football clubs, US leagues,
# tennis / golf / motor and combat. Streams checked 2026-12-16 (TRT Spor,
# Sky Sports and ESPN's free feeds did not answer and are left out).
SPORT_NAMES='A Spor SD|HTSpor TV|Tivibu Spor|Eurosport 1 Turkiye|TJK TV|beIN Sports|beIN Sports English 1|beIN SPORTS XTRA|beIN Sports News|Eurosport 1|Eurosport 2|Eurosport 1 UK|Eurosport 2 UK|Eurovision Sport|talkSPORT|FIFA+|CBS Sports Golazo Network|Real Madrid TV English|MUTV|Milan TV|ESPN 2 HD|Fox Sports 1|CBS Sports HQ|NBC Sports NOW|Stadium|Fubo Sports Network|NBA TV|NFL Channel|MLB|NHL Network|Tennis Channel|PGA Tour|Rally TV|Red Bull TV|DAZN Combat|PFL MMA|Bellator MMA'

NEWS_NAMES='BBC News UK|BBC News North America|BBC News Europe|CNN International|CNN|Al Jazeera English|DW English|France 24 English|Euronews English|Sky News|Bloomberg TV|Bloomberg TV Europe|CNBC Europe|CNBC UK|NHK World-Japan|TRT World|ABC News Live|CBS News 24/7|NBC News NOW|Reuters TV|WION|i24NEWS English World|CNA International|Arirang TV|Fox News Channel'

# picked NAMES: keep the first stream of each channel named in NAMES
# ("A|B|C", matched without the "(1080p)" / "[Not 24/7]" suffix), in that order.
picked() {
  awk -F'\t' -v names="$1" '
    BEGIN { n = split(names, a, "|"); for (i = 1; i <= n; i++) rank[a[i]] = i }
    { b = $1; sub(/ \([0-9]+[pi]\).*$/, "", b); sub(/ \[.*$/, "", b)
      sub(/ [^ -~]+$/, "", b)   # Free-TV marks: Ⓖ geo-blocked, Ⓨ YouTube
      if ((b in rank) && $1 !~ /Geo-blocked/ && !seen[b]++) printf "%03d\t%s\n", rank[b], $0 }' |
    sort -n | cut -f2-
}

build_collections() {
  mkdir -p "$coll"
  eng="$mydir/iptvorg-language-english.csv"
  tur="$mydir/iptvorg-language-turkish.csv"
  main="$mydir/iptvorg-main-safe-only-all.csv"
  ftv="$mydir/freetv-all.csv"
  # Turkish-language channels that are not geo-blocked
  [ -f "$tur" ] && clean <"$tur" | awk -F'\t' '$1 !~ /Geo-blocked/ && !seen[$3]++' | sort -f >"$coll/turkish.csv"
  # hand-picked lists, in the order of their *_NAMES
  { [ -f "$eng" ] && clean <"$eng"; [ -f "$main" ] && clean <"$main"; [ -f "$ftv" ] && clean <"$ftv"; } | picked "$EDU_NAMES" >"$coll/english.csv"
  { [ -f "$main" ] && clean <"$main"; [ -f "$tur" ] && clean <"$tur"; [ -f "$eng" ] && clean <"$eng"; } | picked "$SPORT_NAMES" >"$coll/sports.csv"
  # the big world news channels
  [ -f "$main" ] && clean <"$main" | awk -F'\t' -v names="$NEWS_NAMES" '
    BEGIN { n = split(names, a, "|"); for (i = 1; i <= n; i++) want[a[i]] = 1 }
    { b = $1; sub(/ \(.*$/, "", b); sub(/ \[.*$/, "", b); sub(/ HD$/, "", b)
      if ((b in want) && $1 !~ /Geo-blocked/ && !seen[$3]++) print }' | sort -f >"$coll/news.csv"
  for c in turkish english news sports; do
    printf '  %-17s %s channels\n' "$c" "$(wc -l <"$coll/$c.csv" 2>/dev/null || echo 0)"
  done
}

play() {
  # English-speaking lists open with English subtitles / closed captions
  # when the stream carries them (any track if none is tagged English).
  subs=""
  case "$2" in english | news) subs="--slang=en,eng,en-US --subs-fallback=yes" ;; esac
  name="$(printf '%s' "$1" | cut -f1)"
  url="$(printf '%s' "$1" | cut -f3)"
  [ -n "$url" ] || return
  # newest first, one line per URL, last 50 kept
  { printf '%s\n' "$1"; [ -f "$recent" ] && awk -F'\t' -v u="$url" '$3 != u' "$recent"; } | head -n 50 >"$recent.tmp" &&
    mv -f "$recent.tmp" "$recent"
  # detached mpv, channel title, always on top, bottom right corner
  # shellcheck disable=SC2086 # $subs is a list of options
  setsid mpv $subs --title="$name" --ontop --force-window --autofit=500x280 --geometry=-15-110 "$url" >/dev/null 2>&1 &
}

fav_add() { touch "$favs"; grep -qxF "$1" "$favs" || printf '%s\n' "$1" >>"$favs"; }
# list_del FILE LINE: drop the channel (matched by its URL) from FILE.
list_del() {
  [ -f "$1" ] || return
  url="$(printf '%s' "$2" | cut -f3)"
  awk -F'\t' -v u="$url" '$3 != u' "$1" >"$1.tmp" && mv -f "$1.tmp" "$1"
}

# Called back by fzf's key bindings.
case "$1" in
--play) play "$2" "$3"; exit ;;
--fav-add) fav_add "$2"; exit ;;
--del) list_del "$2" "$3"; exit ;;
--build) build_collections; exit ;;
--list) [ -f "$2" ] && clean <"$2"; exit ;;
--list-all) find -L "$mydir" -maxdepth 1 -name '*.csv' ! -name favorites.csv ! -name recent.csv -exec cat {} + |
  clean | awk -F'\t' '!seen[$3]++'; exit ;;
esac

export FZF_DEFAULT_OPTS="-e -i --info=default --layout=reverse --scroll-off=5 --tiebreak=index --bind 'home:first,end:last,tab:down,shift-tab:up,ctrl-k:preview-page-up,ctrl-j:preview-page-down,ctrl-y:preview-up,ctrl-e:preview-down,ctrl-/:change-preview-window(hidden|)'"

# pick <list-mode> <file-or-empty> <title>: play channels from a list
pick() {
  if [ "$1" = all ]; then src="$self --list-all"; else src="$self --list '$2'"; fi
  [ "$1" = all ] || [ -s "$2" ] || {
    case "$3" in
    favorites) echo "No favorites yet: press ctrl-f on a channel in any list." ;;
    recent) echo "Nothing watched yet." ;;
    *) echo "Empty list: run update-main first." ;;
    esac
    sleep 2; return; }
  # ctrl-x removes from the list on screen when it is favorites or recent,
  # and from favorites anywhere else.
  case "$3" in
  favorites) del="$favs" what="favorites" ;;
  recent) del="$recent" what="recent" ;;
  *) del="$favs" what="favorites" ;;
  esac
  sh -c "$src" | fzf --delimiter='\t' --with-nth=1,2 --no-clear \
    --prompt="ipwebtv ($3) >>> " \
    --header="enter: play · ctrl-f: add to favorites · ctrl-x: remove from $what · esc: back" \
    --bind "enter:execute-silent($self --play {} '$3')" \
    --bind "ctrl-f:execute-silent($self --fav-add {})+change-header(added to favorites · enter: play · esc: back)" \
    --bind "ctrl-x:execute-silent($self --del '$del' {})+reload($src)"
}

mylist() {
  cat <<EOF
favorites| -- your favorite channels (ctrl-f in any list adds one)
recent| -- recently watched
turkish| -- Turkish channels
english| -- picked English channels for study (learner, documentary, science)
news| -- big world news channels (English)
sports| -- best sports channels (Turkish first)
search-all| -- search every downloaded list at once
channels| -- browse one list
update| -- download fresh channel lists
EOF
}

updatelist() {
  cat <<EOF
main| -- the lists behind turkish / english / news / sports [recommended]
extra| -- also topic lists for channels: news, documentary, sports, TR/UK/US...
clean| -- remove old country / language lists no menu uses
EOF
}

while :; do
  selected="$(mylist | column -s '|' -t | fzf --prompt="ipwebtv: " | cut -d ' ' -f1)"
  [ -z "$selected" ] && exit
  mkdir -p "$mydir"
  case $selected in
  favorites) pick file "$favs" favorites ;;
  recent) pick file "$recent" recent ;;
  turkish | english | news | sports)
    [ -s "$coll/$selected.csv" ] || build_collections >/dev/null
    pick file "$coll/$selected.csv" "$selected"
    ;;
  search-all) pick all "" all ;;
  channels)
    list="$(find -L "$mydir" -name '*.csv' ! -name favorites.csv ! -name recent.csv | sort |
      fzf -d / --with-nth -1 --prompt="ipwebtv >>> pick a list: " --preview 'cat {}')"
    [ -n "$list" ] && pick file "$list" "$(basename "$list" .csv)"
    ;;
  update)
    which="$(updatelist | column -s '|' -t | fzf --prompt="ipwebtv >>> update: " | cut -d ' ' -f1)"
    case $which in
    main) refresh_main; convert2csv; build_collections ;;
    extra) refresh_main; refresh_extra; convert2csv; build_collections ;;
    clean) prune_lists; sleep 2 ;;
    esac
    ;;
  esac
done
