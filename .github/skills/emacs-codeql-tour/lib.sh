# shellcheck shell=bash
# helpers for the tour scripts; source it from $TOUR
TOUR=${TOUR:-/tmp/tour}
# $TOUR/bin (setup.sh): `emacs` is the tour's Emacs, plus `timeout`/`emacsclient` if the system lacks them
PATH=$TOUR/bin:$PATH
E() { timeout ${2:-30} emacsclient -s ecql-tour --eval "$1"; }
q() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
cap() { # act title lines...
  local act="$1" title="$2"; shift 2; local args=""
  for l in "$@"; do args="$args \"$(q "$l")\""; done
  E "(tour-caption \"$(q "$act")\" \"$(q "$title")\"$args)" >/dev/null; }
say() { local args=""; for l in "$@"; do args="$args \"$(q "$l")\""; done; E "(tour-say$args)" >/dev/null; }
# issues (timeouts, stuck keys, missing echoes) go to stdout and to $TOUR/issues
issue() { echo "$*"; echo "$*" >> "$TOUR/issues"; }
echoed() { # regexp lines...: narrate, then the last *Messages* line matching regexp
  local re="$1" args=""; shift; for l in "$@"; do args="$args \"$(q "$l")\""; done
  [ "$(E "(if (tour-echo \"$(q "$re")\"$args) 1 0)")" = "1" ] || issue "missing echo: $re"; }
waitkeys() { for i in $(seq 1 ${1:-120}); do [ "$(E '(if (tour-busy-p) 1 0)' 5)" = "0" ] && return 0; sleep 0.5; done; issue "keys stuck"; }
keys() { # keys label [gap]
  E "(tour-keys \"$(q "$1")\" ${2:+\"$(q "$2")\"} ${3:-})" >/dev/null; waitkeys; }
typ() { E "(tour-type \"$(q "$1")\" ${2:+\"$(q "$2")\"})" >/dev/null; waitkeys; }
holds() { [ "$(E "(if (ignore-errors $1) 1 0)" 5)" = "1" ]; }
until_() { # form [secs]: wait until form holds, quietly
  for i in $(seq 1 $(( ${2:-60} * 2 ))); do holds "$1" && return 0; sleep 0.5; done; return 1; }
waitfor() { until_ "$@" || { issue "timeout: $1"; return 1; }; }
# PACE scales the pauses: PACE=0.3 for a quick rehearsal
# (in the background, so that a TERM stops the show and runs its EXIT trap at once)
pause() { sleep "$(awk "BEGIN { print ${1:-3} * ${PACE:-1} }")" & wait $!; }
log() { echo "[$(date +%T)] $*"; }
open_file() { keys "C-x C-f" "C-x C-f  find-file"; typ "$1"; keys "RET"; pause 2; }
# the control panel key, and the key taking a directory as typed in the minibuffer
panel_key() { E 'codeql-transient-binding' | tr -d '"'; }
dir_key() { E '(if (bound-and-true-p vertico-mode) "M-RET" "RET")' | tr -d '"'; }

# settings of the tour Emacs changed for a show, put back by `restore` (an EXIT trap)
setting() { # VAR VALUE: set VAR (an elisp form for VALUE) until the end of the show
  local old; old=$(E "(prog1 (prin1-to-string (bound-and-true-p $1)) (setq $1 $2))")
  echo "(setq $1 (car (read-from-string $old)))" >> "$TOUR/restore"; }
mode_off() { # MODE: turn a global minor mode off until the end of the show
  [ "$(E "(and (bound-and-true-p $1) (progn ($1 -1) t))")" = "t" ] && echo "($1 1)" >> "$TOUR/restore"; true; }
restore() {
  [ -s "$TOUR/restore" ] && awk '{ a[NR] = $0 } END { for (i = NR; i > 0; i--) print a[i] }' "$TOUR/restore" |
    while read -r form; do E "$form" >/dev/null; done
  rm -f "$TOUR/restore"; }

# ready QUERY: QUERY (a .ql of $TOUR/pack) visited, with a query server and a database,
# set up through the control panel unless they already are
ready() {
  local buf; buf=$(basename "$1")
  E "(tour-select \"^$(q "$buf")\$\")" | grep -q t || open_file "$TOUR/pack/$buf"
  E "(tour-select \"^$(q "$buf")\$\")" >/dev/null
  local has="(buffer-local-value (quote codeql--query-server) (get-buffer \"$buf\"))"
  local db="(buffer-local-value (quote codeql--active-database) (get-buffer \"$buf\"))"
  holds "(and $has $db)" && return 0
  local panel; panel=$(panel_key)
  if ! holds "$has"; then
    keys "$panel" "$panel  control panel"; pause 1; keys "s" "s"; pause 1; keys "s" "s  start a query server"
    waitfor "$has" 90 || return 1
  fi
  # a new server of the pack registers its last database by itself
  until_ "$db" 5 && return 0
  keys "$panel" "$panel"; pause 1; keys "d" "d  register a database"; pause 1
  typ "../db"; pause 1; keys "$(dir_key)" "$(dir_key)"
  waitfor "$db" 60; }
pristine() { # QUERY: put back the playground's QUERY, and its buffer if visited
  cp "$TOUR/pristine/$1" "$TOUR/pack/$1"
  E "(when-let ((b (get-file-buffer \"$TOUR/pack/$(q "$1")\"))) (with-current-buffer b (revert-buffer t t)))" >/dev/null; }
kill_server() { # QUERY-BUFFER: kill its query server (SIGTERM), as if it crashed
  E "(signal-process (jsonrpc--process (buffer-local-value (quote codeql--query-server) (get-buffer \"$(q "$1")\"))) 15)" >/dev/null
  waitfor "(null (buffer-local-value (quote codeql--query-server) (get-buffer \"$(q "$1")\")))" 30; }
shot() { screencapture -x "$TOUR/${1:-shot}.png" && sips -Z 1400 "$TOUR/${1:-shot}.png" >/dev/null; }
front() { osascript -e 'tell application "System Events" to set frontmost of (first process whose unix id is '$(cat $TOUR/emacs.pid)') to true'; }

# setup.sh: the GUI Emacs: EMACS_APP (an Emacs.app or a binary), else the first one found
emacs_bin() {
  if [ -n "$EMACS_APP" ]; then
    case "$EMACS_APP" in *.app|*.app/) echo "${EMACS_APP%/}/Contents/MacOS/Emacs" ;; *) echo "$EMACS_APP" ;; esac; return
  fi
  for a in /usr/local/Cellar/emacs-mac*/*/Emacs.app /opt/homebrew/Cellar/emacs-mac*/*/Emacs.app \
           /usr/local/opt/emacs-plus*/Emacs.app /opt/homebrew/opt/emacs-plus*/Emacs.app /Applications/Emacs.app; do
    [ -x "$a/Contents/MacOS/Emacs" ] && { echo "$a/Contents/MacOS/Emacs"; return; }
  done
  PATH=${PATH#"$TOUR/bin:"} command -v emacs || true
}
mkshims() { # DIR EMACS
  mkdir -p "$1" && rm -f "$1/emacs" "$1/timeout" "$1/emacsclient"
  local p=${PATH#"$1:"}
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$2" > "$1/emacs" && chmod +x "$1/emacs"
  if ! PATH=$p command -v timeout >/dev/null; then
    if PATH=$p command -v gtimeout >/dev/null; then ln -s "$(PATH=$p command -v gtimeout)" "$1/timeout"
    else cat > "$1/timeout" <<'PERL'
#!/usr/bin/perl
# timeout SECS COMMAND...: a stand-in for GNU timeout (exit 124 when the time runs out)
my $s = shift; my $p = fork // die "fork: $!";
if (!$p) { exec @ARGV or exit 127 }
$SIG{ALRM} = sub { kill 'TERM', $p; exit 124 }; alarm $s;
waitpid $p, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
PERL
      chmod +x "$1/timeout"
    fi
  fi
  if ! PATH=$p command -v emacsclient >/dev/null; then
    # next to the binary, in Emacs.app/Contents/MacOS/bin, or in the bin/ beside a Homebrew Emacs.app
    local c d; d=$(dirname "$2")
    for c in "$d/emacsclient" "$d/bin/emacsclient" "$d/../../../bin/emacsclient" ""; do [ -x "$c" ] && break; done
    if [ -n "$c" ]; then ln -s "$c" "$1/emacsclient"; else echo "WARNING: no emacsclient found"; fi
  fi
}
