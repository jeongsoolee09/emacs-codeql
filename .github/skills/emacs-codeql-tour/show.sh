#!/bin/bash
# The emacs-codeql tour.  Usage: show.sh [first-act]
TOUR=${TOUR:-/tmp/tour}
cd "$TOUR" && . ./lib.sh
FROM=${1:-1}
# the control panel key, and the key taking a directory as typed in the minibuffer (vertico or not)
PANEL=$(panel_key)
DIRKEY=$(dir_key)
rm -f "$TOUR/issues"
# the settings changed for the show come back at its end (see `setting' and `mode_off')
trap restore EXIT
trap 'exit 130' INT TERM

# the x-ray act edits Functions.ql; start each show from the pristine query
cp "$TOUR/pristine/Functions.ql" "$TOUR/pack/Functions.ql"

if [ "$FROM" -le 1 ]; then
log "act 1"
cap "Act 1 of 6" "A query buffer and its control panel" \
  "The query buffers of a pack share a query server and a database," \
  "set up once from any of them. Let's open the first query of the tour."
pause 4
open_file "pack/Injection.ql"
say "Injection.ql is a path problem: a taint-tracking configuration, from request data" \
    "to the command of child_process.exec or the path of fs.readFileSync."
pause 5
say "$PANEL opens the control panel. It shows the server and database of this buffer:" \
    "nothing yet."
keys "$PANEL" "$PANEL  control panel"; pause 4
say "s starts a query server. Its options are a transient of their own." \
    "Defaults are fine, so s again."
keys "s" "s  server options"; pause 3
keys "s" "s  start"
waitfor '(buffer-local-value (quote codeql--query-server) (get-buffer "Injection.ql"))' 90
pause 2
say "Now the database: d registers one. It's the CodeQL database of a small Express app."
keys "$PANEL" "$PANEL"; pause 2
keys "d" "d  register a database"; pause 1
typ "../db"; pause 1
keys "$DIRKEY" "$DIRKEY  take the directory as typed"
waitfor '(buffer-local-value (quote codeql--active-database) (get-buffer "Injection.ql"))' 60
pause 2
say "The panel now shows the server and the database."
keys "$PANEL" "$PANEL"; pause 4
keys "C-g" "C-g"; pause 1
fi

if [ "$FROM" -le 2 ]; then
log "act 2"
cap "Act 2 of 6" "Path problems" \
  "Queries run with the command map on C-c C-q: r runs the query."
pause 3
keys "C-c C-q r" "C-c C-q r  run the query"
waitfor '(tour-buffer "codeql-org-results:Injection")' 180
pause 2
say "Results are an org buffer: each alert, with its paths from source to sink." \
    "Three alerts: ping's host, the config file name, and run's cmd, through cmd.trim()."
pause 7
say "Point on a step of a path, M-x codeql-results-path-graph draws its paths as a graph." \
    "Let's find the cmd.trim() step."
E '(tour-select "codeql-org-results:Injection")' >/dev/null
keys "/" "/  search"; typ "cmd.trim"; keys "RET"; pause 2
keys "M-x" "M-x codeql-results-path-graph"; typ "codeql-results-path-graph"; keys "RET"
waitfor '(tour-buffer "codeql-graph: paths")' 60
pause 2
say "A text diagram, drawn like undo-tree. The selected node x is the step at point," \
    "and its source is shown beside it, highlighted."
pause 6
say "j and k walk the path. The source follows the selection, without leaving the graph."
keys "j" "j  down the path"; pause 2
keys "j" "j"; pause 2
keys "k" "k  back the way we came"; pause 2
keys "j j j" "j j j  down to the sink"; pause 3
say "Predecessors and successors are listed under the diagram. q closes it."
pause 3
keys "q" "q  quit the graph"; pause 1
fi

if [ "$FROM" -le 3 ]; then
log "act 3"
cap "Act 3 of 6" "Tables: pages, sort, filter, columns" \
  "Expressions.ql lists every expression of the app: 291 rows." \
  "It's in the same pack as Injection.ql, so it shares its server and database."
pause 4
open_file "$TOUR/pack/Expressions.ql"
keys "$PANEL" "$PANEL  shared, nothing to set up"; pause 4
keys "C-g" "C-g"
keys "C-c C-q r" "C-c C-q r  run the query"
waitfor '(tour-buffer "codeql-org-results:Expressions")' 180
pause 2
say "Large tables come a page at a time. The header line tells the page, the order," \
    "and the keys. C-c C-n turns the page."
pause 5
keys "C-c C-n" "C-c C-n  next page"; pause 3
keys "C-c C-p" "C-c C-p  previous page"; pause 2
say "C-c C-s sorts the whole result set, not just the page, like ORDER BY:" \
    "by kind, then by line, descending."
keys "C-c C-s" "C-c C-s  sort"; pause 2
typ "kind, line desc"; pause 1; keys "RET"; pause 5
say "C-c C-w adds a condition, like WHERE. Regexps with ~ and !~," \
    "numbers and strings with = != < <= > >=. Only calls..."
keys "C-c C-w" "C-c C-w  filter"; pause 1
typ "kind"; keys "RET"; pause 1
typ "~"; keys "RET"; pause 1
typ "Call"; pause 1; keys "RET"; pause 4
say "...and only in server.js. Conditions add up."
keys "C-c C-w" "C-c C-w  filter"; pause 1
typ "file"; keys "RET"; pause 1
typ "="; keys "RET"; pause 1
typ "server.js"; pause 1; keys "RET"; pause 4
say "C-c C-v chooses the columns and their order, like SELECT." \
    "Filters may still use the hidden ones."
keys "C-c C-v" "C-c C-v  columns"; pause 1
typ "line, text"; pause 1; keys "RET"; pause 5
say "The footer records the sort, filter and columns. C-c C-k goes back to all of it."
pause 3
keys "C-c C-k" "C-c C-k  reset"; pause 3
fi

if [ "$FROM" -le 4 ]; then
log "act 4"
cap "Act 4 of 6" "The source archive: CFG and AST graphs" \
  "C-c C-q f opens a file of the database's source archive."
E '(tour-select "^Expressions.ql$")' >/dev/null
pause 3
keys "C-c C-q f" "C-c C-q f  source archive file"; pause 1
typ "flow.js"; keys "RET"; pause 2
echoed "source archive (read-only)" "The echo area says what this buffer is: a read-only file of the source archive," \
    "and the keys that ask the database about it."
pause 7
say "M-x codeql-view-cfg shows the control flow graph of the function at point." \
    "JavaScript ships no printCfg query, so emacs-codeql brings its own."
keys "g g" "g g  top of the file"; keys "/" "/"; typ "function sumTo"; keys "RET"; pause 1
keys "M-x" "M-x codeql-view-cfg"; typ "codeql-view-cfg"; keys "RET"
waitfor '(tour-buffer "codeql-graph: print-cfg")' 120
pause 3
say "Branches run side by side, loops point back up (^ i). s searches the labels..."
pause 4
keys "s" "s  search node labels"; typ "guard"; keys "RET"; pause 3
say "...l and h move to the node beside, here the other branch of the loop's guard."
keys "l" "l  the false branch"; pause 3
keys "h" "h  the true branch"; pause 2
say "TAB collapses what only this node leads to: the loop body folds into it."
keys "TAB" "TAB  collapse"; pause 4
keys "TAB" "TAB  expand"; pause 2
keys "q" "q"; pause 1
say "M-x codeql-view-ast-graph draws the AST of the file the same way, one part per function."
E '(tour-select "^flow.js$")' >/dev/null
keys "M-x" "M-x codeql-view-ast-graph"; typ "codeql-view-ast-graph"; keys "RET"
waitfor '(tour-buffer "codeql-graph: ast")' 120
pause 4
say "It follows point in the source: moving in flow.js selects the innermost node at point."
E '(tour-select "^flow.js$")' >/dev/null
keys "j" "j  in flow.js"; pause 2
keys "w" "w"; pause 2
keys "w w" "w w"; pause 2
keys "j w" "j w"; pause 3
fi

if [ "$FROM" -le 5 ]; then
log "act 5"
cap "Act 5 of 6" "Query X-Ray: Compiler Explorer for CodeQL" \
  "C-c C-q x shows what a query compiles to: its DIL and RA, in columns beside it."
pause 2
keys "C-x 1" "C-x 1"
open_file "$TOUR/pack/Functions.ql"
pause 2
say "Functions.ql: a predicate, a class with two member predicates, a helper and a select." \
    "Compiling takes a few seconds."
keys "C-c C-q x" "C-c C-q x  x-ray"
waitfor '(tour-xray-compiled-p)' 120
pause 2
say "Each definition and its code share a color. Only the query's code is shown," \
    "not the libraries': 5 of 527 RA blocks. isAppFile was inlined, and says so."
pause 8
say "Point on a definition lights up its code in every column."
keys "/" "/"; typ "statements()"; keys "RET"; pause 4
keys "/" "/"; typ "describe"; keys "RET"; pause 4
say "r (p with evil) runs the query. Each block then ends with its time and rows," \
    "and each RA step shows its tuple count."
E '(tour-select "Functions.ql/RA")' >/dev/null
keys "p" "p  run"
waitfor '(tour-xray-costed-p)' 180
pause 6
say "Let's change the query: busy now means more than one call. Saving compiles again," \
    "and the blocks whose code changed are marked ~ changed."
# a config saving visited files by itself (auto-save-visited-mode) would save the edits
# away before they are shown unsaved
if holds '(bound-and-true-p auto-save-visited-mode)'; then
  mode_off auto-save-visited-mode
  pause 4
  say "Your config saves visited files every few seconds (auto-save-visited-mode)." \
      "It's off until the end of the show, so unsaved edits stay unsaved."
fi
E '(tour-select "^Functions.ql$")' >/dev/null
keys "/" "/"; typ "> 0"; keys "RET"
keys "w" "w"; keys "r 1" "r 1  > 1"; pause 1
say "Until it's saved, the columns show the old code, and the header line says so:" \
    "modified, and C-x C-s compiles it."
pause 6
keys "C-x C-s" "C-x C-s  save"
pause 3
waitfor '(string-match-p "changed" (tour-xray-header "RA"))' 120
say "The costs are still those of the run before the save. The header line says that too:" \
    "a run before the last save, and r runs it again."
pause 7
say "Run it again: every block, and every RA step that made other tuples," \
    "tells what it was in the run before."
E '(tour-select "Functions.ql/RA")' >/dev/null
keys "p" "p  run again"
waitfor '(string-match-p "was\\|baseline" (tour-xray-header "RA"))' 90
E '(tour-select "Functions.ql/RA")' >/dev/null
pause 7
say "] h and [ h go through the steps by the tuples they make, the most first." \
    "In the DIL there are none: the echo area says where they are, and how to get there."
E '(tour-select "Functions.ql/DIL")' >/dev/null
keys "] h" "] h  in the DIL"; pause 1
echoed "counts are in the RA" "] h and [ h go through the steps by the tuples they make, the most first." \
    "In the DIL there are none: the echo area says where they are, and how to get there."
pause 5
keys "TAB" "TAB  over to the RA"; pause 2
E '(tour-select "Functions.ql/RA")' >/dev/null
keys "] h" "] h"; pause 3
keys "] h" "] h"; pause 3
say "H lists the hotspots of the run: blowups, peaks and times, beside the run before."
keys "H" "H  hotspots"; pause 7
say "A warm run reads from the cache. P clears it and runs cold, B pins that run" \
    "as the baseline the later runs compare with."
E '(tour-select "Functions.ql/RA")' >/dev/null
keys "P" "P  run cold"
pause 3
waitfor '(string-match-p "cold" (tour-xray-header "RA"))' 90
E '(tour-select "Functions.ql/RA")' >/dev/null
echoed "^Cleared the evaluation cache" "The echo area names the database whose cache P cleared."
pause 6
keys "B" "B  pin as baseline"; pause 4
keys "p" "p  a warm run, against the baseline"
pause 3
waitfor '(string-match-p "baseline" (tour-xray-header "RA"))' 90
E '(tour-select "Functions.ql/RA")' >/dev/null
pause 6
say "q closes the x-ray, and the query is back."
keys "q" "q  close"; pause 3
fi

if [ "$FROM" -le 6 ]; then
log "act 6"
cap "Act 6 of 6" "Saying why" \
  "When something doesn't happen, or goes wrong, emacs-codeql says why, and what to do next."
mode_off auto-save-visited-mode
ready Functions.ql
pause 4
say "Say you'd rather save by hand: runs ask first (codeql--run-query-always-save is nil)." \
    "Edit the query, and don't save it."
setting codeql--run-query-always-save nil
keys "g g" "g g"; keys "/" "/"; typ "> [0-9]"; keys "RET"
keys "w" "w"; keys "r 9" "r 9  > 9"; pause 2
say "Quick eval reads the saved file at the positions of the buffer, which now differ." \
    "So it refuses, and says how to fix it."
keys "C-c C-q e" "C-c C-q e  quick eval"; pause 2
keys "n" "n  don't save"; pause 1
echoed "Not quick evaluating" "Quick eval reads the saved file at the positions of the buffer, which now differ." \
    "So it refuses, and says how to fix it."
pause 7
say "A full run goes ahead, and says it runs the saved query, without the edit."
E '(tour-select "^Functions.ql$")' >/dev/null
keys "C-c C-q r" "C-c C-q r  run"; pause 2
keys "n" "n  don't save"; pause 1
echoed "^Running the saved query" "A full run goes ahead, and says it runs the saved query, without the edit."
pause 8
E '(tour-select "^Functions.ql$")' >/dev/null
keys "u" "u  undo the edit"; pause 2
say "And if the query server dies, the echo area says how it ended, its last words" \
    "on stderr and where they are, and what starts a new one."
pause 4
kill_server Functions.ql
echoed "^Query server .* was killed" "And if the query server dies, the echo area says how it ended, its last words" \
    "on stderr and where they are, and what starts a new one."
pause 10
say "The control panel shows no server and no database. s s starts a server..."
E '(tour-select "^Functions.ql$")' >/dev/null
keys "$PANEL" "$PANEL  control panel"; pause 5
keys "s" "s  server options"; pause 1
keys "s" "s  start"
waitfor '(buffer-local-value (quote codeql--active-database) (get-buffer "Functions.ql"))' 90
say "...which registers the pack's last database again, and says so."
pause 5
keys "$PANEL" "$PANEL  back in business"; pause 5
keys "C-g" "C-g"; pause 1
restore
cap "Fin" "That's the tour" \
  "Control panel, path graphs, table operations, CFG and AST graphs, the x-ray," \
  "and a package that says why. Keep the guesswork out of CodeQL development." \
  "See how your query works right in front of you. Thanks for watching!"
log "done"
fi
if [ -s "$TOUR/issues" ]; then echo "issues:"; sed 's/^/  /' "$TOUR/issues"; exit 1; fi
echo "no issues"
