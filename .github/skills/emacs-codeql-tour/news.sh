#!/bin/bash
# What's new: a short show of a batch of changes, played from a news file.
#   news.sh [-f] [NEWS] [FROM]   play NEWS (default: the latest) from part FROM (number or name)
#   news.sh -l                   list the news files and their parts
#   news.sh -n NAME [RANGE]      write news/DATE-NAME.sh in the skill, from news/TEMPLATE.sh,
#                                listing the commits of RANGE (default: main..HEAD of the fork)
# -f restarts the tour Emacs first, and raises it.  PACE=0.3 plays the pauses faster (rehearsal).
# The issues of the show (timeouts, stuck keys, missing echoes) are listed at the end; the
# exit status is 1 when there are any.
TOUR=${TOUR:-/tmp/tour}
cd "$TOUR" && . ./lib.sh
SKILL=$(cat "$TOUR/skill" 2>/dev/null)
FORK=$(cat "$TOUR/fork" 2>/dev/null)

news_files() { ls "$TOUR"/news/*.sh 2>/dev/null | grep -v '/TEMPLATE\.sh$' | sort; }
news_file() { # NAME, path or empty (the latest)
  if [ -z "$1" ]; then news_files | tail -1
  elif [ -f "$1" ]; then echo "$1"
  else news_files | grep -- "$1" | tail -1; fi; }

case "$1" in
  -l)
    for f in $(news_files); do
      (NEWS_PARTS=(); . "$f"; echo "$(basename "$f" .sh): $NEWS_TITLE"
       [ -n "$NEWS_COVERS" ] && echo "  covers: $NEWS_COVERS"
       i=1; for p in "${NEWS_PARTS[@]}"; do echo "  $i. $p"; i=$((i + 1)); done)
    done; exit 0 ;;
  -n)
    [ -n "$2" ] && [ -d "$SKILL/news" ] || { echo "usage: news.sh -n NAME [RANGE] (after setup.sh)"; exit 2; }
    out="$SKILL/news/$(date +%F)-$2.sh"; range=${3:-main..HEAD}
    [ -e "$out" ] && { echo "exists: $out"; exit 1; }
    { sed "s|@COVERS@|$range|" "$SKILL/news/TEMPLATE.sh" | sed '/^# @COMMITS@$/,$d'
      echo "# the commits of $range, to pick the parts from:"
      git -C "$FORK" log --reverse --format='#   %h %s' "$range"
      sed '1,/^# @COMMITS@$/d' "$SKILL/news/TEMPLATE.sh"; } > "$out"
    echo "wrote $out"; exit 0 ;;
esac

FRESH=
[ "$1" = "-f" ] && { FRESH=1; shift; }
NEWS=$(news_file "$1")
[ -n "$NEWS" ] || { echo "no news file ${1:+matching $1 }in $TOUR/news (setup.sh copies them)"; exit 2; }
NEWS_TITLE= NEWS_INTRO=() NEWS_FIN=() NEWS_PARTS=() NEWS_FRESH=
. "$NEWS"
PART_N=${#NEWS_PARTS[@]}
FROM=${2:-1}
if ! [[ "$FROM" =~ ^[0-9]+$ ]]; then
  for i in "${!NEWS_PARTS[@]}"; do [ "${NEWS_PARTS[$i]}" = "$FROM" ] && FROM=$((i + 1)); done
  [[ "$FROM" =~ ^[0-9]+$ ]] || { echo "no part $FROM in $NEWS: ${NEWS_PARTS[*]}"; exit 2; }
fi

if [ -n "$FRESH" ] || { [ -n "$NEWS_FRESH" ] && [ "$FROM" = 1 ]; }; then
  ./start.sh || exit 1
  sleep 5; front; sleep 3
fi

rm -f "$TOUR/issues"
trap restore EXIT
trap 'exit 130' INT TERM
# a part's caption: "What's new I of N" and its title
part() { local title="$1"; shift; cap "What's new $PART_I of $PART_N" "$title" "$@"; }

log "news $(basename "$NEWS" .sh)"
if [ "$FROM" = 1 ]; then
  cap "What's new" "$NEWS_TITLE" "${NEWS_INTRO[@]}"
  pause 6
fi
declare -F news_setup >/dev/null && news_setup
for ((PART_I = FROM; PART_I <= PART_N; PART_I++)); do
  name=${NEWS_PARTS[$((PART_I - 1))]}
  log "part $PART_I $name"
  "part_$name"
done
restore
cap "Fin" "What's new: $NEWS_TITLE" "${NEWS_FIN[@]}"
log "done"
if [ -s "$TOUR/issues" ]; then echo "issues:"; sed 's/^/  /' "$TOUR/issues"; exit 1; fi
echo "no issues"
