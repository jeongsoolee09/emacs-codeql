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
echoed() { # regexp lines...: narrate, then the last message matching regexp
  local re="$1" args=""; shift; for l in "$@"; do args="$args \"$(q "$l")\""; done
  E "(tour-echo \"$(q "$re")\"$args)" >/dev/null; }
waitkeys() { for i in $(seq 1 ${1:-120}); do [ "$(E '(if (tour-busy-p) 1 0)' 5)" = "0" ] && return 0; sleep 0.5; done; echo "keys stuck"; }
keys() { # keys label [gap]
  E "(tour-keys \"$(q "$1")\" ${2:+\"$(q "$2")\"} ${3:-})" >/dev/null; waitkeys; }
typ() { E "(tour-type \"$(q "$1")\" ${2:+\"$(q "$2")\"})" >/dev/null; waitkeys; }
waitfor() { # form [secs]
  for i in $(seq 1 $(( ${2:-60} * 2 ))); do r=$(E "(if (ignore-errors $1) 1 0)" 5); [ "$r" = "1" ] && return 0; sleep 0.5; done; echo "timeout: $1"; return 1; }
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
