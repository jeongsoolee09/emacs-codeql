#!/bin/bash
# What's new from the guesswork fixpoint: emacs-codeql says why, and what to do next.
TOUR=${TOUR:-/tmp/tour}
cd "$TOUR" && . ./lib.sh
pause() { sleep "${1:-3}"; }
log() { echo "[$(date +%T)] $*"; }
PANEL=$(E 'codeql-transient-binding' | tr -d '"')
DIRKEY=$(E '(if (bound-and-true-p vertico-mode) "M-RET" "RET")' | tr -d '"')
cp "$TOUR/pristine/Functions.ql" "$TOUR/pack/Functions.ql"
# unsaved edits must stay unsaved during the show
AUTOSAVE=$(E '(and (bound-and-true-p auto-save-visited-mode) (progn (auto-save-visited-mode -1) t))')

log "part 1"
cap "What's new 1 of 5" "A quieter, clearer echo area" \
  "The latest fixpoint loop read every message emacs-codeql put in the echo area," \
  "asking of each: does it say why, and what to do next? Here's what changed."
pause 6
keys "C-x C-f" "C-x C-f  find-file"; typ "$TOUR/pack/Functions.ql"; keys "RET"; pause 2
say "Starting a server used to print its whole command line, and jsonrpc's request" \
    "bookkeeping. Now that's only with codeql-verbose-commands; it says it once."
keys "$PANEL" "$PANEL  control panel"; pause 2
keys "s" "s"; pause 1; keys "s" "s  start a query server"
waitfor '(buffer-local-value (quote codeql--query-server) (get-buffer "Functions.ql"))' 90
pause 1
echoed "^Start" "Starting a server used to print its whole command line, and jsonrpc's request" \
    "bookkeeping. Now that's only with codeql-verbose-commands; it says it once."
pause 6
keys "$PANEL" "$PANEL"; pause 1
keys "d" "d  register a database"; pause 1
typ "../db"; pause 1; keys "$DIRKEY" "$DIRKEY"
waitfor '(buffer-local-value (quote codeql--active-database) (get-buffer "Functions.ql"))' 60
pause 2
say "A file of the source archive now says what it is, and what you can ask about it."
keys "C-c C-q f" "C-c C-q f  source archive file"; pause 1
typ "flow.js"; keys "RET"; pause 2
echoed "source archive (read-only)" "A file of the source archive now says what it is, and what you can ask about it."
pause 8
keys "C-x b" "C-x b  back to the query"; typ "Functions.ql"; keys "RET"; pause 2

log "part 2"
cap "What's new 2 of 5" "Saying why nothing happened" \
  "In the x-ray, a key with nothing to do used to do nothing, silently."
keys "C-x 1" "C-x 1"
keys "C-c C-q x" "C-c C-q x  x-ray"
waitfor '(tour-xray-compiled-p)' 120
E '(tour-select "Functions.ql/RA")' >/dev/null
pause 3
say "No run yet, so no tuple counts to walk: ] h says so, and which key runs the query."
keys "] h" "] h  the step making most tuples"; pause 1
echoed "^No counts" "No run yet, so no tuple counts to walk: ] h says so, and which key runs the query."
pause 7
say "Same for the hotspots of a query that never ran."
keys "H" "H  hotspots"; pause 1
echoed "No run of" "Same for the hotspots of a query that never ran."
pause 7
say "Now run it, and ] h goes through the steps."
E '(tour-select "Functions.ql/RA")' >/dev/null
keys "p" "p  run"
waitfor '(tour-xray-costed-p)' 180
E '(tour-select "Functions.ql/RA")' >/dev/null
pause 4
say "In the DIL there are no tuple counts. ] h there used to do nothing; now it says where" \
    "they are, and how to get there."
E '(tour-select "Functions.ql/DIL")' >/dev/null
keys "] h" "] h  in the DIL"; pause 1
echoed "counts are in the RA" "In the DIL there are no tuple counts. ] h there used to do nothing; now it says where" \
    "they are, and how to get there."
pause 7
keys "TAB" "TAB  over to the RA"; pause 2
keys "] h" "] h"; pause 3

log "part 3"
cap "What's new 3 of 5" "Which code do these costs belong to?" \
  "The x-ray header line now tells when the columns or the costs are behind the query."
E '(tour-select "^Functions.ql$")' >/dev/null
pause 4
keys "g g" "g g"; keys "/" "/"; typ "> 0"; keys "RET"
keys "w" "w"; keys "r 1" "r 1  > 1"; pause 2
say "Edited, not saved: the header line says modified, and which key compiles it."
pause 8
keys "C-x C-s" "C-x C-s  save"
waitfor '(string-match-p "changed" (tour-xray-header "RA"))' 120
pause 2
say "Compiled, but the costs are from the run before the save, of the old code." \
    "The header line says so, and that r runs it again."
pause 9
say "A cold run clears the cache first. That message used to be the server's" \
    "\"Purged everything.\" Now it names the database."
E '(tour-select "Functions.ql/RA")' >/dev/null
keys "P" "P  run cold"
waitfor '(string-match-p "cold" (tour-xray-header "RA"))' 90
E '(tour-select "Functions.ql/RA")' >/dev/null
echoed "^Cleared the evaluation cache" "A cold run clears the cache first. That message used to be the server's" \
    "\"Purged everything.\" Now it names the database. And the costs are current again."
pause 9
keys "q" "q  close the x-ray"; pause 2

log "part 4"
cap "What's new 4 of 5" "What exactly runs?" \
  "If you save by hand (codeql--run-query-always-save nil), runs ask first. Say no..."
E '(setq codeql--run-query-always-save nil)' >/dev/null
E '(tour-select "^Functions.ql$")' >/dev/null
keys "g g" "g g"; keys "/" "/"; typ "> 1"; keys "RET"
keys "w" "w"; keys "r 2" "r 2  > 2, unsaved"; pause 2
say "Quick eval runs the saved file at the buffer's positions, which no longer match." \
    "It used to evaluate whatever was there. Now it refuses, and says how to fix it."
keys "C-c C-q e" "C-c C-q e  quick eval"; pause 2
keys "n" "n  don't save"; pause 1
echoed "Not quick evaluating" "Quick eval runs the saved file at the buffer's positions, which no longer match." \
    "It used to evaluate whatever was there. Now it refuses, and says how to fix it."
pause 9
E '(tour-select "^Functions.ql$")' >/dev/null
say "A full run goes ahead, but says that it's the saved query, without the edit."
keys "C-c C-q r" "C-c C-q r  run"; pause 2
keys "n" "n  don't save"; pause 1
echoed "^Running the saved query" "A full run goes ahead, but says that it's the saved query, without the edit."
pause 8
E '(tour-select "^Functions.ql$")' >/dev/null
keys "u" "u  undo the edit"; pause 2
E '(setq codeql--run-query-always-save t)' >/dev/null

log "part 5"
cap "What's new 5 of 5" "When the query server dies" \
  "It used to vanish, with a jsonrpc warning at best. Let's kill it (signal 15)."
pause 5
E '(signal-process (jsonrpc--process (buffer-local-value (quote codeql--query-server) (get-buffer "Functions.ql"))) 15)' >/dev/null
waitfor '(null (buffer-local-value (quote codeql--query-server) (get-buffer "Functions.ql")))' 30
pause 1
echoed "^Query server .* was killed" "Now it says how the server ended, its last words on stderr and where they are," \
    "and which key starts a new one."
pause 12
say "Starting one registers the pack's last database again, and says so."
E '(tour-select "^Functions.ql$")' >/dev/null
keys "$PANEL" "$PANEL  control panel"; pause 4
keys "s" "s"; pause 1; keys "s" "s  start"
waitfor '(buffer-local-value (quote codeql--active-database) (get-buffer "Functions.ql"))' 90
pause 1
echoed "^Registering the last database" "Starting one registers the pack's last database again, and says so."
pause 7
[ "$AUTOSAVE" = "t" ] && E '(auto-save-visited-mode 1)' >/dev/null
cap "Fin" "What's new, in short" \
  "Fewer debugging traces; messages that say why nothing happened and what to press next;" \
  "a header line that tells when the x-ray is behind the query; honest quick eval; a crash" \
  "that explains itself. Keep the guesswork out of CodeQL development."
log "done"
