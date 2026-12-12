#!/bin/bash
# setup.sh: (re)create the fixpoint playground in /tmp/cfg-pg from this skill.
# Overwrites the harness files there (not db/, state/ or the logs in /tmp/fp).
#   FORK       the emacs-codeql checkout to test (default: the repository holding this skill)
#   EMACS_LP   load path flags for batch compiling (default: from straight.el or package.el)
#   EMACS_APP  the GUI Emacs (an Emacs.app or a binary; default: the first one found)
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
P=/tmp/cfg-pg
FORK=${FORK:-$(git -C "$HERE" rev-parse --show-toplevel)}
mkdir -p $P /tmp/live-build /tmp/fp
cp -R "$HERE/harness/." $P/
chmod +x $P/*.sh $P/demo/*.sh
echo "$FORK" > $P/fork

# the dependencies of emacs-codeql and ob-codeql, from straight.el or package.el
deps_lp() {
  d=${EMACS_DIR:-$HOME/.emacs.d}
  for p in org-ql dash s ts ov peg org-super-agenda f ht compat transient llama magit-section taxy taxy-magit-section cond-let; do
    if [ -d "$d/straight/build/$p" ]; then printf -- ' -L %s' "$d/straight/build/$p"
    else for e in "$d"/elpa/"$p"-[0-9]*; do [ -d "$e" ] && printf -- ' -L %s' "$e"; done; fi
  done
}
echo "${EMACS_LP:-$(deps_lp)}" > /tmp/orgql-lp

# the GUI Emacs for start.sh
emacs_bin() {
  if [ -n "$EMACS_APP" ]; then
    case "$EMACS_APP" in *.app|*.app/) echo "${EMACS_APP%/}/Contents/MacOS/Emacs" ;; *) echo "$EMACS_APP" ;; esac; return
  fi
  for a in /usr/local/Cellar/emacs-mac*/*/Emacs.app /opt/homebrew/Cellar/emacs-mac*/*/Emacs.app \
           /usr/local/opt/emacs-plus*/Emacs.app /opt/homebrew/opt/emacs-plus*/Emacs.app /Applications/Emacs.app; do
    [ -x "$a/Contents/MacOS/Emacs" ] && { echo "$a/Contents/MacOS/Emacs"; return; }
  done
  PATH=${PATH#"$P/bin:"} command -v emacs || true
}
EMACS_BIN=$(emacs_bin)
[ -n "$EMACS_BIN" ] || { echo "no Emacs found: set EMACS_APP to an Emacs.app or an Emacs binary"; exit 1; }
echo "$EMACS_BIN" > $P/emacs-bin

# $P/bin, first on the scripts' PATH: `emacs` (batch compiles) runs the same Emacs as the
# playground, and `timeout`/`emacsclient` are supplied when the system lacks them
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
    d=$(dirname "$2")
    for c in "$d/emacsclient" "$d/bin/emacsclient" "$d/../../../bin/emacsclient" ""; do [ -x "$c" ] && break; done
    if [ -n "$c" ]; then ln -s "$c" "$1/emacsclient"; else echo "WARNING: no emacsclient found"; fi
  fi
}
mkshims $P/bin "$EMACS_BIN"
echo "fork: $FORK"; echo "emacs: $EMACS_BIN"

(cd $P/pack && codeql pack install >/dev/null 2>&1) && echo "pack ok"
# macOS purges old files under /tmp one by one, which can leave a database without its dbscheme
if [ ! -f $P/db/codeql-database.yml ] || [ $P/src/flow.js -nt $P/db/codeql-database.yml ] ||
   ! ls $P/db/db-javascript/*.dbscheme >/dev/null 2>&1; then
  (cd $P && codeql database create db --language=javascript --source-root=src --overwrite -q >/dev/null 2>&1)
fi
grep -q "finalised: true" $P/db/codeql-database.yml && ls $P/db/db-javascript/*.dbscheme >/dev/null 2>&1 && echo "db ok"
echo "ready: cd $P/demo && ./all.sh 1"
