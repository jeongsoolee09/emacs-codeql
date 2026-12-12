#!/bin/bash
# Build the tour playground in $TOUR (default /tmp/tour).
#   setup.sh [REF]
# REF is a git ref of emacs-codeql to build; without one the working tree is built.
# Environment: FORK (the emacs-codeql checkout; default: the repository holding this skill),
# EMACS_LP (load path flags for batch compiling) and EMACS_APP (the Emacs to use, an Emacs.app
# or a binary; default: the first GUI Emacs found).
set -e
SKILL=$(cd "$(dirname "$0")" && pwd)
TOUR=${TOUR:-/tmp/tour}
FORK=${FORK:-$(git -C "$SKILL" rev-parse --show-toplevel)}
# the dependencies of emacs-codeql and ob-codeql, from straight.el or package.el
deps_lp() {
  d=${EMACS_DIR:-$HOME/.emacs.d}
  for p in org-ql dash s ts ov peg org-super-agenda f ht compat transient llama magit-section taxy taxy-magit-section cond-let; do
    if [ -d "$d/straight/build/$p" ]; then printf -- '-L %s ' "$d/straight/build/$p"
    else for e in "$d"/elpa/"$p"-[0-9]*; do [ -d "$e" ] && printf -- '-L %s ' "$e"; done; fi
  done
}
EMACS_LP=${EMACS_LP:-$(deps_lp)}

mkdir -p "$TOUR"
. "$SKILL/lib.sh"
EMACS_BIN=$(emacs_bin)
[ -n "$EMACS_BIN" ] || { echo "no Emacs found: set EMACS_APP to an Emacs.app or an Emacs binary"; exit 1; }
echo "$EMACS_BIN" > "$TOUR/emacs-bin"
mkshims "$TOUR/bin" "$EMACS_BIN"
echo "emacs: $EMACS_BIN"

cp "$SKILL"/tour.el "$SKILL"/show.sh "$SKILL"/news.sh "$SKILL"/lib.sh "$SKILL"/start.sh "$TOUR"/
chmod +x "$TOUR"/*.sh
rm -rf "$TOUR/news" && cp -rp "$SKILL"/news "$TOUR"/news
# for news.sh -n: where to write a news file, and the commits to list
echo "$SKILL" > "$TOUR/skill"
echo "$FORK" > "$TOUR/fork"
cp "$SKILL"/playground/README.org "$TOUR"/
rm -rf "$TOUR/src" "$TOUR/pristine" && cp -rp "$SKILL"/playground/src "$TOUR"/src
mkdir -p "$TOUR/pack" "$TOUR/pristine"
cp "$SKILL"/playground/pack/* "$TOUR"/pack/
cp "$SKILL"/playground/pack/*.ql "$TOUR"/pristine/

echo "== database"
# macOS purges old files under /tmp one by one, which can leave a database without its dbscheme
if [ ! -f "$TOUR/db/codeql-database.yml" ] || [ "$TOUR/src" -nt "$TOUR/db/codeql-database.yml" ] ||
   ! ls "$TOUR"/db/db-javascript/*.dbscheme >/dev/null 2>&1; then
  (cd "$TOUR" && codeql database create db --language=javascript --source-root=src --overwrite -q >/dev/null)
fi
grep -q "finalised: true" "$TOUR/db/codeql-database.yml" && echo "db ok"

echo "== pack"
(cd "$TOUR/pack" && codeql pack install >/dev/null 2>&1) && echo "pack ok"

echo "== build of emacs-codeql (${1:-working tree})"
rm -rf "$TOUR/build" && mkdir -p "$TOUR/build"
if [ -n "$1" ]; then
  git -C "$FORK" archive "$1" -- '*.el' bin queries | tar -x -C "$TOUR/build"
else
  cp "$FORK"/*.el "$TOUR/build"/ && cp -r "$FORK"/bin "$FORK"/queries "$TOUR/build"/
fi
(cd "$TOUR/build" && emacs -Q --batch -L . $EMACS_LP -f batch-byte-compile *.el 2>&1 | grep -c Warning || true) | sed 's/^/warnings: /'
ls "$TOUR"/build/emacs-codeql.elc >/dev/null && echo "build ok"

cat > "$TOUR/overlay.el" <<ELISP
;;; overlay.el --- load the tour build of emacs-codeql  -*- lexical-binding: t; -*-
(add-hook 'emacs-startup-hook
          (lambda ()
            (require 'server)
            (setq server-name "ecql-tour")
            (server-start)
            (setenv "TOUR" "$TOUR")
            (setq codeql-state-dir "$TOUR/state")
            (add-to-list 'load-path "$TOUR/build")
            ;; not ql-tree-sitter.el: it needs the tsc module, which may be built for another arch
            (dolist (f '("json-pointer" "ql-tree-sitter-builtin" "emacs-codeql" "ob-codeql"))
              (load (expand-file-name f "$TOUR/build") nil t))
            ;; a stale --search-path in ~/.config/codeql/config makes opening a query error
            (advice-add 'codeql--search-paths-from-codeql-config :override #'ignore)
            (setq codeql-graph-format "text")
            ;; save-place would restore point from earlier shows (and fill the user's places file)
            (setq save-place-file "$TOUR/state/places" save-place-alist nil save-place-loaded nil)
            (save-place-mode -1)
            (remove-hook 'find-file-hook #'save-place-find-file-hook)
            (load "$TOUR/tour.el" nil t)
            (tour-start-screen))
          90)
ELISP
echo "setup done: $TOUR"
