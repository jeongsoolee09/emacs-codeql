# shellcheck shell=bash
# What's new: the first customer's feedback, QL tests, pack commands and probing queries.

NEWS_TITLE="Feedback, tests, packs and probes"
NEWS_COVERS="main..news-1211"
NEWS_INTRO=("Our first customer, an agent debugging CodeQL for Rust, told us where it had to guess." \
            "Here's what changed because of it, plus QL tests, pack commands and flow probes.")
NEWS_FIN=("A server that says its memory and why it's stuck; failed runs explained beside the query;" \
          "flow explored from point; local flow for every language; QL tests and pack commands with" \
          "a report; and x-ray costs of earlier code. Keep the guesswork out of CodeQL development.")
NEWS_PARTS=(memory run-error stuck supersede explore local-flow confirm xray-runs ql-tests pack)
# part 1 shows a server starting
NEWS_FRESH=1

# the commits of main..news-1211, by branch:
#   server-memory      the memory a server starts with, stalls, evaluator errors, a stuck server
#   run-errors         a failed run's error beside the query, with what it likely means
#   quickeval-pack     C-u e quick evaluates with the model packs of a query pack
#   cache-lock-hint    a database locked by another process says which one
#   results-supersede  earlier results of a rerun say which buffer has the latest
#   partial-flow       codeql-explore-flow: where the flow from point stops
#   rust-cfg, probe-queries  CFG and local flow graphs for every language
#   graph-annotations  the graph header line shows the selected node's full label
#   results-confirm    a slow sort or filter waits for C-c C-y, without blocking Emacs
#   xray-runs          R shows the costs, and the code, of an earlier run
#   automation         hooks and callbacks for scripts driving Emacs
#   ql-tests           codeql-test-run and its report
#   pack-commands      codeql-pack: install, upgrade, align to a CLI version, ...

# the last message matching REGEXP, within SECS
said() { waitfor "(with-current-buffer (messages-buffer) (save-excursion (goto-char (point-max)) (re-search-backward \"$(q "$1")\" (max 1 (- (point-max) 6000)) t)))" "${2:-60}"; }
results_count() { E "(length (seq-filter (lambda (b) (string-prefix-p \"* codeql-org-results:$1 *\" (buffer-name b))) (buffer-list)))"; }

news_setup() {
  pristine Functions.ql
  pristine Injection.ql
  mode_off auto-save-visited-mode
  # an extensible predicate no model pack gives rows to
  cat > "$TOUR/pack/Models.ql" <<'EOF'
/**
 * @kind table
 */

import javascript

extensible predicate tourSinkModel(string name);

from DataFlow::CallNode call
where tourSinkModel(call.getCalleeName())
select call, call.getCalleeName()
EOF
  # one whose columns don't fit the data extensions of javascript-all
  sed 's/tourSinkModel/sinkModel/g' "$TOUR/pack/Models.ql" > "$TOUR/pack/Clash.ql"
  # a test pack, in a workspace with the query pack
  printf 'provide:\n  - "*/qlpack.yml"\n' > "$TOUR/codeql-workspace.yml"
  mkdir -p "$TOUR/tests/Functions"
  printf 'name: tour/tests\nversion: 0.0.1\ndependencies:\n  tour/queries: "*"\n  codeql/javascript-all: "*"\nextractor: javascript\n' \
    > "$TOUR/tests/qlpack.yml"
  printf 'function quiet() {\n  return 1;\n}\n\nfunction busy() {\n  quiet();\n  return quiet();\n}\n' \
    > "$TOUR/tests/Functions/test.js"
  echo Functions.ql > "$TOUR/tests/Functions/Functions.qlref"
  rm -rf "$TOUR/tests/Functions/Functions.expected" "$TOUR/tests/Functions/Functions.actual" \
    "$TOUR/tests/Functions/Functions.testproj"
  [ -f "$TOUR/tests/codeql-pack.lock.yml" ] || (cd "$TOUR/tests" && timeout 120 codeql_cli pack install >/dev/null 2>&1)
  # the pack part changes the dependencies: put them back at the end (saved under
  # other names, as a second qlpack.yml in the workspace would be a second pack)
  for f in qlpack.yml codeql-pack.lock.yml; do
    [ -f "$TOUR/pack/$f.saved" ] || cp "$TOUR/pack/$f" "$TOUR/pack/$f.saved"
    echo "(copy-file \"$TOUR/pack/$f.saved\" \"$TOUR/pack/$f\" t)" >> "$TOUR/restore"
  done
}

# the CLI that setup.sh found
codeql_cli() { if command -v codeql >/dev/null; then codeql "$@"; else gh codeql "$@"; fi; }

part_memory() {
  part "How much memory does the query server have?" \
    "Starting a server used to say only that it started. Now it says how much memory it has," \
    "and who chose it: the CLI, from the machine's memory, or codeql-query-server-ram."
  ready Injection.ql
  echoed "^Started query server, with" \
    "Starting a server used to say only that it started. Now it says how much memory it has," \
    "and who chose it: the CLI, from the machine's memory, or codeql-query-server-ram."
  pause 8
  say "And a run that stays on one step says so every 30 s: which step, for how long, and" \
    "whether the evaluator is evicting to disk, short of memory."
  pause 7
}

part_run-error() {
  part "Why did that run fail?" \
    "Models.ql uses an extensible predicate that no model pack in the run gives rows to." \
    "A failed run used to leave a line in the echo area, soon gone."
  ready Models.ql
  pause 3
  keys "C-c C-q r" "C-c C-q r  run Models.ql"
  waitfor '(tour-buffer "codeql-run-error:Models")' 120
  pause 2
  say "Now the whole error goes beside the query: what ran, on which database, when," \
    "and what it likely means, here a model pack missing from this pack's dependencies."
  pause 10
}

part_stuck() {
  part "Why is the run stuck?" \
    "Clash.ql's sinkModel has 1 column, javascript-all's data extensions have 4." \
    "The evaluator logs an error and waits forever. The stall message blamed nothing."
  ready Clash.ql
  pause 3
  keys "C-c C-q r" "C-c C-q r  run Clash.ql"
  said "reported an error while evaluating" 120
  echoed "reported an error while evaluating" \
    "Now the error the evaluator logged is said as soon as it's logged:"
  pause 9
  say "A cancel doesn't free the server from it, and later runs would queue behind it." \
    "Canceling says so..."
  keys "M-x" "M-x codeql-query-server-cancel-query"; typ "codeql-query-server-cancel-query"; keys "RET"
  pause 1
  echoed "^Query canceled, but" "A cancel doesn't free the server from it, and later runs would queue behind it." \
    "Canceling says so..."
  pause 8
  say "...and restarting it starts over, with the same options and database."
  keys "M-x" "M-x codeql-query-server-restart"; typ "codeql-query-server-restart"; keys "RET"; pause 1
  keys "RET" "RET  this buffer's server"
  said "^Registered: " 120
  pause 3
}

part_supersede() {
  part "Are these the latest results?" \
    "Run a query twice and there are two results buffers, alike. Which one is current?"
  ready Injection.ql
  local n; n=$(results_count Injection.ql)
  keys "C-c C-q r" "C-c C-q r  run"
  waitfor "(> (length (seq-filter (lambda (b) (string-prefix-p \"* codeql-org-results:Injection.ql *\" (buffer-name b))) (buffer-list))) $n)" 120
  pause 3
  E '(tour-select "^Injection.ql$")' >/dev/null
  keys "C-c C-q r" "C-c C-q r  run again"
  waitfor "(> (length (seq-filter (lambda (b) (string-prefix-p \"* codeql-org-results:Injection.ql *\" (buffer-name b))) (buffer-list))) $((n + 1)))" 120
  pause 3
  say "The new results take the window of the old ones. Back in the old buffer, the header" \
    "line says it's not the latest, and which buffer has the results since when."
  E '(switch-to-buffer (seq-find (lambda (b) (and (string-prefix-p "* codeql-org-results:Injection.ql *" (buffer-name b)) (buffer-local-value (quote codeql--results-superseded-by) b))) (buffer-list)))' >/dev/null
  pause 9
}

part_explore() {
  part "Where does the flow stop?" \
    "Injection.ql finds /ping, /config and /run, not /hello. Where does req.query.name go?" \
    "M-x codeql-explore-flow follows the query's flow from point, not from its sources."
  ready Injection.ql
  keys "C-c C-q f" "C-c C-q f  source archive file"; pause 1
  typ "server.js"; keys "RET"; pause 2
  keys "g g" "g g"; keys "/" "/"; typ "name))"; keys "RET"; pause 2
  keys "M-x" "M-x codeql-explore-flow"; typ "codeql-explore-flow"; keys "RET"
  said "^No flow from server.js" 120
  echoed "^No flow from server.js" \
    "From name alone, nothing flows: it's the name of a property. This used to say" \
    "\"No results\", then \"Where the flow stops\". Now it says why, and what to do:"
  pause 10
  say "Select the whole req.query.name and explore again."
  E '(tour-select "^server.js$")' >/dev/null
  keys "g g" "g g"; keys "/" "/"; typ "req.query.name"; keys "RET"
  keys "v t )" "v t )  select req.query.name"; pause 2
  keys "M-x" "M-x codeql-explore-flow"; typ "codeql-explore-flow"; keys "RET"
  waitfor '(tour-buffer "flow from server.js:17:18")' 120
  pause 2
  echoed "^Where the flow from" "Each result is a place where the flow stops, with the path from point to it:" \
    "into greet and back, then into res.send, which isn't a sink of Config."
  pause 10
  E '(tour-select "flow from server.js:17:18")' >/dev/null
  # the prefix key of this config (with evil, C-u may scroll)
  local uarg
  uarg=$(E '(with-current-buffer (window-buffer (selected-window)) (key-description (where-is-internal (quote universal-argument) nil t)))' | tr -d '"')
  say "$uarg M-x codeql-results-path-graph draws everywhere it goes, as one graph."
  keys "$uarg M-x" "$uarg M-x codeql-results-path-graph"; typ "codeql-results-path-graph"; keys "RET"
  waitfor '(tour-buffer "codeql-graph: paths")' 60
  pause 8
  keys "q" "q"; pause 1
}

part_local-flow() {
  part "What does local flow see?" \
    "The CFG viewer now works for every language CodeQL supports, and so does a new" \
    "local data flow graph: M-x codeql-view-local-flow, for the function at point."
  ready Injection.ql
  keys "C-c C-q f" "C-c C-q f  source archive file"; pause 1
  typ "flow.js"; keys "RET"; pause 2
  keys "g g" "g g"; keys "/" "/"; typ "function sumTo"; keys "RET"; pause 1
  keys "M-x" "M-x codeql-view-local-flow"; typ "codeql-view-local-flow"; keys "RET"
  waitfor '(tour-buffer "codeql-graph: local-flow")' 120
  pause 3
  say "Each node is a data flow node of sumTo; total flows round the loop and out." \
    "Labels are cut to fit, so the header line now shows the selected one in full."
  E '(tour-select "codeql-graph: local-flow")' >/dev/null
  pause 5
  keys "p" "p  predecessor"; pause 3
  keys "p" "p"; pause 3
  keys "q" "q"; pause 1
}

part_confirm() {
  part "Will this sort freeze Emacs?" \
    "Sorting a huge result set used to ask in the minibuffer, which blocks everything else," \
    "or just start. Here the threshold is 100 rows, for a 291-row table."
  setting codeql-results-large-threshold 100
  ready Expressions.ql
  keys "C-c C-q r" "C-c C-q r  run"
  waitfor '(tour-buffer "codeql-org-results:Expressions")' 120
  E '(tour-select "codeql-org-results:Expressions")' >/dev/null
  pause 2
  keys "C-c C-s" "C-c C-s  sort"; pause 1
  typ "kind"; keys "RET"; pause 1
  echoed "sorting them may take a while" "Now it waits, without a prompt: the echo area and the header line say what it" \
    "would cost and which key goes ahead. Emacs keeps serving everything else."
  pause 9
  keys "C-c C-y" "C-c C-y  go ahead"; pause 4
}

part_xray-runs() {
  part "Which run are these costs from?" \
    "The x-ray shows the costs of the latest run. R now picks another run," \
    "and shows the code that run compiled, not the file's."
  ready Functions.ql
  keys "C-x 1" "C-x 1"
  keys "C-c C-q x" "C-c C-q x  x-ray"
  waitfor '(tour-xray-compiled-p)' 120
  E '(tour-select "Functions.ql/RA")' >/dev/null
  keys "p" "p  run"
  waitfor '(tour-xray-costed-p)' 180
  pause 3
  say "Change busy to more than one call, save, and run again."
  E '(tour-select "^Functions.ql$")' >/dev/null
  keys "g g" "g g"; keys "/" "/"; typ "> 0"; keys "RET"
  keys "w" "w"; keys "r 1" "r 1  > 1"; pause 1
  keys "C-x C-s" "C-x C-s  save"
  waitfor '(string-match-p "changed" (tour-xray-header "RA"))' 120
  E '(tour-select "Functions.ql/RA")' >/dev/null
  keys "p" "p  run again"
  waitfor '(string-match-p "was\\|baseline" (tour-xray-header "RA"))' 90
  E '(tour-select "Functions.ql/RA")' >/dev/null
  pause 4
  say "R lists the runs, the latest first, and which code each ran. The earlier one..."
  keys "R" "R  choose a run"; pause 3
  keys "C-n" "C-n"; pause 2
  keys "RET" "RET  the run of the earlier code"
  pause 2
  echoed "^Showing the costs of the run at" "...shows its costs with the DIL and RA of the code it ran, and the header line" \
    "says it is not the file's code."
  pause 10
  keys "q" "q  close the x-ray"; pause 2
  pristine Functions.ql
}

part_ql-tests() {
  part "Does the query still do what it did?" \
    "QL tests used to mean a terminal: codeql test run, then reading a diff." \
    "C-c C-q u runs the tests of the query, here a .qlref in a test pack."
  ready Functions.ql
  E '(tour-select "^Functions.ql$")' >/dev/null
  keys "C-x 1" "C-x 1"
  keys "C-c C-q u" "C-c C-q u  run its tests"
  waitfor '(and (tour-buffer "codeql-tests: ") (with-current-buffer (tour-buffer "codeql-tests: ") (string-match-p "failed\\|passed" (buffer-string))))' 120
  pause 2
  say "The report says why each failing test fails: here, it has no .expected file yet," \
    "with the results it would have. a accepts them."
  pause 8
  E '(tour-select "codeql-tests: ")' >/dev/null
  keys "n" "n  the test"; keys "a" "a  accept"; pause 2
  echoed "^Accepted the results" "The report says why each failing test fails: here, it has no .expected file yet," \
    "with the results it would have. a accepts them."
  pause 5
  say "Now edit the query: busy means more than two calls. Save, and r runs the tests again."
  E '(tour-select "^Functions.ql$")' >/dev/null
  keys "g g" "g g"; keys "/" "/"; typ "> 0"; keys "RET"
  keys "w" "w"; keys "r 2" "r 2  > 2"; pause 1
  keys "C-x C-s" "C-x C-s  save"; pause 2
  E '(tour-select "codeql-tests: ")' >/dev/null
  keys "r" "r  run again"
  waitfor '(with-current-buffer (tour-buffer "codeql-tests: ") (string-match-p "^FAIL" (buffer-string)))' 120
  pause 2
  say "The diff says what the edit changed: busy, with 2 calls, is now quiet." \
    "e compares the files with ediff; a would accept the new results."
  pause 10
  pristine Functions.ql
}

part_pack() {
  part "Which libraries does this pack use?" \
    "The control panel's p is a menu of the codeql pack commands. Its header shows the" \
    "CLI, and each dependency with the version locked."
  ready Injection.ql
  E '(tour-select "^Injection.ql$")' >/dev/null
  keys "C-x 1" "C-x 1"
  local panel; panel=$(panel_key)
  keys "$panel" "$panel  control panel"; pause 2
  keys "p" "p  packs"; pause 6
  say "A routine chore: pin the dependencies to the versions released with a CLI." \
    "A reads them at the CLI's release tag of github/codeql, then upgrades. ~30 s."
  keys "A" "A  align to a CLI version"; pause 2
  keys "RET" "RET  the CLI in use"
  waitfor '(and (tour-buffer "codeql-pack: ") (with-current-buffer (tour-buffer "codeql-pack: ") (string-match-p "done in\\|failed" (buffer-string))))' 180
  pause 2
  say "The report says what it pinned, and how the manifest and the lock file changed," \
    "was → now. The query buffers of the pack resolve their libraries again."
  pause 12
}
