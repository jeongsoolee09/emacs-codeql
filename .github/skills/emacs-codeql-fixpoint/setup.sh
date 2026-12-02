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
  command -v emacs
}
emacs_bin > $P/emacs-bin
echo "fork: $FORK"; echo "emacs: $(cat $P/emacs-bin)"

(cd $P/pack && codeql pack install >/dev/null 2>&1) && echo "pack ok"
if [ ! -f $P/db/codeql-database.yml ] || [ $P/src/flow.js -nt $P/db/codeql-database.yml ]; then
  (cd $P && codeql database create db --language=javascript --source-root=src --overwrite -q >/dev/null 2>&1)
fi
grep -q "finalised: true" $P/db/codeql-database.yml && echo "db ok"
echo "ready: cd $P/demo && ./all.sh 1"
