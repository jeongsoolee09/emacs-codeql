---
name: emacs-codeql-tour
description: Give the user a live, narrated guided tour (demo) of emacs-codeql features in a separate playground Emacs, typing real keys with on-screen captions. Use when the user asks for a demo, tour, walkthrough or showcase of emacs-codeql, or wants to watch features in action (e.g. after a port or before merging).
---

# emacs-codeql guided tour

A self-playing demo: a second Emacs (the user's own config plus the build under test) shows a
caption window at the top, and every step is **typed as real key events** into it, with the
keys shown on the caption's last line. The user is the audience; you are the presenter.

Everything lives in this skill directory and is copied to a playground (`$TOUR`, default
`/tmp/tour`, which macOS purges after a few days, so always run `setup.sh` first).
The commands below use `$TOUR`: start with `export TOUR=${TOUR:-/tmp/tour}` in your shell.

| File | Role |
|------|------|
| `setup.sh [REF]` | builds `$TOUR`: sources, CodeQL JS database, query pack, byte-compiled build of emacs-codeql (`FORK`, default the repository holding this skill; its working tree, or git `REF`), `overlay.el`. Load path of the dependencies: `EMACS_LP`, default from `~/.emacs.d/straight/build` or `~/.emacs.d/elpa`. The Emacs: `EMACS_APP` (an `Emacs.app` or a binary), default the first GUI Emacs found; recorded in `$TOUR/emacs-bin`, and `$TOUR/bin` gets an `emacs` running it (for the batch compile), plus `timeout`/`emacsclient` when the system lacks them |
| `start.sh` | (re)starts the tour Emacs fresh (server `ecql-tour`, state in `$TOUR/state`, pristine queries), with the Emacs that `setup.sh` recorded |
| `show.sh [ACT]` | plays the show from act ACT (1–6) to the end, logging `[time] act N` |
| `news.sh` | a short show (about 4 minutes) of what's new: the changes of the latest fixpoint loop, each with the echo area's words mirrored in the caption (`echoed`). Rewrite it for the next batch of changes |
| `lib.sh` | shell helpers: `E` (emacsclient eval), `cap`, `say`, `keys`, `typ`, `echoed`, `waitfor`, `shot`, `front`; puts `$TOUR/bin` first on `PATH` |
| `tour.el` | caption side window and the key feeder (`tour-keys`, `tour-type`, `tour-busy-p`, `tour-select`, `tour-xray-header`, …) |
| `playground/` | `src/` (small Express app: server.js, routes.js, flow.js), `pack/` (Injection.ql path problem, Expressions.ql ~291-row table, Functions.ql x-ray subject), `README.org` |

## The acts

1. **Control panel** — open Injection.ql, the control panel on `codeql-transient-binding` (read from the tour Emacs; `C-c C-d` by default), `s s` start server, `d` register `../db` (`M-RET` under vertico to take the directory as typed, else `RET`).
2. **Path problems** — `C-c C-q r`, results; `/cmd.trim`, `M-x codeql-results-path-graph`; `j j k j j j` with follow-source; `q`.
3. **Tables** — Expressions.ql shares the pack's server and database; pages `C-c C-n/C-p`; sort `kind, line desc`; filters `kind ~ Call`, `file = server.js`; columns `line, text`; reset `C-c C-k`.
4. **CFG/AST** — `C-c C-q f flow.js`, `g g /function sumTo`, `M-x codeql-view-cfg`; `s guard`, `l`/`h`, `TAB` collapse/expand; `M-x codeql-view-ast-graph` following point in the source.
5. **Query X-Ray** — Functions.ql, `C-c C-q x`; point lights up definitions; `p` run (costs, tuple counts); edit `> 0` → `> 1`, save (`~ changed`); run again (`was`); `]h`; `H` hotspots; `P` cold; `B` baseline; warm run against `baseline`; `q`. Along the way, the header line's `modified` and stale-costs notes, `]h` in the DIL saying the counts are in the RA, and the database `P` cleared.
6. **Saying why** — with `codeql--run-query-always-save` nil and an unsaved edit: quick eval `C-c C-q e` refuses and says why, a full run says it runs the saved query; `u`. The query server is killed: the echo area says how it ended and what's next; `s s` and `d` start over.

## How to present

1. `export TOUR=${TOUR:-/tmp/tour}`, then `bash .github/skills/emacs-codeql-tour/setup.sh` from the repository root (optionally a REF such as a feature branch), then `$TOUR/start.sh`.
2. **Rehearse first** without fanfare: `$TOUR/show.sh > $TOUR/dry.log 2>&1` (about 9 minutes; run the tool with a long `initial_wait`). Then check:
   - the log has no `timeout:` or `keys stuck` lines;
   - `*Messages*` has no unexpected errors: `E '(with-current-buffer "*Messages*" (buffer-string))'`;
   - spot screenshots with `shot NAME` and view `$TOUR/NAME.png`.
   A few `user-error`s from harmless moves are acceptable, but say so in the report.
3. Tell the user, in the chat, that the show starts now, that it takes about 9 minutes, that the window is titled "emacs-codeql — a guided tour", and to keep **hands off the keyboard** (keys typed by the user mix into the show).
4. `$TOUR/start.sh && sleep 6 && (. $TOUR/lib.sh; front) && sleep 4 && $TOUR/show.sh > $TOUR/show.log 2>&1` (fresh Emacs for the real show, after the rehearsal changed state).
   Replaying single acts (`show.sh 4`) in an Emacs that already ran the show works, but the baseline pinned by `B` stays, so the header then says `baseline` where a fresh show says `was`.
5. Afterwards: report what was shown, per act, plus anything odd (check `*Messages*` again). Leave the tour Emacs running for the user to explore. Mention how to replay: `$TOUR/start.sh`, then `$TOUR/show.sh [act]`.

When the user points out something odd in the show, find out whether it is the script (fix `show.sh`/captions in **this skill directory** and re-run `setup.sh`) or a real package bug (fix it on its own branch with a test, per the usual workflow, and patch the tour build).

## Extending the show

- The show demonstrates the package's direction: "Keep the guesswork out of CodeQL development. See how your query works right in front of you." (README, "Direction"). Build each act around a question a query writer would otherwise guess at, and show the answer appearing beside the query or the source.
- Add steps with `cap ACT TITLE LINES…` (new act) or `say LINES…` (narration), `echoed REGEXP LINES…` (narration, then the last `*Messages*` line matching REGEXP, as the echo area said it; `user-error`s there start with `user-error: `), `keys "KBD" "label"` (a `kbd` string; the label shows on the caption), `typ "text"` (typed into the minibuffer or buffer), `pause N`, and `waitfor 'ELISP' SECS` for async work (query runs, compiles).
- Keys go to the **selected window**: use `E '(tour-select "regexp")'` before typing into a specific buffer. Anchor the regexp (`"^flow.js$"`): graph buffers are named after their file, like `*codeql-graph: ast-flow.js*`. Running a query selects its results window, so re-select the x-ray column afterwards.
- Keep the captions **accurate to current behavior**. For example, the query buffers of a pack *share* one query server and database; don't say each buffer has its own.
- Search from a known position (`g g` first). `overlay.el` turns save-place off, but a buffer still open from an earlier act keeps its point.
- Prefer `find-file` with an absolute path (`$TOUR/pack/X.ql`) unless the selected buffer is known to be in `pack/`. Otherwise the file is created in the wrong directory.
- Captions must be one line per string; keep them short. Avoid `!` inside double quotes in shell commands (history expansion silently drops the command).

## Environment notes

- The tour Emacs is a GUI Emacs with the user's full config. Set `EMACS_APP` and rerun `setup.sh` when it picks the wrong one (the build is compiled by that same Emacs).
- `timeout` is GNU coreutils, which stock macOS lacks: `setup.sh` links `gtimeout` or writes a small Perl stand-in into `$TOUR/bin`.
- The show types **evil** keys (normal state: `j`, `w`, `g g`, `/`, `r 1`, `] h`), so it needs evil-mode on in that config; `start.sh` warns when it's off. The control panel key and the minibuffer key for directories are read from the config.
- The scripts are macOS-specific in places: `front` and `shot` use `osascript`, `screencapture` and `sips`.
- `overlay.el` deliberately skips `ql-tree-sitter.el`. Its `tsc` module in `~/.emacs.d/straight` may be built for another architecture, and loading it aborts the overlay before the server starts. The symptom is `start.sh` saying "not up".
- `overlay.el` bypasses `codeql--search-paths-from-codeql-config`: a `--search-path` in `~/.config/codeql/config` that doesn't exist makes opening any query error. Remove that advice once the package tolerates missing paths.
- `front` raises the tour Emacs via `osascript`. Listing windows through System Events needs assistive access, which the terminal may not have, so check the screen with `screencapture` (`shot`).
- First x-ray compile is ~16 s; the first cold run after server start ~15 s; `waitfor` timeouts allow for that.
- Kill a stuck tour Emacs by its PID (`$TOUR/emacs.pid`), and its `java` children by PID, never by name.
