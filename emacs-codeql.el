;;; emacs-codeql.el --- codeql support for emacs -*- lexical-binding: t -*-

;; Author: Bas Alberts
;; Maintainer: Bas Alberts <bas@anti.computer>
;; Version: 0.2.1-pre
;; Package-Requires: ((emacs "27.1") (seq "2.23") (transient "0.3.7") (jsonrpc "1.0.14") (tree-sitter "0.18.0") (tree-sitter-langs "0.11.4") (tree-sitter-indent) (aggressive-indent) (eglot) (org))
;; Homepage: https://github.com/anticomputer/codeql.el
;; Keywords: dev

;; This file is not part of GNU Emacs

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Keep the guesswork out of CodeQL development.  See how your query
;; works right in front of you.
;;
;; This package is a very early version of modern CodeQL support for emacs.
;;
;; It operates three major components:
;;
;; ql-tree-sitter.el || ql-tree-sitter-builtin.el
;;
;; A tree-sitter based QL highlighting and indentation mode. It requires
;; emacs-tree-sitter, tree-sitter-langs, tree-sitter-indent, tree-sitter-hl
;; and aggressive-indent to function for the non-native tree-sitter support.
;;
;; If you are on emacs 29 and have compiled with tree-sitter support you
;; can alternatively use ql-tree-sitter-builtin.el which provides a native
;; tree-sitter ql mode for emacs 29 and above.
;;
;; emacs-codeql.el
;;
;; A utility layer that enhances ql-tree-sitter-mode with modern codeql
;; ide extension functionality. It requires transient and json-pointer
;; to function in a basic capacity but eglot is highly recommended.
;;
;; While ql-tree-sitter.el does function without emacs-codeql.el, the two
;; are assumed to operate in tandem and considered part of the same package.

;; For `emacs-codeql' configuration examples and advice:
;;
;; https://github.com/anticomputer/emacs-codeql

;;; Disclaimers

;; This package has not been tested with lsp-mode and earlier experiments
;; with lsp-mode and QL language support suggest a less than ideal experience
;; when compared with eglot based lsp support for QL.

;;; Acknowledgements

;; This package was heavily inspired by, and in some cases directly ported
;; from, Alvaro Muñoz's codeql.nvim (https://github.com/pwntester/codeql.nvim)
;; I'd like to thank him for dragging me into a continuous, yet good natured,
;; editor arms race. He solved most of the hard problems in lua, and a lot of
;; this package stands on the shoulders of his prior art.

;; A lot of the fundamental ideas behind this package were both inspired and
;; outlined by Esben Sparre Andreasen (https://github.com/esbena). Esben is
;; a CodeQL engineer and his deep QL knowledge and early work on emacs codeql
;; support was a big inspiration to revive this effort. While this package
;; no longer contains Esben's original major mode and org rendering, the very
;; first iteration was heavily drafted on top of his work, and his early
;; design ideas are very much carried forward in this implementation.

;; While I was writing this code I found myself doing an inordinate amount
;; of destructuring binds to chew through the various json objects. In search
;; of a cleaner solution, I came across https://github.com/syohex/emacs-json-pointer
;; which I've found to be infinitely useful for clear json object access in elisp.
;; Since it is not available on MELPA, we bundle it as part of this package.
;; All original copyright and licensing as designated by Shohei YOSHIDA applies,
;; and I'd like to thank them for their continued contributions across the elisp
;; ecosystem.

;;; Support

;; There is none. This package is wholly unsupported and is focused solely on
;; my own workflows and requirements for codeql use. However, if you find it
;; useful and do run into problems, do please file an issue :)

;;; Code:

;; part of emacs
(require 'jsonrpc)
(require 'cl-lib)
(require 'url-util)
(require 'url-parse)
;; org is only needed for results, diagnostics, AST and performance buffers,
;; and loading it takes a noticeable while, see `codeql--require-org'
(eval-when-compile
  (require 'org)
  (require 'ol)
  (require 'org-table)
  (require 'org-src))
(declare-function org-at-table-p "org")
(declare-function org-link-escape "ol")
(declare-function org-link-set-parameters "ol")
(declare-function org-link-unescape "ol")
(declare-function org-reveal "org")
(declare-function org-escape-code-in-string "org-src")
(declare-function org-cycle-hide-drawers "org-cycle")
(declare-function outline-hide-subtree "outline")
(declare-function treesit-ready-p "treesit")
(declare-function treesit-parser-list "treesit.c")
(declare-function treesit-node-at "treesit")
(declare-function treesit-node-parent "treesit.c")
(declare-function treesit-node-type "treesit.c")
(declare-function treesit-node-start "treesit.c")
(declare-function treesit-node-child "treesit.c")
(declare-function treesit-node-child-by-field-name "treesit.c")
(declare-function treesit-node-children "treesit.c")
(declare-function treesit-node-text "treesit.c")
(declare-function tree-sitter-node-at-pos "tree-sitter")
(declare-function tsc-get-parent "tsc")
(declare-function tsc-node-type "tsc")
(declare-function tsc-node-start-position "tsc")
(declare-function tsc-get-child-by-field "tsc")
(declare-function tsc-get-nth-named-child "tsc")
(require 'files)
(require 'project)
(require 'flymake)
(require 'pulse)

(defun codeql--require-org ()
  "Load the parts of org that results and other org buffers rely on."
  (require 'org)
  (require 'ol)
  (require 'org-table)
  (require 'org-src))

;; bundled
(require 'json-pointer)

;; not part of emacs
(require 'transient)

;;; place our artifacts if they don't exist yet (very hacky!)
(cond
 ;; emacs 29+
 ((and (>= emacs-major-version 29)
       (require 'treesit nil t)
       (treesit-available-p))
  (message "Attempting to use builtin tree-sitter support for emacs-codeql.")
  (unless (treesit-ready-p 'ql)
    (if (yes-or-no-p "tree-sitter ql support not found, install artifacts now?")
        (let ((treesit-language-source-alist
               '((ql . ("https://github.com/tree-sitter/tree-sitter-ql"
                        nil
                        nil
                        nil)))))
          (treesit-install-language-grammar 'ql))
      (error "emacs-codeql does not work without tree-sitter-langs support."))))
 ;; emacs 28-
 ((and (<= emacs-major-version 28)
       (require 'tree-sitter-langs nil t))
  (declare-function tree-sitter-langs--bin-dir "ext:tree-sitter-langs")
  (unless
      (member t
              (cl-map 'list
                      (lambda (f)
                        (file-exists-p (concat (tree-sitter-langs--bin-dir) f)))
                      '("/ql.dylib" "/ql.so")))
    (if (yes-or-no-p "tree-sitter-langs ql support not found, install artifacts now?")
        (let* ((arch (string-trim-right (shell-command-to-string "uname -m")))
               (sys (cond ((eq system-type 'gnu/linux) "linux")
                          ((eq system-type 'darwin) "darwin")
                          (t (error "Your platform is currently not supported."))))
               (cmd (format "cp %s/bin/%s/%s/ql.* %s"
                            (file-name-directory (or load-file-name (buffer-file-name)))
                            sys arch (tree-sitter-langs--bin-dir))))
          (message "Placing tree-sitter artifacts with %s" cmd)
          (cl-assert (eql 0 (shell-command cmd))))
      (error "emacs-codeql does not work without tree-sitter-langs support."))))
 ;; bail out if we can't figure out tree-sitter support
 (t (error "emacs-codeql is unable to determine tree-sitter support strategy ... aborting!")))

;; pick a tree-sitter
(if (and (fboundp 'treesit-ready-p) (treesit-ready-p 'ql))
    ;; use the built-in tree-sitter
    (require 'ql-tree-sitter-builtin)
  ;; fall back to the external tree-sitter support
  (require 'ql-tree-sitter))

;;; codeql-mode aliases for ql-tree-sitter-mode

(defun codeql--alias-variable (alias base)
  "Make ALIAS a variable alias of BASE.
A value that ALIAS was given before this package loaded carries over to
BASE: hook functions are added to it, other values replace its value."
  (when (and (boundp base)
             (eq (indirect-variable alias) alias)
             (not (eq alias (indirect-variable base))))
    (let ((bound (boundp alias))
          (value (and (boundp alias) (symbol-value alias))))
      (when bound
        (makunbound alias))
      (defvaralias alias base)
      (when bound
        (if (string-suffix-p "-hook" (symbol-name alias))
            (dolist (fn (reverse (if (functionp value) (list value) value)))
              (unless (eq fn t)
                (add-hook base fn)))
          (set-default base value))))))

(defalias 'codeql-mode 'ql-tree-sitter-mode
  "Major mode for editing CodeQL files.
An alias for `ql-tree-sitter-mode'.")

;; make (derived-mode-p 'codeql-mode) hold in CodeQL buffers
(when (and (fboundp 'derived-mode-add-parents)
           (not (memq 'codeql-mode (get 'ql-tree-sitter-mode
                                        'derived-mode-extra-parents))))
  (derived-mode-add-parents 'ql-tree-sitter-mode
                            (cons 'codeql-mode
                                  (get 'ql-tree-sitter-mode
                                       'derived-mode-extra-parents))))

(dolist (pair '((codeql-mode-map . ql-tree-sitter-mode-map)
                (codeql-mode-hook . ql-tree-sitter-mode-hook)
                (codeql-mode-abbrev-table . ql-tree-sitter-mode-abbrev-table)
                (codeql-mode-syntax-table . ql-tree-sitter-mode-syntax-table)
                (codeql-mode-syntax-table . ql-tree-sitter-mode--syntax-table)
                (codeql-mode-indent-offset . ql-tree-sitter-mode-indent-offset)
                (codeql-mode-indent-offset . ql-tree-sitter-indent-offset)))
  (codeql--alias-variable (car pair) (cdr pair)))

;;; global user configuration options

(defgroup emacs-codeql nil
  "Emacs CodeQL support configuration."
  :prefix "emacs-codeql"
  :group 'emacs-codeql)

(defcustom codeql-ast-sync-highlighting t
  "Enable fancy AST viewer synchronized highlighting.

Moving point in a source file highlights its node in the AST viewer, and
moving point in the AST viewer highlights the source of the node at point
with `codeql-follow-source-face'."
  :type 'boolean
  :group 'emacs-codeql)

(defface codeql-follow-source-face
  '((t :inherit highlight :extend nil))
  "Face of the source of the node selected in a viewer.

See `codeql-ast-sync-highlighting' and `codeql-graph-follow-source'."
  :group 'emacs-codeql)

(defcustom codeql-query-server-timeout most-positive-fixnum
  "Query server compile/run timeout in seconds.

Normally we do not timeout, since queries can be long running.
Users may cancel queries instead with `codeql-query-server-cancel-query'."
  :type 'integer
  :group 'emacs-codeql)

(defcustom codeql-transient-binding "C-c C-d"
  "The keybinding of the emacs-codeql control panel in QL buffers.

The control panel, `codeql-transient-query-server-interact', manages the
query server, database and settings of the buffer.  Queries are run with
the commands of `codeql-command-map' instead."
  :type 'key-sequence
  :group 'emacs-codeql)

(defcustom codeql-command-binding "C-c C-q"
  "The prefix key of `codeql-command-map' in QL buffers, or nil for none."
  :type '(choice (const :tag "None" nil) key-sequence)
  :group 'emacs-codeql)

(defcustom codeql-enable-xrefs t
  "Enable CodeQL xref support for database source archives."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-highlight-visited-location 'pulse
  "How to highlight the location a result link points to when it is visited.

`pulse' briefly flashes the location, `region' leaves it marked as the
active region, with point at its start, and nil doesn't highlight it."
  :type '(choice (const :tag "Flash the location" pulse)
                 (const :tag "Mark the location as the region" region)
                 (const :tag "Don't highlight" nil))
  :group 'emacs-codeql)

(defcustom codeql-pulse-delay 0.3
  "Seconds to wait before pulsing a visited location.

The wait starts once the location's window has been displayed, and gives
you time to find that window before the pulse fades out."
  :type 'number
  :group 'emacs-codeql)

(defcustom codeql-pulse-duration 1.0
  "Seconds that the pulse on a visited location takes to fade out."
  :type 'number
  :group 'emacs-codeql)

(defcustom codeql-xref-resolve-on-visit nil
  "Whether to resolve xrefs as soon as a source archive file is visited.

When nil, the definitions and references of a database source archive file
are resolved by running a query the first time they are looked up, e.g.
with \\[xref-find-definitions], and cached from then on.  When non-nil,
both are resolved in the background whenever a file is opened from a
results buffer for the first time."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-xref-timeout 120
  "Seconds to wait for the definitions or references of a file to resolve."
  :type 'number
  :group 'emacs-codeql)

(defcustom codeql-share-query-server 'project
  "Which QL buffers share a query server and database.

When `project', the default, QL buffers of the same project, on the same
host and with the same CodeQL CLI, use one query server, active database
and query history, much like eglot manages one language server per
project.  A server started in one of them is used by all others,
including ones opened later.  A project is a version controlled
directory tree, or else a CodeQL pack.

When t, all QL buffers on the same host and with the same CodeQL CLI
share one query server, whatever their project.

When nil, every QL buffer has its own query server and database, and you
can share them on demand with `codeql-query-server-inherit'.

Use `codeql-query-servers' to list, restart and shut down the running
query servers."
  :type '(choice (const :tag "Per project" project)
                 (const :tag "Across projects" t)
                 (const :tag "Per buffer" nil))
  :group 'emacs-codeql)

(defcustom codeql-query-server-autoshutdown nil
  "Whether to shut down a query server when no QL buffer uses it anymore.

When nil, the default, a query server keeps running, with its database
and query history, after the last QL buffer that used it is killed, as
with `eglot-autoshutdown'.  QL buffers of its project that are opened
later use it again, see `codeql-share-query-server'.  Shut it down with
`codeql-query-servers' or `codeql-query-server-shutdown'.

When non-nil, the query server is shut down with the last QL buffer that
uses it."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-query-server-default-args '("--threads=0" "--quiet" "--log-to-stderr")
  "Arguments that `codeql-query-server-start' starts a query server with."
  :type '(repeat string)
  :group 'emacs-codeql)

(defcustom codeql-remote-server-ready-timeout 60
  "Seconds to wait for a remote query or CLI server process to start."
  :type 'number
  :group 'emacs-codeql)

(defcustom codeql-enable-remote-xrefs t
  "Enable CodeQL xref support for database source archives in remote sessions."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-configure-eglot-lsp t
  "Use eglot for LSP support by default.

emacs-codeql requires eglot 20220326.2143 or newer from MELPA."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-verbose-commands nil
  "Be verbose about which commands we're running at any given time.
This also shows debugging traces, such as the ids of query server
requests and the roots of source archives."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-state-dir "~/.emacs-codeql"
  "Base directory for codeql emacs state maintenance.

It is important to keep this as a ~/relative path so that it will resolve both
in local and remote contexts to something that readily exists."
  :type 'directory
  :group 'emacs-codeql)

(defcustom codeql-database-history-file nil
  "The file that the databases registered in each project are kept in.

When nil, this is database-history.eld in `codeql-state-dir'.  The file
is always local, also for databases on remote hosts."
  :type '(choice (const :tag "In codeql-state-dir" nil) file)
  :group 'emacs-codeql)

(defcustom codeql-register-last-database t
  "Whether starting a query server registers the last database of the project.

The project is the one of the query buffer, see `codeql-database-history'."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-max-raw-results 200
  "The max amount of raw result tuples to render in an org-table.

Raw result sets that contain more tuples than this are paginated, with each
page holding at most this many tuples.  See `codeql-results-pagination-mode'."
  :type 'integer
  :group 'emacs-codeql)

(defcustom codeql-results-large-threshold 50000
  "The number of rows above which a result set counts as large.

Sorting a large result set with `codeql-results-sort' may take a while,
and filtering it with `codeql-results-filter' decodes all of its rows into
memory, so both ask for confirmation first.  When nil, never ask."
  :type '(choice (const :tag "Never ask" nil) integer)
  :group 'emacs-codeql)

(defcustom codeql-graph-format "svg"
  "The format that graph results are shown in.

Results of queries with `@kind graph', e.g. those of
`codeql-view-cfg', are shown in a `codeql-graph-mode' buffer.  As
\"svg\" or \"png\" they are rendered to an image by graphviz `dot',
where clicking a node visits its location.  As \"text\" they are drawn
as a text diagram in the style of `undo-tree-visualize', which is also
used when `dot' can't be found or the frame can't show images.  When
this is nil, the dot file itself is shown.
\\<codeql-graph-mode-map>\\[codeql-graph-cycle-format] in the graph buffer switches between these formats."
  :type '(choice (const :tag "SVG" "svg")
                 (const :tag "PNG" "png")
                 (const :tag "Text diagram" "text")
                 (const :tag "Show the dot file" nil))
  :group 'emacs-codeql)

(defcustom codeql-graph-follow-source t
  "Whether the source of the selected node of a text graph diagram is shown.

When non-nil, selecting a node of a text diagram, see
`codeql-graph-format', shows its location in another window, without
selecting it, and highlights it with `codeql-follow-source-face'."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-max-sarif-results 100
  "The max amount of problem or path-problem results to render at once.

Queries that report more results than this are paginated, with each page
holding at most this many results.  See `codeql-results-pagination-mode'."
  :type 'integer
  :group 'emacs-codeql)

(defcustom codeql-raw-results-style 'table
  "How new results buffers show the rows of raw results.

`table' shows them as an org table, `outline' shows each row as an org
heading of its own, whose properties hold its row number, location and
the value of each column, see `codeql-results-org-ql'.  The rows of
problem and path-problem results are always headings.  Use
`codeql-results-toggle-raw-style' to switch a results buffer."
  :type '(choice (const :tag "Org table" table)
                 (const :tag "Org headings" outline))
  :group 'emacs-codeql)

(defcustom codeql-results-diagnostics nil
  "Whether new results buffers show their locations as Flymake diagnostics.

When non-nil, `codeql-results-diagnostics-mode' is enabled in the results
buffers of queries, so that the locations they link to are underlined in
the database source files."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-evaluator-log t
  "Whether to write a structured evaluator log for each query run.

The log is kept next to the results of the run, and is what
`codeql-query-performance' summarizes.  Only supported by query-server2."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-performance-max-predicates 300
  "The max amount of predicates to list in a query performance buffer.

The slowest predicates are listed first."
  :type 'integer
  :group 'emacs-codeql)

(defcustom codeql-results-page-cache-size 50
  "The max amount of rendered result pages to keep per results buffer.

Revisiting a cached page skips decoding and org rendering.  Each cached page
holds up to `codeql-max-raw-results' rendered rows, or
`codeql-max-sarif-results' rendered problem results.  Set to 0 to disable
caching."
  :type 'integer
  :group 'emacs-codeql)

(defcustom codeql-use-cli-server t
  "Whether to run CodeQL CLI commands through a persistent CLI server.

When non-nil, commands such as `codeql bqrs decode' are sent to a long-running
`codeql execute cli-server' process, which avoids the JVM startup cost of
spawning a new CLI process for every command.  One server is kept per CLI and
project directory, and it is started on demand."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-use-gh-codeql-extension-when-available t
  "If emacs-codeql detects the presence of a codeql enabled gh cli, use it.

Detection happens once per host, see `codeql-clear-cli-cache'.

See https://github.com/github/gh-codeql for more information."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-query-server-events-buffer-size 2000000
  "The scrollback size for query server event buffers."
  :type 'integer
  :group 'emacs-codeql)

;; globals that the user normally shouldn't have to touch, but may

(defvar codeql-cli (executable-find "codeql")
  "Path to codeql-cli")

(defvar codeql-search-paths '()
  "codeql cli library search paths that require search precedence.

This provides you with search path precedence control and should not be used for
standard search path configurations.")

(defvar-local codeql-query-server nil
  "Which query-server type to use.

This is automatically resolved for the buffer local context since we may be
operating multiple codeql environments, both local and remote, concurrently.

Don't confuse this for codeql--query-server, which represents the active
query server rpc connection.")

;; internal variables and configurations

(defvar codeql--run-query-always-save t
  "Whether you always want to save prior to query evaluation.

Evaluation requires a synced position in the query file on disk, such that the
query server can grab the right contents.

This applies to both normal evaluation and quick evaluation.  When it is
nil and the query isn't saved, a quick evaluation is refused, and a run
runs the saved query.")

(defvar codeql--run-query-save-asked nil
  "Non-nil when the user was already asked to save the query for this run.")

(defvar codeql--query-server-max-ram nil
  "The max amount of RAM to use for query server evaluations.

Leave nil for default.")

;; we use buffer-local copies of these so we can play context dependent tricks
(defvar-local codeql--cli-buffer-local nil)
(defvar-local codeql--search-paths-buffer-local nil)
(defvar-local codeql--search-paths-pending nil
  "Non-nil while the library paths of the buffer are being resolved.")

(defun codeql--gh-codeql-cli-available-p ()
  (condition-case nil
      (eql 0 (with-temp-buffer
               (process-file "gh" nil `(,(current-buffer) nil) nil "codeql")))
    (error nil)))

(defvar codeql--cli-cache (make-hash-table :test #'equal)
  "The CodeQL CLI command of each host, see `codeql--cli-for-host'.")

(defun codeql-clear-cli-cache ()
  "Forget which CodeQL CLI command was picked for each host.

Use this after installing or removing the gh codeql extension, or the
CodeQL CLI of a remote host, so newly opened QL buffers pick again."
  (interactive)
  (clrhash codeql--cli-cache)
  (message "Cleared the CodeQL CLI cache."))

(defun codeql--cli-for-host ()
  "Return the CodeQL CLI command to use for `default-directory'.

Deciding involves running gh, and for remote hosts finding the CLI, so
the decision is cached per host, see `codeql-clear-cli-cache'."
  (let ((key (list (file-remote-p default-directory)
                   codeql-cli
                   codeql-use-gh-codeql-extension-when-available)))
    (or (gethash key codeql--cli-cache)
        (puthash key (codeql--cli-for-host-uncached) codeql--cli-cache))))

(defun codeql--cli-for-host-uncached ()
  "Return the CodeQL CLI command to use for `default-directory'."
  (cond
   ;; decide whether we want to use the gh cli to run our codeql commands
   ((and codeql-use-gh-codeql-extension-when-available
         (codeql--gh-codeql-cli-available-p))
    (when codeql-verbose-commands
      (message "Enabling gh cli codeql extension use."))
    (list (executable-find "gh" (file-remote-p default-directory)) "codeql"))
   ;; if we're in a remote context, make absolutely sure we know where the cli lives
   ((file-remote-p default-directory)
    (let ((remote-path
           (string-trim-right
            (or (executable-find "codeql" t)
                (expand-file-name
                 (read-file-name "Need remote path to codeql cli bin: "
                                 nil default-directory t))))))
      (message "Setting remote codeql cli path: %s" remote-path)
      (list (codeql--tramp-unwrap remote-path))))
   (t (list codeql-cli))))

(defun codeql--cli-buffer-local-as-string ()
  (mapconcat #'identity codeql--cli-buffer-local " "))

(defun codeql--search-paths-from-codeql-config ()
  "Grab search paths from the codeql cli configuration file."
  (let ((config-path "~/.config/codeql/config"))
    (when-let* ((config-file
                 (and (codeql--file-exists-p config-path)
                      (with-temp-buffer
                        (insert-file-contents
                         (codeql--tramp-wrap config-path))
                        (buffer-string))))
                (path-config
                 (when (string-match "^--search-path\\( +\\|=\\)\\(.*\\)" config-file)
                   (match-string 2 config-file))))
      (cl-loop with search-paths = (split-string path-config ":")
               for path in search-paths
               unless (codeql--file-exists-p path) do
               (error (format "Non-existing search path in configuration: %s" path))
               collect
               (let ((local-search-path
                      (codeql--tramp-unwrap
                       (expand-file-name (codeql--tramp-wrap path)))))
                 (message "Adding %s to search path from codeql cli config." local-search-path)
                 local-search-path)))))

(defun codeql--search-paths-from-emacs-config ()
  "Grab search paths from our emacs configuration."
  (cl-loop for path in codeql-search-paths
           unless (and path (codeql--file-exists-p path)) do
           (error (format "Non-existing search path in configuration: %s" path))
           collect (let ((local-search-path
                          (codeql--tramp-unwrap
                           (expand-file-name (codeql--tramp-wrap path)))))
                     (message "Adding %s to search path from emacs config." local-search-path)
                     local-search-path)))

(defun codeql--search-path ()
  "Return any currently configured codeql cli search paths."
  (mapconcat #'identity codeql--search-paths-buffer-local ":"))

;; project.el integration for eglot

(defun codeql--find-project-root (path)
  (or (locate-dominating-file path "qlpack.yml")
      (locate-dominating-file path "codeql-pack.yml")))

(defun project-codeql (dir)
  (let ((root (codeql--find-project-root dir)))
    (when root
      (list 'codeql root))))

(cl-defmethod project-root ((project (head codeql)))
  (nth 1 project))

(cl-defmethod project-external-roots ((project (head codeql)))
  codeql--search-paths-buffer-local)

(add-to-list 'project-find-functions #'project-codeql)

;; Eglot configuration

(when codeql-configure-eglot-lsp
  (require 'eglot)

  (defun codeql--lang-server-contact (_i)
    "Return the currently configured LSP server parameters."
    (cl-assert codeql--cli-buffer-local t)
    (let ((lsp-server-cmd
           (append codeql--cli-buffer-local
                   (list "execute" "language-server"
                         (format "--search-path=%s" (codeql--search-path))
                         "--check-errors" "ON_CHANGE"
                         "-q"))))
      (message "Using LSP server cmd: %s" lsp-server-cmd)
      lsp-server-cmd))

  ;; only configure eglot for codeql when we have the cli available in PATH
  (add-to-list 'eglot-server-programs
               `(ql-tree-sitter-mode . ,#'codeql--lang-server-contact))

  ;; hack to keep eglot project search spaces consistent on following xrefs
  (defvar codeql--eglot-override nil)

  (defun codeql-xref-location-marker (orig-fun &rest args)
    (cond ((eq major-mode 'ql-tree-sitter-mode)
           (let* ((codeql--eglot-override
                   (list default-directory
                         codeql--search-paths-buffer-local)))
             (apply orig-fun args)))
          (t (apply orig-fun args))))

  ;; this advice allows us to implement some special behavior when following
  ;; xrefs from the root of a codeql buffer
  (advice-add 'xref-location-marker :around #'codeql-xref-location-marker))

;; The language server watches **/*.{ql,qll,dbscheme}, which also matches
;; the lock file (.#Foo.ql) Emacs creates on the first change after a save.
;; Hearing about it makes the server drop the pending check of the edited
;; buffer, so the diagnostics of that edit never arrive and stale ones stay.

(declare-function eglot--major-modes "eglot")
(declare-function eglot-uri-to-path "eglot")

(defun codeql--lock-file-uri-p (uri)
  "Return non-nil if URI names an Emacs lock file.
Eglot resolves the lock file symlink, so URI can also be its dangling
target, which looks like USER@HOST.PID:BOOT-TIME."
  (let* ((path (eglot-uri-to-path uri))
         (name (file-name-nondirectory path)))
    (or (string-prefix-p ".#" name)
        (and (string-match-p "@.*\\.[0-9]+\\(?::[0-9]+\\)?\\'" name)
             (not (file-exists-p path))))))

(defun codeql--lsp-server-p (connection)
  "Return non-nil if CONNECTION is an eglot server for QL buffers."
  (and (featurep 'eglot)
       (object-of-class-p connection 'eglot-lsp-server)
       (memq 'ql-tree-sitter-mode
             (ignore-errors (eglot--major-modes connection)))))

(defun codeql--lsp-drop-lock-file-changes (orig-fun connection method
                                                    &optional params)
  "Keep lock file events out of watched file changes sent to QL servers."
  (if (and (eq method :workspace/didChangeWatchedFiles)
           (codeql--lsp-server-p connection))
      (let ((changes (seq-remove (lambda (change)
                                   (codeql--lock-file-uri-p (plist-get change :uri)))
                                 (plist-get params :changes))))
        (when changes
          (funcall orig-fun connection method
                   (plist-put (copy-sequence params) :changes (vconcat changes)))))
    (funcall orig-fun connection method params)))

(advice-add 'jsonrpc-notify :around #'codeql--lsp-drop-lock-file-changes)

(defun codeql--get-cli-version ()
  ;; used in setup for ql-tree-sitter-mode so we can not assert the mode here yet.
  (codeql--cli-command-to-string (list "version")))

(defvar codeql--inhibit-lsp nil
  "Non-nil to not start language servers for buffers set up meanwhile.")

(defvar-local codeql--lsp-inhibited nil
  "Non-nil if the buffer should not get a language server.")

(defun codeql--buffer-local-init-hook ()
  "Set up a codeql buffer context correctly."

  ;; remember this for when the search paths are resolved
  (setq codeql--lsp-inhibited codeql--inhibit-lsp)

  ;; decide between codeql-cli and the gh cli codeql extension
  (setq codeql--cli-buffer-local (copy-sequence (codeql--cli-for-host)))

  ;; ensure we have somewhere to store result data in both local and remote contexts
  (codeql--init-state-dirs)

  ;; ensure we were able to resolve _A_ path for the codeql cli local|remote execution
  (cl-assert codeql--cli-buffer-local t)

  ;; now that default-directory points where it should, resolve our search paths
  (if (and (boundp 'codeql--eglot-override) codeql--eglot-override)
      ;; this buffer is an xref follow from an already open project
      ;; so we just replicate the search path state of the existing project
      ;; which will prevent us from trying to start a bunch of different
      ;; language servers when navigating into xref'd qlpack roots
      (progn
        (message "Replicating search paths and project root from parent project.")
        (setq default-directory (car codeql--eglot-override))
        (setq codeql--search-paths-buffer-local (cadr codeql--eglot-override)))

    ;; this is the root of a new codeql project that we opened ourselves
    (setq default-directory
          (or (codeql--find-project-root (buffer-file-name))
              ;; if we can't find a project root, assume cwd is project root
              (file-name-directory (buffer-file-name))))

    (message "Resolving search paths from configuration.")
    (setq codeql--search-paths-buffer-local
          (append
           ;; emacs-codeql configs always have precedence
           (codeql--search-paths-from-emacs-config)
           ;; only add new paths that weren't already configured to prevent double-hits, this can be nil
           (cl-loop with config-paths = (codeql--search-paths-from-codeql-config)
                    for path in config-paths
                    unless (member path codeql-search-paths)
                    collect path)))

    (let ((query-path (codeql--tramp-unwrap
                       (expand-file-name
                        (codeql--tramp-wrap (buffer-file-name))))))
      (if (file-remote-p default-directory)
          (codeql--add-library-paths (codeql--resolve-library-paths query-path))
        ;; resolving takes a while, so let the buffer show up in the meantime
        (setq codeql--search-paths-pending t)
        (let ((buffer (current-buffer)))
          (codeql--cli-command-async
           (codeql--resolve-library-paths-args query-path)
           (lambda (json)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq codeql--search-paths-pending nil)
                 (codeql--add-library-paths (codeql--parse-library-paths json))
                 ;; out of the process filter, eglot may wait for the server
                 (run-at-time 0 nil #'codeql--lsp-start buffer t)))))))))

  ;; pick up a running query server of another QL buffer if we share them
  (codeql--query-server-adopt)

  (unless codeql--search-paths-pending
    (codeql--lsp-start (current-buffer))))

(defun codeql--add-library-paths (library-paths)
  "Add the vector LIBRARY-PATHS to the search paths of the buffer."
  ;; library paths should contain everything we need in terms of search paths
  (setq codeql--search-paths-buffer-local
        (append
         codeql--search-paths-buffer-local
         (cl-loop for library-path across library-paths
                  unless (member library-path codeql--search-paths-buffer-local)
                  collect library-path)))
  ;; dedupe and remove nil from search paths
  (setq codeql--search-paths-buffer-local
        (delq nil (delete-dups
                   codeql--search-paths-buffer-local))))

(defun codeql--await-search-paths ()
  "Wait until the search paths of the buffer are resolved."
  (let ((deadline (+ (float-time) 60)))
    (while (and codeql--search-paths-pending (< (float-time) deadline))
      (accept-process-output nil 0.05))))

(declare-function eglot--guess-contact "eglot")
(declare-function eglot--connect "eglot")
(declare-function eglot--maybe-activate-editing-mode "eglot")
(declare-function eglot--project "eglot")
(declare-function eglot-lsp-server-p "eglot")
(defvar eglot--managed-mode)
(defvar eglot-sync-connect)

(defun codeql--lsp-start (buffer &optional now)
  "Start the language server of BUFFER, now that its search paths are known.

This relies on our project.el integration to determine the workspace paths.
With NOW, connect right away and without waiting for the server, instead of
after the current command."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and codeql-configure-eglot-lsp
                 (not codeql--lsp-inhibited)
                 (or (and (file-remote-p (buffer-file-name))
                          (yes-or-no-p "[WARNING] Do you want to use LSP remotely? This can be very slow!"))
                     (not (file-remote-p (buffer-file-name)))))
        ;; turn eglot on if local or we really want it remote
        (if now
            (codeql--lsp-connect nil)
          (add-hook 'post-command-hook #'codeql--lsp-connect-after-command
                    'append t))))))

(defun codeql--lsp-connect-after-command ()
  "Connect the buffer to its language server, the way `eglot-ensure' does."
  (remove-hook 'post-command-hook #'codeql--lsp-connect-after-command t)
  (codeql--lsp-connect eglot-sync-connect))

(defun codeql--lsp-server-process-p (process modes project)
  "Return non-nil if PROCESS is a live eglot server for MODES in PROJECT.
This includes servers that are still initializing, which eglot only
registers for their project once they are up."
  (let ((server (process-get process 'jsonrpc-connection)))
    (and (process-live-p process)
         (eglot-lsp-server-p server)
         (equal (eglot--project server) project)
         (cl-intersection (eglot--major-modes server) modes))))

(defun codeql--lsp-connect (sync)
  "Connect the buffer to a language server, unless one is already on its way.
SYNC is used as `eglot-sync-connect'."
  (condition-case nil
      (progn
        ;; join a running server of the project
        (eglot--maybe-activate-editing-mode)
        (unless eglot--managed-mode
          (let ((contact (eglot--guess-contact)))
            ;; a starting server picks up all of its buffers once it is up
            (unless (cl-loop for process in (process-list)
                             thereis (codeql--lsp-server-process-p
                                      process (nth 0 contact) (nth 1 contact)))
              (let ((eglot-sync-connect sync))
                (apply #'eglot--connect contact))))))
    ;; no LSP for us due to error
    (error (message "Ignoring failed LSP initialization and plowing ahead!"))))

(defun codeql--eglot-ensure-skip-p ()
  "Return non-nil if `eglot-ensure' should leave the buffer to us.
We start the language server of CodeQL buffers ourselves once their
search paths are known, so an `eglot-ensure' from the major mode hook
would start a server without them, or a second one."
  (or codeql--inhibit-lsp
      codeql--lsp-inhibited
      (and codeql-configure-eglot-lsp
           buffer-file-name
           (derived-mode-p 'ql-tree-sitter-mode))))

(advice-add 'eglot-ensure :before-until #'codeql--eglot-ensure-skip-p)

(defun codeql--lsp-inhibited-p ()
  "Return non-nil if the buffer must not be managed by a language server.
Eglot manages the buffers of a project whose server is running, as they
are set up and once a server is up, see `codeql--inhibit-lsp'."
  codeql--lsp-inhibited)

(advice-add 'eglot--maybe-activate-editing-mode :before-until #'codeql--lsp-inhibited-p)

(defun codeql--maybe-buffer-local-init ()
  "Run `codeql--buffer-local-init-hook' in buffers that visit a file.
Other buffers in CodeQL mode, such as those org uses to fontify and
edit source blocks, only get the major mode."
  (when (buffer-file-name)
    (codeql--buffer-local-init-hook)))

;; add a hook that sets up all the things we need to be available in the buffer-local context
(remove-hook 'ql-tree-sitter-mode-hook #'codeql--buffer-local-init-hook)
(add-hook 'ql-tree-sitter-mode-hook #'codeql--maybe-buffer-local-init)

;; #+begin_src codeql finds codeql-mode by name, ql needs a mapping
(with-eval-after-load 'org-src
  (add-to-list 'org-src-lang-modes '("ql" . codeql)))

;; backup formatting utilities for when ql-tree-sitter is not available
(defun codeql-format (&optional min max)
  "Format a QL region, use when ql-tree-sitter + agressive-indent is not available."
  (interactive)
  (shell-command-on-region
   (or min (point-min))
   (or max (point-max))
   (format "%s query format --no-syntax-errors -- -"
           (codeql--cli-buffer-local-as-string))
   t t))

(defun codeql-format-region (min max)
  "Format the current CodeQL region if active, or entire buffer if not."
  (interactive "r")
  (codeql-format min max))

;;; storage / persistence

(defvar codeql-results-dir (concat codeql-state-dir "/results"))
(defvar codeql-tmp-dir (concat codeql-state-dir "/tmp"))

;; Eglot lsp-to-point routines that deal with utf-16 code points
;;
;; START LICENSING: https://github.com/joaotavora/eglot/blob/master/LICENSE

;;; deal with utf-16 code points for column calculations, modified from eglot
(defun codeql--lsp-abiding-column ()
  "Calculate current COLUMN as defined by the LSP spec."
  ;; codeql query server uses 1-based column values and utf-16 code points
  (/ (length
      (encode-coding-region
       (line-beginning-position)
       (min (point) (point-max)) 'utf-16 t))
     2))

;; note: this isn't the same as codeql-lsp-abiding column which is 1-based
(defun codeql--eglot-lsp-abiding-column (&optional lbp)
  "Calculate current COLUMN as defined by the LSP spec.
LBP defaults to `line-beginning-position'."
  (/ (- (length
         (encode-coding-region
          (or lbp (line-beginning-position))
          ;; Fix github#860
          (min (point) (point-max)) 'utf-16 t))
        2)
     2))

(cl-defmacro codeql--eglot--widening (&rest body)
  "Save excursion and restriction.  Widen.  Then run BODY." (declare (debug t))
  `(save-excursion (save-restriction (widen) ,@body)))

(defun codeql--eglot-move-to-lsp-abiding-column (column)
  "Move to COLUMN abiding by the LSP spec."
  (save-restriction
    (cl-loop
     with lbp = (line-beginning-position)
     initially
     (narrow-to-region lbp (line-end-position))
     (move-to-column column)
     for diff = (- column
                   (codeql--eglot-lsp-abiding-column lbp))
     until (zerop diff)
     do (condition-case eob-err
            (forward-char (/ (if (> diff 0) (1+ diff) (1- diff)) 2))
          (end-of-buffer (cl-return eob-err))))))

(defun codeql--eglot--lsp-position-to-point (pos-plist &optional marker)
  "Convert LSP position POS-PLIST to Emacs point.
If optional MARKER, return a marker instead"
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (forward-line (min most-positive-fixnum
                         (plist-get pos-plist :line)))
      (unless (eobp) ;; if line was excessive leave point at eob
        (let ((tab-width 1)
              (col (plist-get pos-plist :character)))
          (unless (wholenump col)
            (message "Caution: LSP server sent invalid character position %s. Using 0 instead."
                     col)
            (setq col 0))
          (codeql--eglot-move-to-lsp-abiding-column col)))
      (if marker (copy-marker (point-marker)) (point)))))

;; END LICENSING: https://github.com/joaotavora/eglot/blob/master/LICENSE

;; Helper functions to deal with tramp contexts

(defun codeql--tramp-wrap (file)
  "Wrap a tramp prefix onto file if in a remote context (if needed)."
  (cond ((file-remote-p file)
         file)
        ((file-remote-p default-directory)
         (let* ((v (tramp-dissect-file-name default-directory))
                (method (tramp-file-name-method v))
                (user (tramp-file-name-user v))
                (host (tramp-file-name-host v)))
           (format "/%s:%s%s:%s"
                   method
                   (if user (format "%s@" user) "")
                   host
                   file)))
        (t
         file)))

(defun codeql--tramp-unwrap (file)
  "Strip the tramp prefix from a file if it's a remote file."
  (cond
   ((file-remote-p file)
    (file-local-name file))
   (t
    file)))

(defun codeql--file-truename (file)
  (if (file-remote-p default-directory)
      (codeql--tramp-unwrap file)
    (file-truename file)))

(defun codeql--file-exists-p (file)
  (if (file-remote-p default-directory)
      (file-exists-p (codeql--tramp-wrap file))
    (file-exists-p (codeql--tramp-unwrap file))))

(defun codeql--init-state-dirs ()
  "Create our various storage directories if they do not exist yet."
  (mapcar (lambda (path)
            (unless (codeql--file-exists-p path)
              (mkdir (codeql--tramp-wrap path) t)))
          (list codeql-state-dir
                codeql-results-dir
                codeql-tmp-dir)))

(defun codeql-clear-state-dirs (clear-dirs)
  "Clear out storage directories."
  (interactive (list
                (yes-or-no-p
                 (format "Clear out %s and %s?"
                         codeql-results-dir
                         codeql-tmp-dir))))
  (when (and clear-dirs
             (codeql--file-exists-p codeql-results-dir)
             (codeql--file-exists-p codeql-tmp-dir))
    (when (not (directory-empty-p codeql-results-dir))
      (cl-assert (= 0 (shell-command (format  "rm -v %s/*" codeql-results-dir))) t))
    (when (not (directory-empty-p codeql-tmp-dir))
      (cl-assert (= 0 (shell-command (format "rm -v %s/*" codeql-tmp-dir)))))))

;;; Request and notification handling

(cl-defgeneric codeql--query-server-handle-request (_server method &rest params)
  "Handle SERVER's METHOD request with PARAMS."
  (message "handle request: %s %s" method params))

(cl-defgeneric codeql--query-server-handle-notification (_server _method &rest _params)
  "Handle SERVER's METHOD notification with PARAMS."
  (message "handle notification"))

(cl-defmethod codeql--query-server-handle-notification
  (_server (method (eql ql/progressUpdated)) &rest params)
  "Handle SERVER's ql/progressUpdated notification with PARAMS."
  ;;(message "%s %s" method params)
  (cl-destructuring-bind ((&key step maxStep message &allow-other-keys)) params
    (unless (string= message "")
      (message "[%s] step %s/%s -> %s" method step maxStep message))))

(cl-defmethod codeql--query-server-handle-request
  (_server (method (eql evaluation/queryCompleted)) &rest params)
  "Handle SERVER's evaluation/queryCompleted request with PARAMS."
  ;;(message "%s %s" method params)
  (cl-destructuring-bind ((&key
                           resultType
                           queryId
                           evaluationTime
                           message
                           &allow-other-keys))
      params
    (message "[%s] resultType %s evaluationTime %s"
             method resultType evaluationTime)
    (cond ((eql resultType 0)
           '())
          ((eql resultType 1)
           ;; oh the joys of function binding vs variable binding :P
           (if message
               (message message)
             (message "ERROR: Other")))
          ((eql resultType 2)
           (if message
               (message message)
             (message "ERROR: OOM")))
          ((eql resultType 3)
           (if message
               (message message)
             (message "ERROR: Timeout")))
          ((eql resultType 4)
           (if message
               (message message)
             (message "ERROR: Query was canceled"))))))

(defun codeql--query-server2-handle-message (&rest params)
  "Show and return the error of a query server result in PARAMS, or nil.
The server's own message is shown as is; without one, the message names
the kind of error and what to do about it."
  (cl-destructuring-bind ((&key resultType message &allow-other-keys)) params
    (unless (memql resultType '(0 nil))
      (message "%s"
               (or message
                   (pcase resultType
                     (1 "ERROR: the query server failed without saying why; its stderr may tell, see M-x codeql-query-servers")
                     (2 "ERROR: the query didn't compile")
                     (3 "ERROR: the evaluator ran out of memory; add e.g. --ram=8192 to `codeql-query-server-default-args' and restart the query server, or narrow the query")
                     (4 "ERROR: the query was canceled")
                     (5 "ERROR: the database's dbscheme doesn't match the QL libraries; upgrade the database or use matching library packs")
                     (6 "ERROR: no upgrade of the database's dbscheme to the QL libraries' was found; use library packs that match the database")
                     (_ (format "ERROR: the query server reported result type %s" resultType))))))))

;;; emacs-wide state tracking variables and functions

(defvar codeql--database-history 'unloaded
  "The databases registered in each project, see `codeql-database-history'.

A list of plists with the :path, :project and :language of a database, and
the :added and :used times of when it was first and last registered in
the project, most recently used first.  It is read from
`codeql-database-history-file' on first use.")

;; global caches for database source archive files defs/refs/ast
(defvar codeql--definitions-cache (make-hash-table :test #'equal))
(defvar codeql--references-cache (make-hash-table :test #'equal))
(defvar codeql--ast-cache (make-hash-table :test #'equal))

(defvar codeql--xref-pending (make-hash-table :test #'equal)
  "The (FILE . QUERY-NAME) keys of the xref queries that are running.")

(defvar codeql--ast-backwards-definitions (make-hash-table :test #'equal)
  "A hash table of src-filename -> ast-table.

Provides backwards references into the AST buffer from the source file.")

(defun codeql-clear-refs-defs-ast-cache ()
  "Clear global refs/defs/ast caches in case you need a clean slate."
  (interactive)
  (setq codeql--ast-backwards-definitions (make-hash-table :test #'equal))
  (setq codeql--definitions-cache (make-hash-table :test #'equal))
  (setq codeql--references-cache (make-hash-table :test #'equal))
  (setq codeql--ast-cache (make-hash-table :test #'equal))
  (setq codeql--xref-pending (make-hash-table :test #'equal))
  (message "Cleared refs/defs/ast caches."))

;; (defvar codeql--active-source-roots-with-buffers nil
;;   "A hash table of currently active archive source roots and their query buffers.")

(defvar codeql--active-datasets nil
  "A hash table of all registered databases across all sessions.")

(defun codeql--active-datasets-init ()
  (setq codeql--active-datasets (make-hash-table :test #'equal)))

(defun codeql--active-datasets-add (database-dataset buffer)
  (puthash database-dataset buffer codeql--active-datasets))

(defun codeql--active-datasets-del (database-dataset)
  (remhash database-dataset codeql--active-datasets))

(defun codeql--active-datasets-get (database-dataset)
  (gethash database-dataset codeql--active-datasets))

(codeql--active-datasets-init)

;;; buffer-local state tracking variables and functions

;; query server config state
(defvar-local codeql--path-problem-max-paths 10)

;; local connection state
(defvar-local codeql--query-server nil
  "CodeQL query server rpc connection.")

;; local database state
(defvar-local codeql--active-database nil)
(defvar-local codeql--active-database-language nil)
(defvar-local codeql--database-dataset-folder nil)
(defvar-local codeql--database-source-location-prefix nil)
(defvar-local codeql--database-source-archive-zip nil)
(defvar-local codeql--database-source-archive-root nil)
(defvar-local codeql--library-path nil)
(defvar-local codeql--dbscheme nil)

;; this expects to run inside a query buffer-local context
(defun codeql--reset-database-state ()
  "Clear out all the buffer-local database state."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode))
  (setq codeql--active-database nil)
  (setq codeql--active-database-language nil)
  (setq codeql--database-dataset-folder nil)
  (setq codeql--database-source-location-prefix nil)
  (setq codeql--database-source-archive-root nil)
  (setq codeql--database-source-archive-zip nil))

;; local query id state
(defvar-local codeql--query-server-client-id 0)
(defvar-local codeql--query-server-progress-id 0)
(defvar-local codeql--query-server-evaluate-id 0)

;; local query history
(defvar-local codeql--completed-query-history nil)

(defvar codeql--shared-state-variables
  '(codeql--query-server
    codeql-query-server
    codeql--active-database
    codeql--active-database-language
    codeql--database-dataset-folder
    codeql--database-source-location-prefix
    codeql--database-source-archive-zip
    codeql--database-source-archive-root
    codeql--completed-query-history)
  "Buffer-local state that QL buffers sharing a query server have in common.")

(defun codeql--ql-buffers ()
  "Return all live QL buffers."
  (seq-filter (lambda (buffer)
                (eq (buffer-local-value 'major-mode buffer) 'ql-tree-sitter-mode))
              (buffer-list)))

(defun codeql--query-server-buffers (server &optional except)
  "Return the QL buffers that use query SERVER connection, other than EXCEPT."
  (and server
       (seq-filter (lambda (buffer)
                     (and (not (eq buffer except))
                          (eq (buffer-local-value 'codeql--query-server buffer) server)))
                   (codeql--ql-buffers))))

(defun codeql--query-server-host-key ()
  "Return what QL buffers need in common to use the same query server at all."
  (list (file-remote-p default-directory) codeql--cli-buffer-local))

(defun codeql--query-server-project ()
  "Return the project that the query server of the current buffer belongs to."
  (codeql--database-history-project))

(defun codeql--query-server-share-key ()
  "Return what QL buffers need in common to share a query server automatically.

This depends on `codeql-share-query-server'."
  (append (codeql--query-server-host-key)
          (when (eq codeql-share-query-server 'project)
            (list (codeql--query-server-project)))))

(defvar codeql--query-servers (make-hash-table :test #'eq)
  "The running query server connections, and what they were started with.

The values are plists with :project, :remote, :args and :started.")

(defun codeql--query-server-copy-state (source)
  "Copy the shared query server state of buffer SOURCE to the current buffer."
  (dolist (variable codeql--shared-state-variables)
    (set (make-local-variable variable) (buffer-local-value variable source))))

(defun codeql--query-server-sync-state ()
  "Copy the shared state of the current buffer to the buffers sharing its server."
  (let ((source (current-buffer)))
    (dolist (buffer (codeql--query-server-buffers codeql--query-server source))
      (with-current-buffer buffer
        (codeql--query-server-copy-state source)))))

(defun codeql--query-server-share ()
  "Share the current buffer's query server with QL buffers that have none.

Only applies when `codeql-share-query-server' is non-nil."
  (when (and codeql-share-query-server codeql--query-server)
    (let ((source (current-buffer))
          (key (codeql--query-server-share-key)))
      (dolist (buffer (codeql--ql-buffers))
        (with-current-buffer buffer
          (when (and (not codeql--query-server)
                     (equal (codeql--query-server-share-key) key))
            (codeql--query-server-copy-state source)))))))

(defun codeql--query-server-adopt ()
  "Use the query server of another QL buffer, if `codeql-share-query-server'."
  (unless codeql--query-server
    (when-let ((source (codeql--query-server-shareable)))
      (codeql--query-server-copy-state source)
      (codeql--query-server-kill-holders codeql--query-server)
      (message "Using the query server of %s." (buffer-name source)))))

(defun codeql-query-server-inherit (buffer)
  "Use the query server, database and query history of QL BUFFER."
  (interactive
   (progn
     (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
     (when codeql--query-server
       (user-error "This buffer already has a query server, stop it first"))
     (let* ((key (codeql--query-server-host-key))
            (candidates
             (mapcar #'buffer-name
                     (seq-filter (lambda (buffer)
                                   (and (not (eq buffer (current-buffer)))
                                        (buffer-local-value 'codeql--query-server buffer)
                                        (equal (with-current-buffer buffer
                                                 (codeql--query-server-host-key))
                                               key)))
                                 (codeql--ql-buffers)))))
       (unless candidates
         (user-error "No other QL buffer on this host has a query server"))
       (list (get-buffer (completing-read "Inherit query server from: "
                                          (delete-dups candidates) nil t))))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (with-current-buffer buffer
    ;; share query history from now on
    (unless codeql--completed-query-history
      (setq codeql--completed-query-history (make-hash-table :test #'equal))
      (codeql--query-server-sync-state)))
  (codeql--query-server-copy-state buffer)
  (message "Using the query server of %s." (buffer-name buffer))
  (codeql--query-server-kill-holders codeql--query-server))

(defvar codeql--query-server-restarting nil
  "Non-nil while a query server is restarted, to keep its hidden buffer.")

(defun codeql--query-server-stop (server)
  "Shut down query SERVER on purpose, so its exit isn't reported as a crash."
  (let ((proc (jsonrpc--process server)))
    (process-put proc 'codeql-stopping t)
    ;; the server doesn't exit by itself, which jsonrpc would warn about
    (when (process-live-p proc)
      (delete-process proc)))
  (jsonrpc-shutdown server))

(defun codeql--query-server-exit-message (server)
  "Say why query SERVER exited, if nobody asked it to.
The message tells how the process ended, the last line of its stderr,
and how to go on."
  (let* ((proc (jsonrpc--process server))
         ;; the process writes to the buffer we gave `make-process', not
         ;; to the one jsonrpc makes (and hides) under the same name
         (stderr (seq-find (lambda (buffer)
                             (and (buffer-live-p buffer) (> (buffer-size buffer) 0)))
                           (list (get-buffer (format "*%s stderr*" (jsonrpc-name server)))
                                 (and (fboundp 'jsonrpc-stderr-buffer)
                                      (ignore-errors (jsonrpc-stderr-buffer server)))
                                 (get-buffer (format " *%s stderr*" (jsonrpc-name server))))))
         (last (and (buffer-live-p stderr)
                    (with-current-buffer stderr
                      (car (last (split-string (buffer-string) "\n" t "[ \t]+")))))))
    (unless (process-get proc 'codeql-stopping)
      (format "Query server %s %s%s; its database is cleared, and %s starts a new one"
              (jsonrpc-name server)
              (pcase (process-status proc)
                ('signal (format "was killed by signal %d" (process-exit-status proc)))
                (_ (format "exited unexpectedly with status %d" (process-exit-status proc))))
              (if last (format " (stderr, in %s: %s)" (buffer-name stderr) last) "")
              (substitute-command-keys "\\[codeql-query-server-start]")))))

(defun codeql--query-server-on-shutdown (obj buffer-context)
  "Clear the server and database state of the buffers that used server OBJ."
  (remhash obj codeql--query-servers)
  (let ((buffers (codeql--query-server-buffers obj)))
    (when (and (buffer-live-p buffer-context) (not (memq buffer-context buffers)))
      (push buffer-context buffers))
    (dolist (buffer buffers)
      (with-current-buffer buffer
        ;; remove any active database from global database state
        (when codeql--database-dataset-folder
          (codeql--active-datasets-del codeql--database-dataset-folder))
        ;; clear out the buffer-local server and database state
        (setq codeql--query-server nil)
        (codeql--reset-database-state)))
    (unless codeql--query-server-restarting
      (dolist (buffer buffers)
        (when (and (buffer-live-p buffer)
                   (buffer-local-value 'codeql--query-server-holder buffer))
          (kill-buffer buffer))))
    (message "%s" (or (codeql--query-server-exit-message obj)
                      "Shut down query server and cleared active database."))))

(defvar-local codeql--query-server-holder nil
  "Non-nil in the hidden buffer that keeps a query server without QL buffers.")

(defun codeql--query-server-user-buffers (server &optional except)
  "Return the QL buffers that use query SERVER, other than EXCEPT and hidden ones."
  (seq-remove (lambda (buffer) (buffer-local-value 'codeql--query-server-holder buffer))
              (codeql--query-server-buffers server except)))

(defun codeql--query-server-hand-over (buffer)
  "Make BUFFER the owner of the active database of the current buffer."
  (when (and codeql--database-dataset-folder
             (eq (codeql--active-datasets-get codeql--database-dataset-folder)
                 (current-buffer)))
    (codeql--active-datasets-add codeql--database-dataset-folder buffer)))

(defun codeql--query-server-detach ()
  "Keep the query server of the current buffer running in a hidden buffer.

The hidden buffer keeps the database and query history of the server,
so that QL buffers can use the server again later."
  (let* ((source (current-buffer))
         (server codeql--query-server)
         (holder (generate-new-buffer (format " *%s*" (jsonrpc-name server)))))
    (with-current-buffer holder
      (setq default-directory (buffer-local-value 'default-directory source))
      (setq major-mode 'ql-tree-sitter-mode)
      (setq codeql--query-server-holder t)
      (dolist (variable '(codeql--cli-buffer-local
                          codeql--search-paths-buffer-local
                          codeql--path-problem-max-paths))
        (set (make-local-variable variable) (buffer-local-value variable source)))
      (codeql--query-server-copy-state source))
    (codeql--query-server-hand-over holder)
    (setq codeql--query-server nil)
    (codeql--reset-database-state)
    (message "%s keeps running, shut it down with `codeql-query-servers'."
             (jsonrpc-name server))))

(defun codeql--query-server-kill-holders (server)
  "Kill the hidden buffers that kept query SERVER, now that a QL buffer uses it."
  (dolist (buffer (codeql--query-server-buffers server))
    (when (buffer-local-value 'codeql--query-server-holder buffer)
      (kill-buffer buffer))))

(defun codeql--query-server-release ()
  "Detach the current buffer from its query server.

When no other QL buffer uses the server, it is shut down if
`codeql-query-server-autoshutdown' is non-nil, and kept running otherwise."
  (when codeql--query-server
    (let* ((others (codeql--query-server-buffers codeql--query-server (current-buffer)))
           (users (seq-remove (lambda (buffer)
                                (buffer-local-value 'codeql--query-server-holder buffer))
                              others)))
      (cond
       ;; hand the database over to a buffer that keeps using it
       ((or users (and others (not codeql-query-server-autoshutdown)))
        (codeql--query-server-hand-over (car (or users others)))
        (setq codeql--query-server nil)
        (codeql--reset-database-state))
       ((or codeql-query-server-autoshutdown codeql--query-server-holder)
        (codeql--query-server-stop codeql--query-server))
       (t
        (codeql--query-server-detach))))))

(defun codeql--query-server-next-client-id ()
  (setq codeql--query-server-client-id
        (1+ codeql--query-server-client-id))
  codeql--query-server-client-id)

(defun codeql--query-server-next-progress-id ()
  (setq codeql--query-server-progress-id
        (1+ codeql--query-server-progress-id))
  codeql--query-server-progress-id)

(defun codeql--query-server-next-evaluate-id ()
  (setq codeql--query-server-evaluate-id
        (1+ codeql--query-server-evaluate-id))
  codeql--query-server-evaluate-id)

(defun codeql--query-server-current-or-error ()
  "Check that we have an active CodeQL query server connection, or error."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (or codeql--query-server
      (jsonrpc-error "No active JSON-RPC connection.")))

;;; utility functions for running queries

(defun codeql--shell-command-to-string (cmd &optional verbose keep-stdout)
  "A shell command to string that gives us explicit control over stdout and stderr."
  (when (or verbose codeql-verbose-commands)
    (message "Running %s cmd: %s"
             (if (file-remote-p default-directory)
                 "remote" "local")
             cmd))
  (condition-case nil
      (with-temp-buffer
        (let* ((stdout-buffer (generate-new-buffer (format "* stdout: %s *" cmd)))
               ;; process-file will work in remote context pending default-directory
               (exit-code
                (apply 'process-file
                       ;; rely on something that's ALWAYS there (hopefully)
                       "/bin/sh"
                       nil
                       ;; redirect stderr here somewhere if we need to
                       `(,stdout-buffer nil)
                       nil
                       "-c"
                       (list cmd)))
               (stdout-data
                (when (eql exit-code 0)
                  (with-current-buffer stdout-buffer (buffer-string)))))
          (unless keep-stdout
            (kill-buffer stdout-buffer))
          ;; return stdout or signal error
          (if stdout-data stdout-data (error "failed to execute cmd"))))
    (error (progn (message "Error in codeql--shell-command-to-string: %s" cmd) nil))))

;;; persistent cli server

(defvar codeql--cli-servers (make-hash-table :test #'equal)
  "Running CLI server processes, keyed by CLI command and `default-directory'.")

(defun codeql--cli-server-key ()
  (list codeql--cli-buffer-local default-directory))

(defun codeql--cli-server-live-p (proc)
  (and proc (process-live-p proc)))

(defun codeql--cli-server-start ()
  "Start a CLI server for the current buffer context and return its process."
  (let* ((name (format "CODEQL CLI Server (%s%s)"
                       (or (file-remote-p default-directory) "")
                       (file-name-base (directory-file-name default-directory))))
         (cmd (codeql--query-server-cmd
               (append codeql--cli-buffer-local (list "execute" "cli-server"))))
         (stdout (generate-new-buffer (format " *%s*" name)))
         (stderr (generate-new-buffer (format " *%s stderr*" name))))
    (when codeql-verbose-commands
      (message "Starting CLI server with: %s" cmd))
    (let ((proc (codeql--make-server-process
                 'utf-8-unix
                 :name name
                 :buffer stdout
                 :command cmd
                 :connection-type 'pipe
                 :noquery t
                 :stderr stderr
                 :sentinel #'ignore)))
      (process-put proc 'codeql-stderr stderr)
      (when-let ((stderr-proc (get-buffer-process stderr)))
        (set-process-sentinel stderr-proc #'ignore))
      proc)))

(defun codeql--cli-server-kill (proc)
  "Shut down and clean up CLI server PROC."
  (when proc
    (when (process-live-p proc)
      (ignore-errors
        (process-send-string proc (concat (json-serialize ["shutdown"]) "\0")))
      (delete-process proc))
    (let ((stderr (process-get proc 'codeql-stderr)))
      (dolist (buffer (list (process-buffer proc) stderr))
        (when (buffer-live-p buffer)
          (let ((stderr-proc (get-buffer-process buffer)))
            (when stderr-proc (delete-process stderr-proc)))
          (kill-buffer buffer))))))

(defun codeql--cli-server ()
  "Return a live CLI server for the current buffer context, starting one if needed."
  (let* ((key (codeql--cli-server-key))
         (proc (gethash key codeql--cli-servers)))
    (unless (codeql--cli-server-live-p proc)
      (codeql--cli-server-kill proc)
      (setq proc (codeql--cli-server-start))
      (puthash key proc codeql--cli-servers))
    proc))

(defun codeql--cli-server-command-complete-p (proc)
  (with-current-buffer (process-buffer proc)
    (and (> (buffer-size) 0) (eq (char-before (point-max)) 0))))

(defun codeql--cli-server-run (args)
  "Run CLI ARGS on the CLI server and return stdout, or nil on failure.

The server exits when a command fails, in which case it is restarted on the
next command."
  (let ((proc (codeql--cli-server))
        (done nil))
    (process-put proc 'codeql-busy t)
    (unwind-protect
        (progn
          (with-current-buffer (process-buffer proc) (erase-buffer))
          (with-current-buffer (process-get proc 'codeql-stderr) (erase-buffer))
          (process-send-string
           proc (concat (encode-coding-string (json-serialize (vconcat args)) 'utf-8)
                        "\0"))
          (while (and (not (setq done (codeql--cli-server-command-complete-p proc)))
                      (process-live-p proc))
            (accept-process-output proc 0.05 nil t))
          ;; pick up any output that arrived together with the exit
          (unless done
            (setq done (codeql--cli-server-command-complete-p proc)))
          (if done
              (with-current-buffer (process-buffer proc)
                (buffer-substring-no-properties (point-min) (1- (point-max))))
            (let* ((stderr (process-get proc 'codeql-stderr))
                   (stderr-proc (get-buffer-process stderr)))
              ;; drain the error message, the server exits before it's read
              (while (and stderr-proc (process-live-p stderr-proc)
                          (accept-process-output stderr-proc 0.1 nil t)))
              (message "CLI server command failed: %s"
                       (with-current-buffer stderr (string-trim (buffer-string)))))
            nil))
      (process-put proc 'codeql-busy nil)
      ;; a command that didn't complete leaves the server in an unknown state
      (unless done
        (codeql--cli-server-kill proc)
        (remhash (codeql--cli-server-key) codeql--cli-servers)))))

(defun codeql--cli-command-to-string (args &optional verbose)
  "Run the buffer-local CodeQL CLI with ARGS and return stdout, or nil on failure.

Uses a persistent CLI server when `codeql-use-cli-server' is non-nil."
  (cl-assert codeql--cli-buffer-local t)
  (let ((proc (gethash (codeql--cli-server-key) codeql--cli-servers)))
    (if (and codeql-use-cli-server
             ;; fall back to a new process for commands issued while the server
             ;; is busy, e.g. from a process filter or timer
             (not (and (codeql--cli-server-live-p proc)
                       (process-get proc 'codeql-busy))))
        (progn
          (when (or verbose codeql-verbose-commands)
            (message "Running %s cli server cmd: %s"
                     (if (file-remote-p default-directory) "remote" "local")
                     (string-join args " ")))
          (codeql--cli-server-run args))
      (codeql--shell-command-to-string
       (mapconcat #'shell-quote-argument (append codeql--cli-buffer-local args) " ")
       verbose))))

;; Run a CLI command without blocking

(defun codeql--cli-server-run-async (args callback)
  "Run CLI ARGS on the CLI server and call CALLBACK with stdout, or nil on failure.

Like `codeql--cli-server-run', but returns right away.  The server is busy
until CALLBACK is called, so other commands meanwhile get processes of
their own."
  (let* ((key (codeql--cli-server-key))
         (proc (codeql--cli-server))
         (stdout (process-buffer proc))
         (stderr (process-get proc 'codeql-stderr))
         (finished nil)
         (finish
          (lambda (output)
            (unless finished
              (setq finished t)
              (set-process-filter proc #'internal-default-process-filter)
              (set-process-sentinel proc #'ignore)
              (process-put proc 'codeql-busy nil)
              (funcall callback output)))))
    (process-put proc 'codeql-busy t)
    (with-current-buffer stdout (erase-buffer))
    (with-current-buffer stderr (erase-buffer))
    (set-process-filter
     proc (lambda (proc string)
            (internal-default-process-filter proc string)
            (when (codeql--cli-server-command-complete-p proc)
              (funcall finish (with-current-buffer stdout
                                (buffer-substring-no-properties
                                 (point-min) (1- (point-max))))))))
    ;; the server exits when a command fails
    (set-process-sentinel
     proc (lambda (proc _event)
            (unless (or finished (process-live-p proc))
              (let ((output (and (buffer-live-p stdout)
                                 (codeql--cli-server-command-complete-p proc)
                                 (with-current-buffer stdout
                                   (buffer-substring-no-properties
                                    (point-min) (1- (point-max)))))))
                (unless output
                  (message "CLI server command failed: %s"
                           (if (buffer-live-p stderr)
                               (with-current-buffer stderr (string-trim (buffer-string)))
                             "")))
                (codeql--cli-server-kill proc)
                (when (eq (gethash key codeql--cli-servers) proc)
                  (remhash key codeql--cli-servers))
                (funcall finish output)))))
    (condition-case err
        (process-send-string
         proc (concat (encode-coding-string (json-serialize (vconcat args)) 'utf-8)
                      "\0"))
      (error
       (message "CLI server command failed: %s" (error-message-string err))
       (codeql--cli-server-kill proc)
       (remhash key codeql--cli-servers)
       (funcall finish nil)))))

(defun codeql--cli-process-run-async (args callback)
  "Run CLI ARGS in a new process and call CALLBACK with stdout, or nil on failure."
  (let* ((command (append codeql--cli-buffer-local args))
         (stdout (generate-new-buffer " *codeql cli*"))
         (stderr (generate-new-buffer " *codeql cli stderr*")))
    (when codeql-verbose-commands
      (message "Running async cli cmd: %s" (string-join command " ")))
    (condition-case err
        (make-process
         :name "codeql cli"
         :buffer stdout
         :stderr stderr
         :command command
         :connection-type 'pipe
         :noquery t
         :file-handler t
         :sentinel
         (lambda (proc _event)
           (unless (process-live-p proc)
             (let ((output (and (eq (process-status proc) 'exit)
                                (zerop (process-exit-status proc))
                                (with-current-buffer stdout
                                  (buffer-substring-no-properties
                                   (point-min) (point-max))))))
               (unless output
                 (message "CLI command failed: %s"
                          (with-current-buffer stderr (string-trim (buffer-string)))))
               (when-let ((stderr-proc (get-buffer-process stderr)))
                 (delete-process stderr-proc))
               (kill-buffer stdout)
               (kill-buffer stderr)
               (funcall callback output)))))
      (error
       (message "CLI command failed: %s" (error-message-string err))
       (kill-buffer stdout)
       (kill-buffer stderr)
       (funcall callback nil)))))

(defun codeql--cli-command-async (args callback)
  "Run the buffer-local CodeQL CLI with ARGS without blocking.

CALLBACK is called with stdout, or nil on failure, from a process filter or
sentinel, so it can't rely on the current buffer.  Uses a persistent CLI
server when `codeql-use-cli-server' is non-nil and it isn't busy."
  (cl-assert codeql--cli-buffer-local t)
  (let ((proc (gethash (codeql--cli-server-key) codeql--cli-servers)))
    (when codeql-verbose-commands
      (message "Running async cli cmd: %s" (string-join args " ")))
    (if (and codeql-use-cli-server
             (not (and (codeql--cli-server-live-p proc)
                       (process-get proc 'codeql-busy))))
        (codeql--cli-server-run-async args callback)
      (codeql--cli-process-run-async args callback))))

(defun codeql-cli-servers-shutdown ()
  "Shut down all running CodeQL CLI servers."
  (interactive)
  (maphash (lambda (_key proc) (codeql--cli-server-kill proc)) codeql--cli-servers)
  (clrhash codeql--cli-servers)
  (message "Shut down CLI servers."))

(defun codeql--resolve-query-server ()
  "Resolve which query-server to use, legacy or query-server2."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((help (codeql--cli-command-to-string (list "execute" "--help"))))
    (if (string-match-p (regexp-quote "query-server2") help)
        "query-server2"
      "query-server")))

(defun codeql--resolve-query-paths (query-path)
  "Resolve and set buffer-local library-path and dbscheme for QUERY-PATH.

This version is used as part of actual query resolution and sets buffer local
context variables."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (codeql--await-search-paths)
  ;; only resolve once for current query buffer
  (unless (and codeql--library-path codeql--dbscheme)
    (message "Resolving query paths.")
    (let ((json (codeql--cli-command-to-string
                 (list "resolve" "library-path" "-v" "--log-to-stderr" "--format=json"
                       (format "--additional-packs=%s" (codeql--search-path))
                       (format "--query=%s" (codeql--tramp-unwrap query-path))))))
      (when json
        (condition-case nil
            (cl-destructuring-bind (&key libraryPath dbscheme &allow-other-keys)
                (json-parse-string json :object-type 'plist)
              (setq codeql--library-path libraryPath)
              (setq codeql--dbscheme dbscheme))
          (error (progn (message "error parsing json: %s" json) nil))))))
  ;; nil indicates there was an error resolving these
  (and codeql--library-path codeql--dbscheme))

(defun codeql--resolve-library-paths (query-path)
  "Resolve library paths for QUERY-PATH.

This version is used in early buffer local init of search paths and has no
side effects."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (codeql--parse-library-paths
   (codeql--cli-command-to-string (codeql--resolve-library-paths-args query-path))))

(defun codeql--resolve-library-paths-args (query-path)
  "Return the CLI arguments that resolve the library paths of QUERY-PATH."
  (list "resolve" "library-path" "-v" "--log-to-stderr" "--format=json"
        (format "--query=%s" query-path)))

(defun codeql--parse-library-paths (json)
  "Return the library paths in the JSON output of `codeql resolve library-path'."
  (when json
    (condition-case nil
        (cl-destructuring-bind (&key libraryPath &allow-other-keys)
            (json-parse-string json :object-type 'plist)
          ;; this is a vector
          libraryPath)
      (error (progn (message "error parsing json: %s" json) nil)))))

(defun codeql--resolve-qlpack-paths (dir)
  "Resolve qlpack paths from DIR."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((json (codeql--cli-command-to-string
               (list "resolve" "qlpacks" "-v" "--log-to-stderr" "--format=json"
                     (format "--search-path=%s" dir)))))
    (when json
      (condition-case nil
          (let* ((qlpacks (json-parse-string json :object-type 'alist)))
            (cl-loop for qlpack in qlpacks collect
                     (mapcar #'identity (cdr qlpack))))
        (error (progn (message "error parsing json: %s" json) nil))))))

(defun codeql--database-info (database-path)
  "Resolve info for database at DATABASE-PATH."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((json (codeql--cli-command-to-string
               (list "resolve" "database" "-v" "--log-to-stderr" "--format=json"
                     "--" (codeql--tramp-unwrap database-path)))))
    (when json
      (condition-case nil
          (json-parse-string json :object-type 'alist)
        (error (progn (message "error parsing json: %s" json) nil))))))

(defun codeql--database-upgrades (database-scheme)
  "Resolve upgrades for DATABASE-SCHEME."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((json (codeql--cli-command-to-string
               (list "resolve" "upgrades" "-v" "--log-to-stderr" "--format=json"
                     "--" (codeql--tramp-unwrap database-scheme)))))
    (when json
      (condition-case nil
          (json-parse-string json :object-type 'alist)
        (error (progn (message "error parsing json: %s" json) nil))))))

(defun codeql--query-info (query-path)
  "Retrieve metadata for QUERY-PATH."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((json (codeql--cli-command-to-string
               (list "resolve" "metadata" "-v" "--log-to-stderr" "--format=json"
                     "--" (codeql--tramp-unwrap query-path)))))
    (when json
      (condition-case nil
          (json-parse-string json :object-type 'alist)
        (error (progn (message "error parsing json: %s" json) nil))))))

(defun codeql--bqrs-info (bqrs-path &optional paginate-rows paginate-result-set)
  "Retrieve info for BQRS-PATH.

When PAGINATE-ROWS is non-nil, also compute the byte offsets for pages of
PAGINATE-ROWS rows in result set PAGINATE-RESULT-SET, for use with the
`--start-at' option of `codeql bqrs decode'."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((json (codeql--cli-command-to-string
               (append (list "bqrs" "info" "-v" "--log-to-stderr" "--format=json")
                       (when paginate-rows
                         (list (format "--paginate-rows=%d" paginate-rows)))
                       (when (and paginate-rows paginate-result-set)
                         (list (format "--paginate-result-set=%s" paginate-result-set)))
                       (list "--" (codeql--tramp-unwrap bqrs-path))))))
    (when json
      (condition-case nil
          (json-parse-string json :object-type 'alist)
        (error (progn (message "error parsing json: %s" json) nil))))))

(defun codeql--bqrs-to-csv (bqrs-path entities)
  (let ((csv-file (concat bqrs-path ".csv")))
    (when (codeql--cli-command-to-string
           (list "bqrs" "decode"
                 (format "--output=%s" (codeql--tramp-unwrap csv-file))
                 "--format=csv" (format "--entities=%s" entities)
                 "--" (codeql--tramp-unwrap bqrs-path)))
      (with-temp-buffer (insert-file-contents csv-file) (buffer-string)))))

(defun codeql--bqrs-to-json (bqrs-path entities &optional result-set rows start-at)
  "Decode BQRS-PATH to json with ENTITIES.

When RESULT-SET is non-nil, only decode that result set.  When ROWS and
START-AT are non-nil, only decode ROWS rows starting at byte offset START-AT,
as obtained from `codeql--bqrs-info' pagination offsets."
  (let ((json-file (concat bqrs-path ".json")))
    (when (codeql--cli-command-to-string
           (append (list "bqrs" "decode"
                         (format "--output=%s" (codeql--tramp-unwrap json-file))
                         "--format=json" (format "--entities=%s" entities))
                   (when result-set
                     (list (format "--result-set=%s" result-set)))
                   (when (and rows start-at)
                     (list (format "--rows=%d" rows) (format "--start-at=%d" start-at)))
                   (list "--" (codeql--tramp-unwrap bqrs-path))))
      (with-temp-buffer (insert-file-contents json-file) (buffer-string)))))

(defun codeql--bqrs-to-sarif (bqrs-path id kind &optional max-paths)
  (cl-assert (and id kind) t)
  (let* ((sarif-file (concat bqrs-path ".sarif"))
         ;; XXX: TODO check out --column-kind a bit deeper as well
         ;; it's important to enable --no-group-results, otherwise we get piled
         ;; on messages for a single result which complicates SARIF parsing
         ;; also note that our --max-paths is set to 10 by default, as to 4 in
         ;; the codeql extension, which is why we show more results
         (args (list "bqrs" "interpret" "-v" "--log-to-stderr"
                     (format "-t=id=%s" id) (format "-t=kind=%s" kind)
                     (format "--output=%s" (codeql--tramp-unwrap sarif-file))
                     "--format=sarif-latest"
                     (format "--max-paths=%s" (or max-paths codeql--path-problem-max-paths))
                     "--no-group-results"
                     "--" (codeql--tramp-unwrap bqrs-path))))
    (when (codeql--cli-command-to-string args)
      (with-temp-buffer (insert-file-contents sarif-file) (buffer-string)))))

(defun codeql--bqrs-to-dot (bqrs-path id kind)
  "Interpret the graph results at BQRS-PATH of query ID and KIND as dot.

Return the path of the dot file, or nil on failure."
  (cl-assert (and id kind) t)
  (let ((output-dir (concat bqrs-path ".dot.d")))
    (when (codeql--cli-command-to-string
           (list "bqrs" "interpret" "-v" "--log-to-stderr"
                 (format "-t=id=%s" id) (format "-t=kind=%s" kind)
                 (format "--output=%s" (codeql--tramp-unwrap output-dir))
                 "--format=dot"
                 "--no-group-results"
                 "--" (codeql--tramp-unwrap bqrs-path)))
      ;; one file per query id, ids like rb/print-cfg become subdirectories
      (let ((dot-path (expand-file-name (concat id ".dot") output-dir)))
        (when (codeql--file-exists-p dot-path)
          dot-path)))))

(defun codeql--database-archive-zipinfo ()
  "Return extraction-relative file listing for source archive zip.
Signal a `user-error' saying why when it can't be listed."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let* ((remote (file-remote-p default-directory))
         (lister (cond ((executable-find "zipinfo" remote)
                        (list (executable-find "zipinfo" remote) "-1"))
                       ((executable-find "unzip" remote)
                        (list (executable-find "unzip" remote) "-Z1"))
                       (t (user-error "Listing the source archive needs zipinfo or unzip, and neither is on %s"
                                      (if remote "the remote PATH" "`exec-path'")))))
         (zipinfo (codeql--shell-command-to-string
                   (mapconcat #'shell-quote-argument
                              (append lister (list codeql--database-source-archive-zip))
                              " "))))
    (unless zipinfo
      (user-error "Couldn't list the source archive %s with %s"
                  codeql--database-source-archive-zip (file-name-nondirectory (car lister))))
    (split-string zipinfo "\n" t)))

(defun codeql--source-archive-zip-browsable-p (zip)
  "Return non-nil if the files in the ZIP archive can be visited directly.

That needs `tramp-archive', which only works when Emacs has D-Bus support
and GVFS is running, otherwise the archive is extracted instead."
  (and (bound-and-true-p tramp-archive-enabled)
       (ignore-errors (file-directory-p (file-name-as-directory zip)))))

(defun codeql--database-extract-source-archive-zip (trusted-root)
  "Mount or extract a database source zip archive, ensuring TRUSTED-ROOT.
When it can't, say why, since result locations then don't open."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (when codeql-verbose-commands
    (message "archive-root: %s" (and codeql--database-source-archive-root
                                     (codeql--file-truename codeql--database-source-archive-root)))
    (message "trusted-root: %s" (codeql--file-truename trusted-root)))
  (let ((remote (file-remote-p default-directory)))
    (cond
     ((not (and codeql--database-source-archive-root codeql--database-source-archive-zip))
      (message "The database %s has no source archive: result locations won't open"
               (file-name-nondirectory (directory-file-name trusted-root))))
     ((and (>= emacs-major-version 27) (eq system-type 'gnu/linux)
           (codeql--source-archive-zip-browsable-p codeql--database-source-archive-zip))
      ;; >= emacs 27 we can just interact with the zip archive directly :)
      (setq codeql--database-source-archive-root codeql--database-source-archive-zip))
     ;; darwin does not support the zip archive via tramp
     ((codeql--file-exists-p (codeql--file-truename codeql--database-source-archive-root))
      (when codeql-verbose-commands
        (message "Source archive already processed.")))
     ((not (string-match-p (format "^%s" (regexp-quote (codeql--file-truename trusted-root)))
                           (codeql--file-truename codeql--database-source-archive-root)))
      (message "The source archive isn't extracted, as its root %s is outside the database %s: result locations won't open"
               codeql--database-source-archive-root trusted-root))
     ((not (executable-find "unzip" remote))
      (message "The source archive isn't extracted, as unzip isn't on %s: result locations won't open"
               (if remote "the remote PATH" "`exec-path'")))
     (t
      (message "Extracting the source archive with unzip...")
      (if (codeql--shell-command-to-string
           (mapconcat #'shell-quote-argument
                      (list (executable-find "unzip" remote)
                            (codeql--file-truename codeql--database-source-archive-zip)
                            "-d"
                            (codeql--file-truename codeql--database-source-archive-root))
                      " "))
          (message "Extracted the source archive into %s" codeql--database-source-archive-root)
        (message "Couldn't extract the source archive %s with unzip: result locations won't open"
                 codeql--database-source-archive-zip))))))

;;; jsonrpc interactions with the buffer-local query server

(cl-defmethod jsonrpc-connection-ready-p
  (_server (_method (eql :evaluation/registerDatabases)))
  "Provide synchronization for register/unregister."
  ;; wait until any buffer local deregistration has completed
  (if codeql--active-database
      nil
    t))

(defun codeql-query-server-register-database (database-path)
  "Register a database with the query server."
  (interactive (list (read-file-name "Database or database archive: " nil default-directory t)))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)

  (codeql--require-query-server)

  ;; the cli doesn't expand ~ and resolves relative paths against the query
  (setq database-path (expand-file-name database-path))

  ;; database archives are unbundled into the state dir first
  (when (and (string-suffix-p ".zip" database-path t) (file-regular-p database-path))
    (setq database-path (codeql--database-unbundle database-path)))

  ;; resolve and set the dataset folder, we need this when running queries
  (let* ((database-info (codeql--database-info database-path))
         (database-language (json-pointer-get database-info "/languages/0"))
         (source-location-prefix (json-pointer-get database-info "/sourceLocationPrefix"))
         (source-archive-zip (json-pointer-get database-info "/sourceArchiveZip"))
         (source-archive-root (json-pointer-get database-info "/sourceArchiveRoot"))
         (database-dataset-folder (json-pointer-get database-info "/datasetFolder")))

    (cl-assert codeql--query-server t)
    (unless database-dataset-folder
      (user-error "Not a CodeQL database: %s" database-path))

    ;; perform any local deregistration first
    (when (and codeql--active-database codeql--database-dataset-folder)
      (codeql-query-server-deregister-database codeql--database-dataset-folder database-path))

    ;; check that target dataset is not registered in a different session
    (when-let ((buffer (codeql--active-datasets-get database-dataset-folder)))
      (message "Database is registered in other session! Deregistering there.")
      ;; check if we need to do remote deregister
      (with-current-buffer buffer
        (when (and codeql--active-database codeql--database-dataset-folder)
          (codeql-query-server-deregister-database codeql--database-dataset-folder database-path))))

    (message "Registering: %s" database-dataset-folder)

    (cond
     ;; legacy query-server
     ((string= codeql-query-server "query-server")
      (jsonrpc-async-request
       (codeql--query-server-current-or-error)
       :evaluation/registerDatabases
       `(:body
         (:databases
          [(:dbDir ,database-dataset-folder :workingSet "default")])
         :progressId ,(codeql--query-server-next-progress-id))
       :success-fn
       (let ((buffer (current-buffer))
             (database-language database-language)
             (database-path database-path)
             (database-dataset-folder database-dataset-folder)
             (source-location-prefix source-location-prefix)
             (source-archive-root source-archive-root)
             (source-archive-zip source-archive-zip))
         (jsonrpc-lambda
             (&key registeredDatabases &allow-other-keys)
           ;;(message "Success: %s" registeredDatabases)
           (with-current-buffer buffer
             ;; global addition can be asynchronous, so we do that on success only
             (codeql--active-datasets-add database-dataset-folder (current-buffer))
             ;; save in database selection history
             (codeql--database-history-add database-path database-language)
             ;; these variables are buffer-local to ql-tree-sitter-mode
             (setq codeql--active-database database-path)
             (setq codeql--active-database-language database-language)
             (setq codeql--database-dataset-folder database-dataset-folder)
             (setq codeql--database-source-location-prefix source-location-prefix)
             (setq codeql--database-source-archive-root source-archive-root)
             (setq codeql--database-source-archive-zip source-archive-zip)
             (codeql--query-server-sync-state)
             (message "Registered: %s" database-dataset-folder)
             ;; might change codeql--active-database semantics at some point
             ;; so use the database path value we _KNOW_ is legit
             (codeql--database-extract-source-archive-zip database-path))))
       :error-fn
       (jsonrpc-lambda (&key code message data &allow-other-keys)
         (message "Error %s: %s\n%s\n" code message data))
       ;; synchronize to only register when deregister has completed in global state
       :deferred :evaluation/registerDatabases))

     ;; query-server2
     ((string= codeql-query-server "query-server2")
      (jsonrpc-async-request
       (codeql--query-server-current-or-error)
       :evaluation/registerDatabases
       `(:body
         (:databases
          [,(codeql--file-truename database-path)])
         :progressId ,(codeql--query-server-next-progress-id))
       :success-fn
       (let ((buffer (current-buffer))
             (database-language database-language)
             (database-path database-path)
             (database-dataset-folder database-dataset-folder)
             (source-location-prefix source-location-prefix)
             (source-archive-root source-archive-root)
             (source-archive-zip source-archive-zip))
         (jsonrpc-lambda
             (&rest params)
           (let ((errors (codeql--query-server2-handle-message params)))
             (when errors
               (error errors)))
           (with-current-buffer buffer
             ;; global addition can be asynchronous, so we do that on success only
             (codeql--active-datasets-add database-dataset-folder (current-buffer))
             ;; save in database selection history
             (codeql--database-history-add database-path database-language)
             ;; these variables are buffer-local to ql-tree-sitter-mode
             (setq codeql--active-database database-path)
             (setq codeql--active-database-language database-language)
             (setq codeql--database-dataset-folder database-dataset-folder)
             (setq codeql--database-source-location-prefix source-location-prefix)
             (setq codeql--database-source-archive-root source-archive-root)
             (setq codeql--database-source-archive-zip source-archive-zip)
             (codeql--query-server-sync-state)
             (message "Registered: %s" database-dataset-folder)
             ;; might change codeql--active-database semantics at some point
             ;; so use the database path value we _KNOW_ is legit
             (codeql--database-extract-source-archive-zip database-path))))
       :error-fn
       (jsonrpc-lambda (&key code message data &allow-other-keys)
         (message "Error %s: %s\n%s\n" code message data))
       ;; synchronize to only register when deregister has completed in global state
       :deferred :evaluation/registerDatabases)))))

(defun codeql-query-server-deregister-database (database-dataset-folder &optional database-path)
  "Deregister database associated to DATABASE-DATASET-FOLDER."
  (message "Deregistering: %s" database-dataset-folder)
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  ;; we need global removal to be synchronous, so just pull the entry here
  (codeql--active-datasets-del database-dataset-folder)

  (cond
   ;; legacy query server
   ((string= codeql-query-server "query-server")
    (jsonrpc-async-request
     (codeql--query-server-current-or-error)
     :evaluation/deregisterDatabases
     `(:body
       (:databases
        [(:dbDir ,database-dataset-folder :workingSet "default")])
       :progressId ,(codeql--query-server-next-progress-id))
     :success-fn
     (let ((buffer (current-buffer))
           (database-dataset-folder database-dataset-folder))
       (jsonrpc-lambda
        (&key registeredDatabases &allow-other-keys)
        ;;(message "Success: %s" registeredDatabases)
        (with-current-buffer buffer
          (codeql--reset-database-state)
          (codeql--query-server-sync-state)
          (message "Deregistered: %s" database-dataset-folder))))
     :error-fn
     (jsonrpc-lambda (&key code message data &allow-other-keys)
                     (message "Error %s: %s\n%s\n" code message data))
     :deferred :evaluation/deregisterDatabases))

   ;; query-server2
   ((string= codeql-query-server "query-server2")
    (jsonrpc-async-request
     (codeql--query-server-current-or-error)
     :evaluation/deregisterDatabases
     `(:body
       (:databases [,(codeql--file-truename database-path)])
       :progressId ,(codeql--query-server-next-progress-id))
     :success-fn
     (let ((buffer (current-buffer))
           (database-dataset-folder database-dataset-folder))
       (jsonrpc-lambda
        (&rest params)
        (let ((errors (codeql--query-server2-handle-message params)))
          (when errors
            (error errors)))
        (with-current-buffer buffer
          (codeql--reset-database-state)
          (codeql--query-server-sync-state)
          (message "Deregistered: %s" database-dataset-folder))))
     :error-fn
     (jsonrpc-lambda (&key code message data &allow-other-keys)
                     (message "Error %s: %s\n%s\n" code message data))
     :deferred :evaluation/deregisterDatabases))))

(defun codeql-query-server-active-database ()
  "Get a short identifier for the currently active database."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (if codeql--active-database
      (file-name-base
       (directory-file-name
        codeql--active-database))
    "select"))

;; XXX: this feels a little crummy still, revisit
(defun codeql--uri-to-filename (uri)
  "Turn URI into a file system location."
  (cl-assert (stringp uri) t)
  (let ((template "%%SRCROOT%%")
        (resolved-path uri))
    ;; do any source prefixing required based on global db info
    (when (string-match-p (regexp-quote template) uri)
      (setq resolved-path
            (replace-regexp-in-string
             (regexp-quote template)
             (or codeql--database-source-location-prefix "")
             uri)))
    (let* ((url (url-generic-parse-url (url-unhex-string resolved-path)))
           (type (url-type url)))
      (if (and type (not (string= type "file")))
          (error "Unsupported file scheme: %s" resolved-path))
      (url-filename url))))

(defun codeql--empty-location-uri-p (uri)
  "Return non-nil if URI doesn't name a file.

CodeQL gives entities without a location an empty path."
  (or (not (stringp uri))
      (member uri '("" "file:" "file:/" "file://" "file:///"))))

(defun codeql--location-url (url)
  "Return the bqrs location URL as an alist, or nil if it has no file.

URL is either an alist with a uri and its positions, or a file:// string
in the PATH:LINE:COLUMN:END-LINE:END-COLUMN form of getURL predicates.
A location with all positions 0 spans its whole file."
  (when (stringp url)
    (setq url
          (when (string-match
                 "\\`file://\\(.+\\):\\([0-9]+\\):\\([0-9]+\\):\\([0-9]+\\):\\([0-9]+\\)\\'"
                 url)
            `((uri . ,(concat "file://" (match-string 1 url)))
              ,@(cl-loop for key in '(startLine startColumn endLine endColumn)
                         for group from 2
                         collect (cons key (string-to-number
                                            (match-string group url))))))))
  (when (and (listp url)
             (not (codeql--empty-location-uri-p (alist-get 'uri url))))
    url))

(defun codeql--location-position-text (url)
  "Return the :LINE:COLUMN suffix of a location URL, or \"\" for a whole file."
  (let ((line (json-pointer-get url "/startLine")))
    (if (and (natnump line) (> line 0))
        (format ":%s:%s" line (json-pointer-get url "/startColumn"))
      "")))

(cl-defstruct (codeql--result-node
               (:constructor codeql--result-node-create) (:copier nil))
  (label             nil :read-only t)
  (mark              nil :read-only t)
  (filename          nil :read-only t)
  (line              nil :read-only t)
  (column            nil :read-only t)
  (visitable         nil :read-only t)
  (url               nil :read-only t)
  (code-flow         nil :read-only t)
  (rule-id           nil :read-only t)
  (code-flows        nil :read-only t)
  (locations         nil :read-only t)
  (related-locations nil :read-only t)
  (related-id        nil :read-only t))

;;; Org-mode based result rendering, so we can turn results into audit notes \o/

(defvar-local codeql--permalink-info nil
  "Permalink information of the results this source file was visited from.

See `codeql--results-permalink-info'.")

(defvar-local codeql--org-query-buffer nil
  "Share a buffer local copy of the query buffer in results buffers.")

(defun codeql--org-table-cell (text)
  "Return TEXT as the contents of a single org table cell.

Labels can span multiple lines (e.g. function bodies), which would otherwise
split a row.  Literal | characters would split the cell, so they are
displayed as ¦ instead."
  (string-trim
   (replace-regexp-in-string
    "|" "¦" (replace-regexp-in-string "[ \t]*\r?\n[ \t]*" " " text) t t)
   "[ \t]+" "[ \t]+"))

(defun codeql--org-table-cell-width (cell)
  "Return the display width of CELL in an org buffer.

Bracket links only show their description, as long as
`org-link-descriptive' is set."
  (codeql--require-org)
  (string-width
   (if (and (default-value 'org-link-descriptive)
            (string-match-p "\\[\\[" cell))
       (replace-regexp-in-string
        org-link-bracket-re
        (lambda (link) (or (match-string 2 link) (match-string 1 link)))
        cell t t)
     cell)))

(defun codeql--org-table-column-alignment (cells)
  "Return the alignment of a column holding CELLS, like `org-table-align'.

That is \"r\" when enough of CELLS are numbers, see
`org-table-number-fraction', \"l\" otherwise, unless a cookie such as
<r> fixes the alignment."
  (codeql--require-org)
  (let ((numbers 0) (non-empty 0) fixed)
    (cl-loop for cell in cells until fixed do
             (cond ((string-empty-p cell))
                   ((string-match "\\`<\\([lrc]\\)[0-9]*>\\'" cell)
                    (setq fixed (match-string 1 cell)))
                   (t (cl-incf non-empty)
                      (when (string-match-p org-table-number-regexp cell)
                        (cl-incf numbers)))))
    (cond (fixed)
          ((>= numbers (* org-table-number-fraction non-empty)) "r")
          (t "l"))))

(defun codeql--org-table (rows &optional header)
  "Return an aligned org table holding ROWS, with an optional HEADER row.

ROWS is a list of rows and HEADER a row, where a row is a list of cell
strings that are already valid org, see `codeql--org-table-cell'.  The
result is what `org-table-align' would produce, but building it directly
avoids the cost of parsing and measuring a table in an org buffer."
  (codeql--require-org)
  (let* ((all-rows (if header (cons header rows) rows))
         (ncols (apply #'max 1 (mapcar #'length all-rows)))
         (all-rows (mapcar (lambda (row)
                             (vconcat row (make-vector (- ncols (length row)) "")))
                           all-rows))
         (widths (make-vector ncols 1))
         (cell-widths
          (mapcar (lambda (row)
                    (let ((ws (make-vector ncols 0)))
                      (dotimes (i ncols)
                        (let ((w (codeql--org-table-cell-width (aref row i))))
                          (aset ws i w)
                          (aset widths i (max w (aref widths i)))))
                      ws))
                  all-rows))
         (alignments
          (vconcat (cl-loop for i below ncols collect
                            (codeql--org-table-column-alignment
                             (mapcar (lambda (row) (aref row i)) all-rows)))))
         (rule (concat "|" (mapconcat (lambda (w) (make-string (+ 2 w) ?-)) widths "+")
                       "|\n"))
         ;; org 9.5+ marks the padding around fields for bidi reordering
         (pre (if (boundp 'org-table--separator-space-pre)
                  org-table--separator-space-pre " "))
         (post (if (boundp 'org-table--separator-space-post)
                   org-table--separator-space-post " ")))
    (with-temp-buffer
      (insert rule)
      (cl-loop for row in all-rows
               for ws in cell-widths
               for first = t then nil do
               (dotimes (i ncols)
                 (let* ((spaces (- (aref widths i) (aref ws i)))
                        (prefix (pcase (aref alignments i)
                                  ("r" spaces)
                                  ("c" (/ spaces 2))
                                  (_ 0))))
                   (insert "|" pre
                           (make-string prefix ?\s)
                           (aref row i)
                           (make-string (- spaces prefix) ?\s)
                           post)))
               (insert "|\n")
               (when (and first header)
                 (insert rule)))
      (insert rule)
      (buffer-string))))

(defun codeql--escape-org-description (description)
  "Neutralize characters in DESCRIPTION that org would treat as markup."
  (if (string-match-p "[][=~_/+*<^\\]" description)
      (replace-regexp-in-string "[][=~_/+*<^\\]"
                                ;; this wraps with a zero width space ;)
                                (lambda (x) (format "​%s​" x)) description t t)
    description))

(defun codeql--printable-text (text)
  "Return TEXT on a single line, with control characters made visible."
  (if (string-match-p "[\0-\x1f\x7f]" text)
      (replace-regexp-in-string
       "[\0-\x1f\x7f]"
       (lambda (c) (string (if (eq (aref c 0) ?\x7f) ?␡ (+ ?␀ (aref c 0)))))
       (replace-regexp-in-string "[ \t]*\r?\n[ \t]*" " " text)
       t t)
    text))

(defun codeql--printable-label (label)
  "Return LABEL in a form that is visible and safe to render as org text.

Empty and whitespace-only labels get a placeholder, so their links remain
clickable, line breaks are collapsed and other control characters are shown
as their Unicode control pictures."
  (let ((label (format "%s" (or label ""))))
    (cond
     ((string-empty-p label) "[empty string]")
     ((string-match-p "\\`[[:space:]]+\\'" label)
      (format "[whitespace: \"%s\"]" (codeql--printable-text label)))
     (t (codeql--printable-text label)))))

(defun codeql--org-text (text)
  "Return TEXT escaped for display as literal text in org."
  (codeql--escape-org-description (codeql--printable-label text)))

(defun codeql--encode-link-path (path)
  "Percent encode the characters of PATH that org links in tables can't contain."
  (if (string-match-p "[%|]" path)
      (replace-regexp-in-string
       "[%|]" (lambda (c) (format "%%%02X" (aref c 0))) path t t)
    path))

(defun codeql--decode-link-path (path)
  "Reverse `codeql--encode-link-path' for PATH."
  (replace-regexp-in-string
   "%\\(25\\|7C\\)"
   (lambda (c) (if (string= (match-string 1 c) "25") "%" "|"))
   path t t))

(defvar codeql--source-link-prefix-box nil
  "When non-nil, a cons whose car caches `codeql--source-link-prefix'.

Bound around a rendering pass, so the source archive is located and
checked once rather than for every result node.")

(defun codeql--source-link-prefix ()
  "Return the encoded source archive root that result links point into."
  (or (car codeql--source-link-prefix-box)
      (progn
        (cl-assert codeql--database-source-archive-zip t)
        (cl-assert (codeql--file-exists-p codeql--database-source-archive-root) t)
        (let ((prefix (codeql--encode-link-path
                       ;; we've extracted to the expected location
                       (codeql--tramp-wrap codeql--database-source-archive-root))))
          (when codeql--source-link-prefix-box
            (setcar codeql--source-link-prefix-box prefix))
          prefix))))

(defun codeql--result-node-link (node)
  "Return the path of the codeql: link to the location of the visitable NODE."
  ;; since we have our own link type, also add in a column, and the end
  ;; of the location when known, see `codeql--parse-link-location'
  (let* ((url (codeql--result-node-url node))
         (end-line (and (listp url) (alist-get 'endLine url)))
         (end-column (and (listp url) (alist-get 'endColumn url))))
    (format "%s%s::%s:%s%s"
            (codeql--source-link-prefix)
            (codeql--encode-link-path (codeql--result-node-filename node))
            (codeql--result-node-line node)
            (codeql--result-node-column node)
            (if (and (natnump end-line) (natnump end-column))
                (format ":%s:%s" end-line end-column)
              ""))))

(defun codeql--result-node-to-org (node &optional custom-description)
  "Transform a result node into an org compatible link|string representation."
  (codeql--require-org)
  ;; https://orgmode.org/guide/Hyperlinks.html
  (if (codeql--result-node-visitable node)
      (let ((link (concat "codeql:" (codeql--result-node-link node)))
            (desc (codeql--printable-label (or custom-description
                                               (codeql--result-node-label node)))))
        (format "[[%s][%s]]"
                ;; escaping only affects brackets and backslashes
                (if (string-match-p "[][\\]" link) (org-link-escape link) link)
                (codeql--escape-org-description desc)))
    ;; not visitable, just return the label
    (codeql--org-text (codeql--result-node-label node))))

(defun codeql--org-list-from-nodes (parent-buffer nodes &optional header)
  "Turn a given list of PARENT-BUFFER context location NODES into an org-list.

Sets an optional HEADER."
  (with-temp-buffer
    (when header
      (insert header))
    (cl-loop for node in nodes
             for i below (length nodes) do
             ;; (codeql--print-node node)
             (let* ((prefix
                     (format
                      "%4s. %s %s" (1+ i)
                      (or (codeql--result-node-mark node) " ")
                      ;; make sure we have our buffer-local db state
                      (with-current-buffer parent-buffer
                        (codeql--result-node-to-org node))))
                    (suffix
                     (if-let ((url (and (codeql--result-node-visitable node)
                                        (codeql--result-node-url node))))
                         (format "%s%s"
                                 ;; set a custom description for this link
                                 (with-current-buffer parent-buffer
                                   (codeql--result-node-to-org node
                                                               (file-name-nondirectory
                                                                (codeql--uri-to-filename
                                                                 (json-pointer-get url "/uri")))))
                                 ;; org links don't support column offsets
                                 ;; so this is mostly just eye candy :P
                                 (codeql--location-position-text url))
                       ;; get ahead, but don't say nothing.
                       ""))
                    ;; do some basic ballpark alignment based on prefix label length
                    (align (- 50 (+ 10 (length (codeql--escape-org-description (codeql--result-node-label node)))))))
               ;; yolo alignment
               (insert (concat prefix (make-string (if (< align 0) 10 align) ?\s) suffix "\n"))))
    ;; return our nodes as org list
    (buffer-string)))

(defun codeql--raw-row-to-org-heading (row columns index result-set)
  "Return an org heading for the raw results ROW, a list of result nodes.

The heading lists the cells of ROW like a table row does, and its
properties hold the 0-based INDEX of ROW in the result set named
RESULT-SET, the location of its first cell that has one, and the value
of each cell under the name of its column in COLUMNS.  The current
buffer is the query buffer."
  (let ((seen (make-hash-table :test #'equal)))
    (concat
     (codeql--org-safe-heading
      (format "** %d. %s" (1+ index)
              (mapconcat (lambda (node)
                           (codeql--org-table-cell (codeql--result-node-to-org node)))
                         row " | ")))
     "\n"
     (codeql--org-property-drawer
      `(("CODEQL_KIND" . "result")
        ("CODEQL_QUERY_KIND" . "raw")
        ("CODEQL_RESULT_SET" . ,result-set)
        ("CODEQL_ROW" . ,(1+ index))
        ,@(codeql--result-location-properties
           (seq-find #'codeql--result-node-visitable row))
        ,@(cl-loop for node in row
                   for i from 1
                   for column = (and columns (< (1- i) (length columns)) (aref columns (1- i)))
                   for name = (codeql--org-property-name
                               (or (and column (json-pointer-get column "/name"))
                                   (format "col%d" i)))
                   for unique = (if (gethash name seen) (format "%s_%d" name i) name)
                   do (puthash unique t seen)
                   collect (cons (concat "CODEQL_COL_" unique)
                                 (codeql--printable-label
                                  (codeql--result-node-label node)))))))))

(defun codeql--query-results-to-org (query-results results-type &optional columns start result-set)
  "Turn QUERY-RESULTS of RESULTS-TYPE into an org data.

RESULTS-TYPE is `raw' for an org table of raw result rows, `raw-outline'
for raw result rows as org headings, see `codeql--raw-row-to-org-heading',
and `problem' or `path-problem' for problem results, which are org
headings.  The 0-based index of the first result is START, and the raw
results are from RESULT-SET, a result set name.  COLUMNS is the vector of
the columns of raw results, as decoded from the bqrs."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((parent-buffer (current-buffer))
        ;; reuse the cache of an enclosing rendering pass, if any
        (codeql--source-link-prefix-box (or codeql--source-link-prefix-box (list nil))))
    (with-temp-buffer
      (goto-char (point-min))
      (pcase results-type
        ;; raw result parsing of tuples
        ('raw
         ;; we go through the json rather than csv output of bqrs decode, so
         ;; that each cell's location data is handed to us and can be turned
         ;; into org links directly
         (insert
          (codeql--org-table
           ;; we pushed result tuples to head of list, so reverse for rendering
           (mapcar (lambda (row-data)
                     (mapcar (lambda (node)
                               ;; we use buffer-local variables here
                               (with-current-buffer parent-buffer
                                 (codeql--org-table-cell
                                  (codeql--result-node-to-org node))))
                             (reverse row-data)))
                   (reverse query-results))
           (when columns
             ;; columns are a vector, direct from the json
             (mapcar (lambda (col)
                       (let ((name (json-pointer-get col "/name"))
                             (kind (json-pointer-get col "/kind")))
                         (codeql--org-table-cell
                          (format "%s" (or name kind "(unknown)")))))
                     columns)))))
        ('raw-outline
         (cl-loop for row-data in (reverse query-results)
                  for index from (or start 0) do
                  (insert (with-current-buffer parent-buffer
                            (codeql--raw-row-to-org-heading
                             (reverse row-data) columns index result-set)))))
        ;; kind: problem and path-problem use the exact same SARIF renderer
        ((or 'problem 'path-problem)
         ;; generate an org tree off of a list structure
         (cl-loop for issue in query-results
                  for index from (or start 0)
                  for locations = (codeql--result-node-locations issue)
                  for related-locations = (codeql--result-node-related-locations issue)
                  for code-flows = (codeql--result-node-code-flows issue)
                  do
                  ;; add the locations for this issue, according to spec this can be up to 10
                  ;; but for code scanning etc. it can only have 1, nest flows either way.
                  (cl-loop for location in locations do
                           (insert
                            (concat
                             (if-let ((url (and (codeql--result-node-visitable location)
                                                (codeql--result-node-url location))))
                                 (format "** %s [%s] %s ... %s%s"
                                         (or (codeql--result-node-mark issue) " ")
                                         (codeql--result-node-rule-id issue)
                                         ;; swap sarif markdown links for org links if required
                                         (with-current-buffer parent-buffer
                                           (codeql--swap-sarif-links-for-org-links
                                            (codeql--result-node-label issue) related-locations))
                                         (with-current-buffer parent-buffer
                                           (codeql--result-node-to-org
                                            location
                                            (file-name-nondirectory
                                             (codeql--uri-to-filename
                                              (json-pointer-get url "/uri")))))
                                         (codeql--location-position-text url))
                               (format "** %s [%s] %s ... [location unknown]"
                                       (or (codeql--result-node-mark issue) " ")
                                       (codeql--result-node-rule-id issue)
                                       (with-current-buffer parent-buffer
                                         (codeql--swap-sarif-links-for-org-links
                                          (codeql--result-node-label issue) related-locations))))
                             "\n"
                             (codeql--org-property-drawer
                              `(("CODEQL_KIND" . "result")
                                ("CODEQL_QUERY_KIND" . ,(symbol-name results-type))
                                ("CODEQL_RESULT" . ,(1+ index))
                                ("CODEQL_RULE_ID" . ,(codeql--result-node-rule-id issue))
                                ("CODEQL_MESSAGE" . ,(codeql--sarif-message-text
                                                      (codeql--result-node-label issue)))
                                ,@(codeql--result-location-properties location)
                                ("CODEQL_PATHS" . ,(and code-flows
                                                        (apply #'+ (mapcar #'length code-flows))))))))
                           ;; add any codeflow paths and their associated nodes for this issue
                           (when code-flows
                             (cl-loop for path in code-flows
                                      for i below (length code-flows) do
                                      (cl-loop for nodes in path do
                                               ;; add the location|path nodes to the tree :)
                                               (insert (codeql--org-list-from-nodes
                                                        parent-buffer
                                                        nodes
                                                        (format "*** Path #%s\n" i))))))))))
      ;; return final org data
      (buffer-string))))

(defun codeql--hide-zero-width-spaces ()
  "Display the zero width spaces of escaped org text with no width at all.

By default graphical frames show them as thin spaces, which would offset the
columns of tables aligned by character width."
  (setq-local glyphless-char-display
              (let ((table (copy-sequence (default-value 'glyphless-char-display))))
                (aset table #x200b 'zero-width)
                table)))

;;; The org structure of results buffers
;;
;; A results buffer is an org document laid out as:
;;
;; * Query Source           CODEQL_KIND: query-source, folded initially
;; ** Originating Query     file: link to the query that ran
;; ** Evaluated Code        quick evaluations: the submitted code, verbatim
;; * Results                CODEQL_KIND: results
;; ** <result>              CODEQL_KIND: result, one per problem or raw row
;; *** Path #N              path-problem paths
;; * Results Footer         #+KEYWORD: metadata
;;
;; Raw results shown as a table have it directly under Results instead.

(defvar-local codeql--results-context nil
  "What the results of this buffer came from, a plist.

:provenance describes the CodeQL code that ran, see
`codeql--query-provenance', :database is the database it ran on and
:query-kind is either \"problem\", \"path-problem\" or \"raw\".")

(defun codeql--org-property-value (value)
  "Return VALUE as the text of an org property value, or nil if it is empty.

Line breaks are collapsed and control characters made visible, so the
value stays on one line.  Brackets that could start or end a link are
separated by a zero width space."
  (when value
    (let ((text (string-trim (codeql--printable-text (format "%s" value)))))
      (unless (string-empty-p text)
        (replace-regexp-in-string "\\[\\[\\|\\]\\]"
                                  (lambda (b) (concat (substring b 0 1) "\u200b" (substring b 1)))
                                  text t t)))))

(defun codeql--org-property-name (name)
  "Return NAME as an org property name made of A-Z, 0-9 and _."
  (let ((name (replace-regexp-in-string "[^A-Z0-9_]+" "_" (upcase (format "%s" name)) t t)))
    (if (string-match-p "\\`_*\\'" name) "UNNAMED" name)))

(defun codeql--org-property-drawer (properties)
  "Return an org property drawer holding PROPERTIES.

PROPERTIES is a list of (NAME . VALUE) pairs, see
`codeql--org-property-value'.  Properties without a value are left out."
  (concat ":PROPERTIES:\n"
          (mapconcat (lambda (property)
                       (when-let ((value (codeql--org-property-value (cdr property))))
                         (format ":%s: %s\n" (car property) value)))
                     properties "")
          ":END:\n"))

(defun codeql--org-file-link (path &optional search description)
  "Return an org file: link to PATH, with an optional SEARCH option.

DESCRIPTION defaults to the file name of PATH."
  (codeql--require-org)
  (format "[[%s][%s]]"
          (org-link-escape (concat "file:" path (if search (format "::%s" search) "")))
          (codeql--org-text (or description (file-name-nondirectory path)))))

(defun codeql--org-src-block (source &optional language)
  "Return an org src block of LANGUAGE (default: ql) that holds SOURCE.

Lines that org would read as headings or keywords are escaped with a
comma, which org removes again when the block is read or edited.  The
-i switch keeps the indentation of SOURCE."
  (codeql--require-org)
  (let ((body (org-escape-code-in-string source)))
    (concat (format "#+begin_src %s -i\n" (or language "ql"))
            body
            (unless (or (string-empty-p body) (string-suffix-p "\n" body)) "\n")
            "#+end_src\n")))

(defun codeql--session-action-description (provenance)
  "Describe what the session evaluation of PROVENANCE evaluated."
  (pcase (plist-get provenance :action)
    ('select "query")
    ('expression "expression")
    ('formula "formula")
    ('predicate (if (plist-get provenance :count)
                    "quick evaluation count of a predicate"
                  "quick evaluation of a predicate"))
    ('type (if (plist-get provenance :count) "count of a type" "values of a type"))
    (_ "input")))

(defun codeql--results-session-source-org (provenance)
  "Return the body of the Query Source section for session PROVENANCE.

See `codeql--session-run'."
  (concat
   "** Evaluated Code\n"
   (format "%s %s of session %s:\n"
           (or (plist-get provenance :frontend) "Session")
           (codeql--session-action-description provenance)
           (codeql--org-text (format "%s" (plist-get provenance :session))))
   (codeql--org-src-block (or (plist-get provenance :input) ""))
   "** Session Module\n"
   "The query module that ran, with the definitions of the session:\n"
   (codeql--org-src-block (or (plist-get provenance :module) ""))))

(defun codeql--results-query-source-org (context)
  "Return the Query Source section for the results of CONTEXT.

See `codeql--results-context'."
  (let* ((provenance (plist-get context :provenance))
         (kind (plist-get provenance :kind))
         (path (plist-get provenance :path))
         (session (eq kind 'session))
         (quick-eval (eq kind 'quick-eval))
         (sarif (memq kind '(sarif mrva)))
         (mrva (eq kind 'mrva)))
    (concat
     "* Query Source\n"
     (codeql--org-property-drawer
      `(("CODEQL_KIND" . "query-source")
        ("CODEQL_EVALUATION" . ,(cond (session "session")
                                      (mrva "variant-analysis")
                                      (sarif "sarif")
                                      ((not quick-eval) "query")
                                      ((plist-get provenance :count) "quick-eval-count")
                                      (t "quick-eval")))
        ("CODEQL_SESSION" . ,(and session (plist-get provenance :session)))
        ("CODEQL_QUERY" . ,path)
        ("CODEQL_DATABASE" . ,(plist-get context :database))
        ,@(when mrva
            `(("CODEQL_MRVA_SESSION" . ,(plist-get provenance :session))
              ("CODEQL_MRVA_RUN" . ,(plist-get provenance :run))
              ("CODEQL_MRVA_CONTROLLER" . ,(plist-get provenance :controller))
              ("CODEQL_MRVA_REPOSITORY" . ,(plist-get provenance :repository))))
        ,@(when sarif
            `(("CODEQL_SARIF" . ,(plist-get provenance :sarif))
              ("CODEQL_TOOL" . ,(string-join (plist-get provenance :tools) ", "))
              ("CODEQL_REPOSITORY_URI" . ,(plist-get provenance :repository-uri))
              ("CODEQL_REVISION_ID" . ,(plist-get provenance :revision-id))))
        ("VISIBILITY" . "folded")))
     (when session
       (codeql--results-session-source-org provenance))
     (when path
       (concat "** Originating Query\n" (codeql--org-file-link path) "\n"))
     (when quick-eval
       (let ((line (plist-get provenance :line))
             (column (plist-get provenance :column)))
         (concat
          "** Evaluated Code\n"
          (format "%s%s%s:\n"
                  (if (plist-get provenance :count) "Quick evaluation count" "Quick evaluation")
                  (cond ((plist-get provenance :predicate) " of the enclosing predicate")
                        ((plist-get provenance :at-point) " at point")
                        (t " of the region"))
                  (if (and path line)
                      (format " at %s" (codeql--org-file-link
                                        path line
                                        (format "%s:%s:%s" (file-name-nondirectory path)
                                                line (or column 1))))
                    ""))
          (codeql--org-src-block (or (plist-get provenance :source) "")))))
     (when mrva
       (concat
        "** Submitted Query\n"
        (if-let ((source (plist-get provenance :source)))
            (concat
             (if (plist-get provenance :source-submitted)
                 (format "The query of run %s, as submitted to %s:\n"
                         (plist-get provenance :run) (plist-get provenance :controller))
               (format "The query pack of run %s could not be fetched, %s:\n"
                       (plist-get provenance :run)
                       "this is the query file as it is now"))
             (codeql--org-src-block source))
          (format "The query of run %s could not be found.\n" (plist-get provenance :run)))))
     (when sarif
       (concat
        (when-let ((sarif-path (plist-get provenance :sarif)))
          (concat "** Originating SARIF\n" (codeql--org-file-link sarif-path) "\n"))
        (when-let ((rules (plist-get provenance :rules)))
          (concat "** Rules\n"
                  (mapconcat (lambda (rule)
                               (format "- %s%s\n"
                                       (codeql--org-text (plist-get rule :id))
                                       (if-let ((name (seq-find
                                                       (lambda (name)
                                                         (and name (not (equal name (plist-get rule :id)))))
                                                       (list (plist-get rule :name)
                                                             (plist-get rule :description)))))
                                           (concat ": " (codeql--org-text name))
                                         "")))
                             rules ""))))))))

(defun codeql--results-section-org (context)
  "Return the heading of the Results section for the results of CONTEXT."
  (concat "* Results\n"
          (codeql--org-property-drawer
           `(("CODEQL_KIND" . "results")
             ("CODEQL_QUERY_KIND" . ,(plist-get context :query-kind))))))

(defun codeql--result-location-properties (node)
  "Return org properties describing the location of the result NODE."
  (when (and node (codeql--result-node-visitable node))
    (let ((url (codeql--result-node-url node)))
      `(("CODEQL_FILE" . ,(codeql--result-node-filename node))
        ("CODEQL_LINE" . ,(codeql--result-node-line node))
        ("CODEQL_COLUMN" . ,(codeql--result-node-column node))
        ("CODEQL_END_LINE" . ,(and (listp url) (alist-get 'endLine url)))
        ("CODEQL_END_COLUMN" . ,(and (listp url) (alist-get 'endColumn url)))))))

(defun codeql--sarif-message-text (message)
  "Return SARIF MESSAGE as plain text, with links as their text."
  (mapconcat (lambda (component) (if (stringp component) component (car component)))
             (codeql--parse-sarif-message (or message "")) ""))

(defun codeql--org-safe-heading (heading)
  "Return HEADING so that org doesn't read the end of it as tags."
  (if (string-match-p "[ \t]:[^ \t\n]+:[ \t]*\\'" heading)
      (concat heading "\u200b")
    heading))

(defun codeql--results-initial-visibility ()
  "Fold the Query Source section and the property drawers of this buffer.

Everything else is left as it is, so the results remain visible."
  (save-excursion
    (if (fboundp 'org-fold-hide-drawer-all)
        (org-fold-hide-drawer-all)
      (org-cycle-hide-drawers 'all))
    (goto-char (point-min))
    (when (re-search-forward "^\\* Query Source[ \t]*$" nil t)
      (beginning-of-line)
      (if (fboundp 'org-fold-subtree)
          (org-fold-subtree t)
        (outline-hide-subtree)))))

(defvar codeql-results-mode-map (make-sparse-keymap)
  "Keymap for `codeql-results-mode'.")

(define-derived-mode codeql-results-mode org-mode "CodeQL-Results"
  "Major mode for CodeQL query results, derived from `org-mode'.

Query results, compared results and the saved results of query history
are shown in this mode, so they can have key bindings of their own in
`codeql-results-mode-map' that leave other org buffers alone.  Its
parent `org-mode-map' still applies, and `org-mode-hook' still runs.

\{codeql-results-mode-map}"
  (codeql--hide-zero-width-spaces)
  (setq-local next-error-function #'codeql--results-next-error)
  ;; saved results, rendered results are folded once they are filled in
  (codeql--results-initial-visibility))

;; the results of query history are saved as BQRS-PATH.org
(add-to-list 'auto-mode-alist '("\\.bqrs\\.org\\'" . codeql-results-mode))

(defun codeql--org-render-sarif-results (org-data query-buffer &optional footer marker context)
  "Render ORG-DATA including an optional FOOTER.

CONTEXT describes where the results came from, see
`codeql--results-context'."
  ;; sarif results are org trees
  (let ((buffer
         (generate-new-buffer
          (format "* codeql-org-results:%s *" (if marker marker "")))))
    (with-current-buffer buffer
      (codeql-results-mode)
      (setq codeql--results-context context)
      (codeql--raw-results-fill-buffer org-data footer)
      (setq buffer-read-only t)
      (setq codeql--org-query-buffer query-buffer)
      (when codeql-results-diagnostics
        (codeql-results-diagnostics-mode 1))
      (save-excursion
        (switch-to-buffer-other-window buffer))
      (buffer-string))))

(defvar-local codeql--raw-results-pagination nil
  "Pagination state of a results buffer.

A plist whose :kind is either `raw' for result set tables, or `sarif' for
problem and path-problem results.  Both kinds have the keys :page, the
0-based current page, :page-size, :total-rows and :footer.

Raw results also have :source-bqrs-path, the bqrs the query produced, and
:bqrs-path, the bqrs pages are decoded from, which is a sorted copy when
:sort is a list of (COLUMN . DIRECTION) sort keys.  :result-sets holds the
alists of all result sets as reported by `codeql bqrs info', :result-set
the name of the shown one, :offsets the vector of page byte offsets as
computed by `codeql bqrs info --paginate-rows', or nil for a single page,
and :style, see `codeql-raw-results-style'.

:where is a list of (COLUMN OPERATOR VALUE) conditions rows must all meet,
see `codeql-results-filter', and :projection nil or the list of the
columns to show, see `codeql-results-project'.  COLUMNs are 0-based
indexes into the columns of the result set.  When :where is non-nil, the
whole result set is decoded into :decoded, a list (BQRS-PATH RESULT-SET
TUPLES COLUMNS), and pages are cut from :tuples, the vector of the rows
that meet the conditions, whose columns are :columns.  :total-rows is then
the number of those rows, and :source-rows that of the whole result set.

SARIF results have :results, the vector of all parsed SARIF results,
and :link-prefix, see `codeql--sarif-results-to-org'.")

(defvar-local codeql--raw-results-page-cache nil
  "Rendered org data of recently visited pages, as (PAGE . ORG-DATA) entries.

Most recently used entries come first, see `codeql-results-page-cache-size'.")

(defun codeql--raw-results-fill-buffer (org-data &optional footer)
  "Replace the current buffer contents with results ORG-DATA and FOOTER.

ORG-DATA is an aligned table of raw results, see `codeql--org-table', or
result headings.  It goes into the Results section, after the Query
Source section described by `codeql--results-context'.  Point ends up at
the Results section."
  (codeql--require-org)
  (let ((inhibit-read-only t))
    (unless (derived-mode-p 'codeql-results-mode)
      (let ((context codeql--results-context))
        (codeql-results-mode)
        (setq codeql--results-context context)))
    (erase-buffer)
    (insert (codeql--results-query-source-org codeql--results-context))
    (let ((results (point)))
      (insert (codeql--results-section-org codeql--results-context)
              org-data)
      (unless (bolp)
        (insert "\n"))
      ;; only add footer after the results
      (when footer
        (insert "\n* Results Footer\n")
        (insert footer))
      (codeql--results-initial-visibility)
      (goto-char results))
    (codeql--diagnostics-results-changed)))

(defun codeql--org-render-raw-query-results (org-data query-buffer &optional footer marker pagination context)
  "Render ORG-DATA including an optional FOOTER.

PAGINATION is an optional plist describing a paginated result set, see
`codeql--raw-results-pagination'.  CONTEXT describes where the results
came from, see `codeql--results-context'."
  ;; raw results are org tables or headings
  (let ((buffer
         (generate-new-buffer
          (format "* codeql-org-results:%s *" (if marker marker "")))))
    (with-current-buffer buffer
      (codeql-results-mode)
      (setq codeql--results-context context)
      (setq codeql--org-query-buffer query-buffer)
      (when pagination
        (setq codeql--raw-results-pagination pagination)
        (codeql--raw-results-cache-put (plist-get pagination :page) org-data)
        (codeql-results-pagination-mode 1))
      (codeql--raw-results-fill-buffer
       org-data
       (if pagination (codeql--raw-results-pagination-footer) footer))
      (setq buffer-read-only t)
      (when codeql-results-diagnostics
        (codeql-results-diagnostics-mode 1))
      (save-excursion
        (switch-to-buffer-other-window buffer))
      (buffer-string))))

;;; Pagination of raw results

(defun codeql--raw-results-select-result-set (bqrs-info)
  "Return the alist describing the result set to render from BQRS-INFO.

Prefers #select, otherwise the first result set that holds any rows."
  (let ((result-sets (append (alist-get 'result-sets bqrs-info) nil)))
    (or (cl-find "#select" result-sets
                 :key (lambda (rs) (alist-get 'name rs)) :test #'equal)
        (cl-find-if (lambda (rs) (> (or (alist-get 'rows rs) 0) 0)) result-sets)
        (car result-sets))))

(defun codeql--raw-results-pages (pagination)
  "Return the number of pages described by PAGINATION."
  (if-let ((offsets (plist-get pagination :offsets)))
      (max 1 (length offsets))
    (max 1 (ceiling (or (plist-get pagination :total-rows) 0)
                    (max 1 (or (plist-get pagination :page-size) 1))))))

(defun codeql--sarif-results-p (pagination)
  "Return non-nil if PAGINATION describes problem or path-problem results."
  (eq (plist-get pagination :kind) 'sarif))

(defun codeql--sarif-results-to-org (results start end &optional link-prefix)
  "Return org data for the SARIF RESULTS vector from index START below END.

Result links point into the source archive of the active database,
unless LINK-PREFIX is non-nil, in which case it is used instead, e.g.
the empty string for results whose locations are files on disk."
  (let ((codeql--source-link-prefix-box (list link-prefix))
        (n (length results)))
    (mapconcat
     #'identity
     (cl-loop for i from start below (min end n)
              for result = (aref results i)
              for code-flows = (json-pointer-get result "/codeFlows")
              do (when (zerop (% (- i start) 50))
                   (message "Rendering SARIF results ... %s/%s" (1+ i) n))
              collect
              (codeql--query-results-to-org
               (list (codeql--issue-with-nodes
                      code-flows
                      (json-pointer-get result "/locations")
                      (json-pointer-get result "/relatedLocations")
                      (json-pointer-get result "/message/text")
                      (json-pointer-get result "/ruleId")))
               (if code-flows 'path-problem 'problem)
               nil
               i))
     "")))

(defun codeql--raw-results-cache-get (page)
  "Return cached org data for PAGE in the current results buffer, or nil.

A hit marks PAGE as most recently used."
  (when-let ((entry (assq page codeql--raw-results-page-cache)))
    (setq codeql--raw-results-page-cache
          (cons entry (delq entry codeql--raw-results-page-cache)))
    (cdr entry)))

(defun codeql--raw-results-cache-put (page org-data)
  "Cache ORG-DATA for PAGE, evicting the least recently used pages."
  (when (> codeql-results-page-cache-size 0)
    (setq codeql--raw-results-page-cache
          (cons (cons page org-data)
                (assq-delete-all page codeql--raw-results-page-cache)))
    (when (> (length codeql--raw-results-page-cache) codeql-results-page-cache-size)
      (setcdr (nthcdr (1- codeql-results-page-cache-size) codeql--raw-results-page-cache)
              nil))))

(defun codeql--raw-results-row-range (pagination)
  "Return the 1-based (FIRST . LAST) rows of the current page in PAGINATION."
  (let ((page (plist-get pagination :page))
        (page-size (plist-get pagination :page-size)))
    (cons (1+ (* page page-size))
          (min (plist-get pagination :total-rows) (* (1+ page) page-size)))))

(defun codeql--raw-results-state-column-names (state)
  "Return the column names of the result set shown by STATE."
  (codeql--raw-results-column-names
   (cl-find (plist-get state :result-set) (plist-get state :result-sets)
            :key (lambda (rs) (alist-get 'name rs)) :test #'equal)))

(defun codeql--raw-results-column-name (state column)
  "Return the name of the 0-based COLUMN of the result set shown by STATE."
  (or (nth column (codeql--raw-results-state-column-names state))
      (format "column %d" (1+ column))))

(defun codeql--raw-results-sort-description (state)
  "Return a description of how the results described by STATE are sorted."
  (if-let ((sort (plist-get state :sort)))
      (mapconcat (lambda (key)
                   (format "%s %s" (codeql--raw-results-column-name state (car key)) (cdr key)))
                 sort ", ")
    "original order"))

(defun codeql--raw-results-condition-description (state condition)
  "Return a description of the filter CONDITION of the results of STATE."
  (let ((value (nth 2 condition)))
    (format "%s %s %s" (codeql--raw-results-column-name state (nth 0 condition))
            (nth 1 condition)
            (if (string-match-p "\\`[^[:space:]\"]+\\'" value) value (prin1-to-string value)))))

(defun codeql--raw-results-filter-description (state)
  "Return a description of the filter of STATE, or nil if there is none."
  (when-let ((where (plist-get state :where)))
    (mapconcat (lambda (condition) (codeql--raw-results-condition-description state condition))
               where " and ")))

(defun codeql--raw-results-projection-description (state)
  "Return a description of the projection of STATE, or nil if there is none."
  (when-let ((projection (plist-get state :projection)))
    (mapconcat (lambda (column) (codeql--raw-results-column-name state column))
               projection ", ")))

(defun codeql--raw-results-rows-description (state)
  "Return a description of the number of rows STATE shows."
  (if (plist-get state :where)
      (format "%d, filtered from %d" (plist-get state :total-rows) (plist-get state :source-rows))
    (format "%d" (plist-get state :total-rows))))

(defun codeql--raw-results-pagination-footer ()
  "Return the results footer for the current paginated results buffer."
  (let* ((pagination codeql--raw-results-pagination)
         (page (plist-get pagination :page))
         (total-rows (plist-get pagination :total-rows))
         (rows (codeql--raw-results-row-range pagination))
         (first-row (car rows))
         (last-row (cdr rows)))
    (concat (or (plist-get pagination :footer) "")
            (if (codeql--sarif-results-p pagination)
                (format "#+RESULTS_PAGE: %d/%d\n#+RESULTS_ALERTS: %d-%d of %d\n"
                        (1+ page) (codeql--raw-results-pages pagination)
                        first-row last-row total-rows)
              (concat
               (format "#+RESULT_SET: %s\n#+RESULTS_SORT: %s\n"
                       (plist-get pagination :result-set)
                       (codeql--raw-results-sort-description pagination))
               (when-let ((filter (codeql--raw-results-filter-description pagination)))
                 (format "#+RESULTS_FILTER: %s\n" filter))
               (when-let ((projection (codeql--raw-results-projection-description pagination)))
                 (format "#+RESULTS_COLUMNS: %s\n" projection))
               (format "#+RESULTS_PAGE: %d/%d\n#+RESULTS_ROWS: %d-%d of %s\n"
                       (1+ page) (codeql--raw-results-pages pagination)
                       first-row last-row
                       (if (plist-get pagination :where)
                           (format "%d (filtered from %d)"
                                   total-rows (plist-get pagination :source-rows))
                         total-rows)))))))

(defun codeql--raw-results-header-line ()
  "Return a header line describing the current results page."
  (when codeql--raw-results-pagination
    (let* ((pagination codeql--raw-results-pagination)
           (page (plist-get pagination :page))
           (rows (codeql--raw-results-row-range pagination)))
      (let ((key (lambda (command)
                   (substitute-command-keys
                    (format "\\<codeql-results-pagination-mode-map>\\[%s]" command))))
            ;; the header line is a mode line construct, so escape any %
            (text (lambda (s) (replace-regexp-in-string "%" "%%" s t t))))
        (if (codeql--sarif-results-p pagination)
            (format " Alerts page %d/%d (results %d-%d of %d)   %s next, %s previous, %s jump"
                    (1+ page) (codeql--raw-results-pages pagination)
                    (car rows) (cdr rows)
                    (plist-get pagination :total-rows)
                    (funcall key 'codeql-results-next-page)
                    (funcall key 'codeql-results-previous-page)
                    (funcall key 'codeql-results-goto-page))
          (let ((filter (codeql--raw-results-filter-description pagination))
                (projection (codeql--raw-results-projection-description pagination)))
            (format " %s, %s%s%s: page %d/%d (rows %d-%d of %s)   %s next, %s previous, %s jump, %s sort, %s filter, %s columns, %s reset, %s result set"
                    (funcall text (plist-get pagination :result-set))
                    (funcall text (codeql--raw-results-sort-description pagination))
                    (if filter (funcall text (format ", where %s" filter)) "")
                    (if projection (funcall text (format ", columns %s" projection)) "")
                    (1+ page) (codeql--raw-results-pages pagination)
                    (car rows) (cdr rows)
                    (codeql--raw-results-rows-description pagination)
                    (funcall key 'codeql-results-next-page)
                    (funcall key 'codeql-results-previous-page)
                    (funcall key 'codeql-results-goto-page)
                    (funcall key 'codeql-results-sort)
                    (funcall key 'codeql-results-filter)
                    (funcall key 'codeql-results-project)
                    (funcall key 'codeql-results-reset)
                    (funcall key 'codeql-results-select-result-set))))))))

(defun codeql--raw-tuples-to-query-results (tuples)
  "Transform raw result TUPLES into a list of result node rows."
  (let ((query-results nil))
    ;; tuples are array of tuple, tuple are array of element
    (cl-loop for tuple across tuples do
             (let ((row-data nil))
               (cl-loop for element across tuple do
                        (cond
                         ;; node with location info
                         ((and (listp element)
                               (codeql--location-url (json-pointer-get element "/url")))
                          (let* ((url (codeql--location-url (json-pointer-get element "/url")))
                                 (node (codeql--result-node-create
                                        :label (json-pointer-get element "/label")
                                        :mark "→"
                                        :filename (codeql--uri-to-filename
                                                   (json-pointer-get url "/uri"))
                                        :line (json-pointer-get url "/startLine")
                                        :column (json-pointer-get url "/startColumn")
                                        :visitable t
                                        :url url)))
                            (cl-pushnew node row-data)))
                         ;; node with no location info, but with a label
                         ((and (listp element)
                               (json-pointer-get element "/label"))
                          (let ((node (codeql--result-node-create
                                       :label (json-pointer-get element "/label")
                                       :mark "≔")))
                            (cl-pushnew node row-data)))
                         ;; everything else is a literal node
                         (t
                          (let ((node (codeql--result-node-create
                                       :label element
                                       :mark "≔")))
                            (cl-pushnew node row-data)))))
               ;; represent each tuple as a row of node columns
               (cl-pushnew row-data query-results)))
    query-results))

(defun codeql--raw-results-project (vector projection)
  "Return the elements of VECTOR at the column indexes of PROJECTION.

When PROJECTION is nil, return VECTOR."
  (if projection
      (vconcat (mapcar (lambda (column) (aref vector column)) projection))
    vector))

(defun codeql--raw-results-tuples-to-org (tuples columns start result-set page-size
                                                 &optional style projection)
  "Return org data for the raw result TUPLES of RESULT-SET, or nil if none.

COLUMNS is the vector of the columns of TUPLES, START the 0-based index of
the first of them, PAGE-SIZE the number of rows of a page, STYLE either
`table' (the default) or `outline' and PROJECTION nil or the list of the
0-based columns to show, see `codeql-results-project'."
  (when (> (length tuples) 0)
    ;; size the org-table conversion limit by this buffer's page size, which
    ;; may differ from the current `codeql-max-raw-results'
    (let ((codeql-max-raw-results (max page-size codeql-max-raw-results)))
      (codeql--query-results-to-org
       (codeql--raw-tuples-to-query-results
        (if projection
            (cl-map 'vector (lambda (tuple) (codeql--raw-results-project tuple projection)) tuples)
          tuples))
       (if (eq style 'outline) 'raw-outline 'raw)
       (and columns (codeql--raw-results-project columns projection))
       start
       result-set))))

(defun codeql--raw-results-page-to-org (bqrs-path result-set offsets page page-size
                                                  &optional style projection tuples columns)
  "Return org data for PAGE of RESULT-SET in BQRS-PATH, or nil if empty.

PAGE is 0-based and indexes into the byte OFFSETS vector of pages holding
PAGE-SIZE rows.  When OFFSETS is nil the whole result set is decoded.
STYLE is either `table' (the default) or `outline', see
`codeql-raw-results-style', and PROJECTION nil or the list of the columns
to show.  When TUPLES is non-nil, the page is cut from that vector of
already decoded rows, whose columns are COLUMNS, instead."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (if tuples
      (let ((start (* page page-size)))
        (codeql--raw-results-tuples-to-org
         (cl-subseq tuples (min start (length tuples))
                    (min (+ start page-size) (length tuples)))
         columns start result-set page-size style projection))
    (when-let* ((json-data (codeql--bqrs-to-json
                            bqrs-path "string,url" result-set
                            (when offsets page-size)
                            (when offsets (aref offsets page))))
                (json (json-parse-string json-data :object-type 'alist)))
      (codeql--raw-results-tuples-to-org
       (alist-get 'tuples json) (alist-get 'columns json)
       (if offsets (* page page-size) 0)
       result-set (if offsets page-size 0) style projection))))

(defun codeql--raw-results-sorted-path (bqrs-path result-set sort)
  "Return the path of the copy of RESULT-SET of BQRS-PATH sorted by SORT."
  (format "%s.sorted-%s.bqrs" bqrs-path (md5 (format "%s\0%S" result-set sort))))

(defun codeql--raw-results-sorted-bqrs (bqrs-path result-set sort)
  "Return a bqrs file holding RESULT-SET of BQRS-PATH sorted by SORT.

SORT is a list of (COLUMN . DIRECTION) sort keys with a 0-based COLUMN
and a DIRECTION of either \"asc\" or \"desc\".  Rows are ordered by the
first key, rows that are equal in it by the second, and so on.  Sorted
copies are kept next to BQRS-PATH and reused."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((sorted-path (codeql--raw-results-sorted-path bqrs-path result-set sort)))
    (if (codeql--file-exists-p sorted-path)
        sorted-path
      (message "Sorting results ...")
      (when (codeql--cli-command-to-string
             (list "bqrs" "decode" "--format=bqrs"
                   (format "--result-set=%s" result-set)
                   (format "--sort-key=%s"
                           (mapconcat (lambda (key) (number-to-string (car key))) sort ","))
                   (format "--sort-direction=%s" (mapconcat #'cdr sort ","))
                   (format "--output=%s" (codeql--tramp-unwrap sorted-path))
                   "--" (codeql--tramp-unwrap bqrs-path)))
        sorted-path))))

(defconst codeql--raw-results-operators '("=" "!=" "<" "<=" ">" ">=" "~" "!~")
  "The operators of raw results filter conditions, see `codeql-results-filter'.")

(defun codeql--raw-results-cell-value (element)
  "Return the value of the decoded bqrs tuple ELEMENT that filters compare.

That is the label of entities, and the number or string of literals."
  (cond ((consp element) (or (alist-get 'label element) ""))
        ((eq element t) "true")
        ((eq element :false) "false")
        ((memq element '(nil :null)) "")
        (t element)))

(defun codeql--raw-results-number (value)
  "Return VALUE as a number, or nil if it is neither a number nor numeric."
  (cond ((numberp value) value)
        ((and (stringp value)
              (string-match-p
               "\\`[-+]?\\([0-9]+\\.?[0-9]*\\|\\.[0-9]+\\)\\([eE][-+]?[0-9]+\\)?\\'" value))
         (string-to-number value))))

(defun codeql--raw-results-condition-p (value operator operand)
  "Return non-nil if the cell VALUE meets the condition OPERATOR OPERAND.

The regexp OPERATORs ~ and !~ match the OPERAND string against VALUE.
The others compare numerically when both VALUE and OPERAND are numbers,
and as strings otherwise."
  (let ((string (format "%s" value)))
    (pcase operator
      ("~" (string-match-p operand string))
      ("!~" (not (string-match-p operand string)))
      (_
       (let* ((a (codeql--raw-results-number value))
              (b (codeql--raw-results-number operand))
              (order (if (and a b)
                         (cond ((< a b) -1) ((> a b) 1) (t 0))
                       (let ((c (compare-strings string nil nil operand nil nil)))
                         (cond ((eq c t) 0) ((< c 0) -1) (t 1))))))
         (pcase operator
           ("=" (= order 0))
           ("!=" (/= order 0))
           ("<" (< order 0))
           ("<=" (<= order 0))
           (">" (> order 0))
           (">=" (>= order 0))
           (_ (error "Unknown filter operator: %s" operator))))))))

(defun codeql--raw-results-filter-tuples (tuples where)
  "Return the vector of the TUPLES that meet all conditions of WHERE."
  (cl-remove-if-not
   (lambda (tuple)
     (cl-every (lambda (condition)
                 (codeql--raw-results-condition-p
                  (codeql--raw-results-cell-value (aref tuple (nth 0 condition)))
                  (nth 1 condition) (nth 2 condition)))
               where))
   tuples))

(defun codeql--raw-results-decode-all (bqrs-path result-set)
  "Decode all rows of RESULT-SET in BQRS-PATH.

Return a list (BQRS-PATH RESULT-SET TUPLES COLUMNS) of the vectors of the
decoded rows and of their columns."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (message "Decoding all rows of %s ..." result-set)
  (let* ((json-data (or (codeql--bqrs-to-json bqrs-path "string,url" result-set)
                        (user-error "Failed to decode result set %s" result-set)))
         (json (json-parse-string json-data :object-type 'alist)))
    (list bqrs-path result-set
          (or (alist-get 'tuples json) [])
          (alist-get 'columns json))))

(defun codeql--raw-results-decoded-p (decoded bqrs-path result-set)
  "Return non-nil if DECODED holds the rows of RESULT-SET of BQRS-PATH."
  (and decoded (equal (nth 0 decoded) bqrs-path) (equal (nth 1 decoded) result-set)))

(defun codeql--raw-results-setup (bqrs-path result-sets result-set footer
                                            &optional ops style decoded)
  "Prepare RESULT-SET of BQRS-PATH for display with the table operations OPS.

RESULT-SETS holds the alists of all result sets in BQRS-PATH as reported
by `codeql bqrs info', and RESULT-SET is the alist of the one to show.
OPS is a plist of the :sort, :where and :projection of the rows to show,
see `codeql--raw-results-pagination'.  STYLE defaults to
`codeql-raw-results-style'.  DECODED is nil or a list holding the
:decoded rows of a previous setup, which are reused when they are those
of the same sorted result set; rows decoded anew replace them in DECODED,
even when no row meets the conditions.

Return a cons of the results state, see `codeql--raw-results-pagination',
and the org data of its first page, or nil when there is nothing to show.
Signal a user error when no row meets the conditions of :where."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let* ((name (alist-get 'name result-set))
         (sort (plist-get ops :sort))
         (where (plist-get ops :where))
         (projection (plist-get ops :projection))
         (source-rows (or (alist-get 'rows result-set) 0))
         (decode-path (if sort
                          (or (codeql--raw-results-sorted-bqrs bqrs-path name sort)
                              (user-error "Failed to sort result set %s" name))
                        bqrs-path))
         (decoded (when where
                    (if (codeql--raw-results-decoded-p (car decoded) decode-path name)
                        (car decoded)
                      (let ((rows (codeql--raw-results-decode-all decode-path name)))
                        (when decoded (setcar decoded rows))
                        rows))))
         (tuples (when where
                   (codeql--raw-results-filter-tuples (nth 2 decoded) where)))
         (total-rows (if where (length tuples) source-rows))
         (offsets
          (when (and (not where) (> total-rows codeql-max-raw-results))
            (when-let ((info (codeql--bqrs-info decode-path codeql-max-raw-results name)))
              (alist-get 'offsets
                         (alist-get 'pagination
                                    (cl-find name (alist-get 'result-sets info)
                                             :key (lambda (rs) (alist-get 'name rs))
                                             :test #'equal))))))
         (offsets (and (> (length offsets) 1) offsets))
         (page-size (if (or offsets where) codeql-max-raw-results (max total-rows 1)))
         (style (or style codeql-raw-results-style)))
    (when (and where (zerop total-rows))
      (user-error "No rows of %s meet %s" name
                  (codeql--raw-results-filter-description
                   (list :result-set name :result-sets result-sets :where where))))
    (when (and (not where) (> total-rows codeql-max-raw-results) (not offsets))
      (message "Could not compute result pagination offsets, rendering all %d rows."
               total-rows))
    (when (> total-rows 0)
      (when-let ((org-data (codeql--raw-results-page-to-org
                            decode-path name offsets 0 page-size style projection
                            tuples (nth 3 decoded))))
        (cons (list :kind 'raw
                    :source-bqrs-path bqrs-path
                    :bqrs-path decode-path
                    :result-sets result-sets
                    :result-set name
                    :sort sort
                    :where where
                    :projection projection
                    :decoded decoded
                    :tuples tuples
                    :columns (nth 3 decoded)
                    :offsets offsets
                    :page 0
                    :total-rows total-rows
                    :source-rows source-rows
                    :page-size page-size
                    :style style
                    :footer footer)
              org-data)))))

(defun codeql--results-query-gone ()
  "Signal that the query buffer of these results is gone, and what to do."
  (let ((path (plist-get (plist-get codeql--results-context :provenance) :path)))
    (user-error "The query buffer of these results was killed: open %s again, and %s reloads them from its history"
                (if path (abbreviate-file-name path) "the query")
                (codeql--query-key 'codeql-query-history))))

(defun codeql--raw-results-show-page (page)
  "Render PAGE (0-based) of the paginated results in the current buffer."
  (unless codeql--raw-results-pagination
    (user-error "Not a paginated CodeQL results buffer"))
  (let* ((pagination codeql--raw-results-pagination)
         (pages (codeql--raw-results-pages pagination))
         (query-buffer codeql--org-query-buffer))
    (unless (and (>= page 0) (< page pages))
      (user-error "No such results page: %d (valid pages: 1-%d)" (1+ page) pages))
    (let ((org-data
           (or (codeql--raw-results-cache-get page)
               (progn
                 (unless (buffer-live-p query-buffer)
                   (codeql--results-query-gone))
                 (message "Loading results page %d/%d ..." (1+ page) pages)
                 (with-current-buffer query-buffer
                   (if (codeql--sarif-results-p pagination)
                       (let ((page-size (plist-get pagination :page-size)))
                         (codeql--sarif-results-to-org
                          (plist-get pagination :results)
                          (* page page-size) (* (1+ page) page-size)
                          (plist-get pagination :link-prefix)))
                     (codeql--raw-results-page-to-org
                      (plist-get pagination :bqrs-path)
                      (plist-get pagination :result-set)
                      (plist-get pagination :offsets)
                      page
                      (plist-get pagination :page-size)
                      (plist-get pagination :style)
                      (plist-get pagination :projection)
                      (plist-get pagination :tuples)
                      (plist-get pagination :columns))))))))
      (unless org-data
        (user-error "Failed to load results page %d" (1+ page)))
      (codeql--raw-results-cache-put page org-data)
      (setq codeql--raw-results-pagination
            (plist-put (copy-sequence pagination) :page page))
      (codeql--raw-results-fill-buffer org-data (codeql--raw-results-pagination-footer))
      (force-mode-line-update)
      (message "Showing results page %d/%d." (1+ page) pages))))

(defun codeql-results-next-page ()
  "Show the next page of CodeQL raw results."
  (interactive)
  (codeql--raw-results-show-page
   (1+ (or (plist-get codeql--raw-results-pagination :page) 0))))

(defun codeql-results-previous-page ()
  "Show the previous page of CodeQL raw results."
  (interactive)
  (codeql--raw-results-show-page
   (1- (or (plist-get codeql--raw-results-pagination :page) 0))))

(defun codeql-results-first-page ()
  "Show the first page of CodeQL raw results."
  (interactive)
  (codeql--raw-results-show-page 0))

(defun codeql-results-last-page ()
  "Show the last page of CodeQL raw results."
  (interactive)
  (codeql--raw-results-show-page
   (1- (codeql--raw-results-pages codeql--raw-results-pagination))))

(defun codeql-results-goto-page (page)
  "Show PAGE (1-based) of CodeQL raw results."
  (interactive
   (progn
     (unless codeql--raw-results-pagination
       (user-error "Not a paginated CodeQL results buffer"))
     (list (read-number
            (format "Results page (1-%d): "
                    (codeql--raw-results-pages codeql--raw-results-pagination))
            (1+ (plist-get codeql--raw-results-pagination :page))))))
  (unless (integerp page)
    (user-error "Results page must be a whole number, not %s" page))
  (codeql--raw-results-show-page (1- page)))

(defun codeql--raw-results-state ()
  "Return the raw results state of the current buffer, or signal a user error."
  (let ((state (or codeql--raw-results-pagination
                   (if (codeql--results-buffer-p (current-buffer))
                       (user-error "Only raw (table) results can be sorted, filtered or switched to another result set")
                     (user-error "Not a CodeQL raw results buffer")))))
    (when (codeql--sarif-results-p state)
      (user-error "Only raw (table) results can be sorted, filtered or switched to another result set"))
    state))

(defun codeql--raw-results-column-names (result-set)
  "Return display names for the columns of the RESULT-SET alist."
  (cl-loop for column across (alist-get 'columns result-set)
           for i from 1
           collect (or (alist-get 'name column)
                       (format "column %d (%s)" i (alist-get 'kind column)))))

(defun codeql--raw-results-redisplay (result-set-name ops)
  "Show RESULT-SET-NAME with the table operations OPS from its first page.

OPS is a plist of the :sort, :where and :projection of the rows to show,
see `codeql--raw-results-pagination'."
  (let* ((state (codeql--raw-results-state))
         (query-buffer codeql--org-query-buffer)
         (result-set (or (cl-find result-set-name (plist-get state :result-sets)
                                  :key (lambda (rs) (alist-get 'name rs))
                                  :test #'equal)
                         (user-error "No such result set: %s" result-set-name))))
    (when (zerop (or (alist-get 'rows result-set) 0))
      (user-error "Result set %s has no rows" result-set-name))
    (unless (buffer-live-p query-buffer)
      (codeql--results-query-gone))
    (let* ((decoded (list (plist-get state :decoded)))
           (setup
            (unwind-protect
                (with-current-buffer query-buffer
                  (codeql--raw-results-setup
                   (plist-get state :source-bqrs-path)
                   (plist-get state :result-sets)
                   result-set
                   (plist-get state :footer)
                   ops
                   (plist-get state :style)
                   decoded))
              ;; keep rows decoded for a filter no row met, for the next one
              (unless (eq (car decoded) (plist-get state :decoded))
                (setq codeql--raw-results-pagination
                      (plist-put (copy-sequence state) :decoded (car decoded)))))))
      (unless setup
        (user-error "Failed to load result set %s" result-set-name))
      (setq codeql--raw-results-pagination (car setup)
            codeql--raw-results-page-cache nil)
      (codeql--raw-results-cache-put 0 (cdr setup))
      (codeql--raw-results-fill-buffer (cdr setup) (codeql--raw-results-pagination-footer))
      (force-mode-line-update))))

(defun codeql-results-select-result-set (result-set-name)
  "Show the result set named RESULT-SET-NAME of the current CodeQL results.

The sort, filter and columns of the previous result set don't carry over."
  (interactive
   (let* ((state (codeql--raw-results-state))
          (result-sets (plist-get state :result-sets))
          (candidates
           (mapcar (lambda (rs)
                     (cons (format "%s (%d rows)" (alist-get 'name rs) (or (alist-get 'rows rs) 0))
                           (alist-get 'name rs)))
                   result-sets)))
     (when (< (length result-sets) 2)
       (user-error "These results only hold the result set %s"
                   (plist-get state :result-set)))
     (list (cdr (assoc (completing-read "Result set: " candidates nil t) candidates)))))
  (codeql--raw-results-redisplay result-set-name nil)
  (message "Showing result set %s." result-set-name))

(defun codeql--raw-results-ops (state &rest ops)
  "Return the table operations of STATE, with those of the plist OPS instead."
  (let ((result (list :sort (plist-get state :sort)
                      :where (plist-get state :where)
                      :projection (plist-get state :projection))))
    (while ops
      (setq result (plist-put result (pop ops) (pop ops))))
    result))

(defun codeql--raw-results-confirm-large (state ops)
  "Ask whether to apply OPS to the results of STATE if they are large.

Sorting in an order there is no sorted copy of yet, and decoding all
rows for a filter, is slow and takes memory for result sets of more than
`codeql-results-large-threshold' rows.  Signal a user error unless the
user confirms."
  (let* ((rows (or (plist-get state :source-rows) (plist-get state :total-rows) 0))
         (name (plist-get state :result-set))
         (source (plist-get state :source-bqrs-path))
         (sort (plist-get ops :sort))
         (decode-path (if sort (codeql--raw-results-sorted-path source name sort) source))
         (sorting (and sort
                       (not (equal sort (plist-get state :sort)))
                       (not (and (buffer-live-p codeql--org-query-buffer)
                                 (with-current-buffer codeql--org-query-buffer
                                   (codeql--file-exists-p decode-path))))))
         (decoding (and (plist-get ops :where)
                        (not (codeql--raw-results-decoded-p
                              (plist-get state :decoded) decode-path name)))))
    (when (and codeql-results-large-threshold
               (> rows codeql-results-large-threshold)
               (or sorting decoding)
               (not (y-or-n-p
                     (format "Result set %s has %d rows: %s.  Continue? "
                             (plist-get state :result-set) rows
                             (mapconcat #'identity
                                        (delq nil (list (and sorting "sorting them may take a while")
                                                        (and decoding "filtering decodes them all into memory")))
                                        ", and ")))))
      (user-error "Cancelled"))))

(defun codeql--raw-results-apply (ops)
  "Show the current raw results with the table operations OPS."
  (let ((state (codeql--raw-results-state)))
    (codeql--raw-results-confirm-large state ops)
    (codeql--raw-results-redisplay (plist-get state :result-set) ops)))

(defun codeql--raw-results-check-column (state column)
  "Signal a user error unless COLUMN is a column of the results of STATE."
  (let ((count (length (codeql--raw-results-state-column-names state))))
    (unless (and (integerp column) (<= 0 column) (< column count))
      (user-error "No such column: %s (the result set has %d columns)" column count))))

(defconst codeql--raw-results-all-columns "all columns"
  "The choice of all columns of raw results, in their order.")

(defconst codeql--raw-results-original-order "original order"
  "The choice of the original order of raw results.")

(defun codeql--raw-results-read-columns (state prompt)
  "Read a list of columns of the results of STATE with PROMPT.

Return their 0-based indexes, in the order they were given, or nil for
`codeql--raw-results-all-columns', the default."
  (let ((names (codeql--raw-results-state-column-names state)))
    (cl-remove-duplicates
     (delq nil (mapcar (lambda (name) (cl-position name names :test #'equal))
                       ;; a default, as completion UIs like vertico choose a
                       ;; candidate for empty input
                       (completing-read-multiple
                        prompt (cons codeql--raw-results-all-columns names) nil t nil nil
                        codeql--raw-results-all-columns)))
     :from-end t)))

(defun codeql--raw-results-parse-sort-key (entry names)
  "Return the sort key of the ENTRY of the sort prompt, for the column NAMES.

ENTRY is a column name, optionally followed by \"asc\" or \"desc\".
Return a cons of its 0-based column and its direction, nil when not
given, or nil if ENTRY names no column."
  (let ((entry (string-trim entry)))
    (if-let* ((column (cl-position entry names :test #'equal)))
        (cons column nil)
      (when (string-match "\\`\\(.*?\\)[ \t]+\\(asc\\|desc\\)\\'" entry)
        (when-let* ((column (cl-position (string-trim (match-string 1 entry)) names
                                         :test #'equal)))
          (cons column (match-string 2 entry)))))))

(defun codeql--raw-results-read-sort-keys (state prompt)
  "Read the sort keys of the results of STATE with PROMPT.

Return a list of conses of their 0-based columns and their directions,
nil when not given, in the order they were given, or nil for
`codeql--raw-results-original-order', the default."
  (let* ((names (codeql--raw-results-state-column-names state))
         (candidates (append (list codeql--raw-results-original-order)
                             names (mapcar (lambda (name) (concat name " desc")) names)))
         (keys (delq nil
                     (mapcar (lambda (entry)
                               (cond ((codeql--raw-results-parse-sort-key entry names))
                                     ((equal (string-trim entry) codeql--raw-results-original-order)
                                      nil)
                                     (t (user-error "No such column: %s" entry))))
                             ;; not only the candidates: also a column followed by
                             ;; "asc"; a default, as completion UIs like vertico
                             ;; choose a candidate for empty input
                             (completing-read-multiple prompt candidates nil nil nil nil
                                                       codeql--raw-results-original-order)))))
    (cl-remove-duplicates keys :key #'car :from-end t)))

(defun codeql-results-sort (keys &optional direction)
  "Sort the current CodeQL results by the sort KEYS.

KEYS is a list of (COLUMN . DIRECTION) pairs of a 0-based COLUMN and a
DIRECTION of either \"asc\" or \"desc\", which order the rows
lexicographically: by the first key, rows that are equal in it by the
second, and so on.  When KEYS is nil, restore the original order.  KEYS
may also be a single COLUMN, sorted in DIRECTION.

Interactively, read the columns to sort by, in order, like \"name,
count desc\": a column followed by \"desc\" sorts in descending
order, and the others in ascending order, or with a prefix argument in
the direction read for each.  The whole result set is sorted, not just
the current page, which asks for confirmation first when it is large,
see `codeql-results-large-threshold'."
  (interactive
   (let ((state (codeql--raw-results-state)))
     (list (mapcar (lambda (key)
                     (if (cdr key)
                         key
                       (cons (car key)
                             (if current-prefix-arg
                                 (completing-read
                                  (format "Direction of %s: "
                                          (codeql--raw-results-column-name state (car key)))
                                  '("asc" "desc") nil t nil nil "asc")
                               "asc"))))
                   (codeql--raw-results-read-sort-keys
                    state "Sort by columns, in order, \"desc\" after a column to reverse it (default original order): ")))))
  (let ((state (codeql--raw-results-state))
        (keys (if (integerp keys) (list (cons keys (or direction "asc"))) keys)))
    (dolist (key keys)
      (codeql--raw-results-check-column state (car key))
      (unless (member (cdr key) '("asc" "desc"))
        (user-error "Sort direction must be \"asc\" or \"desc\", not %s" (cdr key))))
    (codeql--raw-results-apply (codeql--raw-results-ops state :sort keys))
    (message (if keys "Sorted results by %s." "Restored the original order.")
             (codeql--raw-results-sort-description codeql--raw-results-pagination))))

(defun codeql-results-filter (where)
  "Show only the rows of the current CodeQL results that meet WHERE.

WHERE is a list of (COLUMN OPERATOR VALUE) conditions a row must all
meet, of a 0-based COLUMN, a VALUE string and an OPERATOR of:

  =  !=  <  <=  >  >=   comparing numerically when both the cell and
                        VALUE are numbers, and as strings otherwise
  ~  !~                 matching the regexp VALUE, or not

Entities are compared by their label.  When WHERE is nil, show all rows.

Interactively, add a condition to those of the current filter; with a
prefix argument, remove conditions instead.  The whole result set is
filtered, not just the current page, which decodes all of its rows into
memory and asks for confirmation first when it is large, see
`codeql-results-large-threshold'."
  (interactive
   (let* ((state (codeql--raw-results-state))
          (where (plist-get state :where)))
     (if current-prefix-arg
         (let* ((descriptions
                 (mapcar (lambda (condition)
                           (codeql--raw-results-condition-description state condition))
                         where))
                (remove (progn
                          (unless where (user-error "These results aren't filtered"))
                          (completing-read-multiple "Remove filter conditions: "
                                                    descriptions nil t))))
           (list (cl-loop for condition in where
                          for description in descriptions
                          unless (member description remove) collect condition)))
       (let* ((names (codeql--raw-results-state-column-names state))
              (name (completing-read "Filter by column: " names nil t))
              (column (or (cl-position name names :test #'equal)
                          (user-error "No column given")))
              (operator (completing-read (format "Operator for %s: " name)
                                         codeql--raw-results-operators nil t nil nil "="))
              (value (read-string (format "%s %s " name operator))))
         (list (append where (list (list column operator value))))))))
  (let ((state (codeql--raw-results-state)))
    (dolist (condition where)
      (pcase-let ((`(,column ,operator ,value) condition))
        (codeql--raw-results-check-column state column)
        (unless (member operator codeql--raw-results-operators)
          (user-error "Unknown filter operator %s, use one of %s"
                      operator (string-join codeql--raw-results-operators " ")))
        (unless (stringp value)
          (user-error "Filter values must be strings, not %S" value))
        (when (member operator '("~" "!~"))
          (condition-case err
              (string-match-p value "")
            (invalid-regexp (user-error "Invalid regexp %S: %s" value (cadr err)))))))
    (codeql--raw-results-apply (codeql--raw-results-ops state :where where))
    (let ((state codeql--raw-results-pagination))
      (if where
          (message "Showing %s rows where %s." (codeql--raw-results-rows-description state)
                   (codeql--raw-results-filter-description state))
        (message "Showing all %d rows." (plist-get state :total-rows))))))

(defun codeql-results-project (columns)
  "Show only the COLUMNS of the current CodeQL results, in that order.

COLUMNS is a list of 0-based columns.  When it is nil, show all columns."
  (interactive
   (list (codeql--raw-results-read-columns
          (codeql--raw-results-state) "Show columns, in order (default all columns): ")))
  (let* ((state (codeql--raw-results-state))
         (count (length (codeql--raw-results-state-column-names state))))
    (dolist (column columns)
      (codeql--raw-results-check-column state column))
    (when (equal columns (number-sequence 0 (1- count)))
      (setq columns nil))
    (codeql--raw-results-apply (codeql--raw-results-ops state :projection columns))
    (message (if columns "Showing columns %s." "Showing all columns.")
             (codeql--raw-results-projection-description codeql--raw-results-pagination))))

(defun codeql-results-reset ()
  "Show all rows and columns of the current CodeQL results in the original order."
  (interactive)
  (codeql--raw-results-apply nil)
  (message "Showing all rows and columns in the original order."))

(defun codeql-results-toggle-raw-style ()
  "Show the raw results of this buffer as org headings or as an org table.

Headings can be searched with `codeql-results-org-ql', see
`codeql-raw-results-style'."
  (interactive)
  (let* ((state (or codeql--raw-results-pagination
                    (user-error "Not a CodeQL raw results buffer")))
         (style (if (eq (plist-get state :style) 'outline) 'table 'outline)))
    (when (codeql--sarif-results-p state)
      (user-error "Problem results are always shown as headings"))
    (setq codeql--raw-results-pagination (plist-put (copy-sequence state) :style style)
          codeql--raw-results-page-cache nil)
    (codeql--raw-results-show-page (plist-get state :page))
    (message "Showing raw results as %s." (if (eq style 'outline) "headings" "a table"))))

;;; Searching results with org-ql

(declare-function org-ql-sparse-tree "ext:org-ql-search")
(declare-function org-ql-search "ext:org-ql-search")
(declare-function org-ql--query-string-to-sexp "ext:org-ql")

(defvar codeql--results-org-ql-history nil
  "The history of `codeql-results-org-ql' queries.")

(defun codeql--results-org-ql-query (query)
  "Return the org-ql QUERY limited to the result headings of a results buffer.

QUERY is an org-ql query in sexp form, or a string holding either a sexp
or a query in org-ql's plain string syntax.  An empty QUERY matches all
results."
  (let ((sexp (cond ((not (stringp query)) query)
                    ((string-match-p "\\`[[:space:]]*\\'" query) nil)
                    ((string-match-p "\\`[[:space:]]*[(\"]" query) (car (read-from-string query)))
                    (t (org-ql--query-string-to-sexp query)))))
    `(and (property "CODEQL_KIND" "result") ,@(when sexp (list sexp)))))

(defun codeql-results-org-ql (query &optional view)
  "Search the results of this CodeQL results buffer with the org-ql QUERY.

QUERY is an org-ql query, as a sexp or in org-ql's plain string syntax,
and it only matches results, not the Query Source or the footer.  Each
result is a heading whose properties describe it:

  CODEQL_KIND        always \"result\"
  CODEQL_QUERY_KIND  \"problem\", \"path-problem\" or \"raw\"
  CODEQL_FILE, CODEQL_LINE, CODEQL_COLUMN, CODEQL_END_LINE, CODEQL_END_COLUMN
                     its location, when it has one
  CODEQL_RESULT, CODEQL_RULE_ID, CODEQL_MESSAGE, CODEQL_PATHS
                     of problems
  CODEQL_ROW, CODEQL_RESULT_SET, CODEQL_COL_<COLUMN>
                     of raw results

For example (property \"CODEQL_RULE_ID\" \"js/xss\"), or
\"property:CODEQL_FILE=src/app.js\" in the string syntax.

The matches are shown as a sparse tree of this buffer, so their links
work as usual.  With VIEW (interactively, a prefix argument) they are
listed in an org-ql view buffer instead.  Raw results shown as a table
are switched to headings first, see `codeql-results-toggle-raw-style'.
Only the current page of paginated results is searched.

This needs the org-ql package."
  (interactive
   (progn
     (unless (codeql--results-buffer-p (current-buffer))
       (user-error "Not a CodeQL results buffer"))
     (unless (require 'org-ql nil t)
       (user-error "Searching results needs the org-ql package"))
     (list (read-string "org-ql query on results: " nil 'codeql--results-org-ql-history)
           current-prefix-arg)))
  (unless (codeql--results-buffer-p (current-buffer))
    (user-error "Not a CodeQL results buffer"))
  (unless (and (require 'org-ql nil t) (require 'org-ql-search nil t))
    (user-error "Searching results needs the org-ql package"))
  (let ((query (codeql--results-org-ql-query query)))
    (when (and codeql--raw-results-pagination
               (not (codeql--sarif-results-p codeql--raw-results-pagination))
               (not (eq (plist-get codeql--raw-results-pagination :style) 'outline)))
      (codeql-results-toggle-raw-style))
    (if view
        (org-ql-search (current-buffer) query
                       :title (format "CodeQL results of %s" (buffer-name)))
      (org-ql-sparse-tree query))))

(defvar codeql-results-pagination-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-n") #'codeql-results-next-page)
    (define-key map (kbd "C-c C-p") #'codeql-results-previous-page)
    (define-key map (kbd "C-c C-j") #'codeql-results-goto-page)
    (define-key map (kbd "C-c <") #'codeql-results-first-page)
    (define-key map (kbd "C-c >") #'codeql-results-last-page)
    (define-key map (kbd "C-c C-r") #'codeql-results-select-result-set)
    (define-key map (kbd "C-c C-s") #'codeql-results-sort)
    (define-key map (kbd "C-c C-w") #'codeql-results-filter)
    (define-key map (kbd "C-c C-v") #'codeql-results-project)
    (define-key map (kbd "C-c C-k") #'codeql-results-reset)
    map)
  "Keymap for `codeql-results-pagination-mode'.")

(define-minor-mode codeql-results-pagination-mode
  "Minor mode for paging, sorting, filtering and switching CodeQL raw result sets.

\\{codeql-results-pagination-mode-map}"
  :lighter " CodeQL-Pages"
  :keymap codeql-results-pagination-mode-map
  (if codeql-results-pagination-mode
      (setq-local header-line-format '(:eval (codeql--raw-results-header-line)))
    (kill-local-variable 'header-line-format)))

(defun codeql--print-node (node)
  ;; just for debugging
  (message "--- NODE SNIP START ---")
  (message ":label %s" (codeql--result-node-label node))
  (message ":mark %s" (codeql--result-node-mark node))
  (message ":filename %s" (codeql--result-node-filename node))
  (message ":line %s" (codeql--result-node-line node))
  (message ":visitable %s" (codeql--result-node-visitable node))
  (message ":url %s" (codeql--result-node-url node))
  (message "-- NODE SNIP STOP ---"))

(defun codeql--related-link-to-org-link (related-link related-locations)
  "Turn a SARIF markdown link into an org link."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (cl-destructuring-bind (text id) related-link
    ;; this expects POST processing related-locations, i.e. result nodes
    (cl-loop for node in related-locations
             when (= (codeql--result-node-related-id node) id)
             do (cl-return (codeql--result-node-to-org node text)))))

(defconst codeql--sarif-message-link-regex
  "\\[\\(\\(?:[^][\\]\\|\\\\[][\\]\\)*\\)\\](\\([0-9]+\\))"
  "Regular expression for a [text](id) link in a SARIF message.

Link text may contain escaped brackets and backslashes.")

(defun codeql--unescape-sarif-text (text)
  "Remove the backslash escapes of [, ] and \\ from SARIF message TEXT."
  (replace-regexp-in-string "\\\\\\([][\\]\\)" "\\1" text t))

(defun codeql--parse-sarif-message (message)
  "Split SARIF MESSAGE into its plain text and link components.

Returns a list of unescaped strings and (TEXT ID) lists for [text](id) links.
Brackets and backslashes in messages are escaped with a backslash, so only an
unescaped [ can start a link."
  (let ((components nil)
        (text-start 0)
        (i 0)
        (len (length message)))
    (while (< i len)
      (pcase (aref message i)
        (?\\ (setq i (+ i 2)))
        (?\[
         (if (eq (string-match codeql--sarif-message-link-regex message i) i)
             (progn
               (push (codeql--unescape-sarif-text (substring message text-start i))
                     components)
               (push (list (codeql--unescape-sarif-text (match-string 1 message))
                           (string-to-number (match-string 2 message)))
                     components)
               (setq i (match-end 0)
                     text-start i))
           (setq i (1+ i))))
        (_ (setq i (1+ i)))))
    (push (codeql--unescape-sarif-text (substring message text-start)) components)
    (nreverse components)))

(defun codeql--swap-sarif-links-for-org-links (message related-locations)
  "Render SARIF MESSAGE as org text, turning its [text](id) links into org links."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (mapconcat
   (lambda (component)
     (if (stringp component)
         (codeql--escape-org-description (codeql--printable-text component))
       (or (codeql--related-link-to-org-link component related-locations)
           ;; unresolvable links are shown as their plain text
           (codeql--escape-org-description
            (codeql--printable-text (car component))))))
   (codeql--parse-sarif-message message) ""))

(defun codeql--issue-with-nodes (code-flows locations related-locations message rule-id)
  "Returns an issue node with all its associated nodes out of a SARIF result."
  (codeql--result-node-create
   :label message
   :mark "≔"
   :code-flows
   ;; this returns a list of a list of code-flow paths
   (when code-flows
     (cl-loop for code-flow across code-flows
              for thread-flows = (json-pointer-get code-flow "/threadFlows")
              collect
              (codeql--paths-from-thread-flows thread-flows)))
   :rule-id rule-id
   :locations
   ;; this returns a list of location nodes, of which there should only be 1
   (codeql--nodes-from-locations locations message)
   :related-locations
   ;; this returns a list of related-location nodes, these resolve message links
   (codeql--nodes-from-locations related-locations message)))

(defun codeql--paths-from-thread-flows (thread-flows)
  "Returns all paths out of THREAD-FLOWS."
  ;; collect all paths out of thread-flows
  (cl-loop for thread-flow across thread-flows
           for locations = (json-pointer-get thread-flow "/locations")
           ;; collect a path
           collect
           (codeql--nodes-from-locations locations nil t)))

(defun codeql--nodes-from-locations (locations &optional message is-thread-flow-location)
  "Returns a list of location nodes from result LOCATIONS."
  ;; note, this operates on an array of location objects, this is not the same
  ;; as the top level locations which are passed for a result ...

  ;; collect all path nodes out of locations
  (cl-loop
   ;; if it's a threadFlowLocation, the actual location is nested one deeper
   with prefix             = (if is-thread-flow-location "/location"  "")
   with uri-index          = (format "%s%s" prefix "/physicalLocation/artifactLocation/uri")
   with uri-base-id-index  = (format "%s%s" prefix "/physicalLocation/artifactLocation/uriBaseId")
   with region-index       = (format "%s%s" prefix "/physicalLocation/region")
   with message-index      = (format "%s%s" prefix "/message/text")
   for location across locations
   for i below (length locations)
   for uri                 = (json-pointer-get location uri-index)
   for uri-base-id         = (json-pointer-get location uri-base-id-index)
   for region              = (json-pointer-get location region-index)
   ;; this only exists in relatedLocations nodes
   for related-id          = (json-pointer-get location "/id")
   ;; collect a node in a path
   collect
   (let* ((uri (if uri-base-id
                   (format "file:%s/%s" uri-base-id uri)
                 uri))
          (visitable (not (codeql--empty-location-uri-p uri)))
          ;; without a region a location spans its whole file, which CodeQL
          ;; locations express with all positions 0
          (start-line (if region (json-pointer-get region "/startLine") 0))
          (start-column (if region (or (json-pointer-get region "/startColumn") 1) 0))
          (node
           (codeql--result-node-create
            :label (or (json-pointer-get location message-index) message)
            :mark (if is-thread-flow-location
                      ;; mark as a path node
                      (cond ((eql i 0)
                             ;; source for a flow
                             "src")
                            ((eql i (1- (length locations)))
                             ;; sink for a flow
                             "snk")
                            (t
                             ;; step for a flow
                             "..."))
                    ;; mark as a result node
                    "-->")
            :filename (and visitable (or (codeql--uri-to-filename uri) uri))
            :line start-line
            :column start-column
            :visitable visitable
            :related-id related-id
            ;; build a json alist to parse out for url
            :url `(,(cons 'uri uri)
                   ,(cons 'startLine start-line)
                   ,(cons 'endLine (if region
                                       (or (json-pointer-get region "/endLine")
                                           start-line)
                                     0))
                   ,(cons 'startColumn start-column)
                   ;; SARIF end columns are exclusive, unlike those of CodeQL locations
                   ,(cons 'endColumn (if region
                                         (when-let ((end (json-pointer-get region "/endColumn")))
                                           (1- end))
                                       0))
                   ;; throw these in here just in case they exist and we need them
                   ,(cons 'charOffset (json-pointer-get region "/charOffset"))
                   ,(cons 'charLength (json-pointer-get region "/charLength"))
                   ,(cons 'snippet (json-pointer-get region "/snippet"))))))
     node)))

;; template queries for definitions, references, and AST

(defvar codeql--templated-query-formats
  (list
   ;; updated for library-path relative paths
   :c           "%s.ql"
   :cpp         "%s.ql"
   :java        "%s.ql"
   :cs          "%s.ql"
   :javascript  "%s.ql"
   :python      "%s.ql"
   :ql          "ide-contextual-queries/%s.ql"
   :ruby        "ide-contextual-queries/%s.ql"
   :go          "%s.ql")
  "A format list for finding templated queries by name")

(defun codeql--templated-query-path (language query-name)
  "Return the relative path for a QUERY-NAME of type LANGUAGE."
  (when-let (fmt(plist-get codeql--templated-query-formats language))
    (format fmt query-name)))

(defun codeql--templated-query-paths (language query-name)
  "Return the relative paths where QUERY-NAME of LANGUAGE may be found.

The path of `codeql--templated-query-formats' comes first, followed by
the locations that library packs of other languages or versions use."
  (delete-dups
   (delq nil (list (codeql--templated-query-path language query-name)
                   (format "%s.ql" query-name)
                   (format "ide-contextual-queries/%s.ql" query-name)))))

(defconst codeql--bundled-queries-directory
  (expand-file-name "queries" (file-name-directory (or load-file-name buffer-file-name)))
  "The directory of the templated queries that come with emacs-codeql.

These are for languages whose library packs lack them, e.g. the printCfg
query of `codeql-view-cfg' for JavaScript.  They are in a pack per
language, whose dependencies are resolved from the search paths and
library path of the query buffer.")

(defun codeql--bundled-templated-query (language query-name)
  "Return the path of the bundled templated QUERY-NAME of LANGUAGE, or nil.

See `codeql--bundled-queries-directory'.  For remote databases the query
is copied to `codeql-tmp-dir' first."
  (let ((path (expand-file-name (format "%s/%s.ql" (substring (symbol-name language) 1)
                                        query-name)
                                codeql--bundled-queries-directory)))
    (when (file-exists-p path)
      (if (not (file-remote-p default-directory))
          path
        ;; along with the pack of the query
        (let ((remote-dir (expand-file-name
                           (format "emacs-codeql-queries/%s"
                                   (file-relative-name (file-name-directory path)
                                                       codeql--bundled-queries-directory))
                           (codeql--tramp-wrap codeql-tmp-dir))))
          (make-directory (file-name-directory (directory-file-name remote-dir)) t)
          (copy-directory (file-name-directory path) remote-dir nil t t)
          (codeql--tramp-unwrap (expand-file-name (file-name-nondirectory path) remote-dir)))))))

(defun codeql--bundled-templated-query-p (query-path)
  "Return non-nil if QUERY-PATH is of `codeql--bundled-templated-query'."
  (or (file-in-directory-p query-path codeql--bundled-queries-directory)
      (string-match-p "/emacs-codeql-queries/" query-path)))

(defun codeql--find-templated-query (language query-name)
  "Return the path of the templated QUERY-NAME of LANGUAGE, or nil.

The queries of the library packs in the search paths take precedence
over those that come with emacs-codeql, see
`codeql--bundled-templated-query'."
  (or (cl-loop for query-path in (codeql--templated-query-paths language query-name)
               thereis (cl-loop for search-path in codeql--search-paths-buffer-local
                                for full-path = (format "%s/%s" search-path query-path)
                                when (codeql--file-exists-p full-path) return full-path))
      (codeql--bundled-templated-query language query-name)))

(defun codeql--archive-path-from-org-filename (filename)
  ;; do a dance to normalize back to the archive root relative path for this filename
  (format "/%s" (cadr
                 (split-string
                  filename
                  (format "%s/*" codeql--database-source-archive-root)))))

(cl-defun codeql--run-templated-query (language query-name src-filename src-buffer
                                                &optional position)
  "Run the templated QUERY-NAME of LANGUAGE for SRC-FILENAME of SRC-BUFFER.

POSITION is nil, or a (LINE . COLUMN) cons of 1-based positions in
SRC-FILENAME for queries that work on what is found there, like the
printCfg query of `codeql-view-cfg'."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (unless codeql--active-database
    (codeql--require-database))

  (codeql--await-search-paths)
  (let ((full-path (codeql--find-templated-query language query-name)))
    (unless full-path
      (user-error "No %s query for %s in the search paths: its library pack (codeql/%s-all) isn't installed or found"
                  query-name (substring (symbol-name language) 1) (substring (symbol-name language) 1)))
    (when codeql-verbose-commands
      (message "Resolved templated query %s to %s" query-name full-path))
    ;; rather than caching the library path of a bundled query for the query buffer
    (when (codeql--bundled-templated-query-p full-path)
      (codeql--resolve-query-paths (buffer-file-name)))
    (let* ((archive-path (codeql--archive-path-from-org-filename
                          (codeql--tramp-unwrap src-filename)))
           (template-values
            (cond ((string= codeql-query-server "query-server")
                   `(:selectedSourceFile
                     (:values (:tuples [(:stringValue ,archive-path)]))
                     ,@(when position
                         `(:selectedSourceLine
                           (:values (:tuples [(:intValue ,(car position))]))
                           :selectedSourceColumn
                           (:values (:tuples [(:intValue ,(cdr position))]))))))
                  ((string= codeql-query-server "query-server2")
                   `(:selectedSourceFile
                     ,archive-path
                     ,@(when position
                         `(:selectedSourceLine
                           ,(number-to-string (car position))
                           :selectedSourceColumn
                           ,(number-to-string (cdr position)))))))))
      (codeql--query-server-run-query-from-path
       full-path
       nil
       template-values
       src-filename
       src-buffer))))

(defun codeql--database-src-path-p (path)
  (let ((prefix (format "^%s/*" (regexp-quote codeql--database-source-archive-root))))
    (when (string-match-p prefix (codeql--tramp-unwrap path))
      t)))

;; showing the source of the node selected in a viewer (AST, graph)

(defvar-local codeql--follow-overlay nil
  "The overlay on the source of the node selected in this viewer buffer.")

(defun codeql--unfollow-source ()
  "Remove the highlight of the source of the node selected in this viewer."
  (when (overlayp codeql--follow-overlay)
    (delete-overlay codeql--follow-overlay)))

(defun codeql--follow-source-setup ()
  "Remove the source highlight of this viewer with it, or its major mode."
  (add-hook 'kill-buffer-hook #'codeql--unfollow-source nil t)
  (add-hook 'change-major-mode-hook #'codeql--unfollow-source nil t))

(defvar codeql--follow-source-quietly nil
  "Non-nil to only move the highlight of `codeql--follow-source'.

The source window then keeps its point and scroll position, as when the
selection follows point in the source, see `codeql--sync-src-to-ast-graph'.")

(defvar-local codeql--ast-graph-last-point nil
  "Point when the AST graph of a source file was last synchronized.")

(defun codeql--follow-source (location &optional query-buffer)
  "Show and highlight LOCATION in another window, without selecting it.

LOCATION is (FILE LINE COLUMN END-LINE END-COLUMN), 1-based and inclusive,
as returned by `codeql--parse-link-location'.  The highlight replaces the
previous one of the current viewer buffer.  Database source files are
associated with QUERY-BUFFER, like files visited from results.  Nothing is
highlighted for a missing file or location."
  (codeql--unfollow-source)
  (when-let* ((filename (car location))
              (line (nth 1 location))
              ((> line 0))
              ((not (directory-name-p filename)))
              ((file-exists-p filename)))
    (pcase-let* ((`(,_ ,_ ,column ,end-line ,end-column) location)
                 (buffer (find-file-noselect filename))
                 (overlay (or codeql--follow-overlay
                              (setq codeql--follow-overlay (make-overlay 1 1)))))
      (with-current-buffer buffer
        ;; like files visited from results, see `codeql--org-open-file-link'
        (when (and (buffer-live-p query-buffer)
                   (not (buffer-live-p codeql--org-query-buffer))
                   (with-current-buffer query-buffer
                     (and codeql--database-source-archive-root
                          (codeql--database-src-path-p filename))))
          (setq codeql--org-query-buffer query-buffer)
          (setq buffer-read-only t))
        (save-restriction
          (widen)
          (let* ((beg (codeql--eglot--lsp-position-to-point
                       `(:line ,(1- line) :character ,(1- (or column 1)))))
                 (end (if (and end-line end-column)
                          ;; an inclusive 1-based end column is an exclusive 0-based one
                          (codeql--eglot--lsp-position-to-point
                           `(:line ,(1- end-line) :character ,end-column))
                        (save-excursion (goto-char beg) (line-end-position))))
                 (window (unless codeql--follow-source-quietly
                           (display-buffer buffer '(nil (inhibit-same-window . t))))))
            (move-overlay overlay beg (max beg end) buffer)
            (overlay-put overlay 'face 'codeql-follow-source-face)
            (overlay-put overlay 'priority 100)
            (when window
              (unless (and (pos-visible-in-window-p beg window)
                           (pos-visible-in-window-p end window))
                (with-selected-window window
                  (goto-char beg)
                  (recenter)))
              (set-window-point window beg)
              ;; not a move of point to synchronize viewers with
              (setq codeql--ast-graph-last-point beg))
            overlay))))))

;; mutual highlighting at point for src/ast buffers

(defvar codeql--ast-to-src-buffer (make-hash-table :test #'equal))
(defvar codeql--src-to-ast-buffer (make-hash-table :test #'equal))

(defvar-local codeql--ast-last-point nil)
(defvar-local codeql--src-last-point nil)

(defvar-local codeql--ast-overlay nil)
(defvar-local codeql--src-overlay nil)

;; not the fastest, but makes life easier for now
(defvar-local codeql--ast-lookup-cache nil)

;; do expensive calc once, then reuse after that
(defun codeql--ast-lookup-cache-init (ast-lookup-vector)
  (message "Building AST lookup cache ... please hold.")
  ;; disable hooks while yolo-ing around with point in src buffer
  (remove-hook 'post-command-hook #'codeql--sync-src-to-ast-overlay :local)
  (setq codeql--ast-lookup-cache
        (cl-loop for ast-def-seq across ast-lookup-vector
                 for i below (length ast-lookup-vector)
                 for src-start-line = (aref ast-def-seq 0)
                 for src-end-line = (aref ast-def-seq 1)
                 for src-start-column = (aref ast-def-seq 2)
                 for src-end-column = (aref ast-def-seq 3)
                 for ast-line = (aref ast-def-seq 4)
                 for lsp-start-point =
                 (codeql--eglot--lsp-position-to-point
                  `(;; align
                    :line ,(1- src-start-line)
                    :character ,(1- src-start-column)))
                 for lsp-end-point =
                 (codeql--eglot--lsp-position-to-point
                  `(;; align
                    :line ,(1- src-end-line)
                    :character ,(1- src-end-column)))
                 collect
                 (vector ast-line lsp-start-point lsp-end-point)))
  (message "AST lookup cache complete ... navigate away.")
  (add-hook 'post-command-hook #'codeql--sync-src-to-ast-overlay 99 :local))

(defun codeql--ast-line-at-src-point (ast-lookup-vector &optional need-ast-buffer)
  (unless codeql--ast-lookup-cache
    (codeql--ast-lookup-cache-init ast-lookup-vector))
  (let ((line-candidates
         ;; we can optimize this much more if we also build a line to candidates index cache
         (cl-loop for ast-def-seq in codeql--ast-lookup-cache
                  for ast-line = (aref ast-def-seq 0)
                  for lsp-start-point = (aref ast-def-seq 1)
                  for lsp-end-point = (aref ast-def-seq 2)
                  when (and (>= (point) lsp-start-point)
                            (<= (point) lsp-end-point))
                  collect (list (- lsp-end-point lsp-start-point) ast-line))))
    ;; renable hook before we do anything else
    (when line-candidates
      (let ((nearest-match (car (sort line-candidates (lambda (a b) (< (car a) (car b)))))))
        (when nearest-match
          (list (cadr nearest-match)
                (when need-ast-buffer
                  (gethash (current-buffer) codeql--src-to-ast-buffer))))))))

(defun codeql--src-point-to-ast-region-highlight (ast-buffer)
  "Return the closest matching AST match available for the thing at src point."
  (when (and (buffer-live-p ast-buffer)
             ;; only do things if ast-buffer is visible and/or focused
             (or (eq ast-buffer (window-buffer (selected-window)))
                 (get-buffer-window ast-buffer)))
    (when-let* ((ast-lookup-vector (gethash (buffer-file-name) codeql--ast-backwards-definitions)))
      (cl-multiple-value-bind (ast-line _) (codeql--ast-line-at-src-point ast-lookup-vector)
        (when (and ast-line (buffer-live-p ast-buffer)
                   ;; only do things if ast-buffer is visible and/or focused
                   (or (eq ast-buffer (window-buffer (selected-window)))
                       (get-buffer-window ast-buffer)))
          (with-current-buffer ast-buffer
            ;; we don't want to save-excursion here
            (widen)
            (cond
             ;; IMPORTANT:
             ;; if we ever do something expensive in our ast buffer hooks
             ;; remember to disable/enable the command hooks them as needed

             ;; we're the focused window for some inexplicable reason
             ((eq ast-buffer (window-buffer (selected-window)))
              (goto-char (point-min)) (forward-line (1- ast-line)) (move-end-of-line nil)
              (recenter))
             ;; we're an unfocused window but visible as expected
             ((get-buffer-window ast-buffer)
              (with-selected-window (get-buffer-window ast-buffer)
                (goto-char (point-min)) (forward-line (1- ast-line)) (move-end-of-line nil)
                (recenter))))
            ;; XXX: I could make this overlay the entire subtree, but that's a little resource hoggy
            (if (overlayp codeql--ast-overlay)
                ;; move overlay if we already have one
                (unless (= (overlay-start codeql--ast-overlay)
                           (line-beginning-position))
                  (move-overlay
                   codeql--ast-overlay
                   (line-beginning-position)
                   (line-end-position)))
              ;; make an overlay if we don't
              (setq codeql--ast-overlay
                    (make-overlay
                     (line-beginning-position)
                     (line-end-position)))
              (overlay-put codeql--ast-overlay 'font-lock-face 'highlight))
            ;; I prefer having a visual ping for each event in the AST
            (pulse-momentary-highlight-one-line (point))))))))

(defun codeql--ast-point-to-src-region-highlight (src-buffer)
  "Show and highlight the source in SRC-BUFFER of the AST node at point."
  (if-let* ((filename (buffer-file-name src-buffer))
            (ast-line (line-number-at-pos))
            ;; the newest AST of the file comes first
            (definition (seq-find (lambda (definition) (eql (aref definition 4) ast-line))
                                  (gethash filename codeql--ast-backwards-definitions))))
      (codeql--follow-source
       (list filename (aref definition 0) (aref definition 2)
             (aref definition 1) (aref definition 3))
       (buffer-local-value 'codeql--org-query-buffer src-buffer))
    (codeql--unfollow-source)))

;; post-command hooks that run locally in ast/src buffers
(defun codeql--sync-src-to-ast-overlay ()
  (let ((ast-buffer (gethash (current-buffer) codeql--src-to-ast-buffer)))
    (when (buffer-live-p ast-buffer)
      (unless (= (point) codeql--src-last-point)
        (setq codeql--src-last-point (point))
        ;; do a thing
        (codeql--src-point-to-ast-region-highlight ast-buffer)))))

(defun codeql--sync-ast-to-src-overlay ()
  (let ((src-buffer (gethash (current-buffer) codeql--ast-to-src-buffer)))
    (when (buffer-live-p src-buffer)
      (unless (eql (point) codeql--ast-last-point)
        (setq codeql--ast-last-point (point))
        (codeql--ast-point-to-src-region-highlight src-buffer)))))

;; xref backend for our global ref/def caches

(defvar-local codeql--xref-has-bindings nil)

(defun codeql--xref-thing-at-point ()
  "Return the thing at point."
  (let ((current-symbol (symbol-at-point)))
    (when current-symbol
      (symbol-name current-symbol))))

;; not what I meant when I said I was looking for closure :/
(defun codeql--set-local-xref-bindings ()
  (unless codeql--xref-has-bindings
    ;; not every major mode has a <mode>-map, e.g. `fundamental-mode'
    (use-local-map (make-composed-keymap nil (current-local-map)))
    (local-set-key (kbd "M->")
                   ;; hail to the guardians of the watch towers of the west.
                   (lambda (identifier)
                     (interactive (list (codeql--xref-thing-at-point)))
                     (cl-letf (((symbol-value 'xref-backend-functions) (list (lambda () 'codeql-ast))))
                       ;; for AST we generally want a side by side
                       (xref-find-definitions identifier))))
    (local-set-key (kbd "M-.")
                   (lambda (identifier)
                     ;;(interactive (list (xref--read-identifier "Find definitions of: ")))
                     ;; skip the completion crud, since lookups are point/location based
                     (interactive (list (codeql--xref-thing-at-point)))
                     (cl-letf (((symbol-value 'xref-backend-functions) '(codeql-xref-backend)))
                       ;; for actual definitions we want to follow
                       (xref-find-definitions identifier))))
    (local-set-key (kbd "M-?")
                   (lambda (identifier)
                     ;;(interactive (list (xref--read-identifier "Find references of: ")))
                     ;; skip the completion crud, since lookups are point/location based
                     (interactive (list (codeql--xref-thing-at-point)))
                     (cl-letf (((symbol-value 'xref-backend-functions) '(codeql-xref-backend)))
                       (xref-find-references identifier))))
    (local-set-key (kbd "M-,") #'xref-pop-marker-stack)
    ;; add a local post command hook so we can sync to ast region highlights
    (when codeql-ast-sync-highlighting
      (setq codeql--src-last-point (point))
      (add-hook 'post-command-hook #'codeql--sync-src-to-ast-overlay 99 :local))
    ;; source archive files are for browsing only!
    (unless buffer-read-only
      (setq buffer-read-only t))
    (message "%s is from the database's source archive (read-only): M-. and M-? ask the database for definitions and references, M-> for the AST"
             (file-name-nondirectory (buffer-file-name)))
    (setq codeql--xref-has-bindings t)))

(defun codeql-xref-backend ()
  "CodeQL backend for Xref.

This function serves two purposes. You can bind it as a command so that
you have a shortcut to enabling the codeql xref backend for a file you
know is a source archive file, overriding any default major-mode bindings.

It also serves as the xref-backend-functions function. So even if you
don't call this yourself, when you invoke any of the standard xref
functions, this will run and replace any existing xref bindings in
the local buffer when appropriate, i.e. when the buffer is a file inside
a codeql database source archive."
  (interactive)
  (when codeql-enable-xrefs
    (unless (and (buffer-file-name)
                 (file-remote-p (buffer-file-name))
                 (not codeql-enable-remote-xrefs))

      (cond ((or (gethash (buffer-file-name) codeql--references-cache)
                 (gethash (buffer-file-name) codeql--definitions-cache))
             (codeql--set-local-xref-bindings)
             'codeql)
            ((buffer-live-p codeql--org-query-buffer)
             ;; otherwise xrefs are resolved when they are first looked up
             (when codeql-xref-resolve-on-visit
               (message "Cooking up CodeQL xrefs for %s, please hold."
                        (file-name-nondirectory (buffer-file-name)))
               (codeql--xref-resolve "localDefinitions")
               (codeql--xref-resolve "localReferences"))
             ;; we want our bindings available
             (codeql--set-local-xref-bindings)
             'codeql)
            (t (message "No xref cache or query buffer available, xref support deactivated.")
               nil)))))

(defun codeql--xref-cache (query-name)
  "Return the cache that holds the results of templated QUERY-NAME."
  (if (string= query-name "localDefinitions")
      codeql--definitions-cache
    codeql--references-cache))

(defun codeql--xref-resolve (query-name)
  "Run templated QUERY-NAME for the current source file, unless done already.

Returns non-nil if its results are cached or on their way."
  (let ((src-filename (buffer-file-name))
        (src-buffer (current-buffer)))
    (cond ((gethash src-filename (codeql--xref-cache query-name)) t)
          ((gethash (cons src-filename query-name) codeql--xref-pending) t)
          ((buffer-live-p codeql--org-query-buffer)
           (with-current-buffer codeql--org-query-buffer
             (codeql--run-templated-query
              (intern (format ":%s" codeql--active-database-language))
              query-name src-filename src-buffer))
           (puthash (cons src-filename query-name) t codeql--xref-pending)
           t))))

(defun codeql--xref-ensure (query-name)
  "Wait for the results of templated QUERY-NAME for the current source file.

Runs the query when needed, see `codeql-xref-resolve-on-visit', and waits
for at most `codeql-xref-timeout' seconds."
  (let* ((src-filename (buffer-file-name))
         (key (cons src-filename query-name))
         (cache (codeql--xref-cache query-name)))
    (unless (gethash src-filename cache)
      (if (not (codeql--xref-resolve query-name))
          (message "No query buffer available to resolve xrefs for %s."
                   (file-name-nondirectory src-filename))
        (let ((deadline (+ (float-time) codeql-xref-timeout))
              (done nil))
          (message "Resolving CodeQL %s for %s, please hold."
                   (if (eq cache codeql--definitions-cache) "definitions" "references")
                   (file-name-nondirectory src-filename))
          (unwind-protect
              (progn
                (while (and (not (gethash src-filename cache))
                            (< (float-time) deadline))
                  (accept-process-output nil 0.05))
                (setq done t))
            ;; let a failed, timed out or interrupted query be run again
            (unless (and done (gethash src-filename cache))
              (remhash key codeql--xref-pending)))
          (unless (gethash src-filename cache)
            (message "Timed out resolving CodeQL xrefs for %s."
                     (file-name-nondirectory src-filename))))))))

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql codeql)))
  "Return the thing at point."
  ;; we get away with this because really our codeql xref lookups are based on position
  (codeql--xref-thing-at-point))

;; implement a special backend definition just for AST definitions
(cl-defmethod xref-backend-definitions ((_backend (eql codeql-ast)) _symbol)
  "Show any AST definitions available for the thing at point."
  (if-let ((ast-lookup-vector (gethash (buffer-file-name) codeql--ast-backwards-definitions)))
      (cl-multiple-value-bind (ast-line ast-buffer) (codeql--ast-line-at-src-point ast-lookup-vector t)
        ;; sort the candidates by diff and return the closest match as an xref
        (if (and ast-line ast-buffer (buffer-live-p ast-buffer))
            (list
             (xref-make "[AST] show thing-at-point in AST buffer."
                        (xref-make-buffer-location
                         ast-buffer
                         (save-excursion
                           (with-current-buffer ast-buffer
                             (goto-char (point-min)) (forward-line (1- ast-line)) (move-end-of-line nil)
                             (pulse-momentary-highlight-one-line (point))
                             (point))))))
          ;; buffer must have disappeared, yank it from the cache
          (remhash (buffer-file-name) codeql--ast-backwards-definitions) nil
          (error "No AST buffer available! Please M-x codeql-view-ast on the source buffer.")))
    (error "No AST buffer available yet! Please M-x codeql-view-ast on the source buffer.")))

(cl-defmethod xref-backend-definitions ((_backend (eql codeql)) _symbol)
  "Get known definitions for location at point."
  (codeql--xref-ensure "localDefinitions")
  (cl-multiple-value-bind (json src-root) (gethash (buffer-file-name) codeql--definitions-cache)
    ;; re-parsing the json for every definition is terribly inefficient
    ;; so once this works, move into more performant datastructures
    (when (and json src-root)
      (cl-loop with tuples = (json-pointer-get json "/#select/tuples")
               for tuple across tuples
               for src = (seq-elt tuple 0)
               for dst = (seq-elt tuple 1)
               for src-start-line = (json-pointer-get src "/url/startLine")
               for src-start-column = (or (json-pointer-get src "/url/startColumn") 1)
               for src-end-column = (json-pointer-get src "/url/endColumn")
               for filename = (format "%s%s" src-root (codeql--uri-to-filename (json-pointer-get dst "/url/uri")))
               for dst-line = (json-pointer-get dst "/url/startLine")
               for dst-column = (json-pointer-get dst "/url/startColumn")
               for dst-desc = (json-pointer-get dst "/label")
               when
               ;; columns in emacs are 0-based, columns in codeql are 1 based
               ;; columns in codeql are utf-16 code points, not visual column
               (let ((point-line (line-number-at-pos))
                     (point-column (codeql--lsp-abiding-column)))
                 (and (eql src-start-line point-line)
                      (>= point-column src-start-column)
                      (<= point-column src-end-column)))
               ;; if point is at a ref that we know about, collect the def
               collect
               (xref-make dst-desc (xref-make-file-location
                                    (codeql--tramp-wrap filename)
                                    dst-line (1- dst-column)))))))

(cl-defmethod xref-backend-references ((_backend (eql codeql)) _symbol)
  "Get known references for location at point."
  (codeql--xref-ensure "localReferences")
  (cl-multiple-value-bind (json src-root) (gethash (buffer-file-name) codeql--references-cache)
    (when (and json src-root)
      (cl-loop with tuples = (json-pointer-get json "/#select/tuples")
               for tuple across tuples
               for src = (seq-elt tuple 0)
               for dst = (seq-elt tuple 1)
               for dst-start-line = (json-pointer-get dst "/url/startLine")
               for dst-start-column = (json-pointer-get dst "/url/startColumn")
               for dst-end-column = (json-pointer-get dst "/url/endColumn")
               for filename = (format "%s%s" src-root (codeql--uri-to-filename (json-pointer-get src "/url/uri")))
               for src-line = (json-pointer-get src "/url/startLine")
               for src-column = (json-pointer-get src "/url/startColumn")
               for src-desc = (json-pointer-get src "/label")
               when
               ;; columns in emacs are 0-based, columns in codeql are 1 based
               ;; columns in codeql are utf-16 code points, not visual column
               (let ((point-line (line-number-at-pos))
                     (point-column (codeql--lsp-abiding-column)))
                 (and (eql dst-start-line point-line)
                      (>= point-column dst-start-column)
                      (<= point-column dst-end-column)))
               ;; if point is at a def that we know about, collect the ref
               collect
               (xref-make src-desc (xref-make-file-location
                                    (codeql--tramp-wrap filename)
                                    src-line (1- src-column)))))))

;; XXX: TODO
(cl-defmethod xref-backend-apropos ((_backend (eql codeql)) _symbol)
  nil)

(cl-defmethod xref-backend-identifier-completion-table ((_backend (eql codeql)))
  "Return a completion list for identifiers.

Our implementation simply returns the thing at point as a candidate."
  ;; just do a dumb thing at point for now so there's not really any completions
  ;; below is what most folks do for this kind of thing, but I don't think we need it.
  ;; (let (words)
  ;;   (save-excursion
  ;;     (save-restriction
  ;;       (widen)
  ;;       (goto-char (point-min))
  ;;       (while (re-search-forward "\\w+" nil t)
  ;;         (add-to-list 'words (match-string-no-properties 0)))
  ;;       (seq-uniq words))))
  (list (codeql--xref-thing-at-point)))

(add-to-list 'xref-backend-functions #'codeql-xref-backend)

;; custom org link so we can do voodoo when C-c C-o on a codeql: link
(defvar codeql--find-file-same-window nil
  "Non-nil to have `codeql--find-file-other-window' use the selected window.")

(defun codeql--find-file-other-window (filename &optional wildcards)
  (interactive
   (find-file-read-args "Find file in other window: "
                        (confirm-nonexistent-file-or-buffer)))
  ;; disable eglot-ensure
  (cl-letf (((symbol-function #'eglot-ensure)
             (lambda ()
               (when codeql-verbose-commands
                 (message "Disabled eglot for codeql org link.")))))
    (let ((value (let ((codeql--inhibit-lsp t))
                   (find-file-noselect filename nil nil wildcards)))
          (show (if codeql--find-file-same-window
                    #'pop-to-buffer-same-window
                  #'switch-to-buffer-other-window)))
      (if (listp value)
	  (progn
	    (setq value (nreverse value))
            ;; prevent folks from editing database source code
            (with-current-buffer (car value)
              (setq buffer-read-only t))
	    (funcall show (car value))
            (mapc (lambda (buf)
                    (with-current-buffer buf
                      (setq buffer-read-only t))
                    (switch-to-buffer buf))
                  (cdr value))
	    value)
        ;; prevent folks from editing database source code
        (with-current-buffer value
          (setq buffer-read-only t))
        (funcall show value)))))

(defun codeql--parse-link-location (link)
  "Parse the path of a codeql: LINK into a list of its location parts.

The list is (FILENAME LINE COLUMN END-LINE END-COLUMN).  Links look like
FILENAME::LINE:COLUMN, optionally followed by :END-LINE:END-COLUMN.
Positions are 1-based and inclusive like those of CodeQL locations, they
are nil when LINK doesn't have them."
  (if (string-match
       "\\`\\(.*\\)::\\([0-9]+\\):\\([0-9]+\\)\\(?::\\([0-9]+\\):\\([0-9]+\\)\\)?\\'" link)
      (cons (codeql--decode-link-path (match-string 1 link))
            (mapcar (lambda (group)
                      (when-let ((n (match-string group link)))
                        (string-to-number n)))
                    '(2 3 4 5)))
    (list (codeql--decode-link-path (car (split-string link "::"))) nil nil nil nil)))

(defun codeql--highlight-location (beg end)
  "Highlight the visited location from BEG to END in the current buffer.

See `codeql-highlight-visited-location'."
  (when (< beg end)
    (pcase codeql-highlight-visited-location
      ('pulse
       ;; a freshly visited file may not have been displayed yet, and the
       ;; pulse could fade out before its window is first drawn
       (let ((beg (copy-marker beg)) (end (copy-marker end)))
         (run-with-idle-timer
          0 nil
          (lambda ()
            (run-with-timer
             codeql-pulse-delay nil
             (lambda ()
               (when (buffer-live-p (marker-buffer beg))
                 (with-current-buffer (marker-buffer beg)
                   ;; the pulse fades out in `pulse-iterations' steps
                   (let ((pulse-delay (/ (float codeql-pulse-duration)
                                         (max 1 pulse-iterations))))
                     (pulse-momentary-highlight-region beg end))))
               (set-marker beg nil)
               (set-marker end nil)))))))
      ('region
       (push-mark end t t)
       (goto-char beg)))))

(defun codeql--org-open-file-link (link)
  (pcase-let ((`(,filename ,line ,column ,end-line ,end-column)
               (codeql--parse-link-location link)))

    ;; XXX: hrmmm ... we probably want to force unique file visits
    ;; XXX: since we don't want to use a cross-query state when there
    ;; XXX: concurrent query buffers operating on the same database
    ;; XXX: although this re-associates to the correct query buffer
    ;; XXX: pending which results are being navigated, so this is
    ;; XXX: probably ok in practice

    ;; results saved before empty locations got rendered as plain text
    (when (directory-name-p filename)
      (user-error "This location has no source file"))
    ;; rather than visiting a new empty file
    (unless (or (file-exists-p filename)
                ;; the sources of variant analysis results, see `codeql-mrva'
                (codeql--permalink-fetch-file filename (codeql--results-permalink-info)))
      (user-error "Source file not found: %s" filename))

    (codeql--alerts-note-visit link)
    (let* ((query-buffer codeql--org-query-buffer)
           (permalink-info (codeql--results-permalink-info))
           ;; results loaded from a SARIF file may point at a source
           ;; checkout instead, see `codeql-load-sarif'
           (database-file-p (or (not (buffer-live-p query-buffer))
                                (with-current-buffer query-buffer
                                  (and codeql--database-source-archive-root
                                       (codeql--database-src-path-p filename))))))
      (when-let ((src-buffer (codeql--find-file-other-window filename)))
        (with-current-buffer src-buffer
          ;; this will be nil for org history, which means we lose any
          ;; dynamic xref capabilities and things of that nature ...
          ;; we could restore the state for the org-file on find-file
          ;; but that's making the assumption that the active database
          ;; is still related to the query history I suppose?
          (unless (buffer-live-p query-buffer)
            (message "%s"
                     (substitute-command-keys
                      "No query buffer for these results (killed, or loaded from history), so \\[codeql-view-ast], CFGs and definitions don't work here")))
          ;; links of buffers without a query buffer, e.g. from history,
          ;; don't detach files from the query buffer they already have
          (when (and database-file-p (buffer-live-p query-buffer))
            (setq codeql--org-query-buffer query-buffer))
          (when permalink-info
            (setq codeql--permalink-info permalink-info))
          (widen)
          ;; codeql is 1 based, eglot calcs are 0 based, adjust accordingly,
          ;; line 0 is a location spanning the whole file
          (if (not (and line column (> line 0)))
              (goto-char (point-min))
            (goto-char (codeql--eglot--lsp-position-to-point
                        `(;; align
                          :line ,(1- line)
                          :character ,(1- column))))
            (when (and end-line end-column)
              (codeql--highlight-location
               (point)
               ;; an inclusive 1-based end column is an exclusive 0-based one
               (codeql--eglot--lsp-position-to-point
                `(:line ,(1- end-line) :character ,end-column)))))
          ;; enable our xref backend, this kicks in templated queries for refs and defs
          (when database-file-p
            (codeql-xref-backend)))))))

(with-eval-after-load 'ol
  (org-link-set-parameters "codeql" :follow #'codeql--org-open-file-link))

;;; Jumping to result locations, with optional consult and embark support

(declare-function consult--read "ext:consult")
(declare-function consult--temporary-files "ext:consult")
(declare-function consult--jump-preview "ext:consult")
(declare-function consult--lookup-member "ext:consult")
(defvar embark-target-finders)
(defvar embark-keymap-alist)

(defconst codeql--org-link-regexp
  "\\[\\[codeql:\\([^]]+\\)\\]\\(?:\\[\\([^]]*\\)\\]\\)?\\]"
  "Regexp matching a codeql: org link, with its path and description as groups.")

(defun codeql--location-line-context (line)
  "Return the text of a results buffer LINE, with links as their descriptions."
  (let ((text (replace-regexp-in-string
               codeql--org-link-regexp
               (lambda (link)
                 (or (match-string 2 link) ""))
               line t t)))
    (setq text (replace-regexp-in-string "\u200b" "" text t t))
    (setq text (replace-regexp-in-string "\\`\\*+ +\\|\\`[ \t]*\\(?:[-+]\\|[0-9]+[.)]\\) +" "" text))
    (setq text (replace-regexp-in-string "[ \t]*|[ \t|]*" "  " text))
    (string-trim (replace-regexp-in-string "[ \t]\\{3,\\}" "  " text))))

(defun codeql--results-location-candidates ()
  "Return a completion candidate for each codeql: link in the current buffer.

A candidate looks like FILE:LINE:COLUMN followed by the text of the line
the link is on, and by the description of the link when the line has more
than one.  FILE is relative to the directory that all locations share.  A
candidate has the `codeql-link' and `codeql-results-buffer' properties,
and `codeql-file' holding the length of its FILE part."
  (let ((buffer (current-buffer))
        (seen (make-hash-table :test #'equal))
        links candidates)
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (while (re-search-forward codeql--org-link-regexp nil t)
          (let ((link (match-string-no-properties 1))
                (description (match-string-no-properties 2))
                (line (buffer-substring-no-properties (line-beginning-position)
                                                      (line-end-position))))
            (push (list link description line
                        (car (codeql--parse-link-location link)))
                  links)))))
    (setq links (seq-remove (lambda (link) (directory-name-p (nth 3 link)))
                            (nreverse links)))
    (let* ((files (delete-dups (mapcar (lambda (link) (nth 3 link)) links)))
           (prefix (if (cdr files)
                       (file-name-directory (try-completion "" files))
                     (and files (file-name-directory (car files))))))
      (pcase-dolist (`(,link ,description ,line ,filename) links)
        (pcase-let* ((`(,_ ,line-number ,column) (codeql--parse-link-location link))
                     (file (if (and prefix (string-prefix-p prefix filename))
                               (substring filename (length prefix))
                             filename))
                     (context (codeql--location-line-context line))
                     (several (> (length (split-string line "\\[\\[codeql:")) 2))
                     (cand (format "%s:%s:%s  %s%s"
                                   file (or line-number 0) (or column 0)
                                   (if (and several description)
                                       (concat (replace-regexp-in-string
                                                "\u200b" "" description t t)
                                               ": ")
                                     "")
                                   context)))
          (unless (gethash cand seen)
            (puthash cand t seen)
            (add-text-properties 0 (length cand)
                                 `(codeql-link ,link
                                   codeql-results-buffer ,buffer
                                   codeql-file ,(length file))
                                 cand)
            (when (facep 'consult-file)
              (add-face-text-property 0 (length file) 'consult-file nil cand))
            (push cand candidates)))))
    (nreverse candidates)))

(defvar codeql--location-candidates (make-hash-table :test #'equal)
  "The candidates of the last `codeql-results-goto-location', by their text.

Completion UIs and embark don't always keep the text properties of a
candidate, so its location is looked up here as well.")

(defun codeql--location-candidate-link (cand)
  "Return the codeql: link path and results buffer of the location CAND.

CAND is a candidate of `codeql-results-goto-location', or a codeql: org link."
  (cond ((and (stringp cand) (get-text-property 0 'codeql-link cand))
         (cons (get-text-property 0 'codeql-link cand)
               (get-text-property 0 'codeql-results-buffer cand)))
        ((and (stringp cand) (gethash (substring-no-properties cand) codeql--location-candidates)))
        ((and (stringp cand) (string-match "\\`\\(?:\\[\\[\\)?codeql:\\([^]]+\\)" cand))
         (cons (match-string 1 cand) (current-buffer)))))

(defun codeql--location-preview-position (cand open)
  "Return the consult preview position of the location CAND.

The file of CAND is opened with OPEN.  The position is a marker, along
with the span of the location on its first line."
  (when-let* ((location (car (codeql--location-candidate-link cand))))
    (pcase-let ((`(,filename ,line ,column ,end-line ,end-column)
                 (codeql--parse-link-location location)))
      (when-let* (((file-exists-p filename))
                  (buffer (funcall open filename)))
        (with-current-buffer buffer
          (save-restriction
            (widen)
            (if (not (and line column (> line 0)))
                (cons (copy-marker (point-min)) nil)
              (let* ((start (codeql--eglot--lsp-position-to-point
                             `(:line ,(1- line) :character ,(1- column))))
                     (end (if (and end-line end-column)
                              (codeql--eglot--lsp-position-to-point
                               `(:line ,(1- end-line) :character ,end-column))
                            start))
                     (end (min end (save-excursion (goto-char start) (line-end-position)))))
                (cons (copy-marker start)
                      (when (< start end)
                        (list (cons 0 (- end start)))))))))))))

(defun codeql--location-consult-state ()
  "Return a consult state function that previews the location candidates."
  (let ((open (consult--temporary-files))
        (preview (consult--jump-preview)))
    (lambda (action cand)
      (unless cand
        (funcall open))
      (funcall preview action
               (and cand (eq action 'preview)
                    (codeql--location-preview-position cand open))))))

(defun codeql--location-group (cand transform)
  "Return the file of the location CAND, or CAND without it if TRANSFORM.

This groups the candidates of `codeql-results-goto-location' by file."
  (let ((file-length (or (get-text-property 0 'codeql-file cand)
                         (string-match-p ":[0-9]+:[0-9]+  " cand)
                         0)))
    (if transform
        (substring cand (min (length cand) (1+ file-length)))
      (substring cand 0 file-length))))

(defun codeql-location-open (cand)
  "Visit the result location CAND, like following its codeql: org link."
  (interactive (list (codeql--read-results-location)))
  (pcase-let ((`(,link . ,buffer) (or (codeql--location-candidate-link cand)
                                      (user-error "Not a result location: %s" cand))))
    (with-current-buffer (if (buffer-live-p buffer) buffer (current-buffer))
      (codeql--org-open-file-link link))))

(defun codeql-location-copy (cand)
  "Copy the result location CAND as FILE:LINE:COLUMN to the kill ring."
  (interactive (list (codeql--read-results-location)))
  (pcase-let* ((`(,link . ,_) (or (codeql--location-candidate-link cand)
                                  (user-error "Not a result location: %s" cand)))
               (`(,filename ,line ,column) (codeql--parse-link-location link))
               (text (if (and line (> line 0))
                         (format "%s:%s:%s" filename line column)
                       filename)))
    (kill-new text)
    (message "Copied %s" text)))

(defun codeql--read-results-location ()
  "Read one of the result locations in the current buffer."
  (let ((candidates (or (codeql--results-location-candidates)
                        (user-error "No result locations in this buffer"))))
    (clrhash codeql--location-candidates)
    (dolist (cand candidates)
      (puthash (substring-no-properties cand)
               (cons (get-text-property 0 'codeql-link cand)
                     (get-text-property 0 'codeql-results-buffer cand))
               codeql--location-candidates))
    (if (require 'consult nil t)
        (consult--read candidates
                       :prompt "Go to result location: "
                       :category 'codeql-location
                       :require-match t
                       :sort nil
                       :group #'codeql--location-group
                       :lookup #'consult--lookup-member
                       :state (codeql--location-consult-state))
      (let ((cand (completing-read
                   "Go to result location: "
                   (lambda (string predicate action)
                     (if (eq action 'metadata)
                         '(metadata (category . codeql-location)
                                    (display-sort-function . identity))
                       (complete-with-action action candidates string predicate)))
                   nil t)))
        (or (seq-find (lambda (candidate) (string= candidate cand)) candidates)
            cand)))))

(defun codeql-results-goto-location ()
  "Go to one of the result locations in the current results buffer.

The locations are offered for completion along with the text they appear
in.  With consult installed, they are grouped by file and previewed as
you move between them.  The chosen location is visited like following
its codeql: org link."
  (interactive)
  (codeql-location-open (codeql--read-results-location)))

(defun codeql-embark-target-location ()
  "Return the codeql: org link at point as an embark target."
  (when (and (derived-mode-p 'org-mode) (not (use-region-p)))
    (let ((pos (point)))
      (save-excursion
        (beginning-of-line)
        (catch 'found
          (while (re-search-forward codeql--org-link-regexp (line-end-position) t)
            (when (and (<= (match-beginning 0) pos) (< pos (match-end 0)))
              (throw 'found
                     `(codeql-location
                       ,(concat "codeql:" (match-string-no-properties 1))
                       ,(match-beginning 0) . ,(match-end 0)))))
          nil)))))

(defvar codeql-location-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'codeql-location-open)
    (define-key map (kbd "o") #'codeql-location-open)
    (define-key map (kbd "w") #'codeql-location-copy)
    map)
  "Embark actions for CodeQL result locations.")

(with-eval-after-load 'embark
  (add-to-list 'embark-target-finders #'codeql-embark-target-location)
  (add-to-list 'embark-keymap-alist '(codeql-location . codeql-location-map)))

;;; Flymake diagnostics for the locations in a results buffer

(defvar codeql-results-diagnostics-mode)

(defvar codeql--diagnostics-results-buffers nil
  "Results buffers in which `codeql-results-diagnostics-mode' is enabled.")

(defvar-local codeql--results-diagnostics nil
  "Hash table of the locations in a results buffer, keyed by file name.

Its values are lists of (LINE COLUMN END-LINE END-COLUMN TYPE TEXT)
entries, see `codeql--parse-link-location' for the positions.")

(defvar-local codeql--diagnostics-enabled-flymake nil
  "Non-nil if `flymake-mode' was enabled to show results diagnostics.")

(defun codeql--diagnostics-file-key (file)
  "Return the key that FILE is stored under in `codeql--results-diagnostics'."
  (expand-file-name file))

(defun codeql--diagnostics-text (text)
  "Return org TEXT as plain text, with links replaced by their descriptions."
  (codeql--require-org)
  (string-trim
   (replace-regexp-in-string
    "[ \t]+" " "
    (replace-regexp-in-string
     "\u200b" ""
     (replace-regexp-in-string
      org-link-bracket-re
      (lambda (link) (or (match-string 2 link) (match-string 1 link)))
      text t t)
     t t))))

(defun codeql--diagnostics-location-text (text)
  "Return org TEXT as plain text, without a trailing FILE:LINE:COLUMN.

Whole file locations are shown as just their FILE after \"... \"."
  (replace-regexp-in-string
   " *\\(?:\\(?:\\.\\.\\. \\)?[^ ]+:[0-9]+:[0-9]+\\|\\.\\.\\. [^ ]+\\)\\'" ""
   (codeql--diagnostics-text text) t t))

(defun codeql--diagnostics-problem-text (heading)
  "Return the message of the problem described by an org HEADING line."
  (replace-regexp-in-string
   "\\`[^][:alnum:][]+ +" ""
   (codeql--diagnostics-location-text
    (replace-regexp-in-string "\\`\\*+ +" "" heading t t))
   t t))

(defun codeql--diagnostics-table-header ()
  "Return the column names of the org table at point, or nil if it has none."
  (codeql--require-org)
  (save-excursion
    (goto-char (org-table-begin))
    (when (looking-at-p "[ \t]*|-")
      (forward-line 1)
      (let ((header (buffer-substring-no-properties
                     (line-beginning-position) (line-end-position))))
        (forward-line 1)
        (when (looking-at-p "[ \t]*|-")
          (mapcar #'codeql--diagnostics-text
                  (split-string (string-trim header "[ \t]*|" "|[ \t]*") "|")))))))

(defun codeql--diagnostics-table-row-text (header)
  "Describe the org table row at point, using the column names in HEADER."
  (let ((cells (mapcar #'codeql--diagnostics-text
                       (split-string
                        (string-trim (buffer-substring-no-properties
                                      (line-beginning-position) (line-end-position))
                                     "[ \t]*|" "|[ \t]*")
                        "|"))))
    (mapconcat #'identity
               (cl-loop for cell in cells
                        for i from 0
                        for name = (nth i header)
                        collect (if (and name (not (string-empty-p name)))
                                    (format "%s: %s" name cell)
                                  cell))
               ", ")))

(defun codeql--diagnostics-collect ()
  "Return the locations of the codeql: links in the current results buffer.

The result is a hash table as described in `codeql--results-diagnostics'.
The locations of raw result rows and of problem results are `:warning'
diagnostics, path steps and related locations are `:note' diagnostics."
  (codeql--require-org)
  (let ((diagnostics (make-hash-table :test #'equal))
        (seen (make-hash-table :test #'equal))
        (header-cache nil))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (while (re-search-forward org-link-bracket-re nil t)
          (let ((link (org-link-unescape (match-string-no-properties 1)))
                (description (or (match-string-no-properties 2) ""))
                (link-end (match-end 0)))
            (when (string-prefix-p "codeql:" link)
              (pcase-let*
                  ((`(,file ,line ,column ,end-line ,end-column)
                    (codeql--parse-link-location (substring link (length "codeql:"))))
                   (line-text (buffer-substring-no-properties
                               (line-beginning-position) (line-end-position)))
                   (`(,type ,text)
                    (cond
                     ;; a row of a raw results table
                     ((org-at-table-p)
                      (let ((table (org-table-begin)))
                        (unless (eq (car header-cache) table)
                          (setq header-cache
                                (cons table (codeql--diagnostics-table-header))))
                        (list :warning (codeql--diagnostics-table-row-text
                                        (cdr header-cache)))))
                     ;; a row of raw results shown as a heading
                     ((and (string-match-p "\\`\\*+ " line-text)
                           (eq (codeql--results-heading-kind) 'row))
                      (list :warning (codeql--diagnostics-text
                                      (replace-regexp-in-string
                                       "\\`\\*+ +[0-9]+\\. +" "" line-text t t))))
                     ;; a problem heading, its last link is the problem location
                     ((string-match-p "\\`\\*+ " line-text)
                      (let ((message (codeql--diagnostics-problem-text line-text)))
                        (if (save-excursion
                              (goto-char link-end)
                              (re-search-forward org-link-bracket-re
                                                 (line-end-position) t))
                            (list :note (format "Related location \"%s\" of: %s"
                                                (codeql--diagnostics-text description)
                                                message))
                          (list :warning message))))
                     ;; a step of a path, or some other location
                     (t
                      (list :note (concat "Path step "
                                          (codeql--diagnostics-location-text line-text))))))
                   (entry (list line column end-line end-column type text))
                   (key (codeql--diagnostics-file-key file)))
                (when (and line (not (gethash (cons key entry) seen)))
                  (puthash (cons key entry) t seen)
                  (push entry (gethash key diagnostics)))))
            (goto-char link-end)))))
    diagnostics))

(defun codeql--diagnostics-region (line column end-line end-column)
  "Return the (BEG . END) region of a CodeQL location in the current buffer."
  (let ((beg (and column (> line 0)
                  (codeql--eglot--lsp-position-to-point
                   `(:line ,(1- line) :character ,(max 0 (1- column))))))
        (end (and end-line end-column (> end-line 0)
                  (codeql--eglot--lsp-position-to-point
                   `(:line ,(1- end-line) :character ,end-column)))))
    (if (and beg end (< beg end))
        (cons beg end)
      ;; whole file locations have line 0, otherwise guess the extent
      (flymake-diag-region (current-buffer) (max 1 line) (and (> line 0) column)))))

(defun codeql--flymake-backend (report-fn &rest _args)
  "Flymake backend reporting the locations of results buffers to REPORT-FN.

See `codeql-results-diagnostics-mode'."
  (funcall
   report-fn
   (when buffer-file-name
     (let ((key (codeql--diagnostics-file-key buffer-file-name))
           (source (current-buffer)))
       (cl-loop
        for results in codeql--diagnostics-results-buffers
        when (buffer-live-p results)
        nconc
        (cl-loop
         with marker = (buffer-name results)
         for (line column end-line end-column type text)
         in (gethash key (buffer-local-value 'codeql--results-diagnostics results))
         for region = (codeql--diagnostics-region line column end-line end-column)
         when region
         collect (flymake-make-diagnostic
                  source (car region) (cdr region) type
                  (format "%s [%s]" text (string-trim marker "[* ]+" "[* ]+")))))))))

;; it only reports the locations of results buffers, so it's safe to run on
;; source archive files, which newer Flymake treats as untrusted content
(put 'codeql--flymake-backend 'flymake-always-safe t)

(defun codeql--diagnostics-wanted-p ()
  "Return non-nil if a results buffer has diagnostics for the current buffer."
  (when buffer-file-name
    (let ((key (codeql--diagnostics-file-key buffer-file-name)))
      (cl-some (lambda (results)
                 (and (buffer-live-p results)
                      (gethash key (buffer-local-value 'codeql--results-diagnostics
                                                       results))))
               codeql--diagnostics-results-buffers))))

(defun codeql--diagnostics-refresh-buffer ()
  "Show or clear results diagnostics in the current file buffer."
  (let ((wanted (codeql--diagnostics-wanted-p))
        (active (memq #'codeql--flymake-backend flymake-diagnostic-functions)))
    (cond
     (wanted
      (unless active
        (if flymake-mode
            (add-hook 'flymake-diagnostic-functions #'codeql--flymake-backend nil t)
          ;; the database source archive needs no other checkers
          (setq-local flymake-diagnostic-functions (list #'codeql--flymake-backend))
          (setq codeql--diagnostics-enabled-flymake t)
          (flymake-mode 1)))
      (flymake-start))
     (active
      (if codeql--diagnostics-enabled-flymake
          (progn
            (flymake-mode -1)
            (kill-local-variable 'flymake-diagnostic-functions)
            (setq codeql--diagnostics-enabled-flymake nil))
        ;; report nothing before letting go of the backend
        (when flymake-mode
          (flymake-start))
        (remove-hook 'flymake-diagnostic-functions #'codeql--flymake-backend t))))))

(defun codeql--diagnostics-refresh ()
  "Update the results diagnostics of all file buffers."
  (setq codeql--diagnostics-results-buffers
        (seq-filter #'buffer-live-p codeql--diagnostics-results-buffers))
  (dolist (buffer (buffer-list))
    (when (buffer-local-value 'buffer-file-name buffer)
      (with-current-buffer buffer
        (codeql--diagnostics-refresh-buffer)))))

(defun codeql--diagnostics-find-file ()
  "Show the diagnostics of results buffers in a newly visited file."
  (when codeql--diagnostics-results-buffers
    (codeql--diagnostics-refresh-buffer)))

(add-hook 'find-file-hook #'codeql--diagnostics-find-file)

(defun codeql--diagnostics-results-changed ()
  "Recollect the diagnostics of the current results buffer, if it shows them."
  (when codeql-results-diagnostics-mode
    (setq codeql--results-diagnostics (codeql--diagnostics-collect))
    (codeql--diagnostics-refresh)))

(defun codeql--diagnostics-results-killed ()
  "Clear the diagnostics of the current results buffer as it is killed."
  (when codeql-results-diagnostics-mode
    (setq codeql--diagnostics-results-buffers
          (delq (current-buffer) codeql--diagnostics-results-buffers))
    (setq codeql--results-diagnostics nil)
    (codeql--diagnostics-refresh)))

(define-minor-mode codeql-results-diagnostics-mode
  "Show the locations of a CodeQL results buffer as Flymake diagnostics.

The locations linked from the results buffer are underlined in the
database source files they point into, and listed by
`flymake-show-buffer-diagnostics'.  Raw result rows and problem
locations are warnings, path steps and related locations are notes.
Paginated results only show the locations of the current page.

See also `codeql-results-diagnostics'."
  :lighter " CodeQL-Diag"
  (cond
   ((not (derived-mode-p 'codeql-results-mode))
    (setq codeql-results-diagnostics-mode nil)
    (user-error "Not a CodeQL results buffer"))
   (codeql-results-diagnostics-mode
    (setq codeql--results-diagnostics (codeql--diagnostics-collect))
    (cl-pushnew (current-buffer) codeql--diagnostics-results-buffers)
    (add-hook 'kill-buffer-hook #'codeql--diagnostics-results-killed nil t)
    (codeql--diagnostics-refresh)
    (let ((count (cl-loop for entries being the hash-values of codeql--results-diagnostics
                          sum (length entries))))
      (message "Showing %d result location%s in %d file%s." count (if (= count 1) "" "s")
               (hash-table-count codeql--results-diagnostics)
               (if (= (hash-table-count codeql--results-diagnostics) 1) "" "s"))))
   (t
    (remove-hook 'kill-buffer-hook #'codeql--diagnostics-results-killed t)
    (setq codeql--diagnostics-results-buffers
          (delq (current-buffer) codeql--diagnostics-results-buffers))
    (setq codeql--results-diagnostics nil)
    (codeql--diagnostics-refresh))))

;;; Navigating between alerts and their locations

(cl-defstruct (codeql--alert (:constructor codeql--alert-create)
                             (:copier nil))
  "An alert of a results buffer: a problem, or a row of a raw results table.

START and END delimit it in the results buffer and MESSAGE describes it.
LOCATIONS is a vector of (LINK DESCRIPTION POSITION) entries, holding the
path of a codeql: link, its description, and where it is in the results
buffer.  The location of the alert comes first, followed by its related
locations and path steps in the order they are listed."
  start end message locations)

(defvar-local codeql--results-alerts-cache nil
  "The alerts of a results buffer, as (MODIFICATION-TICK . ALERTS).")

(defvar codeql--current-alert nil
  "The last visited alert location, as a plist.

Its keys are :buffer, the results buffer, :tick, the modification tick of
its contents, :alert, the index of the alert, and :location, the index of
the location within the alert.")

(defun codeql--line-links ()
  "Return the codeql: links on the current line, see `codeql--alert'."
  (codeql--require-org)
  (let (links)
    (save-excursion
      (beginning-of-line)
      (while (re-search-forward org-link-bracket-re (line-end-position) t)
        (let ((link (org-link-unescape (match-string-no-properties 1)))
              (description (or (match-string-no-properties 2) ""))
              (start (match-beginning 0)))
          (when (string-prefix-p "codeql:" link)
            (setq link (substring link (length "codeql:")))
            ;; locations with no source file
            (unless (directory-name-p (car (codeql--parse-link-location link)))
              (push (list link (codeql--diagnostics-text description) start)
                    links))))))
    (nreverse links)))

(defun codeql--alert-finish (start end message links)
  "Return an alert from START to END described by MESSAGE, or nil.

LINKS are its locations, see `codeql--alert', duplicates are dropped."
  (let ((seen (make-hash-table :test #'equal))
        locations)
    (dolist (link links)
      (unless (gethash (car link) seen)
        (puthash (car link) t seen)
        (push link locations)))
    (when locations
      (codeql--alert-create :start start :end end :message message
                            :locations (vconcat (nreverse locations))))))

(defun codeql--results-heading-kind ()
  "Return what the heading on the current line of a results buffer holds.

That is `problem' for a problem or path-problem result, `row' for a row
of raw results, `section' for the other top level headings, such as
Query Source, `other' for the headings nested in a result, such as its
paths, or nil when the line isn't a heading.  Results are told apart by
their CODEQL_KIND and CODEQL_QUERY_KIND properties, and in results saved
before results had properties, every other top level heading is a
problem."
  (save-excursion
    (beginning-of-line)
    (when (looking-at "\\(\\*+\\) +\\(.*?\\)[ \t]*$")
      (let ((level (length (match-string 1)))
            (title (match-string 2))
            kind query-kind)
        (forward-line 1)
        (when (looking-at-p "[ \t]*:PROPERTIES:[ \t]*$")
          (forward-line 1)
          (while (and (not (eobp))
                      (looking-at "[ \t]*:\\([^: \t\n]+\\):\\(?:[ \t]+\\(.*?\\)\\)?[ \t]*$")
                      (not (equal (match-string 1) "END")))
            (pcase (match-string 1)
              ("CODEQL_KIND" (setq kind (match-string 2)))
              ("CODEQL_QUERY_KIND" (setq query-kind (match-string 2))))
            (forward-line 1)))
        (cond ((equal kind "result") (if (equal query-kind "raw") 'row 'problem))
              (kind 'section)
              ((> level 1) 'other)
              ((member title '("Query Source" "Results" "Results Footer")) 'section)
              (t 'problem))))))

(defun codeql--results-collect-alerts ()
  "Return a vector of the alerts in the current results buffer.

Each result heading is an alert, see `codeql--results-heading-kind'.  The
last link of a problem heading is the location of the problem, and the
first link of a raw results heading its location.  Each table row with
links is an alert of a raw results table, its first link is its
location."
  (let (alerts heading)
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (cl-flet ((finish-heading ()
                    (when heading
                      (pcase-let ((`(,start ,message ,links) heading))
                        (when-let ((alert (codeql--alert-finish
                                           start (line-beginning-position)
                                           message (nreverse links))))
                          (push alert alerts)))
                      (setq heading nil))))
          (while (not (eobp))
            (let ((line (buffer-substring-no-properties
                         (line-beginning-position) (line-end-position))))
              (pcase-exhaustive (and (string-prefix-p "*" line)
                                     (codeql--results-heading-kind))
               ((and (or 'problem 'row) kind)
                (finish-heading)
                (let ((links (codeql--line-links)))
                  ;; the location of a problem comes after its message
                  (unless (or (eq kind 'row) (string-suffix-p "[location unknown]" line))
                    (setq links (append (last links) (butlast links))))
                  (setq heading (list (line-beginning-position)
                                      (if (eq kind 'row)
                                          (codeql--location-line-context line)
                                        (codeql--diagnostics-problem-text line))
                                      (reverse links)))))
               ('section (finish-heading))
               (_
                (cond
                 (heading
                  (setf (nth 2 heading)
                        (append (reverse (codeql--line-links)) (nth 2 heading))))
                 ((string-match-p "\\`[ \t]*|" line)
                  (when-let ((alert (codeql--alert-finish
                                     (line-beginning-position)
                                     (min (point-max) (1+ (line-end-position)))
                                     (codeql--location-line-context line)
                                     (codeql--line-links))))
                    (push alert alerts)))))))
            (forward-line 1))
          (finish-heading))))
    (vconcat (nreverse alerts))))

(defun codeql--results-alerts ()
  "Return the alerts of the current results buffer, see `codeql--alert'."
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eq (car codeql--results-alerts-cache) tick)
      (setq codeql--results-alerts-cache
            (cons tick (codeql--results-collect-alerts))))
    (cdr codeql--results-alerts-cache)))

(defun codeql--results-buffer-p (buffer)
  "Return non-nil if BUFFER is a live buffer of CodeQL results.

These are the rendered results buffers, and the saved results of query
history.  Other buffers with codeql: links, like the AST viewer, are not."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (derived-mode-p 'codeql-results-mode))))

(defun codeql--alerts-results-buffer ()
  "Return the results buffer to navigate the alerts of."
  (or (cl-find-if #'codeql--results-buffer-p
                  (list (current-buffer)
                        (plist-get codeql--current-alert :buffer)
                        next-error-last-buffer))
      (cl-find-if #'codeql--results-buffer-p codeql--diagnostics-results-buffers)
      (cl-find-if #'codeql--results-buffer-p (mapcar #'window-buffer (window-list)))
      (cl-find-if (lambda (buffer)
                    (and (string-prefix-p "* codeql-org-results" (buffer-name buffer))
                         (codeql--results-buffer-p buffer)))
                  (buffer-list))
      (user-error "No CodeQL results buffer")))

(defun codeql--alert-at (alerts position)
  "Return the index of the last of ALERTS starting at or before POSITION."
  (cl-loop with found = -1
           for alert across alerts
           for i from 0
           while (<= (codeql--alert-start alert) position)
           do (setq found i)
           finally return found))

(defun codeql--alert-location-at (alert position)
  "Return the index of the location of ALERT on the line of POSITION, or nil."
  (save-excursion
    (goto-char position)
    (let ((bol (line-beginning-position))
          (eol (line-end-position)))
      (cl-position-if (lambda (location)
                        (<= bol (nth 2 location) eol))
                      (codeql--alert-locations alert)))))

(defun codeql--alert-location-at-point (alert)
  "Return the index of the location of ALERT that point is in, or nil.

The current buffer is a source file."
  (when buffer-file-name
    (let ((key (codeql--diagnostics-file-key buffer-file-name)))
      (cl-position-if
       (lambda (location)
         (pcase-let ((`(,file ,line ,column ,end-line ,end-column)
                      (codeql--parse-link-location (car location))))
           (when (and line (equal (codeql--diagnostics-file-key file) key))
             (when-let ((region (codeql--diagnostics-region
                                 line column end-line end-column)))
               (<= (car region) (point) (cdr region))))))
       (codeql--alert-locations alert)))))

(defun codeql--alerts-visited (results alerts)
  "Return the last visited (ALERT . LOCATION) indices into ALERTS of RESULTS.

Return nil when no alert of the current contents of RESULTS was visited."
  (and (eq (plist-get codeql--current-alert :buffer) results)
       (eql (plist-get codeql--current-alert :tick)
            (car (buffer-local-value 'codeql--results-alerts-cache results)))
       (< (plist-get codeql--current-alert :alert) (length alerts))
       (cons (plist-get codeql--current-alert :alert)
             (plist-get codeql--current-alert :location))))

(defun codeql--alerts-position (results alerts)
  "Return the current (ALERT . LOCATION) indices into ALERTS of RESULTS.

In the window of RESULTS this is the alert at point, in a source file it
is the last visited alert, or else an alert with a location at point.
The indices are -1 when there is no current alert."
  (let ((current (codeql--alerts-visited results alerts))
        (selected (window-buffer)))
    (cond
     ((eq selected results)
      (with-current-buffer results
        (let ((alert (codeql--alert-at alerts (window-point))))
          (cons alert
                (if (< alert 0)
                    -1
                  (or (codeql--alert-location-at (aref alerts alert) (window-point))
                      (and (eql alert (car current)) (cdr current))
                      0))))))
     ((buffer-local-value 'buffer-file-name selected)
      (with-current-buffer selected
        (or (and current
                 (when-let ((location (codeql--alert-location-at-point
                                       (aref alerts (car current)))))
                   (cons (car current) location)))
            current
            (cl-loop for alert across alerts
                     for i from 0
                     for location = (codeql--alert-location-at-point alert)
                     when location return (cons i location))
            (cons -1 -1))))
     (t (or current (cons -1 -1))))))

(defun codeql--alerts-note-visit (link)
  "Remember the alert location of LINK as the current one.

The current buffer is the results buffer LINK is followed from, and the
alert at point is preferred when it has the location of LINK."
  (codeql--require-org)
  (when (codeql--results-buffer-p (current-buffer))
    (let* ((alerts (codeql--results-alerts))
           (link (org-link-unescape link))
           (find (lambda (i)
                   (and (<= 0 i) (< i (length alerts))
                        (when-let ((location (cl-position
                                              link (codeql--alert-locations (aref alerts i))
                                              :key #'car :test #'equal)))
                          (cons i location)))))
           (found (or (funcall find (codeql--alert-at alerts (point)))
                      (cl-loop for i below (length alerts)
                               thereis (funcall find i)))))
      (when found
        (setq codeql--current-alert
              (list :buffer (current-buffer)
                    :tick (car codeql--results-alerts-cache)
                    :alert (car found)
                    :location (cdr found)))
        (setq next-error-last-buffer (current-buffer))))))

(defun codeql--alert-location-text (alert index)
  "Describe the location at INDEX of ALERT."
  (pcase-let ((`(,_ ,description ,position) (aref (codeql--alert-locations alert) index)))
    (if (zerop index)
        (codeql--alert-message alert)
      (let ((line (save-excursion
                    (goto-char position)
                    (buffer-substring-no-properties (line-beginning-position)
                                                    (line-end-position)))))
        (cond
         ((and (string-match-p "\\`\\*+ " line)
               (eq (save-excursion (goto-char position) (codeql--results-heading-kind))
                   'problem))
          (format "Related location \"%s\"" description))
         ((string-match "\\`[ \t]*\\([0-9]+\\)\\. +\\(?:src\\|snk\\|\\.\\.\\.\\|→\\)? *" line)
          (format "Path step %s: %s" (match-string 1 line)
                  (codeql--location-line-context (substring line (match-end 0)))))
         (t (codeql--location-line-context line)))))))

(defun codeql--alert-visit (results alert-index location-index)
  "Visit the location at LOCATION-INDEX of the alert at ALERT-INDEX of RESULTS."
  (codeql--require-org)
  (with-current-buffer results
    (let* ((alerts (codeql--results-alerts))
           (alert (aref alerts alert-index))
           (locations (codeql--alert-locations alert))
           (position (nth 2 (aref locations location-index)))
           (window (get-buffer-window results)))
      ;; follow along in the results buffer, like `next-error' does
      (goto-char position)
      (when (invisible-p position)
        (org-reveal))
      (when window
        (set-window-point window position))
      (let ((codeql--find-file-same-window (not (eq (window-buffer) results))))
        (codeql--org-open-file-link (car (aref locations location-index))))
      (setq codeql--current-alert (list :buffer results
                                        :tick (car codeql--results-alerts-cache)
                                        :alert alert-index
                                        :location location-index))
      (setq next-error-last-buffer results)
      (message "Alert %d/%d%s: %s"
               (1+ alert-index) (length alerts)
               (if (> (length locations) 1)
                   (format ", location %d/%d" (1+ location-index) (length locations))
                 "")
               (with-current-buffer results
                 (codeql--alert-location-text alert location-index))))))

(defun codeql--alerts-boundary-hint (results)
  "Return a hint about the other result pages of RESULTS, if any."
  (with-current-buffer results
    (if (and codeql--raw-results-pagination
             (> (codeql--raw-results-pages codeql--raw-results-pagination) 1))
        (format " on this page, see %s and %s"
                (substitute-command-keys
                 "\\<codeql-results-pagination-mode-map>\\[codeql-results-next-page]")
                (substitute-command-keys
                 "\\<codeql-results-pagination-mode-map>\\[codeql-results-previous-page]"))
      "")))

(defun codeql-next-alert (&optional n)
  "Visit the location of the Nth next alert of a CodeQL results buffer.

Alerts are the results of problem queries and the rows of raw results,
in the order the results buffer lists them.  Following a link of the
results buffer, or visiting the location of an alert with any of the
alert commands, makes its alert the current one.  Point in the results
buffer moves along.  Use `codeql-next-alert-location' to visit the
other locations of the current alert.

The results buffer is the current one, the one of the current alert,
or one that shows Flymake diagnostics.  Results buffers also work with
`next-error' and `previous-error'."
  (interactive "p")
  (let* ((n (or n 1))
         (results (codeql--alerts-results-buffer))
         (alerts (with-current-buffer results (codeql--results-alerts)))
         (current (car (codeql--alerts-position results alerts)))
         (target
          (cond
           ((eq (window-buffer) results)
            ;; like in compilation buffers, point between alerts or on an
            ;; alert that wasn't visited yet is before the next alert
            (let ((between (or (< current 0)
                               (>= (window-point)
                                   (codeql--alert-end (aref alerts current)))))
                  (visited (eql current (car (codeql--alerts-visited results alerts)))))
              (cond ((or visited (and between (> n 0))) (+ current n))
                    (between (+ current n 1))
                    ((> n 0) (+ current n -1))
                    (t (+ current n)))))
           ;; with no current alert, start from either end
           ((< current 0) (if (> n 0) (1- n) (+ (length alerts) n)))
           (t (+ current n)))))
    (cond
     ((zerop (length alerts))
      (user-error "No alerts in %s" (buffer-name results)))
     ((>= target (length alerts))
      (user-error "No more alerts%s" (codeql--alerts-boundary-hint results)))
     ((< target 0)
      (user-error "No previous alerts%s" (codeql--alerts-boundary-hint results))))
    (codeql--alert-visit results target 0)))

(defun codeql-previous-alert (&optional n)
  "Visit the location of the Nth previous alert of a CodeQL results buffer.

See `codeql-next-alert'."
  (interactive "p")
  (codeql-next-alert (- (or n 1))))

(defun codeql-next-alert-location (&optional n)
  "Visit the Nth next location of the current alert of CodeQL results.

The locations of an alert are its own location, followed by the related
locations of its message and the steps of its paths, from source to
sink.  Moving past either end wraps around.  See `codeql-next-alert'
for the current alert."
  (interactive "p")
  (let* ((n (or n 1))
         (results (codeql--alerts-results-buffer))
         (alerts (with-current-buffer results (codeql--results-alerts)))
         (position (codeql--alerts-position results alerts))
         (alert (car position)))
    (when (< alert 0)
      (user-error "No current alert, visit one with `codeql-next-alert' first"))
    (let ((count (length (codeql--alert-locations (aref alerts alert)))))
      (codeql--alert-visit results alert (mod (+ (max 0 (cdr position)) n) count)))))

(defun codeql-previous-alert-location (&optional n)
  "Visit the Nth previous location of the current alert of CodeQL results.

See `codeql-next-alert-location'."
  (interactive "p")
  (codeql-next-alert-location (- (or n 1))))

(defun codeql--results-next-error (n &optional reset)
  "Visit the Nth next alert of the current results buffer, for `next-error'.

With RESET, count from the first alert."
  (if (not reset)
      (codeql-next-alert n)
    (let ((alerts (codeql--results-alerts)))
      (unless (< 0 n (1+ (length alerts)))
        (user-error "No alert %d%s" n (codeql--alerts-boundary-hint (current-buffer))))
      (codeql--alert-visit (current-buffer) (1- n) 0))))

(defvar codeql-alert-navigation-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "n") #'codeql-next-alert)
    (define-key map (kbd "p") #'codeql-previous-alert)
    (define-key map (kbd "f") #'codeql-next-alert-location)
    (define-key map (kbd "b") #'codeql-previous-alert-location)
    map)
  "Keymap of the commands navigating the alerts of CodeQL results.

Bind it to a prefix key, for example:

  (keymap-global-set \"C-c n\" codeql-alert-navigation-map)

It's also a `repeat-mode' map, so with `repeat-mode' enabled the
commands can be repeated without the prefix key.")

(dolist (command '(codeql-next-alert codeql-previous-alert
                   codeql-next-alert-location codeql-previous-alert-location))
  (put command 'repeat-map 'codeql-alert-navigation-map))

(defun codeql--process-defs (json src-filename src-root _src-buffer)
  (puthash src-filename (list json src-root) codeql--definitions-cache)
  (remhash (cons src-filename "localDefinitions") codeql--xref-pending)
  (message "Processed definitions for: %s" (file-name-nondirectory src-filename)))

(defun codeql--process-refs (json src-filename src-root _src-buffer)
  (puthash src-filename (list json src-root) codeql--references-cache)
  (remhash (cons src-filename "localReferences") codeql--xref-pending)
  (message "Processed references for: %s" (file-name-nondirectory src-filename)))

;; AST viewer

(cl-defstruct
    (codeql--ast-item (:constructor codeql--ast-item-create) (:copier nil))
  (id                nil :read-only t)
  (parent            nil :read-only nil)
  (label             nil :read-only t)
  (location          nil :read-only t)
  (children          []  :read-only nil)
  (order             nil :read-only nil)
  (result-node       nil :read-only nil))

(defun codeql--valid-graph-p (graph-props)
  (cl-loop for prop across (json-pointer-get graph-props "/tuples")
           when (and (string= (seq-elt prop 0) "semmle.graphKind")
                     (string= (seq-elt prop 1) "tree"))
           do
           (cl-return t)))

(defvar-local codeql--ast-as-graph nil
  "How the AST of this source file is to be shown when it is ready.

This is nil for the org tree of `codeql-view-ast', or the (LINE . COLUMN)
position of the node to select in the graph of `codeql-view-ast-graph'.")

(defvar codeql--ast-graph-directory nil
  "The directory of the dot files of the AST graphs of this Emacs session.")

(defun codeql--render-ast (json src-root src-filename src-buffer)
  (message "Rendering AST")
  ;; oh boy.
  (let ((id-to-item (make-hash-table :test #'equal))
        (parent-to-children (make-hash-table :test #'equal))
        (child-to-parent (make-hash-table :test #'equal))
        (ast-order (make-hash-table :test #'equal))
        (roots [])
        (edge-labels (make-hash-table :test #'equal))
        (node-tuples (json-pointer-get json "/nodes"))
        (edge-tuples (json-pointer-get json "/edges"))
        (graph-props (json-pointer-get json "graphProperties")))
    (when (codeql--valid-graph-p graph-props)
      ;; round 1
      (cl-loop for tuple across (json-pointer-get edge-tuples "/tuples")
               for source = (seq-elt tuple 0)
               for target = (seq-elt tuple 1)
               for tuple-type = (seq-elt tuple 2)
               for value = (seq-elt tuple 3)
               for source-id = (json-pointer-get source "/id")
               for target-id = (json-pointer-get target "/id") do
               (cond ((string= tuple-type "semmle.order")
                      (puthash target-id (string-to-number value) ast-order))
                     ((string= tuple-type "semmle.label")
                      (puthash target-id source-id child-to-parent)
                      (let ((children (gethash source-id parent-to-children)))
                        (puthash source-id (vconcat children `[,target-id]) parent-to-children))
                      (condition-case nil
                          (cl-parse-integer value)
                        (error (puthash target-id value edge-labels))))))
      ;; round 2
      (cl-loop for tuple across (json-pointer-get node-tuples "/tuples")
               for entity = (seq-elt tuple 0)
               for tuple-type = (seq-elt tuple 1)
               for value = (seq-elt tuple 2)
               for entity-id = (json-pointer-get entity "/id")
               for entity-label = (json-pointer-get entity "/label")
               for entity-url = (json-pointer-get entity "/url")
               ;; XXX: double check value isn't "" here
               for node-label = (or value entity-label)
               for edge-label = (gethash entity-id edge-labels)
               for label = (if edge-label (format "%s: %s" edge-label node-label) node-label) do
               (cond ((string= tuple-type "semmle.order")
                      (puthash entity-id (string-to-number value) ast-order))
                     ((string= tuple-type "semmle.label")
                      ;; create an AST item node
                      (let ((item (codeql--ast-item-create
                                   :id entity-id
                                   :label label
                                   :location entity-url
                                   :children [])))
                        ;; tag on a location result node for our org renderer to use
                        (when entity-url
                          (setf (codeql--ast-item-result-node item)
                                (codeql--result-node-create
                                 :label label
                                 :mark ""
                                 :filename (codeql--uri-to-filename (json-pointer-get entity-url "/uri"))
                                 :line (json-pointer-get entity-url "/startLine")
                                 :column (json-pointer-get entity-url "/startColumn")
                                 :visitable t
                                 :url entity-url)))
                        (puthash entity-id item id-to-item)
                        ;; check if this item has a known parent
                        (when-let ((parent (gethash (gethash entity-id child-to-parent) id-to-item)))
                          (setf (codeql--ast-item-parent item) parent)
                          (setf (codeql--ast-item-children parent)
                                (vconcat (codeql--ast-item-children parent) `[,item])))
                        ;; check if this item has known children, children is a vector
                        (when-let ((children (gethash entity-id parent-to-children)))
                          (cl-loop for child-id across children
                                   for child = (gethash child-id id-to-item)
                                   when child do
                                   (setf (codeql--ast-item-parent child) item)
                                   (setf (codeql--ast-item-children item)
                                         (vconcat (codeql--ast-item-children item) `[,child]))))))))
      ;; round 3: sort the tree
      (maphash
       (lambda (_ item)
         (setf (codeql--ast-item-order item)
               (or (gethash (codeql--ast-item-id item) ast-order)
                   most-positive-fixnum))
         (unless (or (codeql--ast-item-parent item))
           (setq roots (vconcat roots `[,item]))))
       id-to-item)
      ;; round 4: ding ding ding,  order and render
      (let ((sorted-tree (codeql--sort-tree roots)))
        (message "Tree is sorted (%d roots) ... rendering." (length sorted-tree))
        ;; render with buffer context ...
        (with-current-buffer src-buffer
          (cond
           (codeql--ast-as-graph
            (codeql--ast-to-graph sorted-tree src-filename codeql--org-query-buffer
                                  codeql--ast-as-graph))
           ((buffer-live-p codeql--org-query-buffer)
            (codeql--ast-to-org sorted-tree src-filename src-buffer codeql--org-query-buffer))
           (t
            (message "No active buffer context available to render AST with, going to plaintext.")
            (codeql--ast-to-org sorted-tree src-filename src-buffer))))))))

(defun codeql--ast-item-link (item query-buffer)
  "Return the codeql: link path of the location of AST ITEM, or nil.

The link is resolved with the database of QUERY-BUFFER."
  (when-let* (((buffer-live-p query-buffer))
              (url (codeql--location-url (codeql--ast-item-location item)))
              ((natnump (alist-get 'startLine url)))
              ((> (alist-get 'startLine url) 0)))
    (with-current-buffer query-buffer
      (ignore-errors (codeql--location-link-path url)))))

(defun codeql--ast-item-contains-p (item position)
  "Return non-nil when the location of AST ITEM contains POSITION.

POSITION is a (LINE . COLUMN) cons, 1-based like locations are."
  (codeql--location-url-contains-p
   (codeql--location-url (codeql--ast-item-location item)) position))

(defun codeql--location-url-contains-p (url position)
  "Return non-nil when the location URL contains POSITION.

URL is as returned by `codeql--location-url', and POSITION a (LINE .
COLUMN) cons, 1-based like locations are."
  (when-let* ((url)
              (line (alist-get 'startLine url))
              ((natnump line))
              ((> line 0)))
    (let ((start (cons line (or (alist-get 'startColumn url) 1)))
          (end (cons (or (alist-get 'endLine url) line)
                     (or (alist-get 'endColumn url) most-positive-fixnum)))
          (before-p (lambda (a b)
                      (or (< (car a) (car b))
                          (and (= (car a) (car b)) (<= (cdr a) (cdr b)))))))
      (and (funcall before-p start position) (funcall before-p position end)))))

(defvar-local codeql--ast-graph-urls nil
  "The locations of the nodes of an AST graph buffer, by dot node id.

They are as returned by `codeql--location-url', or nil for nodes
without a location.")

(defvar-local codeql--ast-graph-buffer nil
  "The AST graph buffer of a source file, see `codeql-view-ast-graph'.")

(defun codeql--ast-to-graph (sorted-tree src-filename &optional query-buffer position)
  "Show the AST SORTED-TREE of SRC-FILENAME as a graph.

The graph is shown by `codeql--show-graph', with its locations resolved
with QUERY-BUFFER.  The innermost node containing POSITION, a (LINE .
COLUMN) cons, is selected when the graph is shown as text."
  (unless (and codeql--ast-graph-directory (file-directory-p codeql--ast-graph-directory))
    (setq codeql--ast-graph-directory (make-temp-file "codeql-ast-graphs-" t)))
  (let ((dot-path (expand-file-name (format "ast-%s.dot" (file-name-nondirectory src-filename))
                                    codeql--ast-graph-directory))
        (count 0)
        nodes edges selected urls)
    ;; nodes are numbered in preorder, so children come after their parents
    (cl-labels ((walk (item parent)
                  (let ((id count)
                        (label (string-trim (replace-regexp-in-string
                                             "[ \t\n]+" " "
                                             (format "%s" (codeql--ast-item-label item))))))
                    (setq count (1+ count))
                    (push (cons label (codeql--ast-item-link item query-buffer)) nodes)
                    (push (codeql--location-url (codeql--ast-item-location item)) urls)
                    (when parent
                      (push (cons parent id) edges))
                    (when (and position (codeql--ast-item-contains-p item position))
                      (setq selected id))
                    (cl-loop for child across (codeql--ast-item-children item)
                             do (walk child id)))))
      (cl-loop for root across sorted-tree do (walk root nil)))
    (setq nodes (nreverse nodes))
    (with-temp-file dot-path
      (insert "digraph {\n")
      (cl-loop for (label . _) in nodes for id from 0 do
               (insert (format "%d[\"label\"=\"%s\"];\n" id
                               (replace-regexp-in-string "[\"\\]" "\\\\\\&" label))))
      (pcase-dolist (`(,from . ,to) (nreverse edges))
        (insert (format "%d -> %d;\n" from to)))
      (insert "}\n"))
    (codeql--show-graph dot-path nodes query-buffer t)
    (when-let ((buffer (get-buffer (format "*codeql-graph: %s*" (file-name-base dot-path)))))
      (with-current-buffer buffer
        (setq codeql--ast-graph-urls (vconcat (nreverse urls)))
        (when (and selected (codeql--graph-text-p))
          (codeql--graph-select selected)))
      (when codeql-ast-sync-highlighting
        (setq codeql--ast-graph-buffer buffer
              codeql--ast-graph-last-point nil)
        (add-hook 'post-command-hook #'codeql--sync-src-to-ast-graph 99 :local)))))

(defun codeql--ast-graph-node-at (urls position)
  "Return the innermost node of URLS containing POSITION, or nil.

URLS are the locations of the nodes, `codeql--ast-graph-urls', whose
dot node ids are in preorder, so the innermost node is the last one."
  (cl-loop with found = nil
           for url across urls
           for id from 0
           when (codeql--location-url-contains-p url position)
           do (setq found id)
           finally return found))

(defvar codeql--graph-selected)

(defun codeql--sync-src-to-ast-graph ()
  "Select the node at point of the source file in its visible AST graph."
  (let ((graph codeql--ast-graph-buffer))
    (cond
     ((not (buffer-live-p graph))
      (remove-hook 'post-command-hook #'codeql--sync-src-to-ast-graph :local))
     ((and (not (eql (point) codeql--ast-graph-last-point))
           (get-buffer-window graph t))
      (setq codeql--ast-graph-last-point (point))
      (when-let* ((position (cons (line-number-at-pos)
                                  (1+ (- (point) (line-beginning-position)))))
                  (id (codeql--ast-graph-node-at
                       (buffer-local-value 'codeql--ast-graph-urls graph) position)))
        (with-current-buffer graph
          (when (and (codeql--graph-text-p) (not (eql id codeql--graph-selected)))
            (let ((codeql--follow-source-quietly t))
              (codeql--graph-select id)))))))))

(defun codeql--ast-to-org (sorted-tree src-filename src-buffer &optional buffer-context)
  ;; src-filename is (buffer-filename) for the src buffer ... XXX: check with TRAMP
  (let ((ast-buffer (get-buffer-create (format "* AST viewer: %s *" src-filename))))
    (with-current-buffer ast-buffer
      ;; link the src buffer and the ast buffer in mutual harmony if it's still around
      (when (buffer-live-p src-buffer)
        (puthash ast-buffer src-buffer codeql--ast-to-src-buffer)
        (puthash src-buffer ast-buffer codeql--src-to-ast-buffer))
      (setq buffer-read-only nil)
      (erase-buffer)
      (insert (format "#+AST_VIEWER: %s\n\n" (file-name-nondirectory src-filename)))
      (codeql--render-tree sorted-tree buffer-context)
      (goto-char (point-min))
      (setq buffer-read-only t)
      (save-excursion
        (org-mode)
        ;; its links are visited with the database of the query buffer
        (setq codeql--org-query-buffer buffer-context)
        ;; add our highlighting sync
        (when codeql-ast-sync-highlighting
          (setq codeql--ast-last-point (point))
          (codeql--follow-source-setup)
          (add-hook 'post-command-hook #'codeql--sync-ast-to-src-overlay 99 :local))
        (switch-to-buffer-other-window (current-buffer))))))

(defun codeql--render-node (node level &optional buffer-context)
  (insert
   (concat
    (format
     "%s %s" level
     (if-let* ((result-node
                ;; if these things hold, we want to resolve the org link
                (and buffer-context
                     (codeql--ast-item-result-node node)))
               ;; line == 0 means no location available
               (line (and (> (codeql--result-node-line result-node) 0)
                          (codeql--result-node-line result-node))))
         (progn
           ;; init ast reference cache if need be
           (let* ((src-filename (codeql--result-node-filename result-node))
                  ;; XXX: double check under TRAMP
                  (full-src-path
                   (with-current-buffer buffer-context
                     (format (codeql--tramp-wrap
                              (format "%s%s"
                                      codeql--database-source-archive-root
                                      src-filename))))))
             (unless (gethash full-src-path codeql--ast-backwards-definitions)
               (puthash full-src-path [] codeql--ast-backwards-definitions)))
           ;; there's backwards messages in this stuff
           (let* ((src-filename (codeql--result-node-filename result-node))
                  (full-src-path
                   (with-current-buffer buffer-context
                     (format (codeql--tramp-wrap
                              (format "%s%s"
                                      codeql--database-source-archive-root
                                      src-filename)))))
                  (ast-line (line-number-at-pos))
                  (ast-lookup-vector (gethash full-src-path codeql--ast-backwards-definitions))
                  (entity-url (codeql--result-node-url result-node))
                  (src-start-line (json-pointer-get entity-url "/startLine"))
                  (src-end-line (or (json-pointer-get entity-url "/endLine") src-start-line))
                  (src-start-column (or (json-pointer-get entity-url "/startColumn") 1))
                  (src-end-column (json-pointer-get entity-url "/endColumn")))
             ;; make all the info we need to build an AST definition available from our xref backend
             (puthash full-src-path
                      (vconcat `[,(vector
                                   src-start-line
                                   src-end-line
                                   src-start-column
                                   src-end-column
                                   ast-line)]
                               ast-lookup-vector)
                      codeql--ast-backwards-definitions))
           ;; go into the active query buffer context and resolve from database
           (save-excursion
             (with-current-buffer buffer-context
               (format "%s %s%s"
                       (codeql--org-text (codeql--ast-item-label node))
                       (codeql--result-node-to-org result-node "⧉")
                       ;; only add Line stamp to roots
                       (if (codeql--ast-item-parent node) "" (format " Line %s" line))))))
       ;; if not, just return a plain text heading
       (codeql--org-text (codeql--ast-item-label node)))) "\n"))
  ;; hail to the guardians of the watch towers of the south.
  (cl-loop for node across (codeql--ast-item-children node) do
           (codeql--render-node node (concat level "*") buffer-context)))

(defun codeql--render-tree (tree &optional buffer-context)
  (let ((codeql--source-link-prefix-box (list nil)))
    (cl-loop for root across tree do
             (codeql--render-node root "*" buffer-context))))

(defun codeql--sort-node (node)
  ;; sort this node's children
  (setf (codeql--ast-item-children node)
        (sort (codeql--ast-item-children node)
              (lambda (left right)
                (< (codeql--ast-item-order left)
                   (codeql--ast-item-order right)))))
  ;; sort any children of this node's children
  (when (> (length (codeql--ast-item-children node)) 0)
    (seq-map #'codeql--sort-node (codeql--ast-item-children node))))

(defun codeql--sort-tree (tree)
  ;; sort all the children of the tree
  (seq-map #'codeql--sort-node tree)
  ;; sort all the roots of the tree and return that vector
  (sort tree (lambda (left right)
               (< (codeql--ast-item-order left)
                  (codeql--ast-item-order right)))))

(defun codeql--not-a-database-file ()
  "Signal that this buffer isn't a source archive file of a query's database."
  (user-error "%s isn't a file of the source archive of a query's database: open one from results, or with %s in the query"
              (buffer-name) (codeql--query-key 'codeql-database-open-source-archive-file)))

(defun codeql-view-ast (&optional as-graph)
  "Display the AST for the current source archive file.

With AS-GRAPH, show it as a graph instead, see `codeql-view-ast-graph'."
  (interactive)
  (setq codeql--ast-as-graph
        (and as-graph (cons (line-number-at-pos) (codeql--lsp-abiding-column))))
  (cl-multiple-value-bind (json src-root) (gethash (buffer-file-name) codeql--ast-cache)
    (if json
        ;; render the AST from cache
        (codeql--render-ast json src-root (buffer-file-name) (current-buffer))
      ;; need to build an AST
      (if (buffer-live-p codeql--org-query-buffer)
          (let ((src-filename (buffer-file-name))
                (src-buffer (current-buffer)))
            (with-current-buffer codeql--org-query-buffer
              (message "Cooking up AST for %s, please hold." (file-name-nondirectory src-filename))
              (let ((language (intern (format ":%s" codeql--active-database-language))))
                (codeql--run-templated-query language "printAst" src-filename src-buffer))))
        (codeql--not-a-database-file)))))

(defun codeql-view-ast-graph ()
  "Display the AST for the current source archive file as a graph.

The AST is shown in a `codeql-graph-mode' buffer as set by
`codeql-graph-format', like the graphs of `codeql-view-cfg', with the
innermost node at point selected in text diagrams."
  (interactive)
  (codeql-view-ast t))

(defvar codeql--cfg-position nil
  "The (FILE LINE . COLUMN) of point when `codeql-view-cfg' was last called.

The innermost node of the graph there is selected when it is shown, see
`codeql--graph-node-at-position'.")

(defun codeql-view-cfg ()
  "Display the control flow graph of the function at point.

This works in database source archive files, like `codeql-view-ast',
for languages whose library packs come with a printCfg query, and for
JavaScript, see `codeql--bundled-queries-directory'.  The graph is shown
as described for `codeql-graph-format'."
  (interactive)
  (if (buffer-live-p codeql--org-query-buffer)
      (let ((src-filename (buffer-file-name))
            (src-buffer (current-buffer))
            (position (cons (line-number-at-pos) (codeql--lsp-abiding-column))))
        (setq codeql--cfg-position
              (cons (file-local-name src-filename)
                    (cons (line-number-at-pos) (1+ (- (point) (line-beginning-position))))))
        (with-current-buffer codeql--org-query-buffer
          (message "Cooking up CFG for %s, please hold." (file-name-nondirectory src-filename))
          (let ((language (intern (format ":%s" codeql--active-database-language))))
            (codeql--run-templated-query language "printCfg" src-filename src-buffer position))))
    (codeql--not-a-database-file)))

;;; Graph viewer

(defvar-local codeql--graph-dot-path nil
  "The dot file of the graph shown in a `codeql-graph-mode' buffer.")

(defvar-local codeql--graph-format nil
  "The format the graph of a `codeql-graph-mode' buffer is shown in.

This takes the values of `codeql-graph-format', it starts out as that
and is changed with `codeql-graph-cycle-format'.")

(defvar-local codeql--graph-nodes nil
  "The nodes of the graph of a `codeql-graph-mode' buffer, by dot node id.

This is a vector of (LABEL . LINK) conses, where LINK is the codeql:
link path of the location of the node, or nil when it has none.  It is
nil when the nodes of the dot file are not known, see
`codeql--graph-match-nodes'.")

(defvar-local codeql--graph-render-process nil
  "The graphviz process rendering the graph of a `codeql-graph-mode' buffer.")

(defvar-local codeql--graph-text nil
  "The text diagram of the graph of a `codeql-graph-mode' buffer.

This is a plist of the :labels of the nodes of the graph and their
:successors and :predecessors, vectors by dot node id, its :edges as
returned by `codeql--dot-edges' and the :rows of its diagram as returned
by `codeql--graph-text-layout'.  Its :places are the (ROW . LANE) of the
nodes and :back the successors their edges point back up to, vectors by
dot node id, and its :roots the nodes no edge leads down the diagram to,
from top to bottom.  Only the nodes that aren't collapsed are part of
the diagram, see `codeql--graph-visible': :all-predecessors are the
predecessors of all the nodes, and :collapsed an alist of the shown
collapsed nodes and the number of nodes they hide.  It is nil until the
graph is first shown as text.")

(defvar-local codeql--graph-compact nil
  "Non-nil when the rows of a text graph diagram show short node labels.

Dense graphs like ASTs list the node types of their rows, like
[IfStmt], without locations, while the header line and the description
below the diagram show the full label and location of the selected node,
see `codeql--graph-text-short-label'.")

(defface codeql-graph-node-face '((t :weight bold))
  "Face of the nodes of a text graph diagram."
  :group 'emacs-codeql)

(defface codeql-graph-selected-face
  '((((class color) (background dark)) :foreground "#ff5f5f" :weight bold)
    (((class color) (background light)) :foreground "red2" :weight bold)
    (t :inverse-video t :weight bold))
  "Face of the selected node of a text graph diagram, and of its label."
  :group 'emacs-codeql)

(defvar-local codeql--graph-selected nil
  "The dot node id of the selected node of a text graph diagram.")

(defvar-local codeql--graph-collapsed nil
  "The dot node ids of the collapsed nodes of a text graph diagram.

See `codeql-graph-toggle-collapse'.")

(defvar-local codeql--graph-trail nil
  "The nodes selected before `codeql--graph-selected', most recent first.

`codeql-graph-previous' goes back along it.")

(defun codeql--location-link-path (url)
  "Return the codeql: link path of the location URL, see `codeql--location-url'.

This must be called from the query buffer, as for
`codeql--source-link-prefix'."
  (let ((end-line (alist-get 'endLine url))
        (end-column (alist-get 'endColumn url)))
    (format "%s%s::%s:%s%s"
            (codeql--source-link-prefix)
            (codeql--encode-link-path (codeql--uri-to-filename (alist-get 'uri url)))
            (alist-get 'startLine url)
            (alist-get 'startColumn url)
            (if (and (natnump end-line) (natnump end-column))
                (format ":%s:%s" end-line end-column)
              ""))))

(defun codeql--bqrs-graph-nodes (bqrs-path)
  "Return the nodes of the graph results at BQRS-PATH, or nil on failure.

This is a list of (LABEL . LINK) conses as for `codeql--graph-nodes', in
order of first appearance in the nodes result set.  LABEL is the
`semmle.label' property of the node, or the label of its entity.  This
must be called from the query buffer, see `codeql--location-link-path'."
  (when-let* ((json (codeql--bqrs-to-json bqrs-path "id,url,string" "nodes"))
              (tuples (json-pointer-get
                       (json-parse-string json :object-type 'alist) "/tuples")))
    (let ((seen (make-hash-table :test #'equal))
          (link-prefix (ignore-errors (codeql--source-link-prefix)))
          nodes)
      (cl-loop for tuple across tuples
               for entity = (aref tuple 0)
               for key = (or (json-pointer-get entity "/id") entity)
               for node = (gethash key seen)
               unless node do
               (let ((url (and link-prefix (listp entity)
                               (codeql--location-url (json-pointer-get entity "/url")))))
                 (setq node (cons (if (listp entity)
                                      (json-pointer-get entity "/label")
                                    (format "%s" entity))
                                  (and url (codeql--location-link-path url))))
                 (puthash key node seen)
                 (push node nodes))
               when (and (= (length tuple) 3) (equal (aref tuple 1) "semmle.label"))
               do (setcar node (aref tuple 2)))
      (nreverse nodes))))

(defun codeql--dot-node-labels (dot-path)
  "Return the labels of the nodes of the dot file at DOT-PATH, by node id.

Dot files of `codeql bqrs interpret' number their nodes from 0, return
nil when the nodes of DOT-PATH aren't numbered like that."
  (with-temp-buffer
    (insert-file-contents dot-path)
    (let (labels)
      (while (re-search-forward
              "^ *\\([0-9]+\\)\\[\"label\"=\"\\(\\(?:[^\"\\\\]\\|\\\\.\\)*\\)\"" nil t)
        (push (cons (string-to-number (match-string 1))
                    (replace-regexp-in-string "\\\\\\(.\\)" "\\1" (match-string 2) t))
              labels))
      (setq labels (nreverse labels))
      (when (equal (mapcar #'car labels) (number-sequence 0 (1- (length labels))))
        (mapcar #'cdr labels)))))

(defun codeql--graph-match-nodes (dot-path nodes)
  "Return the vector of NODES of the dot file at DOT-PATH, by node id.

NODES are as returned by `codeql--bqrs-graph-nodes'.  Return nil unless
they are the nodes of DOT-PATH in the same order, as told by their
labels, since dot files don't carry the locations of their nodes."
  (let ((labels (codeql--dot-node-labels dot-path))
        (normalize (lambda (label)
                     (string-trim (replace-regexp-in-string "[ \t\n]+" " " (or label ""))))))
    (when (and labels (= (length labels) (length nodes))
               (cl-every (lambda (label node)
                           (string= (funcall normalize label) (funcall normalize (car node))))
                         labels nodes))
      (vconcat nodes))))

(defun codeql--parse-image-map (cmapx nodes)
  "Return the image map for the graphviz CMAPX image map text.

The areas of CMAPX are those of the nodes of the dot file, their href
is their node id.  NODES are as for `codeql--graph-nodes' and give the
tooltips of the areas, see the :map image property."
  (with-temp-buffer
    (insert cmapx)
    (let ((dom (libxml-parse-xml-region (point-min) (point-max))))
      ;; the children of the map element are its area elements
      (delq nil
            (mapcar
             (lambda (area)
               (when (eq (car-safe area) 'area)
                 (let* ((attributes (nth 1 area))
                        (id (alist-get 'href attributes))
                        (node (and nodes id (string-match-p "\\`[0-9]+\\'" id)
                                   (< (string-to-number id) (length nodes))
                                   (aref nodes (string-to-number id))))
                        (coords (mapcar #'string-to-number
                                        (split-string (or (alist-get 'coords attributes) "")
                                                      "," t)))
                        (shape (pcase (alist-get 'shape attributes)
                                 ("rect" (pcase-let ((`(,x0 ,y0 ,x1 ,y1) coords))
                                           (and x1 `(rect (,x0 . ,y0) . (,x1 . ,y1)))))
                                 ("circle" (pcase-let ((`(,x ,y ,r) coords))
                                             (and r `(circle (,x . ,y) . ,r))))
                                 ("poly" (and coords (cons 'poly (vconcat coords)))))))
                   (when (and id shape)
                     (list shape id
                           (list 'help-echo
                                 (if node
                                     (format "%s\n%s" (car node)
                                             (if (cdr node)
                                                 (car (codeql--parse-link-location (cdr node)))
                                               "No location"))
                                   (alist-get 'title attributes))))))))
             (cddr dom))))))

(defun codeql--svg-size-to-pixels (svg)
  "Return SVG with its point width and height turned into pixels.

Graphviz gives SVG sizes in points, which may be rendered at another
resolution than the 96 dpi pixels of its image maps."
  (replace-regexp-in-string
   "<svg width=\"\\([0-9.]+\\)pt\" height=\"\\([0-9.]+\\)pt\""
   (lambda (match)
     (format "<svg width=\"%d\" height=\"%d\""
             (round (* (string-to-number (match-string 1 match)) (/ 96.0 72)))
             (round (* (string-to-number (match-string 2 match)) (/ 96.0 72)))))
   svg t t))

(defun codeql--graph-insert-dot (dot-path &optional note)
  "Insert the dot file at DOT-PATH, after NOTE when it is non-nil."
  (when note
    (insert (propertize (concat note "\n\n") 'face 'shadow)))
  (insert-file-contents dot-path)
  (goto-char (point-min)))

(defvar codeql-graph-image-map)

(defun codeql--graph-insert-image (image-path map-path)
  "Insert the image at IMAGE-PATH with the image map at MAP-PATH."
  (let* ((type (if (string-suffix-p ".svg" image-path) 'svg 'png))
         (data (with-temp-buffer
                 (set-buffer-multibyte nil)
                 (insert-file-contents-literally image-path)
                 (buffer-string)))
         (map (codeql--parse-image-map
               (with-temp-buffer
                 (insert-file-contents map-path)
                 (buffer-string))
               codeql--graph-nodes)))
    (when (eq type 'svg)
      (setq data (codeql--svg-size-to-pixels data)))
    (insert-image (create-image data type t :map map) "graph")
    (put-text-property (point-min) (point-max) 'keymap codeql-graph-image-map)
    (goto-char (point-min))))

;; text diagrams of graphs, drawn like those of `undo-tree-visualize':
;; the nodes are drawn as `o' in their lanes, in rows by the length of
;; the longest path to them, so that branches run side by side, and the
;; edges pointing down the diagram as lanes of `|' between them
;;
;;   o      while (i < n)
;;   |
;;   o-.    if (x)
;;   | |
;;   o o    then │ else
;;   | |
;;   o-'    i++  ^ while (i < n)
;;
;; `.' starts the lane of another successor, `'' ends that of another
;; predecessor, and edges pointing up the diagram are listed after the
;; label as `^ LABEL'.  The weakly connected components of a graph are
;; drawn one after another.

(defun codeql--dot-edges (dot-path)
  "Return the edges of the dot file at DOT-PATH as (FROM TO LABEL) lists.

FROM and TO are dot node ids, as for `codeql--dot-node-labels', LABEL
is the label of the edge or nil when it has none."
  (with-temp-buffer
    (insert-file-contents dot-path)
    (let (edges)
      (while (re-search-forward
              (concat "^ *\\([0-9]+\\) -> \\([0-9]+\\)"
                      "\\(?:\\[\"label\"=\"\\(\\(?:[^\"\\\\]\\|\\\\.\\)*\\)\"\\)?")
              nil t)
        (push (list (string-to-number (match-string 1))
                    (string-to-number (match-string 2))
                    (and (match-string 3)
                         (replace-regexp-in-string "\\\\\\(.\\)" "\\1" (match-string 3) t)))
              edges))
      (nreverse edges))))

(defun codeql--graph-text-order (successors)
  "Return the dot node ids of a graph in the order of its text diagram.

SUCCESSORS is a vector of the lists of successors of the nodes, by dot
node id.  This is the reverse postorder of a depth-first search from the
nodes without predecessors, then from those left over by id, so that most
edges point down the diagram.  A node is followed by its first
successor where possible."
  (let* ((count (length successors))
         (visited (make-bool-vector count nil))
         (rootp (make-bool-vector count t))
         (search
          (lambda (roots)
            (let (order)
              ;; visit the roots in reverse so the first comes first
              (dolist (root (reverse roots))
                (unless (aref visited root)
                  (aset visited root t)
                  ;; a stack of (NODE . SUCCESSORS-LEFT-TO-VISIT)
                  (let ((stack (list (cons root (reverse (aref successors root))))))
                    (while stack
                      (let* ((top (car stack))
                             (next (cl-find-if-not (lambda (id) (aref visited id)) (cdr top))))
                        (if (not next)
                            (push (car (pop stack)) order)
                          (setcdr top (cdr (memq next (cdr top))))
                          (aset visited next t)
                          (push (cons next (reverse (aref successors next))) stack)))))))
              order))))
    (dotimes (id count)
      (dolist (successor (aref successors id))
        (unless (= successor id)
          (aset rootp successor nil))))
    (append (funcall search (cl-remove-if-not (lambda (id) (aref rootp id))
                                              (number-sequence 0 (1- count))))
            ;; nodes on cycles that can't be reached from those, by id
            (cl-loop for id below count
                     unless (aref visited id) append (funcall search (list id))))))

(defun codeql--graph-text-ranks (successors order)
  "Return the rows of the nodes of a graph in its text diagram, by id.

SUCCESSORS is a vector of the lists of successors of the nodes, by dot
node id, and ORDER their order as returned by `codeql--graph-text-order'.
The edges pointing forward in ORDER are those drawn down the diagram.
A node is in the row below the lowest of its predecessors along them, so
the nodes of parallel branches share rows.  The weakly connected
components of the graph get rows of their own, in ORDER of their nodes."
  (let* ((count (length successors))
         (position (make-vector count 0))
         (neighbors (make-vector count nil))
         (component (make-vector count nil))
         (depth (make-vector count 0))
         (height (make-hash-table))
         (bases (make-hash-table))
         (base 0)
         (rank (make-vector count 0)))
    (cl-loop for id in order for index from 0 do (aset position id index))
    (dotimes (id count)
      (dolist (successor (aref successors id))
        (push successor (aref neighbors id))
        (push id (aref neighbors successor))))
    (dolist (id order)
      (unless (aref component id)
        (aset component id id)
        (let ((stack (list id)))
          (while stack
            (dolist (neighbor (aref neighbors (pop stack)))
              (unless (aref component neighbor)
                (aset component neighbor id)
                (push neighbor stack)))))))
    ;; the forward predecessors of a node come before it in ORDER
    (dolist (id order)
      (dolist (successor (aref successors id))
        (when (> (aref position successor) (aref position id))
          (aset depth successor (max (aref depth successor) (1+ (aref depth id)))))))
    (dolist (id order)
      (puthash (aref component id)
               (max (aref depth id) (gethash (aref component id) height 0))
               height))
    (dolist (id order)
      (let ((key (aref component id)))
        (unless (gethash key bases)
          (puthash key base bases)
          (setq base (+ base 1 (gethash key height))))))
    (dotimes (id count)
      (aset rank id (+ (gethash (aref component id) bases) (aref depth id))))
    rank))

(defun codeql--graph-text-layout (successors)
  "Return the rows of the text diagram of a graph.

SUCCESSORS is a vector of the lists of successors of the nodes, by dot
node id.  Each row is a (NODES NODE-LINE LINK-LINE) list: the NODES drawn
in it from left to right, the diagram of its NODE-LINE, and the
LINK-LINE drawn below it, which is nil for the last row.  Each of NODES
is an (ID LANE BACK) list of the dot node ID, the LANE it is drawn in,
whose `o' is at twice LANE in NODE-LINE, and its successors that edges
point BACK up to, which aren't drawn."
  (let* ((order (codeql--graph-text-order successors))
         (count (length successors))
         (position (make-vector count 0))
         (rank (codeql--graph-text-ranks successors order))
         (by-rank (make-vector (1+ (apply #'max -1 (append rank nil))) nil))
         ;; the target nodes of the edges drawn in each lane
         (width (make-vector count 1))
         (lanes [])
         (grow (lambda (size)
                 (when (< (length lanes) size)
                   (setq lanes (vconcat lanes (make-vector (- size (length lanes)) nil))))))
         rows)
    (cl-loop for id in order for index from 0 do (aset position id index))
    (dolist (id (reverse order))
      (push id (aref by-rank (aref rank id))))
    ;; the lanes taken by the branches below each node up to where they
    ;; join others, so that its branches start far enough apart not to
    ;; cross those of the branches beside them
    (let ((parent (make-vector count nil))
          (joins (make-bool-vector count nil)))
      (dolist (id order)
        (dolist (successor (aref successors id))
          (when (> (aref position successor) (aref position id))
            (if (aref parent successor)
                (aset joins successor t)
              (aset parent successor id)))))
      (dotimes (id count)
        (when (aref joins id)
          (aset parent id nil)))
      (let ((sums (make-vector count 0)))
        (dolist (id (reverse order))
          (aset width id (max 1 (aref sums id)))
          (when-let ((up (aref parent id)))
            (aset sums up (+ (aref sums up) (aref width id)))))))
    (dolist (ids (append by-rank nil))
      (let* ((ends (mapcar (lambda (id)
                             (cons id (cl-loop for k below (length lanes)
                                               when (eql (aref lanes k) id) collect k)))
                           ids))
             (through (cl-loop for k below (length lanes)
                               when (and (aref lanes k) (not (memq (aref lanes k) ids)))
                               collect k))
             (columns (cl-loop for (id . lanes-in) in ends
                               when lanes-in collect (cons id (car lanes-in))))
             nodes)
        ;; nodes no lane leads to start in the first free lane
        (dolist (id ids)
          (unless (assq id columns)
            (let ((k (cl-loop for k from 0
                              unless (or (and (< k (length lanes)) (aref lanes k))
                                         (rassq k columns))
                              return k)))
              (push (cons id k) columns))))
        (setq columns (sort columns (lambda (a b) (< (cdr a) (cdr b)))))
        (funcall grow (1+ (apply #'max (mapcar #'cdr columns))))
        (let ((merges (mapcar (lambda (entry) (cons (car entry) (cdr (cdr entry)))) ends))
              starts)
          (pcase-dolist (`(,id . ,k) columns)
            (aset lanes k (cl-find-if (lambda (successor)
                                        (> (aref position successor) (aref position id)))
                                      (aref successors id)))
            (dolist (end (alist-get id merges))
              (aset lanes end nil)))
          (pcase-dolist (`(,id . ,column) columns)
            (let ((forward (cl-remove-if-not (lambda (successor)
                                               (> (aref position successor) (aref position id)))
                                             (aref successors id))))
              (dolist (successor (cdr forward))
                (let ((k (cl-loop for k from (+ column
                                                (cl-loop for previous in forward
                                                         until (eq previous successor)
                                                         sum (aref width previous)))
                                  unless (or (and (< k (length lanes)) (aref lanes k))
                                             (rassq k columns)
                                             (memq k (apply #'append (mapcar #'cdr merges))))
                                  return k)))
                  (funcall grow (1+ k))
                  (aset lanes k successor)
                  (push (cons id k) starts)))))
          (let ((line (make-string (max 0 (1- (* 2 (length lanes)))) ?\s)))
            (dolist (k through)
              (aset line (* 2 k) ?|))
            (pcase-dolist (`(,id . ,column) columns)
              (let* ((marks (append (alist-get id merges)
                                    (cl-loop for (from . k) in starts
                                             when (eq from id) collect k)))
                     (low (apply #'min column marks))
                     (high (apply #'max column marks)))
                (dolist (k (alist-get id merges))
                  (aset line (* 2 k) ?'))
                (cl-loop for (from . k) in starts
                         when (eq from id) do (aset line (* 2 k) ?.))
                (cl-loop for p from (* 2 low) to (* 2 high)
                         when (eq (aref line p) ?\s) do (aset line p ?-))
                (aset line (* 2 column) ?o)
                (push (list id column
                            (cl-remove-if-not (lambda (successor)
                                                (<= (aref position successor)
                                                    (aref position id)))
                                              (aref successors id)))
                      nodes)))
            (while (and (> (length lanes) 0) (null (aref lanes (1- (length lanes)))))
              (setq lanes (substring lanes 0 -1)))
            (push (list (nreverse nodes)
                        (string-trim-right line)
                        (string-trim-right
                         (mapconcat (lambda (target) (if target "|" " ")) lanes " ")))
                  rows)))))
    (when rows
      (setf (nth 2 (car rows)) nil))
    (nreverse rows)))

(defun codeql--graph-visible (successors predecessors collapsed)
  "Return the bool vector of the nodes of a graph that aren't collapsed.

SUCCESSORS and PREDECESSORS are vectors of the lists of successors and
predecessors of the nodes, by dot node id.  A node is hidden when it
can't be reached from the nodes without predecessors, or from those on
cycles no such node leads to, without going through one of the
COLLAPSED nodes.  In a tree, those are the subtrees of the COLLAPSED
nodes."
  (let* ((count (length successors))
         (visible (make-bool-vector count nil))
         (reached (make-bool-vector count nil))
         (walk (lambda (starts seen stop)
                 (let ((stack starts))
                   (dolist (start starts) (aset seen start t))
                   (while stack
                     (let ((id (pop stack)))
                       (unless (memq id stop)
                         (dolist (next (aref successors id))
                           (unless (aref seen next)
                             (aset seen next t)
                             (push next stack)))))))))
         (starts (cl-loop for id below count
                          unless (cl-remove id (aref predecessors id))
                          collect id)))
    (funcall walk starts reached nil)
    ;; the nodes on cycles no node without predecessors leads to, by id
    (dotimes (id count)
      (unless (aref reached id)
        (push id starts)
        (funcall walk (list id) reached nil)))
    (funcall walk starts visible collapsed)
    visible))

(defun codeql--graph-text-graph (dot-path &optional collapsed)
  "Return the text diagram of the dot file at DOT-PATH, or nil.

See `codeql--graph-text'.  This is nil when the nodes of DOT-PATH aren't
numbered from 0, see `codeql--dot-node-labels'.  The descendants of the
COLLAPSED nodes are left out, see `codeql--graph-visible'."
  (when-let ((labels (codeql--dot-node-labels dot-path)))
    (let* ((count (length labels))
           (all-edges (cl-remove-if-not (lambda (edge)
                                          (and (< (car edge) count) (< (nth 1 edge) count)))
                                        (codeql--dot-edges dot-path)))
           (all-successors (make-vector count nil))
           (all-predecessors (make-vector count nil)))
      (dolist (edge (reverse all-edges))
        (cl-pushnew (nth 1 edge) (aref all-successors (car edge)))
        (cl-pushnew (car edge) (aref all-predecessors (nth 1 edge))))
      (let* ((visible (codeql--graph-visible all-successors all-predecessors collapsed))
             (shown (cl-loop for id below count when (aref visible id) collect id))
             (edges (cl-remove-if-not (lambda (edge)
                                        (and (aref visible (car edge))
                                             (aref visible (nth 1 edge))))
                                      all-edges))
             (filter (lambda (ids) (cl-remove-if-not (lambda (id) (aref visible id)) ids)))
             (successors (vconcat (mapcar filter all-successors)))
             (predecessors (vconcat (mapcar filter all-predecessors)))
             ;; the layout is of the shown nodes only, renumbered from 0
             (ids (vconcat shown))
             (index (make-vector count nil))
             (rows (progn
                     (cl-loop for id across ids for new from 0 do (aset index id new))
                     (mapcar
                      (lambda (row)
                        (cons (mapcar (pcase-lambda (`(,id ,lane ,up))
                                        (list (aref ids id) lane
                                              (mapcar (lambda (id) (aref ids id)) up)))
                                      (car row))
                              (cdr row)))
                      (codeql--graph-text-layout
                       (vconcat (mapcar (lambda (id)
                                          (mapcar (lambda (next) (aref index next))
                                                  (aref successors id)))
                                        shown))))))
             (places (make-vector count nil))
             (back (make-vector count nil))
             (hidden (cl-loop for id in collapsed
                              when (aref visible id)
                              collect (cons id (codeql--graph-hidden-below
                                                id all-successors visible))))
             roots)
        (cl-loop for row in rows for index from 0 do
                 (pcase-dolist (`(,id ,lane ,up) (car row))
                   (aset places id (cons index lane))
                   (aset back id up)))
        ;; the nodes no edge leads down the diagram to, top to bottom
        (pcase-dolist (`(,nodes . ,_) rows)
          (pcase-dolist (`(,id . ,_) nodes)
            (unless (cl-find-if (lambda (predecessor)
                                  (< (car (aref places predecessor)) (car (aref places id))))
                                (aref predecessors id))
              (push id roots))))
        (list :labels (vconcat (mapcar (lambda (label)
                                         ;; dot labels break lines with \n
                                         (string-trim (replace-regexp-in-string
                                                       "\\(?:\\\\n\\|[ \t\n]\\)+" " " label)))
                                       labels))
              :edges edges
              :successors successors
              :predecessors predecessors
              :all-predecessors all-predecessors
              :collapsed hidden
              :rows rows
              :places places
              :back back
              :roots (nreverse roots))))))

(defun codeql--graph-hidden-below (id successors visible)
  "Return the number of hidden nodes the node ID leads to.

SUCCESSORS is the vector of the successors of all the nodes, and VISIBLE
the bool vector of `codeql--graph-visible'."
  (let ((seen (make-bool-vector (length successors) nil))
        (stack (list id))
        (count 0))
    (while stack
      (dolist (next (aref successors (pop stack)))
        (unless (or (aref seen next) (aref visible next))
          (aset seen next t)
          (setq count (1+ count))
          (push next stack))))
    count))

(defun codeql--graph-text-label (id &optional width)
  "Return the label of the node with dot node ID, truncated to WIDTH."
  (let ((label (aref (plist-get codeql--graph-text :labels) id)))
    (if width (truncate-string-to-width label width nil nil "…") label)))

(defun codeql--graph-text-short-label (id)
  "Return the short label of the node with dot node ID.

See `codeql--graph-compact'.

This is the [TYPE] of AST node labels like \"[TYPE] text\", after the
\"EDGE: \" label they may have, or else the label truncated to 20."
  (let ((label (codeql--graph-text-label id)))
    (if (string-match "\\`\\(?:[^][]*: \\)?\\[[^]]*\\]" label)
        (match-string 0 label)
      (truncate-string-to-width label 20 nil nil "…"))))

(defun codeql--graph-text-location (id)
  "Return the location of the node with dot node ID as FILE:LINE, or nil."
  (when-let* ((node (and codeql--graph-nodes (aref codeql--graph-nodes id)))
              (location (and (cdr node) (codeql--parse-link-location (cdr node)))))
    (if (nth 1 location)
        (format "%s:%s" (file-name-nondirectory (car location)) (nth 1 location))
      (file-name-nondirectory (car location)))))

(defun codeql--graph-text-button (id &optional edge-label)
  "Return a button selecting the node with dot node ID, after EDGE-LABEL."
  (concat (if edge-label (propertize (format "[%s] " edge-label) 'face 'shadow) "")
          (make-text-button (codeql--graph-text-label id 40) nil
                            'action (lambda (_) (codeql--graph-select id))
                            'follow-link t
                            'help-echo (codeql--graph-text-label id))))

(defun codeql--graph-text-details ()
  "Insert the description of the selected node of a text graph diagram."
  (let* ((id codeql--graph-selected)
         (edges (plist-get codeql--graph-text :edges))
         (list-nodes
          (lambda (ids label-of)
            (if ids
                (mapconcat (lambda (other) (codeql--graph-text-button
                                            other (funcall label-of other)))
                           ids ", ")
              "none"))))
    (insert "\n  " (propertize (codeql--graph-text-label id) 'face 'bold) "\n"
            (format "  Location: %s\n" (or (codeql--graph-text-location id) "unknown"))
            (format "  Predecessors: %s\n"
                    (funcall list-nodes (aref (plist-get codeql--graph-text :predecessors) id)
                             (lambda (other)
                               (nth 2 (cl-find-if (lambda (edge) (and (= (car edge) other)
                                                                      (= (nth 1 edge) id)))
                                                  edges)))))
            (format "  Successors: %s\n"
                    (funcall list-nodes (aref (plist-get codeql--graph-text :successors) id)
                             (lambda (other)
                               (nth 2 (cl-find-if (lambda (edge) (and (= (car edge) id)
                                                                      (= (nth 1 edge) other)))
                                                  edges)))))
            "\n"
            (propertize (substitute-command-keys
                         (concat "  \\<codeql-graph-mode-map>\\[codeql-graph-next]/\\[codeql-graph-previous] successor/predecessor"
                                 "   \\[codeql-graph-forward]/\\[codeql-graph-backward] beside"
                                 "   \\[codeql-graph-next-root]/\\[codeql-graph-previous-root] root"
                                 "   \\[codeql-graph-visit-node] visit"
                                 "   \\[codeql-graph-search] search"
                                 "   \\[codeql-graph-toggle-collapse] collapse"
                                 "   \\[codeql-graph-cycle-format] format"
                                 "   \\[quit-window] quit"))
                        'face 'shadow)
            "\n")))

(defun codeql--graph-insert-text ()
  "Insert the text diagram of the graph of the current buffer.

Point is left on the selected node, see `codeql--graph-selected'.  The
labels of the nodes of a row follow the diagram from left to right."
  (let* ((rows (plist-get codeql--graph-text :rows))
         ;; the labels of each part are aligned after its own diagram, an
         ;; empty link line ends a part, see `codeql--graph-text-ranks'
         (widths (let (widths (width 0) (count 0))
                   (pcase-dolist (`(,_ ,node-line ,link-line) rows)
                     (setq width (max width (length node-line))
                           count (1+ count))
                     (when (or (null link-line) (string-empty-p link-line))
                       (setq widths (append widths (make-list count width))
                             width 0
                             count 0)))
                   widths))
         target)
    (unless codeql--graph-selected
      ;; rather than a node without edges, like a function name in a CFG
      (setq codeql--graph-selected
            (let ((ids (cl-loop for (nodes) in rows append (mapcar #'car nodes))))
              (or (cl-find-if (lambda (id)
                                (or (aref (plist-get codeql--graph-text :successors) id)
                                    (aref (plist-get codeql--graph-text :predecessors) id)))
                              ids)
                  (car ids)))))
    (pcase-dolist (`(,nodes ,node-line ,link-line) rows)
      (let ((start (point))
            (width (pop widths))
            (label-width (if (cdr nodes) (max 20 (/ 60 (length nodes))) 60)))
        (setq node-line (copy-sequence node-line))
        (insert "  " node-line (make-string (- width (length node-line)) ?\s))
        ;; the diagram belongs to the node of the nearest lane
        (cl-loop for pos from start below (point)
                 for column = (/ (- pos start 2) 2.0)
                 do (put-text-property
                     pos (1+ pos) 'codeql-graph-node
                     (car (cl-reduce (lambda (a b)
                                       (if (<= (abs (- (nth 1 a) column))
                                               (abs (- (nth 1 b) column)))
                                           a b))
                                     nodes))))
        (insert "  ")
        (cl-loop for (id lane back) in nodes
                 for first = t then nil
                 for selected = (eql id codeql--graph-selected)
                 for hidden = (alist-get id (plist-get codeql--graph-text :collapsed))
                 for location = (codeql--graph-text-location id)
                 for help = (format "%s\n%s" (codeql--graph-text-label id)
                                    (or location "No location"))
                 for shown-location = (and (not codeql--graph-compact) location)
                 do
                 (unless first
                   (insert (propertize " │ " 'face 'shadow)))
                 (let ((label-start (point)))
                   (insert (propertize (if codeql--graph-compact
                                           (codeql--graph-text-short-label id)
                                         (codeql--graph-text-label id label-width))
                                       'face (and selected 'codeql-graph-selected-face)
                                       'mouse-face 'highlight
                                       'help-echo help)
                           (if hidden
                               (propertize (format " [+%d]" hidden) 'face 'codeql-graph-node-face)
                             "")
                           (if shown-location
                               (propertize (concat "  " shown-location) 'face 'shadow)
                             "")
                           (mapconcat (lambda (other)
                                        (propertize (format "  ^ %s"
                                                            (if codeql--graph-compact
                                                                (codeql--graph-text-short-label other)
                                                              (codeql--graph-text-label other 30)))
                                                    'face 'shadow))
                                      back ""))
                   (put-text-property label-start (point) 'codeql-graph-node id))
                 (let ((mark (+ start 2 (* 2 lane))))
                   (put-text-property mark (1+ mark) 'help-echo help)
                   (put-text-property mark (1+ mark) 'face 'codeql-graph-node-face)
                   (when (and hidden (not selected))
                     (save-excursion
                       (goto-char mark)
                       (delete-char 1)
                       (insert (propertize "+" 'face 'codeql-graph-node-face
                                           'codeql-graph-node id 'help-echo help))))
                   (when selected
                     (setq target mark)
                     (save-excursion
                       (goto-char mark)
                       (delete-char 1)
                       (insert (propertize "x" 'face 'codeql-graph-selected-face
                                           'codeql-graph-node id 'help-echo help))))))
        (insert "\n")
        (when link-line
          (insert "  " link-line "\n"))))
    (codeql--graph-text-details)
    (goto-char (or target (point-min)))
    (dolist (window (get-buffer-window-list (current-buffer) nil t))
      (set-window-point window (point)))))

(defun codeql--graph-header-line ()
  "Return the header line of a text graph diagram, the selected node."
  (when codeql--graph-selected
    (concat " " (codeql--graph-text-label codeql--graph-selected)
            (when-let ((location (codeql--graph-text-location codeql--graph-selected)))
              (propertize (concat "  " location) 'face 'shadow)))))

(defun codeql--graph-text-p ()
  "Return non-nil when the current graph buffer shows a text diagram."
  (equal codeql--graph-format "text"))

(defun codeql--graph-require-text (what)
  "Signal a `user-error' saying WHAT needs a text diagram, unless this is one.
The error names the key that switches the diagram to text."
  (unless (codeql--graph-text-p)
    (user-error "%s in text diagrams; %s cycles the format to text"
                what (substitute-command-keys "\\[codeql-graph-cycle-format]"))))

(defun codeql--graph-select (id &optional trail)
  "Select the node with dot node ID of the text diagram, after TRAIL.

TRAIL is the new `codeql--graph-trail'.  A node hidden by a collapsed
node selects the nearest node shown above it, see
`codeql-graph-toggle-collapse'."
  (setq codeql--graph-selected (codeql--graph-shown-node id)
        codeql--graph-trail (cl-remove-if-not #'codeql--graph-shown-p trail))
  (let ((inhibit-read-only t))
    (erase-buffer)
    (codeql--graph-insert-text)
    (set-buffer-modified-p nil))
  (codeql--graph-follow))

(defun codeql--graph-shown-p (id)
  "Return non-nil when the node ID is shown in the text diagram."
  (aref (plist-get codeql--graph-text :places) id))

(defun codeql--graph-shown-node (id)
  "Return the node ID, or the nearest node shown above it when it's hidden.

Hidden nodes are found from the nodes their predecessors collapse, see
`codeql--graph-visible'."
  (if (codeql--graph-shown-p id)
      id
    (let ((predecessors (plist-get codeql--graph-text :all-predecessors))
          (seen (list id))
          (queue (list id))
          found)
      (while (and queue (not found))
        (dolist (previous (aref predecessors (pop queue)))
          (unless (or found (memq previous seen))
            (push previous seen)
            (if (codeql--graph-shown-p previous)
                (setq found previous)
              (setq queue (append queue (list previous)))))))
      (or found id))))

(defun codeql--graph-recollapse (collapsed)
  "Show the text diagram with the COLLAPSED nodes, keeping the selection."
  (let ((selected codeql--graph-selected)
        (trail codeql--graph-trail))
    (setq codeql--graph-collapsed collapsed
          codeql--graph-text (codeql--graph-text-graph codeql--graph-dot-path collapsed))
    (codeql--graph-select selected trail)))

(defun codeql-graph-toggle-collapse ()
  "Collapse the nodes below the selected node of a text diagram, or expand them.

A collapsed node is drawn as a `+', its label followed by the number of
nodes it hides.  These are the nodes that can only be reached through
it, its subtree in an AST."
  (interactive)
  (codeql--graph-require-text "Nodes are only collapsed")
  (let ((id codeql--graph-selected))
    (if (memq id codeql--graph-collapsed)
        (codeql--graph-recollapse (remq id codeql--graph-collapsed))
      (let ((collapsed (cons id codeql--graph-collapsed)))
        (unless (> (alist-get id (plist-get (codeql--graph-text-graph
                                             codeql--graph-dot-path collapsed)
                                            :collapsed)
                              0)
                   0)
          (user-error "No nodes to collapse below %s" (codeql--graph-text-label id 40)))
        (codeql--graph-recollapse collapsed)))))

(defun codeql-graph-expand-all ()
  "Expand all the collapsed nodes of a text diagram."
  (interactive)
  (codeql--graph-require-text "Nodes are only collapsed")
  (unless codeql--graph-collapsed
    (user-error "No collapsed nodes"))
  (codeql--graph-recollapse nil))

(defun codeql--graph-follow ()
  "Show and highlight the source of the selected node of a text graph diagram.

See `codeql-graph-follow-source'."
  (if-let* ((codeql-graph-follow-source)
            ((codeql--graph-text-p))
            (id codeql--graph-selected)
            (link (and codeql--graph-nodes (< id (length codeql--graph-nodes))
                       (cdr (aref codeql--graph-nodes id)))))
      (codeql--follow-source (codeql--parse-link-location link) codeql--org-query-buffer)
    (codeql--unfollow-source)))

(defun codeql--graph-text-node-at (pos)
  "Return the dot node id of the text diagram row at POS, or nil."
  (and (codeql--graph-text-p) (get-text-property pos 'codeql-graph-node)))

(defun codeql--graph-parent ()
  "Return the node the selected node was reached from, or nil.

This is the previously selected node if it is a predecessor, or else the
first predecessor of the selected node."
  (let ((predecessors (aref (plist-get codeql--graph-text :predecessors)
                            codeql--graph-selected)))
    (if (memq (car codeql--graph-trail) predecessors)
        (car codeql--graph-trail)
      (car predecessors))))

(defun codeql--graph-text-next ()
  "Select a successor of the selected node, the one below it if any."
  (let* ((id codeql--graph-selected)
         (successors (aref (plist-get codeql--graph-text :successors) id))
         (back (aref (plist-get codeql--graph-text :back) id))
         (next (or (cl-find-if-not (lambda (successor) (memq successor back)) successors)
                   (car successors))))
    (unless next
      (user-error "This node has no successors"))
    (codeql--graph-select next (cons id codeql--graph-trail))))

(defun codeql--graph-text-previous ()
  "Select the node the selected node was reached from."
  (let ((parent (codeql--graph-parent)))
    (unless parent
      (user-error "This node has no predecessors"))
    (codeql--graph-select parent (and (eq parent (car codeql--graph-trail))
                                      (cdr codeql--graph-trail)))))

(defun codeql--graph-text-switch (delta)
  "Select the node DELTA nodes away on the row of the selected node.

Branches run side by side, so these are the nodes of the other branches
at the same depth."
  (let* ((place (aref (plist-get codeql--graph-text :places) codeql--graph-selected))
         (nodes (car (nth (car place) (plist-get codeql--graph-text :rows))))
         (index (+ (cl-position codeql--graph-selected nodes :key #'car) delta))
         (next (and (>= index 0) (car (nth index nodes)))))
    (unless next
      (user-error "No other node in that direction"))
    ;; going back still leads to a branch node they share
    (codeql--graph-select next (and (memq (car codeql--graph-trail)
                                          (aref (plist-get codeql--graph-text :predecessors) next))
                                    codeql--graph-trail))))

(defun codeql--graph-text-root (delta)
  "Select the root DELTA roots away from the selected node.

The roots are the nodes no edge leads down the diagram to, see
`codeql--graph-text'.  Going back from a node that isn't one selects
the root above it."
  (let* ((places (plist-get codeql--graph-text :places))
         (here (aref places codeql--graph-selected))
         (before (lambda (a b) (or (< (car a) (car b))
                                   (and (= (car a) (car b)) (< (cdr a) (cdr b))))))
         (roots (plist-get codeql--graph-text :roots))
         (next (if (> delta 0)
                   (nth (1- delta)
                        (cl-remove-if-not (lambda (root) (funcall before here (aref places root)))
                                          roots))
                 (nth (1- (- delta))
                      (reverse (cl-remove-if-not
                                (lambda (root) (funcall before (aref places root) here))
                                roots))))))
    (unless next
      (user-error "No other root in that direction"))
    (codeql--graph-select next)))

(defun codeql-graph-next ()
  "Move to a successor of the selected node of a text graph diagram.

Successors pointing down the diagram are preferred.  Images are scrolled
instead, and the dot file is moved in by line."
  (interactive)
  (cond ((codeql--graph-text-p) (codeql--graph-text-next))
        ((codeql--graph-image-p) (image-next-line 1))
        ((not codeql--graph-format) (forward-line 1))))

(defun codeql-graph-previous ()
  "Move back to the node the selected node was reached from.

That is the previously selected node, or the first predecessor of the
selected node.  Images are scrolled instead, and the dot file is moved
in by line."
  (interactive)
  (cond ((codeql--graph-text-p) (codeql--graph-text-previous))
        ((codeql--graph-image-p) (image-previous-line 1))
        ((not codeql--graph-format) (forward-line -1))))

(defun codeql-graph-forward ()
  "Switch to the next branch of the node the selected node was reached from.

Images are scrolled instead, and point moves by character in the dot
file."
  (interactive)
  (cond ((codeql--graph-text-p) (codeql--graph-text-switch 1))
        ((codeql--graph-image-p) (image-forward-hscroll 1))
        ((not codeql--graph-format) (forward-char 1))))

(defun codeql-graph-backward ()
  "Switch to the previous branch of the node the selected node was reached from.

Images are scrolled instead, and point moves by character in the dot
file."
  (interactive)
  (cond ((codeql--graph-text-p) (codeql--graph-text-switch -1))
        ((codeql--graph-image-p) (image-backward-hscroll 1))
        ((not codeql--graph-format) (backward-char 1))))

(defun codeql-graph-next-root ()
  "Select the next root node of a text graph diagram.

Roots are the nodes no edge leads down the diagram to, like the entry
points of the graph and its separate parts."
  (interactive)
  (if (codeql--graph-text-p)
      (codeql--graph-text-root 1)
    (codeql--graph-require-text "Roots are only selected")))

(defun codeql-graph-previous-root ()
  "Select the previous root node of a text graph diagram.

From a node that isn't a root, this selects the root above it."
  (interactive)
  (if (codeql--graph-text-p)
      (codeql--graph-text-root -1)
    (codeql--graph-require-text "Roots are only selected")))

(defvar codeql--graph-search-history nil
  "The history of `codeql-graph-search'.")

(defvar codeql--graph-search-buffer nil
  "The graph buffer of the running `codeql-graph-search'.")

(defvar-local codeql--graph-search-string nil
  "The last string searched for with `codeql-graph-search'.")

(defun codeql--graph-search-order ()
  "Return the dot node ids of a text diagram from top to bottom, left to right."
  (cl-loop for (nodes) in (plist-get codeql--graph-text :rows)
           append (mapcar #'car nodes)))

(defun codeql--graph-search-find (string from direction)
  "Return the next node of the text diagram whose label contains STRING.

The search starts at the node with dot node ID FROM, which matches too
when DIRECTION is 0, and goes down the diagram when DIRECTION is 1, up
when it is -1, wrapping around.  Like isearch, it ignores case unless
STRING has upper case letters.  Return nil when no node matches."
  (unless (string-empty-p string)
    (let* ((order (vconcat (codeql--graph-search-order)))
           (n (length order))
           (start (or (cl-position from order) 0))
           (case-fold-search (not (string-match-p "[[:upper:]]" string)))
           (regexp (regexp-quote string)))
      (cl-loop for i from (if (eql direction 0) 0 1) below (1+ n)
               for id = (aref order (mod (+ start (* i (if (eql direction -1) -1 1))) n))
               when (string-match-p regexp (codeql--graph-text-label id))
               return id))))

(defun codeql--graph-search-update (direction)
  "Select the next match of the minibuffer input in the searched graph.

DIRECTION is as for `codeql--graph-search-find'."
  (let ((string (minibuffer-contents-no-properties))
        (graph codeql--graph-search-buffer))
    (when (buffer-live-p graph)
      (with-current-buffer graph
        (when-let ((id (codeql--graph-search-find string codeql--graph-selected direction)))
          (unless (eql id codeql--graph-selected)
            ;; keep the source of the node from being shown in the graph window
            (with-selected-window (or (get-buffer-window graph) (selected-window))
              (with-current-buffer graph
                (codeql--graph-select id codeql--graph-trail)))))))
    (when (and (not (string-empty-p string))
               (not (with-current-buffer graph
                      (codeql--graph-search-find string codeql--graph-selected 0))))
      (minibuffer-message "No match"))))

(defun codeql-graph-search-forward ()
  "Select the next node matching the input of `codeql-graph-search'."
  (interactive)
  (codeql--graph-search-update 1))

(defun codeql-graph-search-backward ()
  "Select the previous node matching the input of `codeql-graph-search'."
  (interactive)
  (codeql--graph-search-update -1))

(defvar codeql-graph-search-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map minibuffer-local-map)
    (define-key map (kbd "C-s") #'codeql-graph-search-forward)
    (define-key map (kbd "C-r") #'codeql-graph-search-backward)
    map)
  "Keymap of the minibuffer of `codeql-graph-search'.")

(defun codeql-graph-search ()
  "Search the labels of the nodes of a text graph diagram, incrementally.

As you type, the first node from the selected one down whose label
contains the input is selected.  In the minibuffer, \\<codeql-graph-search-map>\\[codeql-graph-search-forward] and \\[codeql-graph-search-backward] select the
next and previous match, and \\[abort-recursive-edit] goes back to the node selected
before the search.  With an empty input, search for the next match of
the last search.  Afterwards, \\<codeql-graph-mode-map>\\[codeql-graph-previous] goes back to that node too."
  (interactive)
  (codeql--graph-require-text "Nodes are only searched")
  (let* ((graph (current-buffer))
         (start codeql--graph-selected)
         (trail codeql--graph-trail)
         (string
          (condition-case nil
              (let ((codeql--graph-search-buffer graph))
                (minibuffer-with-setup-hook
                    (lambda ()
                      (add-hook 'after-change-functions
                                (lambda (&rest _) (codeql--graph-search-update 0))
                                nil t))
                  (read-from-minibuffer
                   (if codeql--graph-search-string
                       (format "Search nodes (default %s): " codeql--graph-search-string)
                     "Search nodes: ")
                   nil codeql-graph-search-map nil 'codeql--graph-search-history)))
            (quit
             (with-current-buffer graph
               (codeql--graph-select start trail))
             (signal 'quit nil)))))
    (with-current-buffer graph
      (if (string-empty-p string)
          (let ((last codeql--graph-search-string))
            (unless last
              (user-error "No previous search"))
            (if-let ((id (codeql--graph-search-find last codeql--graph-selected 1)))
                (codeql--graph-select id trail)
              (user-error "No node matches %s" last)))
        (setq codeql--graph-search-string string))
      (unless (or (null start) (eql start codeql--graph-selected))
        (setq codeql--graph-trail (cons start trail))))))

(defun codeql--graph-image-p ()
  "Return non-nil when the current graph buffer shows a rendered image."
  (eq (car-safe (get-text-property (point-min) 'display)) 'image))

(defun codeql--graph-images-p (format)
  "Return non-nil when the selected frame can show graph images in FORMAT."
  (and (display-images-p) (image-type-available-p (intern format))))

(defun codeql--graph-render ()
  "Render the graph of the current `codeql-graph-mode' buffer.

The image is rendered asynchronously by graphviz in `codeql--graph-format',
with an image map of its nodes, or the dot file is shown when that is
nil."
  (let* ((buffer (current-buffer))
         (dot-path codeql--graph-dot-path)
         (format codeql--graph-format)
         (dot (and format (executable-find "dot" (file-remote-p dot-path))))
         (base (file-name-sans-extension dot-path))
         (image-path (concat base "." format))
         (map-path (concat base ".cmapx"))
         (inhibit-read-only t)
         note)
    ;; forget the process first, so its sentinel doesn't take it for a failure
    (when-let ((process codeql--graph-render-process))
      (setq codeql--graph-render-process nil)
      (when (process-live-p process)
        (delete-process process)))
    (codeql--unfollow-source)
    (erase-buffer)
    (setq header-line-format nil)
    (when (and (member format '("svg" "png"))
               (not (and dot (codeql--graph-images-p format))))
      (message (if dot "This frame can't show %s images, showing the graph as text."
                 "Install graphviz to render graphs as %s images, showing the graph as text.")
               format)
      (setq format "text"
            codeql--graph-format format))
    (when (equal format "text")
      (unless codeql--graph-text
        (setq codeql--graph-text (codeql--graph-text-graph dot-path codeql--graph-collapsed)))
      (unless codeql--graph-text
        (setq format nil
              codeql--graph-format nil
              note "This graph can't be drawn as text, showing the dot file instead.")))
    (cond
     ((not format)
      (codeql--graph-insert-dot dot-path note))
     ((equal format "text")
      (codeql--graph-insert-text)
      (setq header-line-format '(:eval (codeql--graph-header-line)))
      ;; a new graph buffer follows once it is shown, see `codeql--show-graph'
      (when (get-buffer-window buffer t)
        (codeql--graph-follow)))
     (t
      (insert (propertize "Rendering graph ..." 'face 'shadow))
      (let ((default-directory (file-name-directory dot-path)))
        (setq codeql--graph-render-process
              (make-process
               :name "codeql-dot"
               :buffer (generate-new-buffer " *codeql-dot*")
               ;; image map areas link to their dot node ids
               :command (list dot "-NURL=\\N"
                              (format "-T%s" format) "-o" (file-local-name image-path)
                              "-Tcmapx" "-o" (file-local-name map-path)
                              (file-local-name dot-path))
               :file-handler t
               :sentinel
               (lambda (process _event)
                 (unless (process-live-p process)
                   (let ((output (with-current-buffer (process-buffer process)
                                   (string-trim (buffer-string)))))
                     (kill-buffer (process-buffer process))
                     (when (and (buffer-live-p buffer)
                                (eq process (buffer-local-value
                                             'codeql--graph-render-process buffer)))
                       (with-current-buffer buffer
                         (let ((inhibit-read-only t))
                           (erase-buffer)
                           (if (and (zerop (process-exit-status process))
                                    (file-exists-p image-path)
                                    (file-exists-p map-path))
                               (codeql--graph-insert-image image-path map-path)
                             (setq codeql--graph-format nil)
                             (codeql--graph-insert-dot
                              dot-path (format "Failed to render graph, showing the dot file instead: %s"
                                               output)))
                           (set-buffer-modified-p nil))))))))))))
    (set-buffer-modified-p nil)))

(defun codeql--graph-revert (&rest _)
  "Render the graph of the current `codeql-graph-mode' buffer again."
  (codeql--graph-render))

(defun codeql--graph-visit (id)
  "Visit the location of the node with dot node ID of the current graph."
  (let ((node (and codeql--graph-nodes (< id (length codeql--graph-nodes))
                   (aref codeql--graph-nodes id))))
    (cond ((not codeql--graph-nodes)
           (user-error "The node locations of this graph are unknown"))
          ((not (cdr node))
           (user-error "Node %s has no location" (car node)))
          (t (codeql--org-open-file-link (cdr node))))))

(defun codeql-graph-visit-node-at-mouse (event)
  "Visit the location of the graph node clicked with EVENT.

In a text diagram, the clicked node is selected, and visited when it
already was."
  (interactive "e")
  (let* ((position (event-start event))
         (area (nth 1 position)))
    (with-current-buffer (window-buffer (posn-window position))
      (let ((id (and (posn-point position) (codeql--graph-text-node-at (posn-point position)))))
        (cond ((and (stringp area) (string-match-p "\\`[0-9]+\\'" area))
               (codeql--graph-visit (string-to-number area)))
              ((and id (eql id codeql--graph-selected))
               (codeql--graph-visit id))
              (id (codeql--graph-select id (cons codeql--graph-selected codeql--graph-trail)))
              (t (message "Click a node to visit its location.")))))))

(defun codeql-graph-visit-node (&optional choose)
  "Visit the location of a graph node chosen by its label.

In a text diagram, visit the node of the row at point, or the selected
node, unless CHOOSE is non-nil, interactively with a prefix argument."
  (interactive "P")
  (unless codeql--graph-nodes
    (user-error "The node locations of this graph are unknown"))
  (if (and (codeql--graph-text-p) (not choose))
      (codeql--graph-visit (or (codeql--graph-text-node-at (point)) codeql--graph-selected))
    (codeql--graph-choose-node)))

(defun codeql--graph-choose-node ()
  "Visit the location of a graph node chosen by its label."
  (let* ((candidates
          (cl-loop for (label . link) across codeql--graph-nodes
                   for id from 0
                   when link collect
                   (cons (format "%s  %s" (string-trim (replace-regexp-in-string
                                                        "[ \t\n]+" " " label))
                                 (propertize
                                  (format "%s%s"
                                          (file-name-nondirectory
                                           (car (codeql--parse-link-location link)))
                                          (if-let ((line (nth 1 (codeql--parse-link-location link))))
                                              (format ":%s" line)
                                            ""))
                                  'face 'shadow))
                         id)))
         (choice (completing-read "Visit node: " candidates nil t)))
    (codeql--graph-visit (cdr (assoc choice candidates)))))

(defun codeql-graph-cycle-format ()
  "Show the graph in the next of the formats of `codeql-graph-format'.

Image formats are skipped when they can't be rendered or shown."
  (interactive)
  (let* ((dot (executable-find "dot" (file-remote-p codeql--graph-dot-path)))
         (formats (cl-remove-if (lambda (format)
                                  (and (member format '("svg" "png"))
                                       (not (and dot (codeql--graph-images-p format)))))
                                '("svg" "png" "text" nil)))
         (next (if (member codeql--graph-format formats)
                   (car (or (cdr (member codeql--graph-format formats)) formats))
                 (car formats))))
    (setq codeql--graph-format next)
    (codeql--graph-render)
    (message "Showing the graph as %s." (or next "dot"))))

(declare-function image-next-line "image-mode")
(declare-function image-previous-line "image-mode")
(declare-function image-forward-hscroll "image-mode")
(declare-function image-backward-hscroll "image-mode")
(declare-function image-scroll-up "image-mode")
(declare-function image-scroll-down "image-mode")
(declare-function image-bob "image-mode")
(declare-function image-eob "image-mode")
(declare-function image-mode-setup-winprops "image-mode")

(defvar codeql-graph-image-map
  (let ((map (make-sparse-keymap)))
    (when (boundp 'image-map)
      (set-keymap-parent map image-map))
    ;; scroll large graphs like `image-mode' does
    (define-key map [remap scroll-up-command] #'image-scroll-up)
    (define-key map [remap scroll-down-command] #'image-scroll-down)
    (define-key map [remap beginning-of-buffer] #'image-bob)
    (define-key map [remap end-of-buffer] #'image-eob)
    map)
  "Keymap of the graph images of `codeql-graph-mode' buffers.")

(defvar codeql-graph-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map [mouse-1] #'codeql-graph-visit-node-at-mouse)
    (define-key map (kbd "RET") #'codeql-graph-visit-node)
    (define-key map (kbd "f") #'codeql-graph-cycle-format)
    (define-key map (kbd "n") #'codeql-graph-next)
    (define-key map (kbd "p") #'codeql-graph-previous)
    (define-key map (kbd "C-f") #'codeql-graph-forward)
    (define-key map (kbd "C-b") #'codeql-graph-backward)
    (define-key map (kbd "N") #'codeql-graph-next-root)
    (define-key map (kbd "P") #'codeql-graph-previous-root)
    (define-key map (kbd "M-n") #'codeql-graph-next-root)
    (define-key map (kbd "M-p") #'codeql-graph-previous-root)
    (define-key map (kbd "s") #'codeql-graph-search)
    (define-key map (kbd "/") #'codeql-graph-search)
    (define-key map (kbd "TAB") #'codeql-graph-toggle-collapse)
    (define-key map [backtab] #'codeql-graph-expand-all)
    (define-key map [remap next-line] #'codeql-graph-next)
    (define-key map [remap previous-line] #'codeql-graph-previous)
    (define-key map [remap forward-char] #'codeql-graph-forward)
    (define-key map [remap right-char] #'codeql-graph-forward)
    (define-key map [remap backward-char] #'codeql-graph-backward)
    (define-key map [remap left-char] #'codeql-graph-backward)
    map)
  "Keymap for `codeql-graph-mode'.")

(declare-function evil-define-key* "evil-core")

(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) codeql-graph-mode-map
                    "j" #'codeql-graph-next
                    "k" #'codeql-graph-previous
                    "l" #'codeql-graph-forward
                    "h" #'codeql-graph-backward
                    "J" #'codeql-graph-next-root
                    "K" #'codeql-graph-previous-root
                    "f" #'codeql-graph-cycle-format
                    "/" #'codeql-graph-search
                    "s" #'codeql-graph-search
                    (kbd "TAB") #'codeql-graph-toggle-collapse
                    [backtab] #'codeql-graph-expand-all
                    "za" #'codeql-graph-toggle-collapse
                    "zR" #'codeql-graph-expand-all
                    (kbd "RET") #'codeql-graph-visit-node
                    "gr" #'revert-buffer
                    "q" #'quit-window))

(define-derived-mode codeql-graph-mode special-mode "CodeQL-Graph"
  "Major mode for the graphs of `@kind graph' query results.

Click a node to visit its location, or choose one by its label with
\\<codeql-graph-mode-map>\\[codeql-graph-visit-node].  \\[codeql-graph-cycle-format] switches between the formats of
`codeql-graph-format', \\[revert-buffer] renders the graph again.

In a text diagram, \\[codeql-graph-next] and \\[codeql-graph-previous] move to a successor and back to a
predecessor of the selected node, \\[codeql-graph-forward] and \\[codeql-graph-backward] move to the
nodes beside it, on the other branches, \\[codeql-graph-next-root] and \\[codeql-graph-previous-root] jump between the
roots of the graph, and \\[codeql-graph-visit-node] visits it, like in `undo-tree-visualize'.
\\[codeql-graph-toggle-collapse] collapses the nodes below the selected node, like a subtree of
an AST, or expands them again, \\[codeql-graph-expand-all] expands them all.
The source of the selected node is shown and highlighted in another window,
see `codeql-graph-follow-source'.

\\{codeql-graph-mode-map}"
  (require 'image-mode)
  ;; image scrolling keeps per window state, see `image-mode-winprops'
  (image-mode-setup-winprops)
  (setq truncate-lines t)
  (setq-local revert-buffer-function #'codeql--graph-revert)
  (codeql--follow-source-setup))

(defun codeql--show-graph (dot-path &optional nodes query-buffer compact position)
  "Show the graph of the dot file at DOT-PATH in a `codeql-graph-mode' buffer.

NODES are the nodes of the graph as returned by `codeql--bqrs-graph-nodes',
their locations are visited with the database of QUERY-BUFFER.  The
graph is shown as set by `codeql-graph-format', with the short labels of
`codeql--graph-compact' when COMPACT is non-nil.  The innermost node at
POSITION, a (FILE LINE . COLUMN) list, is selected, see
`codeql--graph-node-at-position'."
  (let ((nodes (and nodes (codeql--graph-match-nodes dot-path nodes))))
    (with-current-buffer (get-buffer-create
                          (format "*codeql-graph: %s*" (file-name-base dot-path)))
      (codeql-graph-mode)
      (setq codeql--graph-dot-path dot-path
            codeql--graph-text nil
            codeql--graph-selected (codeql--graph-node-at-position nodes position)
            codeql--graph-trail nil
            codeql--graph-collapsed nil
            codeql--graph-format codeql-graph-format
            codeql--graph-nodes nodes
            codeql--graph-compact compact
            codeql--org-query-buffer query-buffer)
      (codeql--graph-render)
      (switch-to-buffer-other-window (current-buffer))
      (codeql--graph-follow))))

(defun codeql--graph-node-at-position (nodes position)
  "Return the dot node id of the innermost of NODES at POSITION, or nil.

NODES is a vector of the (LABEL . LINK) of the nodes, as for
`codeql--graph-nodes', and POSITION nil or a (FILE LINE . COLUMN) list
of a file, a line and a 1-based column.  The innermost node is the one
whose location starts last, and of those, ends first."
  (when (and position (arrayp nodes))
    (let ((file (file-local-name (car position)))
          (point (cdr position))
          (before-p (lambda (a b)
                      (or (< (car a) (car b))
                          (and (= (car a) (car b)) (<= (cdr a) (cdr b))))))
          best best-start best-end)
      (cl-loop
       for (_ . link) across nodes
       for id from 0
       for parts = (and link
                        (string-match "\\`\\(.*\\)::\\([0-9]+\\):\\([0-9]+\\):\\([0-9]+\\):\\([0-9]+\\)\\'"
                                      link)
                        (cons (match-string 1 link)
                              (mapcar (lambda (group) (string-to-number (match-string group link)))
                                      '(2 3 4 5))))
       when (and parts (equal (file-local-name (car parts)) file))
       do (pcase-let* ((`(,_ ,start-line ,start-column ,end-line ,end-column) parts)
                       (start (cons start-line start-column))
                       (end (cons end-line end-column)))
            (when (and (funcall before-p start point)
                       (funcall before-p point end)
                       (or (not best)
                           (not (funcall before-p start best-start))
                           (and (equal start best-start)
                                (funcall before-p end best-end)
                                (not (equal end best-end)))))
              (setq best id best-start start best-end end))))
      best)))

(defvar codeql--path-graph-directory nil
  "The directory of the dot files of `codeql-results-path-graph'.")

(defun codeql--results-paths (start end)
  "Return the paths of the path-problem result from START to END.

Each path is a list of its steps, (LINK . LABEL) conses, from source to
sink.  LINK is the codeql: link path of the location of the step, or nil
when it has none, and LABEL its message.  POSITION, the start of the
line of the step, is kept as the `codeql-path-step' text property of
LABEL."
  (let (paths path in-path)
    (save-excursion
      (goto-char start)
      (while (< (point) end)
        (cond
         ((looking-at-p "\\*+ +Path #")
          (when path (push (nreverse path) paths))
          (setq path nil in-path t))
         ((and in-path (looking-at "[ \t]*[0-9]+\\. +\\S-+ +\\(.*\\)$"))
          (let* ((links (codeql--line-links))
                 (label (if links
                            (nth 1 (car links))
                          (codeql--diagnostics-text (match-string-no-properties 1)))))
            (push (cons (car (car links))
                        (propertize (string-trim label)
                                    'codeql-path-step (line-beginning-position)))
                  path))))
        (forward-line 1))
      (when path (push (nreverse path) paths)))
    (nreverse paths)))

(defun codeql--paths-to-graph (paths)
  "Return the graph of PATHS, as (NODES . EDGES).

PATHS are as returned by `codeql--results-paths'.  Steps at the same
location are the same node, so the paths share their common steps.
NODES is a list of (LABEL . LINK) conses, numbered from 0 in the order
they first appear, and EDGES a list of (FROM . TO) node numbers."
  (let ((ids (make-hash-table :test #'equal))
        (count 0)
        nodes edges)
    (dolist (path paths)
      (let (previous)
        (pcase-dolist (`(,link . ,label) path)
          (let ((id (or (and link (gethash link ids))
                        (prog1 count
                          (when link (puthash link count ids))
                          (push (cons label link) nodes)
                          (setq count (1+ count))))))
            (when (and previous (/= previous id)
                       (not (member (cons previous id) edges)))
              (push (cons previous id) edges))
            (setq previous id)))))
    (cons (nreverse nodes) (nreverse edges))))

(defun codeql--write-dot (dot-path nodes edges)
  "Write the graph of NODES and EDGES to the dot file at DOT-PATH.

NODES are (LABEL . LINK) conses numbered from 0, and EDGES (FROM . TO)
node numbers."
  (with-temp-file dot-path
    (insert "digraph {\n")
    (cl-loop for (label . _) in nodes for id from 0 do
             (insert (format "%d[\"label\"=\"%s\"];\n" id
                             (replace-regexp-in-string
                              "[\"\\]" "\\\\\\&"
                              (replace-regexp-in-string "[ \t\n]+" " " label)))))
    (pcase-dolist (`(,from . ,to) edges)
      (insert (format "%d -> %d;\n" from to)))
    (insert "}\n")))

(defun codeql-results-path-graph ()
  "Show the paths of the path-problem result at point as a graph.

Each step is a node, from the sources at the top to the sink at the
bottom.  Steps at the same location are the same node, so where the
paths of the result part ways and join again shows in the graph.  When
point is on a step, its node is selected."
  (interactive)
  (unless (derived-mode-p 'codeql-results-mode)
    (user-error "Not a CodeQL results buffer"))
  (let* ((alerts (codeql--results-alerts))
         (index (codeql--alert-at alerts (point)))
         (alert (and (>= index 0) (aref alerts index)))
         (paths (and alert (codeql--results-paths (codeql--alert-start alert)
                                                  (codeql--alert-end alert))))
         (step (save-excursion (beginning-of-line) (point)))
         (query-buffer codeql--org-query-buffer))
    (unless paths
      (user-error "No path-problem result with paths at point"))
    (unless (and codeql--path-graph-directory
                 (file-directory-p codeql--path-graph-directory))
      (setq codeql--path-graph-directory (make-temp-file "codeql-path-graphs-" t)))
    (pcase-let* ((`(,nodes . ,edges) (codeql--paths-to-graph paths))
                 (selected (cl-position step nodes
                                        :key (lambda (node)
                                               (get-text-property 0 'codeql-path-step
                                                                  (car node)))))
                 (selected
                  (or selected
                      ;; a step shared with an earlier path is the node of its location
                      (when-let ((link (car (cl-find step (apply #'append paths)
                                                     :key (lambda (s)
                                                            (get-text-property
                                                             0 'codeql-path-step (cdr s)))))))
                        (cl-position link nodes :key #'cdr :test #'equal))))
                 (name (format "paths-%s-%d"
                               (replace-regexp-in-string
                                "[^[:alnum:].]+" "-"
                                (string-remove-prefix
                                 "codeql-org-results:"
                                 (string-trim (buffer-name) "[* ]+" "[* ]+")))
                               (1+ index)))
                 (dot-path (expand-file-name (concat name ".dot")
                                             codeql--path-graph-directory)))
      (codeql--write-dot dot-path nodes edges)
      (codeql--show-graph dot-path nodes query-buffer)
      (when-let ((buffer (get-buffer (format "*codeql-graph: %s*" name))))
        (with-current-buffer buffer
          (when (and selected (codeql--graph-text-p))
            (codeql--graph-select selected)))))))

(defun codeql--process-ast (json src-filename src-root src-buffer)
  ;; only allow this to be called as part of a templated flow
  (puthash src-filename (list json src-root) codeql--ast-cache)
  (codeql--render-ast json src-root src-filename src-buffer))

(defun codeql--templated-query-p (query-path)
  (or (string-match-p "/localDefinitions\\.ql$" query-path)
      (string-match-p "/localReferences\\.ql$" query-path)
      (string-match-p "/printAst\\.ql$" query-path)))

;; abandon hope, all ye who enter here ...
(defvar codeql--results-marker-suffix nil
  "When non-nil, a description added to the names of new results buffers.")

(defun codeql--results-marker (query-path)
  "Return the marker that names the results buffer of QUERY-PATH."
  (concat (file-name-nondirectory query-path)
          (when codeql--results-marker-suffix
            (format " (%s)" codeql--results-marker-suffix))))

(defun codeql--render-sarif-results (results query-buffer footer marker
                                             &optional link-prefix context)
  "Render the vector of SARIF RESULTS of QUERY-BUFFER in a results buffer.

FOOTER, MARKER and CONTEXT are as for `codeql--org-render-sarif-results',
and LINK-PREFIX is as for `codeql--sarif-results-to-org'.  Results are shown
one page of `codeql-max-sarif-results' at a time.  Return the rendered
org data when everything fits on a single page, nil otherwise."
  (let* ((total (length results))
         (page-size (max 1 codeql-max-sarif-results))
         (org-data (codeql--sarif-results-to-org results 0 page-size link-prefix)))
    (if (<= total page-size)
        (codeql--org-render-sarif-results org-data query-buffer footer marker context)
      (codeql--org-render-raw-query-results
       org-data query-buffer footer marker
       (list :kind 'sarif
             :results results
             :link-prefix link-prefix
             :page 0
             :page-size page-size
             :total-rows total
             :footer footer)
       context)
      nil)))

(defun codeql-load-bqrs (bqrs-path
                         query-path
                         db-path
                         query-name
                         query-kind
                         query-id
                         query-buffer
                         &optional
                         src-filename
                         src-root
                         src-buffer
                         provenance)
  "Parse the results at BQRS-PATH and render them accordingly to the user.

PROVENANCE describes the CodeQL code that produced the results, see
`codeql--query-provenance'.  It defaults to a run of the whole query at
QUERY-PATH, and is shown in the Query Source section of the results."
  (when codeql-verbose-commands
    (message "Loading bqrs from %s (name: %s kind: %s id: %s)"
             bqrs-path
             (or query-name "no-meta")
             (or query-kind "no-meta")
             (or query-id "no-meta")))
  (when-let ((bqrs-info (codeql--bqrs-info bqrs-path)))
    (let ((_result-sets (json-pointer-get bqrs-info "/result-sets"))
          (compatible-query-kinds (json-pointer-get bqrs-info "compatible-query-kinds"))
          (footer
           (concat
            ;; include query meta if we have some
            (if (and query-name query-kind query-id)
                (format
                 (mapconcat
                  #'identity
                  '("#+QUERY_NAME: %s"
                    "#+QUERY_KIND: %s"
                    "#+QUERY_ID: %s" "") "\n")
                 query-name
                 query-kind
                 query-id)
              "")
            ;; info we always want
            (format
             (mapconcat
              #'identity
              '("#+QUERY_TIME: %s"
                "#+BQRS_PATH: %s"
                "#+QUERY_PATH: %s"
                "#+DB_PATH: %s") "\n")
             (current-time-string)
             bqrs-path
             query-path
             db-path) "\n")))
      (setq provenance (or provenance (list :kind 'file :path query-path)))
      ;; parse results according to the query meta data
      (cond
       ;; AST parsing
       ;; process AST's, definitions, and references
       ((codeql--templated-query-p query-path)
        ;; don't let these be entered from query history
        (if (and src-filename src-root)
            (let* ((json (json-parse-string
                          (codeql--bqrs-to-json bqrs-path "id,url,string")
                          ;; json-pointer-get wants list based json
                          :object-type 'alist)))
              (when json
                (cond ((string-match-p "/localDefinitions\\.ql$" query-path)
                       (codeql--process-defs json src-filename src-root src-buffer))
                      ((string-match-p "/localReferences\\.ql$" query-path)
                       (codeql--process-refs json src-filename src-root src-buffer))
                      ((string-match-p "/printAst\\.ql$" query-path)
                       (codeql--process-ast json src-filename src-root src-buffer)))))
          (message "Can't process templated query without src-filename and src-root.")))
       ;; SARIF parsing
       ;;
       ;; https://codeql.github.com/docs/codeql-cli/sarif-output/
       ;; https://docs.github.com/en/code-security/code-scanning/integrating-with-code-scanning/sarif-support-for-code-scanning
       ;;
       ;; Parse out a path-problem or problem query result set
       ;;
       ;; for a path-problem the org-tree will look like:
       ;;
       ;; * Issue: Location node
       ;; ** Path0
       ;; *** Source node
       ;; *** Path node(s)
       ;; *** Sink node
       ;; ** ..
       ;; ** Related Locations
       ;; *** Location node
       ;;
       ;; for a regular problem the org-tree will look like:
       ;;
       ;; * Issue: Location node
       ;; ** Related Locations
       ;; *** Location node
       ((or
         ;; path-problem
         (and (seq-contains-p compatible-query-kinds "PathProblem")
              (string= query-kind "path-problem")
              query-id)
         ;; problem
         (and (seq-contains-p compatible-query-kinds "Problem")
              (string= query-kind "problem")
              query-id))
        (when-let ((json (json-parse-string (codeql--bqrs-to-sarif bqrs-path query-id query-kind)
                                            :object-type 'alist)))
          ;; results of all runs are shown together, one page of
          ;; `codeql-max-sarif-results' results at a time
          (let* ((runs (json-pointer-get json "/runs"))
                 (results
                  (apply #'vconcat
                         (cl-loop for run across runs
                                  for run-id below (length runs)
                                  do (message "Rendering results for run %s" run-id)
                                  collect (or (json-pointer-get run "/results") [])))))
            (if (zerop (length results))
                (message "%s" (codeql--no-results-message query-path provenance db-path))
              (let ((rendered (codeql--render-sarif-results
                               results query-buffer footer
                               (codeql--results-marker query-path)
                               nil
                               (list :provenance provenance
                                     :database db-path
                                     :query-kind query-kind))))
                (if rendered
                    ;; save off the fully rendered version for speedy re-loads
                    (with-temp-file (format "%s.org" bqrs-path)
                      (insert rendered))
                  ;; paginated results are re-rendered from the bqrs on reload
                  (when (file-exists-p (format "%s.org" bqrs-path))
                    (delete-file (format "%s.org" bqrs-path)))))))))
       ;; graphs, e.g. control flow graphs of `codeql-view-cfg'
       ((and (seq-contains-p compatible-query-kinds "Graph")
             (string= query-kind "graph")
             query-id)
        (if-let ((dot-path (codeql--bqrs-to-dot bqrs-path query-id query-kind)))
            (codeql--show-graph dot-path
                                (when (buffer-live-p query-buffer)
                                  (with-current-buffer query-buffer
                                    (codeql--bqrs-graph-nodes bqrs-path)))
                                query-buffer nil
                                (prog1 codeql--cfg-position
                                  (setq codeql--cfg-position nil)))
          (message "Failed to interpret graph results in %s." bqrs-path)))
       ;; fall through to raw results parsing
       (t
        ;; raw results are decoded one page of `codeql-max-raw-results' rows at a
        ;; time, using byte offsets precomputed by `codeql bqrs info'
        (let* ((result-sets (append (alist-get 'result-sets bqrs-info) nil))
               (result-set-info (codeql--raw-results-select-result-set bqrs-info))
               (setup (when (> (or (alist-get 'rows result-set-info) 0) 0)
                        (codeql--raw-results-setup
                         bqrs-path result-sets result-set-info footer))))
          (if (not setup)
              (message "%s" (codeql--no-results-message query-path provenance db-path))
            (progn
              (codeql--org-render-raw-query-results
               (cdr setup) query-buffer footer
               (codeql--results-marker query-path)
               (car setup)
               (list :provenance provenance
                     :database db-path
                     :query-kind "raw"))
              ;; raw results are re-rendered from the bqrs on reload so that
              ;; they can still be paged, sorted, filtered and so on
              (when (file-exists-p (format "%s.org" bqrs-path))
                (delete-file (format "%s.org" bqrs-path)))))))))))

;; loading SARIF files, e.g. the output of codeql database analyze

(defun codeql--sarif-file-uri-path (uri)
  "Return the local path of the absolute file URI, or nil if it isn't one."
  (let ((url (url-generic-parse-url (url-unhex-string uri))))
    (when (and (equal (url-type url) "file")
               (file-name-absolute-p (url-filename url)))
      (url-filename url))))

(defun codeql--sarif-artifact-location (artifact-location run)
  "Return ARTIFACT-LOCATION of RUN with any uri it inherits from its artifact.

SARIF locations may reference an entry of the run's artifacts by index
rather than spell out their uri."
  (let ((index (json-pointer-get artifact-location "/index")))
    (if (or (json-pointer-get artifact-location "/uri") (not (natnump index)))
        artifact-location
      (let ((artifact (ignore-errors (aref (json-pointer-get run "/artifacts") index))))
        (append (json-pointer-get artifact "/location") artifact-location)))))

(defun codeql--sarif-artifact-contents (artifact-location run)
  "Return the embedded text contents of the artifact at ARTIFACT-LOCATION in RUN."
  (let ((index (json-pointer-get artifact-location "/index"))
        (uri (json-pointer-get artifact-location "/uri")))
    (cl-loop for artifact across (or (json-pointer-get run "/artifacts") [])
             for i from 0
             when (or (eql i index)
                      (and uri (equal uri (json-pointer-get artifact "/location/uri"))))
             return (json-pointer-get artifact "/contents/text"))))

(defun codeql--sarif-resolve-location (artifact-location run base-dir artifacts-dir)
  "Return the absolute path that ARTIFACT-LOCATION of RUN refers to, or nil.

Relative uris are resolved against the run's `originalUriBaseIds' for
their `uriBaseId' when those name an absolute file uri, and otherwise
against the directory returned by calling BASE-DIR.  When ARTIFACTS-DIR
is non-nil and the resolved file doesn't exist, but the artifact has
embedded contents, those are written below ARTIFACTS-DIR instead."
  (let* ((location (codeql--sarif-artifact-location artifact-location run))
         (uri (json-pointer-get location "/uri"))
         (base-id (json-pointer-get location "/uriBaseId")))
    (when (and (stringp uri) (not (codeql--empty-location-uri-p uri)))
      (let* ((relative (and (not (url-type (url-generic-parse-url uri)))
                            (not (file-name-absolute-p uri))
                            (url-unhex-string uri)))
             (path
              (cond
               ((not relative)
                (or (codeql--sarif-file-uri-path uri)
                    (and (file-name-absolute-p uri) uri)))
               ((when-let* ((base-id)
                            (base-uri (json-pointer-get
                                       run (format "/originalUriBaseIds/%s/uri" base-id)))
                            (base-path (codeql--sarif-file-uri-path base-uri)))
                  (expand-file-name relative base-path)))
               (t
                (expand-file-name relative (funcall base-dir))))))
        (if-let ((artifacts-dir)
                 ((and path (not (codeql--file-exists-p path))))
                 (contents (codeql--sarif-artifact-contents location run)))
            (let ((copy (expand-file-name (or relative (file-name-nondirectory path))
                                          artifacts-dir)))
              (make-directory (file-name-directory copy) t)
              (with-temp-file copy
                (insert contents))
              copy)
          path)))))

(defun codeql--sarif-normalize-locations (node run base-dir artifacts-dir)
  "Rewrite all artifact locations below the parsed SARIF NODE of RUN in place.

Their uris become absolute file uris, or empty ones when they can't be
resolved, see `codeql--sarif-resolve-location' for BASE-DIR and
ARTIFACTS-DIR."
  (cond
   ((vectorp node)
    (cl-loop for child across node
             do (codeql--sarif-normalize-locations child run base-dir artifacts-dir)))
   ((and (consp node) (consp (car node)))
    (dolist (entry node)
      (if (eq (car-safe entry) 'artifactLocation)
          (let ((path (codeql--sarif-resolve-location (cdr entry) run base-dir artifacts-dir)))
            (setcdr entry `((uri . ,(if path (concat "file://" path) "")))))
        (codeql--sarif-normalize-locations (cdr-safe entry) run base-dir artifacts-dir))))))

(defun codeql--sarif-normalize-rule-id (result run)
  "Give RESULT of RUN a ruleId, looking it up in the run's rules if needed."
  (unless (json-pointer-get result "/ruleId")
    (let* ((index (or (json-pointer-get result "/ruleIndex")
                      (json-pointer-get result "/rule/index")))
           (rule-id (or (json-pointer-get result "/rule/id")
                        (and (natnump index)
                             (ignore-errors
                               (json-pointer-get
                                (aref (json-pointer-get run "/tool/driver/rules") index)
                                "/id")))
                        "unknown-rule")))
      (nconc result (list (cons 'ruleId rule-id))))))

(defun codeql--sarif-rule-provenance (json results)
  "Return the rules of the parsed SARIF JSON that RESULTS were reported for.

Each rule is a plist of its :id, and its :name and :description when
the SARIF has them."
  (let ((ids (delete-dups (cl-loop for result across results
                                   collect (alist-get 'ruleId result))))
        (rules (make-hash-table :test #'equal)))
    (cl-loop for run across (or (json-pointer-get json "/runs") [])
             do (cl-loop for component in (cons (json-pointer-get run "/tool/driver")
                                                (append (json-pointer-get run "/tool/extensions")
                                                        nil))
                         do (cl-loop for rule across (or (alist-get 'rules component) [])
                                     for id = (alist-get 'id rule)
                                     when (and id (not (gethash id rules)))
                                     do (puthash id rule rules))))
    (mapcar (lambda (id)
              (let ((rule (gethash id rules)))
                (list :id id
                      :name (or (alist-get 'name (alist-get 'properties rule))
                                (alist-get 'name rule))
                      :description (json-pointer-get rule "/shortDescription/text"))))
            (sort (delq nil ids) #'string<))))

(defun codeql--sarif-tools (json)
  "Return the names and versions of the tools that produced the parsed SARIF JSON."
  (delete-dups
   (cl-loop for run across (or (json-pointer-get json "/runs") [])
            for driver = (json-pointer-get run "/tool/driver")
            for name = (alist-get 'name driver)
            for version = (or (alist-get 'semanticVersion driver) (alist-get 'version driver))
            when name
            collect (if version (format "%s %s" name version) name))))

(defun codeql--sarif-provenance-plist (json sarif-path results)
  "Return the provenance of the RESULTS of the SARIF JSON at SARIF-PATH.

See `codeql--query-provenance', its :kind is `sarif'.  :sarif is
SARIF-PATH, :tools the tools that produced it, :rules the rules that
RESULTS were reported for, see `codeql--sarif-rule-provenance', and
:repository-uri and :revision-id its version control provenance."
  (let ((version-control (codeql--sarif-provenance json)))
    (list :kind 'sarif
          :sarif sarif-path
          :tools (codeql--sarif-tools json)
          :rules (codeql--sarif-rule-provenance json results)
          :repository-uri (car version-control)
          :revision-id (cdr version-control))))

(defun codeql-load-sarif (sarif-path &optional checkout-dir provenance)
  "Render the results of the SARIF file at SARIF-PATH.

This shows SARIF produced outside of this query buffer, e.g. by
`codeql database analyze' or a code scanning run, like the results of a
problem or path-problem query.

When the query buffer has an active database, result locations are
taken to be files of its source archive, so that they can be browsed
with xrefs like regular query results.  With a prefix argument, or
without an active database, they are taken to be files of the source
checkout at CHECKOUT-DIR instead, which is prompted for when the SARIF
contains relative locations its `originalUriBaseIds' don't resolve.
Locations that are missing from the checkout, but whose contents are
embedded in the SARIF, are shown from a copy of those contents.

The Query Source section of the results describes the SARIF file, see
`codeql--sarif-provenance-plist'.  PROVENANCE is a plist that takes
precedence over that description, e.g. a :kind of `mrva' for the results
of a variant analysis, see `codeql-mrva-load-results'."
  (interactive
   (list (read-file-name "SARIF file: " nil nil t nil
                         (lambda (f) (or (file-directory-p f)
                                         (string-match-p "\\.sarif\\(?:\\.json\\)?\\'" f))))
         (when current-prefix-arg
           (read-directory-name "Source checkout: " nil nil t))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let* ((sarif-path (expand-file-name sarif-path))
         (database-p (and codeql--active-database
                          codeql--database-source-archive-zip
                          (not checkout-dir)))
         (json (with-temp-buffer
                 (insert-file-contents sarif-path)
                 (json-parse-buffer :object-type 'alist)))
         (base-dir
          (if database-p
              (lambda () (or codeql--database-source-location-prefix "/"))
            (lambda ()
              (or checkout-dir
                  (setq checkout-dir
                        (read-directory-name "Source checkout for relative locations: "
                                             nil nil t))))))
         (artifacts-dir (unless database-p
                          (expand-file-name
                           (format "codeql-sarif-artifacts/%s" (md5 sarif-path))
                           temporary-file-directory)))
         (results
          (apply #'vconcat
                 (cl-loop for run across (or (json-pointer-get json "/runs") [])
                          for results = (or (json-pointer-get run "/results") [])
                          do (cl-loop for result across results
                                      do (codeql--sarif-normalize-rule-id result run)
                                      (codeql--sarif-normalize-locations
                                       result run base-dir artifacts-dir))
                          collect results))))
    (if (zerop (length results))
        (message "No results found in %s." sarif-path)
      (codeql--render-sarif-results
       results (current-buffer)
       (concat
        (format (mapconcat #'identity
                           '("#+QUERY_TIME: %s"
                             "#+SARIF_PATH: %s"
                             "#+SOURCE_ROOT: %s" "") "\n")
                (current-time-string)
                sarif-path
                (if database-p
                    (directory-file-name codeql--active-database)
                  (or checkout-dir "-")))
        (when-let ((provenance (codeql--sarif-provenance json)))
          (mapconcat
           (lambda (line) (concat line "\n"))
           `(,(format "#+REPOSITORY_URI: %s" (car provenance))
             ,(format "#+REVISION_ID: %s" (cdr provenance))
             ,@(mapcar (lambda (root) (format "#+REPOSITORY_ROOT: %s" root))
                       (if database-p
                           (list (concat (directory-file-name
                                          (codeql--tramp-wrap
                                           codeql--database-source-archive-root))
                                         (directory-file-name
                                          (or codeql--database-source-location-prefix "/"))))
                         (delete-dups
                          (delq nil
                                `(,checkout-dir
                                  ,@(cl-loop for run across (or (json-pointer-get json "/runs") [])
                                             append (mapcar (lambda (base)
                                                              (codeql--sarif-file-uri-path
                                                               (or (json-pointer-get (cdr base) "/uri") "")))
                                                            (json-pointer-get run "/originalUriBaseIds")))
                                  ,artifacts-dir))))))
           "")))
       (file-name-nondirectory sarif-path)
       (unless database-p "")
       (list :provenance (append provenance
                                 (codeql--sarif-provenance-plist json sarif-path results))
             :database (and database-p (directory-file-name codeql--active-database))
             :query-kind (if (seq-some (lambda (result) (alist-get 'codeFlows result)) results)
                             "path-problem"
                           "problem"))))))

;; permalinks to the results of SARIF files with version control provenance

(defun codeql--sarif-provenance (json)
  "Return the (REPOSITORY-URI . REVISION-ID) of the parsed SARIF JSON, or nil.

This is the first `versionControlProvenance' of its runs that has both."
  (cl-loop for run across (or (json-pointer-get json "/runs") [])
           thereis (cl-loop for provenance across (or (json-pointer-get
                                                       run "/versionControlProvenance")
                                                      [])
                            for repository = (json-pointer-get provenance "/repositoryUri")
                            for revision = (json-pointer-get provenance "/revisionId")
                            when (and (stringp repository) (stringp revision))
                            return (cons repository revision))))

(defun codeql--results-keyword-values (keyword)
  "Return the values of the org KEYWORD lines of the current buffer."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (let ((re (format "^#\\+%s:[ \t]*\\(.*?\\)[ \t]*$" (regexp-quote keyword)))
            values)
        (while (re-search-forward re nil t)
          (push (match-string-no-properties 1) values))
        (nreverse values)))))

(defun codeql--results-permalink-info ()
  "Return the permalink information of the current results buffer, or nil.

This is a plist of the :repository uri and :revision that the results
were produced for, and the local :roots that their locations are
relative to, as recorded by `codeql-load-sarif'."
  (when (derived-mode-p 'codeql-results-mode)
    (let ((repository (car (codeql--results-keyword-values "REPOSITORY_URI")))
          (revision (car (codeql--results-keyword-values "REVISION_ID"))))
      (when (and repository revision)
        (list :repository repository
              :revision revision
              :roots (codeql--results-keyword-values "REPOSITORY_ROOT"))))))

(defun codeql--permalink-relative-path (file roots)
  "Return the path of FILE relative to the longest of ROOTS it is in, or nil."
  (let ((file (expand-file-name file)))
    (cl-loop for root in (sort (mapcar (lambda (root)
                                         (file-name-as-directory (expand-file-name root)))
                                       roots)
                               (lambda (a b) (> (length a) (length b))))
             when (string-prefix-p root file)
             return (substring file (length root)))))

(defun codeql--permalink (info path line &optional end-line)
  "Return the permalink to LINE through END-LINE of PATH for INFO.

INFO is as returned by `codeql--results-permalink-info' and PATH is
relative to the repository root.  This assumes a GitHub style
repository URI."
  (let ((repository (replace-regexp-in-string
                     "\\(?:\\.git\\)?/*\\'" ""
                     (replace-regexp-in-string
                      ;; scp-like git@host:owner/name
                      "\\`[^@/:]+@\\([^:/]+\\):" "https://\\1/"
                      (plist-get info :repository)))))
    (concat (format "%s/blob/%s/%s" repository (plist-get info :revision)
                    (mapconcat #'url-hexify-string (split-string path "/") "/"))
            (when line
              (if (and end-line (> end-line line))
                  (format "#L%d-L%d" line end-line)
                (format "#L%d" line))))))

(defun codeql--permalink-at-point ()
  "Return the permalink to the result location at point.

In a results buffer this is the location of the codeql: link at or
before point on the current line.  In a source file visited from those
results it is the current line, or the lines of the active region."
  (cl-destructuring-bind (info file line end-line)
      (cond
       ((derived-mode-p 'codeql-results-mode)
        (let ((links (or (codeql--line-links)
                         (user-error "No result location on this line"))))
          (pcase-let ((`(,file ,line ,_ ,end-line)
                       (codeql--parse-link-location
                        (car (or (cl-find-if (lambda (link) (<= (nth 2 link) (point)))
                                             links :from-end t)
                                 (car links))))))
            (list (or (codeql--results-permalink-info)
                      (user-error "These results have no version control provenance"))
                  file line end-line))))
       ((and buffer-file-name codeql--permalink-info)
        (if (use-region-p)
            (list codeql--permalink-info buffer-file-name
                  (line-number-at-pos (region-beginning))
                  (line-number-at-pos (if (and (> (region-end) (region-beginning))
                                               (save-excursion
                                                 (goto-char (region-end))
                                                 (bolp)))
                                          (1- (region-end))
                                        (region-end))))
          (list codeql--permalink-info buffer-file-name (line-number-at-pos) nil)))
       (t (user-error "Not a result location with version control provenance")))
    (codeql--permalink
     info
     (or (codeql--permalink-relative-path file (plist-get info :roots))
         (user-error "%s is not in the repository of these results" file))
     line end-line)))

(defun codeql-copy-permalink ()
  "Copy the permalink to the result location at point to the kill ring.

This works for the results of SARIF files that record the repository
and revision they were produced for, like those of code scanning, see
`codeql-load-sarif', and for source files visited from their links."
  (interactive)
  (let ((permalink (codeql--permalink-at-point)))
    (kill-new permalink)
    (message "Copied %s" permalink)))

(defun codeql-browse-permalink ()
  "Browse the permalink to the result location at point.

See `codeql-copy-permalink'."
  (interactive)
  (browse-url (codeql--permalink-at-point)))

;;; Multi-repository variant analysis with gh-mrva

;; see https://github.com/GitHubSecurityLab/gh-mrva, sessions are submitted
;; with `gh mrva submit' and browsed from here

(defvar-local codeql--mrva-session nil
  "The name of the gh-mrva session of a `codeql-mrva-mode' buffer.")

(defvar-local codeql--mrva-query-buffer nil
  "The query buffer that the results of a `codeql-mrva-mode' buffer render in.")

(defvar-local codeql--mrva-status nil
  "The parsed `gh mrva status' of the session of a `codeql-mrva-mode' buffer.")

(defun codeql--mrva-directory (&rest components)
  "Return the local directory of gh-mrva downloads, joined with COMPONENTS."
  (let ((directory (expand-file-name "mrva" codeql-state-dir)))
    (dolist (component components)
      (setq directory (expand-file-name component directory)))
    directory))

(defun codeql--mrva-sources-directory (nwo run-id)
  "Return the directory that the sources of NWO in RUN-ID are fetched to."
  (file-name-as-directory
   (codeql--mrva-directory "sources" (format "%s_%s" (string-replace "/" "_" nwo) run-id))))

(defun codeql--gh (&rest args)
  "Run the local gh with ARGS and return its stdout.

Signal an error with its output when it fails."
  (let ((gh (or (executable-find "gh")
                (user-error "The gh CLI was not found, see https://cli.github.com"))))
    (with-temp-buffer
      (let* ((stderr (make-temp-file "codeql-gh-stderr"))
             (code (unwind-protect
                       (let ((default-directory (expand-file-name "~/")))
                         (apply #'call-process gh nil (list t stderr) nil args))
                     (setq stderr (prog1 (with-temp-buffer
                                           (insert-file-contents stderr)
                                           (string-trim (buffer-string)))
                                    (delete-file stderr))))))
        (unless (eql code 0)
          (error "Running gh %s failed: %s" (string-join args " ")
                 (if (string-empty-p stderr) (string-trim (buffer-string)) stderr)))
        (buffer-string)))))

(defun codeql--gh-json (&rest args)
  "Run the local gh with ARGS and return its parsed JSON output, or nil."
  (let ((output (string-trim (apply #'codeql--gh args))))
    (unless (or (string-empty-p output) (equal output "null"))
      (json-parse-string output :object-type 'alist :null-object nil))))

(defun codeql--permalink-fetch-file (file info)
  "Fetch the missing FILE from the GitHub repository of permalink INFO.

This only fetches into the gh-mrva sources directory, where FILE is
relative to one of the roots of INFO, see
`codeql--results-permalink-info'.  Return non-nil if FILE was fetched."
  (when-let* ((info)
              ((not (file-remote-p file)))
              ((string-prefix-p (file-name-as-directory (codeql--mrva-directory "sources"))
                                (expand-file-name file)))
              (path (codeql--permalink-relative-path file (plist-get info :roots)))
              (url (url-generic-parse-url (plist-get info :repository)))
              ((member (url-type url) '("http" "https")))
              (nwo (replace-regexp-in-string
                    "\\`/+\\|\\(?:\\.git\\)?/*\\'" "" (url-filename url))))
    (message "Fetching %s from %s at %s" path nwo (plist-get info :revision))
    (let ((contents (condition-case err
                        (apply #'codeql--gh
                               `("api"
                                 ,@(unless (equal (url-host url) "github.com")
                                     (list "--hostname" (url-host url)))
                                 "-H" "Accept: application/vnd.github.raw"
                                 ,(format "repos/%s/contents/%s?ref=%s"
                                          nwo
                                          (mapconcat #'url-hexify-string
                                                     (split-string path "/") "/")
                                          (url-hexify-string (plist-get info :revision)))))
                      (error (message "%s" (error-message-string err)) nil))))
      (when contents
        (make-directory (file-name-directory file) t)
        (let ((coding-system-for-write 'no-conversion))
          (with-temp-file file
            (set-buffer-multibyte nil)
            (insert contents)))
        t))))

(defun codeql--mrva-sessions ()
  "Return the saved gh-mrva sessions, newest first."
  (sort (append (codeql--gh-json "mrva" "list" "--json") nil)
        (lambda (a b)
          (string> (or (alist-get 'timestamp a) "") (or (alist-get 'timestamp b) "")))))

(defun codeql-mrva (session)
  "Browse the results of the gh-mrva SESSION.

Sessions are submitted with `gh mrva submit'.  The repositories with
findings are listed in a `codeql-mrva-mode' buffer, from which their
results are downloaded and rendered for the current query buffer."
  (interactive
   (progn
     (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
     (let* ((sessions (or (codeql--mrva-sessions)
                          (user-error "No gh-mrva sessions, submit one with gh mrva submit")))
            (table (mapcar (lambda (session) (cons (alist-get 'name session) session))
                           sessions)))
       (list (completing-read
              "gh-mrva session: "
              (lambda (string pred action)
                (if (eq action 'metadata)
                    `(metadata
                      (display-sort-function . identity)
                      (annotation-function
                       . ,(lambda (name)
                            (let ((session (cdr (assoc name table))))
                              (format "  %s  %s  %s repositories"
                                      (replace-regexp-in-string
                                       "T\\([0-9:]+\\).*" " \\1"
                                       (or (alist-get 'timestamp session) ""))
                                      (or (alist-get 'language session) "")
                                      (or (alist-get 'repository_count session) "?"))))))
                  (complete-with-action action table string pred)))
              nil t)))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((query-buffer (current-buffer)))
    (with-current-buffer (get-buffer-create (format "*codeql-mrva: %s*" session))
      (codeql-mrva-mode)
      (setq codeql--mrva-session session)
      (setq codeql--mrva-query-buffer query-buffer)
      (revert-buffer)
      (pop-to-buffer (current-buffer)))))

(defun codeql--mrva-header-line ()
  "Return the `header-line-format' summary of the session status."
  (let ((status codeql--mrva-status))
    (if (not status)
        (format "%s: fetching status..." codeql--mrva-session)
      (format "%s: %s, %d findings in %d repositories, %d scans, %d failed, %d skipped"
              codeql--mrva-session
              (alist-get 'status status)
              (or (alist-get 'total_findings_count status) 0)
              (or (alist-get 'total_repositories_with_findings status) 0)
              (or (alist-get 'total_successful_scans status) 0)
              (or (alist-get 'total_failed_scans status) 0)
              (or (alist-get 'total_skipped_repositories status) 0)))))

(defun codeql--mrva-refresh ()
  "Fetch the status of the session of the current `codeql-mrva-mode' buffer."
  (let ((status (car (append (codeql--gh-json "mrva" "status" "--json"
                                              "--session" codeql--mrva-session)
                             nil))))
    (setq codeql--mrva-status status)
    (cl-loop for run across (or (alist-get 'runs status) [])
             when (equal (alist-get 'status run) "failed")
             do (message "Run %s of %s failed: %s"
                         (alist-get 'id run) (alist-get 'query_id run)
                         (alist-get 'failure_reason run)))
    (setq tabulated-list-entries
          (cl-loop for repo across (or (alist-get 'repositories_with_findings status) [])
                   collect (list repo
                                 (vector (alist-get 'nwo repo)
                                         (number-to-string (alist-get 'count repo))
                                         (number-to-string (or (alist-get 'stars repo) 0))
                                         (or (alist-get 'query_id repo) "")
                                         (number-to-string (alist-get 'run_id repo))))))
    (setq header-line-format (codeql--mrva-header-line))))

(defun codeql--mrva-numeric-sort (column)
  "Return a `tabulated-list-format' sort predicate of the numeric COLUMN."
  (lambda (a b)
    (< (string-to-number (aref (cadr a) column))
       (string-to-number (aref (cadr b) column)))))

(defvar codeql-mrva-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'codeql-mrva-load-results)
    map)
  "Keymap for `codeql-mrva-mode'.")

(define-derived-mode codeql-mrva-mode tabulated-list-mode "CodeQL-MRVA"
  "Major mode for the repositories with findings of a gh-mrva session.

\\<codeql-mrva-mode-map>\\[codeql-mrva-load-results] shows the results of the repository at point, \\[revert-buffer]
refreshes the session status.

\\{codeql-mrva-mode-map}"
  (setq tabulated-list-format
        (vector '("Repository" 40 t)
                (list "Findings" 9 (codeql--mrva-numeric-sort 1) :right-align t)
                (list "Stars" 7 (codeql--mrva-numeric-sort 2) :right-align t)
                '("Query" 35 t)
                '("Run" 12 t)))
  (setq tabulated-list-sort-key '("Stars" . t))
  (setq tabulated-list-padding 1)
  (add-hook 'tabulated-list-revert-hook #'codeql--mrva-refresh nil t)
  (tabulated-list-init-header)
  (setq header-line-format (codeql--mrva-header-line)))

(defun codeql--mrva-query-pack-query (directory query)
  "Return the file of QUERY in the query pack extracted to DIRECTORY, or nil.

The dependencies bundled with the pack are left out.  Without a file of
the same name as QUERY, a pack of a single query has that one."
  (when (file-directory-p directory)
    (let ((files (seq-remove (lambda (file) (string-match-p "/\\.codeql/" file))
                             (directory-files-recursively directory "\\.ql\\'"))))
      (or (and query
               (seq-find (lambda (file)
                           (equal (file-name-nondirectory file) (file-name-nondirectory query)))
                         files))
          (and (= (length files) 1) (car files))))))

(defun codeql--mrva-fetch-query-pack (controller run-id directory)
  "Fetch the query pack of the variant analysis RUN-ID of CONTROLLER.

The pack is extracted to DIRECTORY.  Return non-nil on success."
  (require 'url)
  (when-let* ((analysis (codeql--gh-json
                         "api" (format "repos/%s/code-scanning/codeql/variant-analyses/%s"
                                       controller run-id)))
              (url (alist-get 'query_pack_url analysis)))
    (let ((archive (make-temp-file "codeql-mrva-pack" nil ".tgz")))
      (unwind-protect
          (progn
            (url-copy-file url archive t)
            (make-directory directory t)
            (or (eql 0 (call-process "tar" nil nil nil "-xzf" archive "-C" directory))
                (progn (delete-directory directory t) nil)))
        (delete-file archive)))))

(defun codeql--mrva-submitted-query (controller run-id query)
  "Return the text of QUERY as submitted in the variant analysis RUN-ID.

The text is taken from the query pack of the run, which is fetched from
CONTROLLER once.  Return (TEXT . t) for the submitted text, (TEXT . nil)
for the text of the QUERY file as it is now when the pack can't be
fetched, or nil when neither is available."
  (let ((directory (codeql--mrva-directory "queries" (format "%s" run-id))))
    (when (and controller (not (file-directory-p directory)))
      (message "Fetching the query pack of run %s..." run-id)
      (condition-case err
          (codeql--mrva-fetch-query-pack controller run-id directory)
        (error (message "Fetching the query pack of run %s failed: %s"
                        run-id (error-message-string err)))))
    (if-let ((file (codeql--mrva-query-pack-query directory query)))
        (cons (codeql--file-text file) t)
      (when (and query (file-name-absolute-p query) (file-readable-p query))
        (cons (codeql--file-text query) nil)))))

(defun codeql--file-text (file)
  "Return the contents of FILE as a string."
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(defun codeql--mrva-provenance (session repo)
  "Return the provenance of the results of REPO in the gh-mrva SESSION.

See `codeql--query-provenance', its :kind is `mrva'.  :source holds the
whole query that ran, see `codeql--mrva-submitted-query'."
  (let* ((run-id (alist-get 'run_id repo))
         (query (alist-get 'query repo))
         (controller (alist-get 'controller
                                (seq-find (lambda (info) (equal (alist-get 'name info) session))
                                          (ignore-errors (codeql--mrva-sessions)))))
         (submitted (codeql--mrva-submitted-query controller run-id query)))
    (list :kind 'mrva
          :path (and query (file-name-absolute-p query) (file-exists-p query) query)
          :session session
          :run run-id
          :controller controller
          :repository (alist-get 'nwo repo)
          :source (car submitted)
          :source-submitted (cdr submitted))))

(defun codeql--mrva-show-results (repo directory query-buffer &optional session)
  "Show the downloaded results of REPO in DIRECTORY for QUERY-BUFFER.

SESSION is the gh-mrva session of REPO, see `codeql--mrva-provenance'."
  (let* ((nwo (alist-get 'nwo repo))
         (run-id (alist-get 'run_id repo))
         (base (expand-file-name (format "%s_%s" (string-replace "/" "_" nwo) run-id)
                                 directory))
         (sarif (concat base ".sarif"))
         (bqrs (concat base ".bqrs")))
    (unless (buffer-live-p query-buffer)
      (user-error "The query buffer of this session is gone, use M-x codeql-mrva again"))
    (cond
     ((file-exists-p sarif)
      (let ((sources (codeql--mrva-sources-directory nwo run-id)))
        (make-directory sources t)
        (let ((provenance (codeql--mrva-provenance session repo)))
          (with-current-buffer query-buffer
            (codeql-load-sarif sarif sources provenance)))))
     ((file-exists-p bqrs)
      (let ((text (with-current-buffer query-buffer
                    (codeql--cli-command-to-string
                     (list "bqrs" "decode" "--format=text" "--entities=string,url" bqrs)))))
        (with-current-buffer (get-buffer-create (format "*codeql-mrva: %s %s*" nwo run-id))
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert (or text (format "Could not decode %s" bqrs))))
          (goto-char (point-min))
          (special-mode)
          (pop-to-buffer (current-buffer)))))
     (t (message "No results were downloaded for %s" nwo)))))

(defun codeql-mrva-load-results (repo)
  "Download and show the results of the gh-mrva REPO at point.

Results are downloaded below `codeql-state-dir' once.  SARIF results
are rendered like `codeql-load-sarif' does for a source checkout, whose
files are fetched from GitHub as they are visited, at the revision that
was analyzed.  Raw BQRS results are shown decoded."
  (interactive (list (or (tabulated-list-get-id)
                         (user-error "No repository at point"))))
  (let* ((nwo (alist-get 'nwo repo))
         (run-id (alist-get 'run_id repo))
         (directory (codeql--mrva-directory codeql--mrva-session))
         (base (expand-file-name (format "%s_%s" (string-replace "/" "_" nwo) run-id)
                                 directory))
         (query-buffer codeql--mrva-query-buffer)
         (session codeql--mrva-session)
         (gh (or (executable-find "gh")
                 (user-error "The gh CLI was not found, see https://cli.github.com"))))
    (if (or (file-exists-p (concat base ".sarif")) (file-exists-p (concat base ".bqrs")))
        (codeql--mrva-show-results repo directory query-buffer session)
      (make-directory directory t)
      (message "Downloading the results of %s..." nwo)
      (let ((output (generate-new-buffer " *codeql-mrva-download*")))
        (make-process
         :name "codeql-mrva-download"
         :buffer output
         :command (list gh "mrva" "download"
                        "--run" (number-to-string run-id)
                        "--nwo" nwo
                        "--output-dir" directory)
         :sentinel
         (lambda (process _event)
           (unless (process-live-p process)
             (let ((text (with-current-buffer output (string-trim (buffer-string)))))
               (kill-buffer output)
               (cond
                ((string-match-p "try again later" text)
                 (message "The results of %s are not ready yet" nwo))
                ((not (eql (process-exit-status process) 0))
                 (message "Downloading the results of %s failed: %s" nwo text))
                (t (codeql--mrva-show-results repo directory query-buffer session)))))))))))

;; request cancellation control

(defvar-local codeql--query-server-jsonrpc-current-id nil)
(defvar-local codeql--query-server-jsonrpc-current-deferred nil)
(defvar-local codeql--query-server-jsonrpc-current-connection nil)

(defun codeql--query-server-jsonrpc-register-request (id connection deferred)
  (when codeql-verbose-commands
    (message "Registering jsonrpc request: %s" id))
  (setq codeql--query-server-jsonrpc-current-id id)
  (setq codeql--query-server-jsonrpc-current-connection connection)
  (setq codeql--query-server-jsonrpc-current-deferred deferred))

(defun codeql--query-server-jsonrpc-unregister-request ()
  (when codeql-verbose-commands
    (message "Unregistering jsonrpc request: %s" codeql--query-server-jsonrpc-current-id))
  (setq codeql--query-server-jsonrpc-current-id nil)
  (setq codeql--query-server-jsonrpc-current-connection nil)
  (setq codeql--query-server-jsonrpc-current-deferred nil))

(declare-function jsonrpc--remove "jsonrpc")
(declare-function jsonrpc--request-continuations "jsonrpc")
(declare-function jsonrpc--deferred-actions "jsonrpc")

(defun codeql--jsonrpc-forget-request (connection id deferred-spec)
  "Make CONNECTION forget the continuations of request ID.

DEFERRED-SPEC is the key of its deferred action."
  (if (fboundp 'jsonrpc--remove)
      (jsonrpc--remove connection id deferred-spec)
    ;; jsonrpc before 1.0.24 keeps continuations in a hash table
    (remhash id (jsonrpc--request-continuations connection))
    (remhash deferred-spec (jsonrpc--deferred-actions connection))))

(defun codeql-query-server-cancel-query ()
  "Cancel a currently active query."
  (interactive)
  (codeql--require-query-buffer)
  (if (and codeql--query-server-jsonrpc-current-id
           codeql--query-server-jsonrpc-current-deferred
           codeql--query-server-jsonrpc-current-connection)
      (progn
        (message "Canceling query id: %s" codeql--query-server-jsonrpc-current-id)
        (jsonrpc-notify (codeql--query-server-current-or-error) :$/cancelRequest
                        `(:id ,codeql--query-server-jsonrpc-current-id))
        (codeql--jsonrpc-forget-request codeql--query-server-jsonrpc-current-connection
                                        codeql--query-server-jsonrpc-current-id
                                        (list codeql--query-server-jsonrpc-current-deferred
                                              (current-buffer)))
        (message "Query canceled."))
    (message "No active query running.")))

(cl-defun codeql--jsonrpc-async-request (connection
                                         method
                                         params
                                         &rest
                                         args
                                         &key
                                         _success-fn
                                         _error-fn
                                         _timeout-fn
                                         _timeout
                                         _deferred)
  ;; we need to get at the request id, so we use our own wrapper
  (apply #'jsonrpc--async-request-1 connection method params args))

(defun codeql--run-kind-label (quick-eval)
  "Describe a query run with QUICK-EVAL, see `codeql--query-target'."
  (pcase quick-eval
    ('nil "full-query")
    ('count "quick-eval count")
    ('predicate "quick-eval predicate")
    (_ "quick-eval")))

;; bound by code that quick evaluates text of a buffer that isn't displayed
(defvar codeql--quick-eval-region nil
  "When non-nil, the (BEG . END) of the code to quick evaluate.

It is used instead of the active region or point, see
`codeql--quick-eval-bounds'.")

(defun codeql--quick-eval-predicate-position (quick-eval)
  "Return the position of the predicate name that QUICK-EVAL evaluates, or nil.

That is the name of the predicate enclosing point when QUICK-EVAL is
`predicate' and neither `codeql--quick-eval-region' nor the region is
active, see `codeql--enclosing-predicate-name-position'."
  (and (eq quick-eval 'predicate)
       (not codeql--quick-eval-region)
       (not (use-region-p))
       (codeql--enclosing-predicate-name-position)))

(defun codeql--quick-eval-bounds (&optional quick-eval)
  "Return the (BEG . END) of what a quick evaluation evaluates.

That is `codeql--quick-eval-region' when it is bound, else the active
region, else the name of the enclosing predicate when QUICK-EVAL is
`predicate', or point."
  (let ((pred-pos (codeql--quick-eval-predicate-position quick-eval)))
    (cond (codeql--quick-eval-region)
          ((use-region-p) (car (region-bounds)))
          (pred-pos (cons pred-pos pred-pos))
          (t (cons (point) (point))))))

(defun codeql--query-target (query-path quick-eval)
  "Return the query server target for running QUERY-PATH.

When QUICK-EVAL is nil the whole query runs.  Otherwise the active
region, or point when there is none, is quick evaluated: the query
server evaluates the predicate or expression found there.  When
QUICK-EVAL is `predicate', the predicate enclosing point is evaluated
instead, see `codeql--enclosing-predicate-name-position'.  When
QUICK-EVAL is `count', only the number of results is computed.  See
`codeql--quick-eval-bounds' for code that is not in the region."
  (if quick-eval
      (let* ((bounds (codeql--quick-eval-bounds quick-eval))
             (min (car bounds))
             (max (cdr bounds)))
        ;; positions in CodeQL are 1-based
        `(:quickEval
          (:quickEvalPos
           (;; align
            :fileName ,(codeql--tramp-unwrap query-path)
            :line ,(line-number-at-pos min)
            :column ,(save-excursion (goto-char min) (codeql--lsp-abiding-column))
            :endLine ,(line-number-at-pos max)
            :endColumn ,(save-excursion (goto-char max) (codeql--lsp-abiding-column)))
           ,@(when (eq quick-eval 'count)
               '(:countOnly t)))))
    ;; any non-null value will trigger a full query run
    `(:query (:xx ""))))

(defun codeql--query-provenance (query-path quick-eval)
  "Return the provenance of running QUERY-PATH with QUICK-EVAL.

This describes the CodeQL code a run evaluates, for the Query Source
section of its results buffer.  It is captured from the current buffer
when the run is requested, so editing the buffer while the run is in
flight doesn't change it.  It's a plist whose :kind is either:

- `file': the whole query at :path ran.
- `quick-eval': the region, or what is at point when :at-point is
  non-nil, of the query at :path was quick evaluated.  :source holds
  the evaluated text exactly as it was submitted, :line and :column
  (both 1-based) where it starts, and :count is non-nil for a quick
  evaluation count.  :predicate is non-nil when the predicate
  enclosing point was evaluated, then :source is its name, see
  `codeql-query-server-quick-eval-predicate'.

Other code that runs queries, e.g. to evaluate a snippet that has no
file of its own, can pass a `quick-eval' provenance whose :path is nil.

Either has :cold non-nil when the run follows clearing the evaluation
cache, see `codeql-query-server-run-query-cold'."
  (if (not quick-eval)
      (list :kind 'file :path query-path)
    (let* ((pred-pos (codeql--quick-eval-predicate-position quick-eval))
           (bounds (codeql--quick-eval-bounds quick-eval))
           (beg (car bounds))
           (region (/= beg (cdr bounds))))
      (list :kind 'quick-eval
            :path query-path
            :count (eq quick-eval 'count)
            :at-point (not region)
            :predicate (and pred-pos t)
            :line (line-number-at-pos beg)
            :column (1+ (save-excursion (goto-char beg) (current-column)))
            :source (if region
                        (buffer-substring-no-properties beg (cdr bounds))
                      (or (save-excursion (goto-char beg) (thing-at-point 'symbol t))
                          ""))))))

(defvar codeql--query-result-handler nil
  "Function that receives the outcome of the query runs requested now.

When nil, results are shown in a results buffer and failures are
reported as messages.  Otherwise it is called with a plist whose
:status is one of:

- `results': the run produced the results in :bqrs-path.  The plist
  also holds :query-path, :db-path, :name, :kind and :id (from the
  query metadata, any of which can be nil), :quick-eval, :provenance,
  :buffer (the QL buffer the run was requested in), :src-filename,
  :src-root, :src-buffer and :log-path, see `codeql-load-bqrs'.
- `empty': the run finished without results.
- `error': the run failed, or was canceled, as described by :message.

The handler is captured when a run is requested, so let-bind this
around `codeql--query-server-run-query-from-path'.")

(defun codeql--query-run-history-name (query-path quick-eval provenance)
  "Return how the run of QUERY-PATH with QUICK-EVAL and PROVENANCE is named.

This names the run in query history, after the time it completed."
  (if (eq (plist-get provenance :kind) 'session)
      (format "%s %s: %s"
              (or (plist-get provenance :frontend) "session")
              (plist-get provenance :session)
              (truncate-string-to-width
               (replace-regexp-in-string "[ \t\n]+" " "
                                         (string-trim (or (plist-get provenance :input) "")))
               60 nil nil "..."))
    (format "%s (%s)" (file-name-nondirectory query-path)
            (codeql--run-kind-label quick-eval))))

(defun codeql--no-results-message (query-path provenance db-path)
  "Say that the run of QUERY-PATH with PROVENANCE found nothing in DB-PATH.
The message names what ran and where, so an empty run isn't mistaken for
a stale one."
  (let ((what (if (eq (plist-get provenance :kind) 'quick-eval)
                  (format "quick eval of %s%s"
                          (truncate-string-to-width
                           (replace-regexp-in-string
                            "[ \t\n]+" " " (string-trim (or (plist-get provenance :source) "")))
                           40 nil nil "...")
                          (if query-path
                              (format " in %s" (file-name-nondirectory query-path))
                            ""))
                (if query-path (file-name-nondirectory query-path) "the query"))))
    (format "No results: %s found nothing in database %s"
            what
            (if db-path
                (file-name-nondirectory (directory-file-name db-path))
              "?"))))

(defun codeql--query-run-show (outcome)
  "Show the OUTCOME of a query run, see `codeql--query-result-handler'."
  (pcase (plist-get outcome :status)
    ('results
     (with-current-buffer (plist-get outcome :buffer)
       (codeql-load-bqrs
        (plist-get outcome :bqrs-path)
        (plist-get outcome :query-path)
        (plist-get outcome :db-path)
        (plist-get outcome :name)
        (plist-get outcome :kind)
        (plist-get outcome :id)
        (plist-get outcome :buffer)
        (plist-get outcome :src-filename)
        (plist-get outcome :src-root)
        (plist-get outcome :src-buffer)
        (plist-get outcome :provenance))))
    ('empty
     (message "%s" (codeql--no-results-message (plist-get outcome :query-path)
                                               (plist-get outcome :provenance)
                                               (plist-get outcome :db-path))))
    ('error
     (message "%s" (plist-get outcome :message)))))

(defun codeql--query-run-report (handler outcome)
  "Hand the OUTCOME of a query run to HANDLER, or show it when that is nil."
  (funcall (or handler #'codeql--query-run-show) outcome))

(defun codeql--query-run-failed (handler buffer-context message &rest properties)
  "Report to HANDLER that the run requested in BUFFER-CONTEXT failed with MESSAGE.

PROPERTIES are added to the outcome, see `codeql--query-result-handler'."
  (codeql--query-run-report
   handler `(:status error :message ,message :buffer ,buffer-context ,@properties)))

(defvar codeql-query-run-functions nil
  "Functions called with the outcome of each query run that completed.

The outcome is a plist, see `codeql--query-result-handler', with the
:query-path of the query, whether it was a :quick-eval, whether it was
:cold, and the :log-path of its evaluator log.")

(defun codeql--query-run-completed (handler outcome)
  "Record the query run of OUTCOME in query history and report it to HANDLER.

OUTCOME is a `results' outcome, see `codeql--query-result-handler',
which becomes an `empty' one when the run has no results."
  (message "Query run completed, checking results.")
  (run-hook-with-args 'codeql-query-run-functions outcome)
  (let* ((bqrs-path (plist-get outcome :bqrs-path))
         (buffer-context (plist-get outcome :buffer))
         (query-path (plist-get outcome :query-path))
         (bqrs-size (file-attribute-size (file-attributes bqrs-path))))
    ;; if size is > 0 then we have results to deal with
    (if (not (and bqrs-size (> bqrs-size 0)))
        (codeql--query-run-report handler (plist-put (copy-sequence outcome) :status 'empty))
      ;; save in query history, name/kind/id can be nil!
      ;; skip templated queries and session definition checks in query history
      (when (and (buffer-live-p buffer-context)
                 (not (codeql--templated-query-p query-path))
                 (not (plist-get (plist-get outcome :provenance) :check)))
        (with-current-buffer buffer-context
          (unless codeql--completed-query-history
            (setq codeql--completed-query-history (make-hash-table :test #'equal))
            (codeql--query-server-sync-state))
          (let ((timestamp (current-time-string))
                (log-path (plist-get outcome :log-path)))
            (puthash
             (format "[%s] %s [%s]"
                     timestamp
                     (codeql--query-run-history-name
                      query-path (plist-get outcome :quick-eval) (plist-get outcome :provenance))
                     (codeql-query-server-active-database))
             `(;; align
               :quick-eval ,(plist-get outcome :quick-eval)
               :provenance ,(plist-get outcome :provenance)
               :query-path ,query-path
               :bqrs-path ,bqrs-path
               :db-path ,(plist-get outcome :db-path)
               :timestamp ,timestamp
               :name ,(plist-get outcome :name)
               :kind ,(plist-get outcome :kind)
               :id ,(plist-get outcome :id)
               ,@(when (plist-get outcome :cold)
                   (list :cold t))
               :requested ,(plist-get outcome :requested)
               ,@(when log-path
                   (list :log-path (and (file-exists-p log-path) log-path))))
             codeql--completed-query-history))))
      (codeql--query-run-report handler outcome))))

(defun codeql--query-server-request-run (buffer-context
                                         qlo-path
                                         bqrs-path
                                         query-path
                                         query-info
                                         library-path
                                         db-path
                                         quick-eval
                                         &optional
                                         template-values
                                         src-filename
                                         src-buffer
                                         provenance
                                         handler)
  "Request a query evaluation from the query server.

PROVENANCE describes the evaluated code, see `codeql--query-provenance'.
HANDLER receives the outcome, see `codeql--query-result-handler'."
  (with-current-buffer buffer-context
    (let ((outcome
           `(;; align
             :status results
             :bqrs-path ,bqrs-path
             :query-path ,query-path
             :db-path ,db-path
             :name ,(json-pointer-get query-info "/name")
             :kind ,(json-pointer-get query-info "/kind")
             :id ,(json-pointer-get query-info "/id")
             :quick-eval ,quick-eval
             :provenance ,provenance
             :cold ,(plist-get provenance :cold)
             :requested ,(float-time)
             :buffer ,buffer-context
             :src-filename ,src-filename
             :src-root ,codeql--database-source-archive-root
             :src-buffer ,src-buffer))
          (error-fn
           (jsonrpc-lambda (&key code message data &allow-other-keys)
             (when (buffer-live-p buffer-context)
               (with-current-buffer buffer-context
                 (codeql--query-server-jsonrpc-unregister-request)))
             (codeql--query-run-failed
              handler buffer-context
              (format "Error %s: %s\n%s\n" code message data)))))
      (cond
       ;; legacy query-server
       ((string= codeql-query-server "query-server")
        (let ((run-query-params
               `(:body
                 (:db
                  (;; align
                   :dbDir ,codeql--database-dataset-folder
                   :workingSet "default")
                  :evaluateId ,(codeql--query-server-next-evaluate-id)
                  :queries
                  (;; align
                   :resultsPath ,(codeql--tramp-unwrap bqrs-path)
                   :qlo ,(format "file:%s" (codeql--tramp-unwrap qlo-path))
                   :allowUnknownTemplates t
                   :templateValues ,template-values
                   :id 0
                   :timeoutSecs 0)
                  :stopOnError :json-false
                  :useSequenceHint :json-false)
                 :progressId ,(codeql--query-server-next-progress-id))))
          (message "Running query ...")
          (cl-multiple-value-bind (id _timer)
              (codeql--jsonrpc-async-request
               (codeql--query-server-current-or-error)
               :evaluation/runQueries run-query-params
               :timeout codeql-query-server-timeout
               :success-fn
               (jsonrpc-lambda
                   (&rest _)
                 (when (buffer-live-p buffer-context)
                   (with-current-buffer buffer-context
                     (codeql--query-server-jsonrpc-unregister-request)))
                 (codeql--query-run-completed handler outcome))
               :error-fn error-fn
               :deferred :evaluation/runQueries)
            (codeql--query-server-jsonrpc-register-request
             id (codeql--query-server-current-or-error)
             :evaluation/runQueries))))

       ;; query-server2
       ((string= codeql-query-server "query-server2")
        (let* ((query-target
                (codeql--query-target query-path quick-eval))
               (log-path (when codeql-evaluator-log
                           (concat (file-name-sans-extension bqrs-path) ".evaluator-log.jsonl")))
               (run-query-params
                `(:body
                  (;; align
                   :db ,(codeql--file-truename codeql--active-database)
                   :additionalPacks ,library-path
                   :externalInputs ()
                   :singletonExternalInputs ,(or template-values '())
                   :outputPath ,(codeql--tramp-unwrap bqrs-path)
                   :queryPath ,(codeql--tramp-unwrap query-path)
                   ;; do we want Datalog Intermediary Language dumps?
                   ;; https://codeql.github.com/docs/codeql-overview/codeql-glossary/#dil
                   ;;:dilPath: string
                   ,@(when log-path
                       (list :logPath (codeql--tramp-unwrap log-path)))
                   :target ,query-target)
                  :progressId ,(codeql--query-server-next-progress-id))))
          (message "Running query ...")
          (cl-multiple-value-bind (id _timer)
              (codeql--jsonrpc-async-request
               (codeql--query-server-current-or-error)
               :evaluation/runQuery run-query-params
               :timeout codeql-query-server-timeout
               :success-fn
               (jsonrpc-lambda
                   (&rest params)
                 (when (buffer-live-p buffer-context)
                   (with-current-buffer buffer-context
                     (codeql--query-server-jsonrpc-unregister-request)))
                 (let ((errors (codeql--query-server2-handle-message params)))
                   (if errors
                       (codeql--query-run-failed
                        handler buffer-context errors
                        :result-type (plist-get params :resultType))
                     (codeql--query-run-completed
                      handler (append outcome (list :log-path log-path))))))
               :error-fn error-fn
               :deferred :evaluation/runQuery)
            (codeql--query-server-jsonrpc-register-request
             id (codeql--query-server-current-or-error)
             :evaluation/runQuery))))))))

(defun codeql--query-server-request-compile-and-run (buffer-context
                                                     library-path
                                                     qlo-path
                                                     bqrs-path
                                                     query-path
                                                     query-info
                                                     db-path
                                                     db-scheme
                                                     quick-eval
                                                     &optional
                                                     template-values
                                                     src-filename
                                                     src-buffer
                                                     provenance
                                                     handler)
  "Request query compilation from the query server.

HANDLER receives the outcome, see `codeql--query-result-handler'."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (with-current-buffer buffer-context
    (let*
        ((query-target
          (codeql--query-target query-path quick-eval))
         (compile-query-params
          `(:body
            (:compilationOptions
             (;; align
              :computeNoLocationUrls t
              :failOnWarnings :json-false
              :fastCompilation :json-false
              :includeDilInQlo t
              :localChecking :json-false
              :noComputeGetUrl :json-false
              :noComputeToString :json-false
              :computeDefaultStrings t)
             :extraOptions
             (:timeoutSecs 0)
             :queryToCheck
             (;; align
              :libraryPath ,library-path
              :dbschemePath ,db-scheme
              :queryPath ,(codeql--tramp-unwrap query-path))
             :resultPath ,(codeql--tramp-unwrap qlo-path)
             :target ,query-target)
            :progressId ,(codeql--query-server-next-progress-id))))
      (cond
       ;; legacy query-server
       ((string= codeql-query-server "query-server")
        (message "Compiling query (%s) ..." (codeql--run-kind-label quick-eval))
        (cl-multiple-value-bind (id _timer)
            (codeql--jsonrpc-async-request
             (codeql--query-server-current-or-error)
             :compilation/compileQuery compile-query-params
             :timeout codeql-query-server-timeout
             :success-fn
             (jsonrpc-lambda
                 (&key messages &allow-other-keys)
               (when (buffer-live-p buffer-context)
                 (with-current-buffer buffer-context
                   (codeql--query-server-jsonrpc-unregister-request)))
               (message "Compilation completed, checking results.")
               (let ((errors nil))
                 (seq-map
                  (lambda (m)
                    (cl-destructuring-bind
                        (&key severity message &allow-other-keys) m
                      (message "[compilation/compileQuery] severity %s: %s" severity message)
                      (when (eql severity 0)
                        (message "[compilation/compileQuery] Aborting query! severity 0: %s" message)
                        (push message errors))))
                  messages)
                 (if errors
                     (codeql--query-run-failed
                      handler buffer-context (string-join (nreverse errors) "\n"))
                   ;; note: this is a nested jsonrpc request, maintain buffer-local context
                   (codeql--query-server-request-run
                    buffer-context qlo-path
                    bqrs-path query-path
                    query-info
                    library-path
                    db-path
                    quick-eval
                    template-values
                    src-filename
                    src-buffer
                    provenance
                    handler))))
             :error-fn
             (jsonrpc-lambda
                 (&key code message data &allow-other-keys)
               (when (buffer-live-p buffer-context)
                 (with-current-buffer buffer-context
                   (codeql--query-server-jsonrpc-unregister-request)))
               (codeql--query-run-failed
                handler buffer-context
                (format "Error %s: %s\n%s\n" code message data)))
             :deferred :compilation/compileQuery)
          ;; register this request so we can cancel it if need be
          (codeql--query-server-jsonrpc-register-request
           id (codeql--query-server-current-or-error)
           :compilation/compileQuery)))

       ;; query-server2, compilation is part of the runQuery request
       ((string= codeql-query-server "query-server2")
        (codeql--query-server-request-run
         buffer-context
         qlo-path
         bqrs-path
         query-path
         query-info
         library-path
         db-path
         quick-eval
         template-values
         src-filename
         src-buffer
         provenance
         handler))))))

(defvar codeql--query-run-cold nil
  "Non-nil while requesting a run that follows clearing the evaluation cache.")

(defun codeql--query-server-run-query-from-path (query-path
                                                 quick-eval
                                                 &optional
                                                 template-values
                                                 src-filename
                                                 src-buffer
                                                 provenance)
  "Run the query at QUERY-PATH.

PROVENANCE describes the code that runs, and defaults to what QUICK-EVAL
selects in the current buffer, see `codeql--query-provenance'.  It is
captured now, before the run is requested, as is the handler of the
outcome, see `codeql--query-result-handler'."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (cl-assert codeql--active-database t)
  (cl-assert (codeql--resolve-query-paths query-path) t)
  (let* ((qlo-path
          (let ((temporary-file-directory (codeql--tramp-wrap codeql-tmp-dir)))
            (make-temp-file "qlo" nil ".qlo")))
         (bqrs-path
          (let ((temporary-file-directory (codeql--tramp-wrap codeql-results-dir)))
            (make-temp-file "bqrs" nil ".bqrs")))
         (library-path codeql--library-path)
         (db-scheme codeql--dbscheme)
         (db-path (directory-file-name codeql--active-database))
         (query-info (codeql--query-info query-path))
         (provenance (or provenance (codeql--query-provenance query-path quick-eval))))
    (when codeql--query-run-cold
      (setq provenance (plist-put (copy-sequence provenance) :cold t)))
    ;; request a query compilation, its success callback will then request a query run
    (codeql--query-server-request-compile-and-run
     (current-buffer)
     library-path
     qlo-path
     bqrs-path
     query-path
     query-info
     db-path
     db-scheme
     quick-eval
     template-values
     src-filename
     src-buffer
     provenance
     codeql--query-result-handler)))

(defun codeql--require-query-buffer ()
  "Signal a `user-error' unless the current buffer is a QL buffer."
  (unless (eq major-mode 'ql-tree-sitter-mode)
    (user-error "Not a QL buffer: %s" (buffer-name))))

(defun codeql--require-query-server ()
  "Signal a `user-error' unless the current QL buffer has a query server."
  (codeql--require-query-buffer)
  (unless codeql--query-server
    (user-error "%s"
                (substitute-command-keys
                 "No query server for this buffer; start one with \\[codeql-query-server-start]"))))

(defun codeql--require-database ()
  "Signal a `user-error' unless the current QL buffer can run queries.

That is, it has a query server and an active database."
  (codeql--require-query-server)
  (unless codeql--active-database
    (user-error "%s"
                (substitute-command-keys
                 "No database registered for this buffer; register one with \\[codeql-query-server-register-database]"))))

(defun codeql-query-server-run-query (&optional quick-eval)
  "Run a query or quick eval a query region.

With QUICK-EVAL, quick evaluate the region or what is at point even when
no region is active, see `codeql--query-target'."
  (interactive)
  (codeql--require-database)
  ;; init the query history if need be
  (unless codeql--completed-query-history
    (setq codeql--completed-query-history (make-hash-table :test #'equal)))
  (let* ((query-path (buffer-file-name))
         (quick-eval (or quick-eval (if (use-region-p) t nil))))
    (when (and (eq quick-eval 'count)
               (string= codeql-query-server "query-server"))
      (user-error "Quick evaluation counts need query-server2"))
    ;; make sure we save the query before running it
    (cond ((or codeql--run-query-always-save
               (and (buffer-modified-p)
                    (not codeql--run-query-save-asked)
                    (y-or-n-p "Query was not saved prior to evaluation, save now?")))
           (save-buffer))
          ;; the server reads the file, where the code at the positions of
          ;; the buffer may be another
          ((and (buffer-modified-p) quick-eval)
           (user-error "Not quick evaluating: the server reads the saved query, and the code there differs from the buffer's; %s saves it"
                       (substitute-command-keys "\\[save-buffer]")))
          ((buffer-modified-p)
           (message "Running the saved query: its unsaved edits aren't part of this run")))
    (codeql--query-server-run-query-from-path query-path quick-eval)))

(defun codeql-database-clear-cache (&optional callback)
  "Clear the evaluation cache of the database in the query server.

So the next run computes every relation again.  CALLBACK is called with
non-nil when the cache was cleared, nil when it wasn't."
  (interactive)
  (codeql--require-database)
  (let ((buffer (current-buffer))
        (then (if callback ", so the query didn't run cold" ""))
        (callback (or callback #'ignore)))
    (codeql--jsonrpc-async-request
     (codeql--query-server-current-or-error)
     :evaluation/clearCache
     `(:body
       (:db ,(if (string= codeql-query-server "query-server")
                 `(:dbDir ,codeql--database-dataset-folder :workingSet "default")
               (codeql--file-truename codeql--active-database))
        :dryRun :json-false)
       :progressId ,(codeql--query-server-next-progress-id))
     :timeout codeql-query-server-timeout
     :success-fn
     (jsonrpc-lambda (&key deletionMessage &allow-other-keys)
       (let ((database (buffer-local-value 'codeql--active-database buffer)))
         (if deletionMessage
             (message "Cleared the evaluation cache of %s: %s" database deletionMessage)
           (message "Cleared the evaluation cache of %s" database)))
       (funcall callback t))
     :error-fn
     (jsonrpc-lambda (&key code message &allow-other-keys)
       (message "Could not clear the cache%s: %s %s"
                then code message)
       (funcall callback nil))
     :deferred :evaluation/clearCache)))

(defun codeql-query-server-run-query-cold ()
  "Clear the evaluation cache of the database, then run the query.

Nothing is read from the cache, so its times compare with those of
another cold run.  The run is marked cold in the hotspots and the x-ray."
  (interactive)
  (codeql--require-database)
  (when (or codeql--run-query-always-save
            (and (buffer-modified-p)
                 (y-or-n-p "Query was not saved prior to evaluation, save now?")))
    (save-buffer))
  (let ((buffer (current-buffer)))
    (codeql-database-clear-cache
     (lambda (cleared)
       (when (and cleared (buffer-live-p buffer))
         (with-current-buffer buffer
           (let ((codeql--query-run-cold t)
                 (codeql--run-query-always-save nil)
                 (codeql--run-query-save-asked t)
                 (mark-active nil))
             (codeql-query-server-run-query))))))))

(defun codeql-query-server-quick-eval ()
  "Quick evaluate the active region, or the predicate or expression at point.

To evaluate a predicate, put point on its name."
  (interactive)
  (codeql-query-server-run-query t))

(defun codeql--enclosing-predicate-name-position (&optional pos)
  "Return the position of the name of the predicate enclosing POS, or nil.

POS defaults to point.  Predicates are member predicates, classless
predicates and characteristic predicates, whose name is their class
name.  Return nil when POS is outside of any predicate, e.g. in the
select clause, or when no QL syntax tree is available."
  (let ((pos (or pos (point))))
    (cond
     ;; builtin tree-sitter, emacs 29+
     ((and (fboundp 'treesit-parser-list)
           (treesit-parser-list nil 'ql))
      (cl-loop for node = (treesit-node-at pos 'ql) then (treesit-node-parent node)
               while node
               for type = (treesit-node-type node)
               when (member type '("memberPredicate" "classlessPredicate"))
               return (treesit-node-start (treesit-node-child-by-field-name node "name"))
               when (equal type "charpred")
               return (treesit-node-start (treesit-node-child node 0 t))))
     ;; emacs-tree-sitter, emacs 28-
     ((and (bound-and-true-p tree-sitter-tree)
           (fboundp 'tree-sitter-node-at-pos))
      (cl-loop for node = (tree-sitter-node-at-pos nil pos) then (tsc-get-parent node)
               while node
               for type = (tsc-node-type node)
               when (memq type '(memberPredicate classlessPredicate))
               return (tsc-node-start-position (tsc-get-child-by-field node :name))
               when (eq type 'charpred)
               return (tsc-node-start-position (tsc-get-nth-named-child node 0)))))))

(defun codeql-query-server-quick-eval-predicate ()
  "Quick evaluate the predicate enclosing point, or the active region.

Unlike `codeql-query-server-quick-eval', point can be anywhere in the
predicate, not just on its name.  Outside of any predicate, e.g. in the
select clause, the whole query runs."
  (interactive)
  (codeql--require-query-buffer)
  (cond ((use-region-p)
         (codeql-query-server-run-query t))
        ((codeql--enclosing-predicate-name-position)
         (codeql-query-server-run-query 'predicate))
        (t
         (message "Not in a predicate, running the whole query.")
         (codeql-query-server-run-query))))

(defun codeql-query-server-quick-eval-count ()
  "Count the results of quick evaluating the region or what is at point.

This is faster than `codeql-query-server-quick-eval' for predicates
with many results, as their tuples aren't decoded and rendered."
  (interactive)
  (codeql-query-server-run-query 'count))

(defun codeql-query-history ()
  "Offer query history selection to the user."
  (interactive)
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (if (and codeql--completed-query-history (not (eql 0 (hash-table-count codeql--completed-query-history))))
      (let* ((query-keys (vconcat (hash-table-keys codeql--completed-query-history)))
             (query (completing-read "Query History: " (reverse (append query-keys nil)) nil t)))
        (when query
          (let ((query-data (gethash query codeql--completed-query-history)))
            (cl-destructuring-bind
                (&key
                 query-path
                 bqrs-path
                 timestamp
                 db-path
                 name kind
                 id
                 provenance &allow-other-keys)
                query-data
              (let ((org-results (format "%s.org" bqrs-path)))
                ;; since we render results in a flat text format
                ;; we store it to disk on first render
                (if (file-exists-p org-results)
                    (find-file org-results)
                  (codeql-load-bqrs
                   bqrs-path
                   query-path
                   db-path
                   name
                   kind
                   id
                   (current-buffer)
                   nil nil nil
                   provenance)))))))
    ;; XXX: do we want to serialize query history state to disk?
    (message "No query has run in this buffer yet: %s runs it"
             (codeql--query-key 'codeql-query-server-run-query))))

;;; Comparing the results of two query runs

(defun codeql--history-entry-label (data)
  "Return a short label for the query history entry DATA."
  (cl-destructuring-bind (&key query-path timestamp quick-eval &allow-other-keys) data
    (format "%s%s@%s"
            (file-name-nondirectory query-path)
            (if quick-eval " quick-eval" "")
            ;; the time of day of a `current-time-string' timestamp
            (if (and timestamp (>= (length timestamp) 19)) (substring timestamp 11 19) "?"))))

(defun codeql--history-entry-interpreted-p (data)
  "Return non-nil if the history entry DATA has problem or path-problem results."
  (and (member (plist-get data :kind) '("problem" "path-problem"))
       (plist-get data :id)
       t))

(defun codeql--bqrs-row-counts (bqrs-path)
  "Return an alist of the result set names and row counts of BQRS-PATH."
  (when-let ((info (codeql--bqrs-info bqrs-path)))
    (cl-loop for result-set across (alist-get 'result-sets info)
             collect (cons (alist-get 'name result-set)
                           (or (alist-get 'rows result-set) 0)))))

(defun codeql--bqrs-column-counts (bqrs-path)
  "Return an alist of the result set names and column counts of BQRS-PATH."
  (when-let ((info (codeql--bqrs-info bqrs-path)))
    (cl-loop for result-set across (alist-get 'result-sets info)
             collect (cons (alist-get 'name result-set)
                           (length (alist-get 'columns result-set))))))

(defun codeql--check-comparable-result-sets (from-bqrs to-bqrs)
  "Signal a `user-error' unless FROM-BQRS and TO-BQRS can be compared.

They must have result sets of the same names, and those must have the
same number of columns."
  (let ((from-columns (codeql--bqrs-column-counts from-bqrs))
        (to-columns (codeql--bqrs-column-counts to-bqrs)))
    (unless (and from-columns to-columns)
      (user-error "Could not read the result sets to compare"))
    (unless (equal (sort (mapcar #'car from-columns) #'string<)
                   (sort (mapcar #'car to-columns) #'string<))
      (user-error "The queries have different result sets: %s and %s"
                  (mapconcat #'car from-columns ", ")
                  (mapconcat #'car to-columns ", ")))
    (cl-loop for (name . columns) in from-columns
             for to = (cdr (assoc name to-columns))
             unless (= columns to)
             do (user-error "The columns of %s do not match: %d and %d"
                            name columns to))))

(defun codeql--compared-rows (counts)
  "Return the number of compared result rows in the alist of row COUNTS.

Path graph result sets are copied rather than compared by `codeql bqrs
diff', so this is the size of #select when there is one."
  (or (alist-get "#select" counts nil nil #'equal)
      (apply #'+ (mapcar #'cdr counts))))

(defun codeql-query-history-compare (from to)
  "Compare the results of the query history entries FROM and TO.

The rows only found in the results of FROM, and those only found in the
results of TO, are shown side by side in two results buffers that work
like any other.  Both runs must be on the active database, and must have
compatible result sets, e.g. be runs of two versions of a query.

Interactively, prompt for FROM and then for TO."
  (interactive
   (progn
     (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
     (unless (and codeql--completed-query-history
                  (> (hash-table-count codeql--completed-query-history) 1))
       (user-error "Comparing needs at least two queries in the query history"))
     (let* ((keys (reverse (hash-table-keys codeql--completed-query-history)))
            (from (completing-read "Compare query results of: " keys nil t))
            (from-db (plist-get (gethash from codeql--completed-query-history) :db-path))
            (others (seq-filter
                     (lambda (key)
                       (and (not (equal key from))
                            (equal (plist-get (gethash key codeql--completed-query-history)
                                              :db-path)
                                   from-db)))
                     keys)))
       (unless others
         (user-error "No other query in the history ran on the same database"))
       (list from (completing-read (format "Compare %s with: " from) others nil t)))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let ((from-data (gethash from codeql--completed-query-history))
        (to-data (gethash to codeql--completed-query-history)))
    (unless (and from-data to-data)
      (user-error "Unknown query history entry"))
    (unless (equal (plist-get from-data :db-path) (plist-get to-data :db-path))
      (user-error "Only results of queries on the same database can be compared"))
    (unless (and codeql--active-database
                 (equal (directory-file-name (plist-get from-data :db-path))
                        (directory-file-name codeql--active-database)))
      (user-error "Register %s to compare the results of its queries"
                  (plist-get from-data :db-path)))
    (unless (eq (codeql--history-entry-interpreted-p from-data)
                (codeql--history-entry-interpreted-p to-data))
      (user-error "Problem results can only be compared with problem results"))
    (codeql--check-comparable-result-sets (plist-get from-data :bqrs-path)
                                          (plist-get to-data :bqrs-path))
    (let* ((left (let ((temporary-file-directory (codeql--tramp-wrap codeql-results-dir)))
                   (make-temp-file "bqrs" nil ".bqrs")))
           (right (let ((temporary-file-directory (codeql--tramp-wrap codeql-results-dir)))
                    (make-temp-file "bqrs" nil ".bqrs")))
           (from-label (codeql--history-entry-label from-data))
           (to-label (codeql--history-entry-label to-data)))
      (message "Comparing %s with %s ..." from-label to-label)
      (unless (codeql--cli-command-to-string
               (list "bqrs" "diff"
                     (format "--left=%s" (codeql--tramp-unwrap left))
                     (format "--right=%s" (codeql--tramp-unwrap right))
                     "--"
                     (codeql--tramp-unwrap (plist-get from-data :bqrs-path))
                     (codeql--tramp-unwrap (plist-get to-data :bqrs-path))))
        (user-error "Could not compare the results, are their result sets compatible?"))
      (let* ((from-rows (codeql--compared-rows
                         (codeql--bqrs-row-counts (plist-get from-data :bqrs-path))))
             (to-rows (codeql--compared-rows
                       (codeql--bqrs-row-counts (plist-get to-data :bqrs-path))))
             (left-rows (codeql--compared-rows (codeql--bqrs-row-counts left)))
             (right-rows (codeql--compared-rows (codeql--bqrs-row-counts right)))
             (buffers
              (cl-loop for (bqrs rows label data) in
                       `((,left ,left-rows ,(format "only in %s" from-label) ,from-data)
                         (,right ,right-rows ,(format "only in %s" to-label) ,to-data))
                       when (> rows 0)
                       collect
                       (let ((before (buffer-list))
                             (codeql--results-marker-suffix label))
                         (cl-destructuring-bind (&key query-path db-path name kind id
                                                      provenance &allow-other-keys)
                             data
                           (save-window-excursion
                             (codeql-load-bqrs bqrs query-path db-path name kind id
                                               (current-buffer) nil nil nil
                                               provenance)))
                         (seq-find (lambda (buffer)
                                     (and (not (memq buffer before))
                                          (string-prefix-p "* codeql-org-results:"
                                                           (buffer-name buffer))))
                                   (buffer-list))))))
        (setq buffers (delq nil buffers))
        (when buffers
          (let ((window (display-buffer (car buffers) '(nil (inhibit-same-window . t)))))
            (when (cadr buffers)
              (set-window-buffer (split-window window nil 'right) (cadr buffers)))))
        (message "%s: %d of %d rows only in %s, %d of %d rows only in %s%s"
                 (if (and (zerop left-rows) (zerop right-rows))
                     "The results are the same"
                   "Compared results")
                 left-rows from-rows from-label right-rows to-rows to-label
                 (if (and (> left-rows 0) (= left-rows from-rows) (= right-rows to-rows))
                     ", no rows in common"
                   ""))))))

;;; Query performance

(defun codeql--evaluator-log-summary-path (log-path)
  "Return where the summary of the evaluator log at LOG-PATH is kept."
  (concat (file-name-sans-extension log-path) ".summary.jsonl"))

(defun codeql--evaluator-log-summary-args (log-path)
  "Return the CLI arguments summarizing the evaluator log at LOG-PATH."
  (list "generate" "log-summary" "--format=predicates" "--minify-output"
        "--" (codeql--tramp-unwrap log-path)
        (codeql--tramp-unwrap (codeql--evaluator-log-summary-path log-path))))

(defun codeql--read-evaluator-log-summary (summary-path)
  "Return the predicate events of the evaluator log summary at SUMMARY-PATH."
  (with-temp-buffer
    (insert-file-contents summary-path)
    (goto-char (point-min))
    (let (events)
      (while (progn (skip-chars-forward " \t\r\n") (not (eobp)))
        (let ((event (json-parse-buffer :object-type 'plist :null-object nil)))
          (when (plist-get event :predicateName)
            (push event events))))
      (nreverse events))))

(defun codeql--evaluator-log-summary (log-path)
  "Return the predicate events of the evaluator log at LOG-PATH.

The log is summarized by `codeql generate log-summary', and the summary is
kept next to the log for later use.  Each event is a plist."
  (let ((summary-path (codeql--evaluator-log-summary-path log-path)))
    (unless (file-exists-p summary-path)
      (message "Summarizing the evaluator log ...")
      (unless (codeql--cli-command-to-string (codeql--evaluator-log-summary-args log-path))
        (user-error "Could not summarize the evaluator log %s" log-path)))
    (codeql--read-evaluator-log-summary summary-path)))

(defun codeql--evaluator-log-summary-async (log-path callback)
  "Call CALLBACK with the predicate events of the evaluator log at LOG-PATH.

Like `codeql--evaluator-log-summary', without blocking.  CALLBACK gets
nil when the log can't be summarized."
  (let ((summary-path (codeql--evaluator-log-summary-path log-path)))
    (if (file-exists-p summary-path)
        (funcall callback (codeql--read-evaluator-log-summary summary-path))
      (codeql--cli-command-async
       (codeql--evaluator-log-summary-args log-path)
       (lambda (output)
         (funcall callback (and output (file-exists-p summary-path)
                                (codeql--read-evaluator-log-summary summary-path))))))))

(defun codeql--performance-history-entries ()
  "Return the query history keys of runs with an evaluator log, newest first."
  (when codeql--completed-query-history
    (let (entries)
      (maphash (lambda (key data)
                 (when (plist-get data :log-path)
                   (push (cons (date-to-time (plist-get data :timestamp)) key) entries)))
               codeql--completed-query-history)
      (mapcar #'cdr (sort entries (lambda (a b) (time-less-p (car b) (car a))))))))

(defun codeql--no-performance-entries-message (&optional exclude)
  "Say why the query history has no run with an evaluator log, but EXCLUDE.
And what to do about it."
  (cond (exclude
         "No other run in the history has an evaluator log to compare with: run the query again")
        ((not codeql-evaluator-log)
         "No run in the history has an evaluator log: turn on `codeql-evaluator-log', then run the query")
        ((or (null codeql--completed-query-history)
             (zerop (hash-table-count codeql--completed-query-history)))
         (substitute-command-keys
          "No query has run in this buffer yet: \\[codeql-query-server-run-query] runs it"))
        (t
         "No run in the history has an evaluator log; only query-server2 writes them")))

(defun codeql--read-performance-history-entry (prompt &optional exclude)
  "Read a query history key with an evaluator log with PROMPT, other than EXCLUDE."
  (let ((keys (remove exclude (codeql--performance-history-entries))))
    (unless keys
      (user-error "%s" (codeql--no-performance-entries-message exclude)))
    (completing-read prompt keys nil t nil nil (car keys))))

(defun codeql--performance-computed-events (events)
  "Return the EVENTS of predicates that were computed, the slowest first."
  (seq-sort-by (lambda (event) (plist-get event :millis)) #'>
               (seq-filter (lambda (event) (plist-get event :millis)) events)))

(defun codeql--performance-predicate-cell (name)
  "Return the predicate NAME as the text of an org table cell."
  (codeql--escape-org-description (codeql--org-table-cell name)))

(defun codeql--performance-cell-predicate (cell)
  "Return the predicate name shown in the org table CELL."
  (replace-regexp-in-string "\u200b" "" cell t t))

(defun codeql--performance-predicate-link (event)
  "Return an org link to the definition of the predicate of EVENT, or its name."
  (let ((name (codeql--performance-predicate-cell (plist-get event :predicateName)))
        (position (plist-get event :position)))
    (if (and position (string-match "\\`\\(.*\\):\\([0-9]+\\),[0-9]+-[0-9]+,[0-9]+\\'" position))
        (format "[[file:%s::%s][%s]]"
                (codeql--tramp-wrap (match-string 1 position))
                (match-string 2 position)
                name)
      name)))

(defun codeql--performance-strategy (event)
  "Return a short name for the evaluation strategy of EVENT."
  (pcase (plist-get event :evaluationStrategy)
    ("COMPUTE_SIMPLE" "simple")
    ("COMPUTE_RECURSIVE" "recursive")
    ("COMPUTED_EXTENSIONAL" "extensional")
    (strategy (downcase (or strategy "?")))))

(defvar-local codeql--performance-events nil
  "The predicate events of the evaluator log shown in a query performance buffer.")

(defvar codeql-performance-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-a") #'codeql-performance-show-ra)
    map)
  "Keymap for `codeql-performance-mode'.")

(define-minor-mode codeql-performance-mode
  "Minor mode for query performance buffers.

\\{codeql-performance-mode-map}"
  :lighter " CodeQL-Perf"
  :keymap codeql-performance-mode-map)

(defun codeql--performance-buffer (name events)
  "Return a new org buffer NAME for the evaluator log EVENTS."
  (let ((buffer (generate-new-buffer name)))
    (with-current-buffer buffer
      (org-mode)
      (codeql-performance-mode 1)
      (setq codeql--performance-events events))
    buffer))

(defun codeql--performance-insert-table (header rows)
  "Insert an org table with HEADER and ROWS, both lists of org cell strings."
  (insert (codeql--org-table rows header)))

(defun codeql-query-performance (entry)
  "Show where the time of the query run ENTRY of the query history went.

The evaluator log of the run is summarized, and the predicates that were
computed are listed in an org table, the slowest first.  Each predicate
links to its definition, and `codeql-performance-show-ra' shows the
relational algebra it was evaluated with.  Sort the table with
`org-table-sort-lines'.

Interactively, prompt for a run, defaulting to the most recent one."
  (interactive
   (progn
     (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
     (list (codeql--read-performance-history-entry "Query performance of: "))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let* ((data (or (gethash entry codeql--completed-query-history)
                   (user-error "Unknown query history entry")))
         (log-path (or (plist-get data :log-path)
                       (user-error "%s has no evaluator log" entry)))
         (events (codeql--evaluator-log-summary log-path))
         (computed (codeql--performance-computed-events events))
         (shown (seq-take computed codeql-performance-max-predicates))
         (buffer (codeql--performance-buffer
                  (format "* codeql-performance:%s *"
                          (file-name-nondirectory (plist-get data :query-path)))
                  events)))
    (with-current-buffer buffer
      (insert (format "#+TITLE: Query performance of %s\n\n" entry))
      (insert (format "Evaluation time: %s ms in %d computed predicates (%d cache hits, %d empty)\n"
                      (apply #'+ (mapcar (lambda (event) (plist-get event :millis)) computed))
                      (length computed)
                      (seq-count (lambda (event)
                                   (equal (plist-get event :evaluationStrategy) "CACHE_HIT"))
                                 events)
                      (seq-count (lambda (event)
                                   (equal (plist-get event :evaluationStrategy) "SENTINEL_EMPTY"))
                                 events)))
      (when (< (length shown) (length computed))
        (insert (format "Showing the %d slowest predicates.\n" (length shown))))
      (insert "\n")
      (codeql--performance-insert-table
       '("Time (ms)" "Tuples" "Iterations" "Strategy" "Predicate")
       (mapcar (lambda (event)
                 (list (number-to-string (plist-get event :millis))
                       (number-to-string (or (plist-get event :resultSize) 0))
                       (number-to-string (max 1 (length (plist-get event :deltaSizes))))
                       (codeql--performance-strategy event)
                       (codeql--performance-predicate-link event)))
               shown))
      (goto-char (point-min))
      (set-buffer-modified-p nil))
    (switch-to-buffer-other-window buffer)))

(defun codeql--performance-predicate-at-point ()
  "Return the name of the predicate in the table row at point, if any."
  (codeql--require-org)
  (when (org-at-table-p)
    (let ((cell (car (last (split-string
                            (buffer-substring-no-properties (line-beginning-position)
                                                            (line-end-position))
                            "|" t "[ \t]+")))))
      (if (and cell (string-match "\\`\\[\\[.*\\]\\[\\(.*\\)\\]\\]\\'" cell))
          (match-string 1 cell)
        cell))))

(defun codeql-performance-show-ra (name &optional step)
  "Show the relational algebra that the predicate NAME was evaluated with.

At the line STEP of it, if given.  Interactively, NAME is the predicate
in the table row at point."
  (interactive
   (list (let ((at-point (codeql--performance-predicate-at-point))
               (names (delete-dups
                       (mapcar (lambda (event) (plist-get event :predicateName))
                               (seq-filter (lambda (event) (plist-get event :ra))
                                           codeql--performance-events)))))
           (if (and at-point (member (codeql--performance-cell-predicate at-point) names))
               (codeql--performance-cell-predicate at-point)
             (completing-read "Show the RA of: " names nil t)))))
  (let ((events (seq-filter (lambda (event)
                              (and (equal (plist-get event :predicateName) name)
                                   (plist-get event :ra)))
                            codeql--performance-events)))
    (unless events
      (user-error "No relational algebra for %s" name))
    (with-current-buffer (get-buffer-create "*codeql-performance-ra*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (dolist (event events)
          (insert (format "%s\n  %s, %s ms, %s tuples%s\n"
                          name
                          (codeql--performance-strategy event)
                          (or (plist-get event :millis) "?")
                          (or (plist-get event :resultSize) "?")
                          (if-let ((deltas (plist-get event :deltaSizes)))
                              (format ", %d iterations with deltas %s"
                                      (length deltas)
                                      (mapconcat #'number-to-string deltas " "))
                            "")))
          (let ((ra (plist-get event :ra))
                (runs (plist-get event :pipelineRuns)))
            (while ra
              (let* ((pipeline (substring (symbol-name (car ra)) 1))
                     (counts (seq-some (lambda (run)
                                         (and (equal (plist-get run :raReference) pipeline)
                                              (plist-get run :counts)))
                                       runs)))
                (insert (format "\n  pipeline %s%s:\n" pipeline
                                (if counts
                                    (format " (tuple counts per step: %s)"
                                            (mapconcat #'number-to-string counts " "))
                                  "")))
                (seq-doseq (line (cadr ra))
                  (insert line "\n")))
              (setq ra (cddr ra))))
          (insert "\n")))
      (goto-char (point-min))
      (when (and step (search-forward (concat "\n" step "\n") nil t))
        (forward-line -1))
      (special-mode)
      (let ((pos (point)))
        (set-window-point (display-buffer (current-buffer)) pos)))))

(defun codeql--performance-millis-by-predicate (events)
  "Return a hash table of the total time and tuples of each predicate in EVENTS."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (event events)
      (when-let ((millis (plist-get event :millis)))
        (let ((entry (gethash (plist-get event :predicateName) table (cons 0 0))))
          (puthash (plist-get event :predicateName)
                   (cons (+ (car entry) millis)
                         (+ (cdr entry) (or (plist-get event :resultSize) 0)))
                   table))))
    table))

(defun codeql-query-performance-compare (from to)
  "Compare where the time of the query runs FROM and TO went.

The computed predicates of both runs are matched by name and listed in an
org table, the largest difference in time first.

Interactively, prompt for FROM and then for TO."
  (interactive
   (progn
     (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
     (let ((from (codeql--read-performance-history-entry "Compare query performance of: ")))
       (list from (codeql--read-performance-history-entry
                   (format "Compare %s with: " from) from)))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (let* ((from-data (or (gethash from codeql--completed-query-history)
                        (user-error "Unknown query history entry")))
         (to-data (or (gethash to codeql--completed-query-history)
                      (user-error "Unknown query history entry")))
         (from-events (codeql--evaluator-log-summary
                       (or (plist-get from-data :log-path)
                           (user-error "%s has no evaluator log" from))))
         (to-events (codeql--evaluator-log-summary
                     (or (plist-get to-data :log-path)
                         (user-error "%s has no evaluator log" to))))
         (from-table (codeql--performance-millis-by-predicate from-events))
         (to-table (codeql--performance-millis-by-predicate to-events))
         (names (delete-dups (append (hash-table-keys from-table) (hash-table-keys to-table))))
         (rows (mapcar (lambda (name)
                         (let ((a (gethash name from-table))
                               (b (gethash name to-table)))
                           (list name a b (- (if b (car b) 0) (if a (car a) 0)))))
                       names))
         (rows (seq-sort-by (lambda (row) (abs (nth 3 row))) #'> rows))
         (total (lambda (table)
                  (let ((sum 0))
                    (maphash (lambda (_ entry) (setq sum (+ sum (car entry)))) table)
                    sum)))
         (buffer (codeql--performance-buffer
                  (format "* codeql-performance-compare:%s *"
                          (file-name-nondirectory (plist-get to-data :query-path)))
                  (append from-events to-events))))
    (with-current-buffer buffer
      (insert (format "#+TITLE: Query performance of %s compared with %s\n\n" to from))
      (insert (format "Evaluation time: %s ms in %d computed predicates, compared with %s ms in %d\n"
                      (funcall total to-table) (hash-table-count to-table)
                      (funcall total from-table) (hash-table-count from-table)))
      (when (> (length rows) codeql-performance-max-predicates)
        (insert (format "Showing the %d largest differences.\n" codeql-performance-max-predicates)))
      (insert "\n")
      (codeql--performance-insert-table
       '("Delta (ms)" "Before (ms)" "After (ms)" "Tuples before" "Tuples after" "Predicate")
       (mapcar (lambda (row)
                 (cl-destructuring-bind (name a b delta) row
                   (list (format "%+d" delta)
                         (if a (number-to-string (car a)) "-")
                         (if b (number-to-string (car b)) "-")
                         (if a (number-to-string (cdr a)) "-")
                         (if b (number-to-string (cdr b)) "-")
                         (codeql--performance-predicate-cell name))))
               (seq-take rows codeql-performance-max-predicates)))
      (goto-char (point-min))
      (set-buffer-modified-p nil))
    (switch-to-buffer-other-window buffer)))

;;; Hotspots: the steps blowing up

(defcustom codeql-performance-blowup 50
  "How many times as many tuples as its relation reads or makes a step blows up at.

Like the warnings of bad join orders of VS Code.  See
`codeql-query-hotspots' and the costs of `codeql-xray'."
  :type 'number
  :group 'emacs-codeql)

(defun codeql--performance-milliseconds (ms)
  "Return the duration of MS milliseconds as text."
  (cond ((< ms 1) "<1 ms")
        ((>= ms 1000) (format "%.1f s" (/ ms 1000.0)))
        (t (format "%d ms" (truncate ms)))))

(defun codeql--performance-count (n)
  "Return N in at most four characters, like \"2.8k\" or \"13M\"."
  (or (cl-loop for (unit . suffix) in '((1e9 . "G") (1e6 . "M") (1e3 . "k"))
               when (>= n unit)
               return (let ((x (/ n unit)))
                        (if (< x 9.95)
                            (format "%.1f%s" x suffix)
                          (format "%d%s" (floor (+ x 0.5)) suffix))))
      (number-to-string n)))

(defun codeql--performance-times (b)
  "Return a blowup of B times as text, like \"×2.5\" or \"×812\"."
  (if (< b 9.95)
      (format "×%.1f" b)
    (concat "×" (codeql--performance-count (floor (+ b 0.5))))))

(defun codeql--performance-sizes (events)
  "Return the rows of each relation of EVENTS, by RA hash."
  (let ((sizes (make-hash-table :test #'equal)))
    (seq-doseq (event events)
      (when-let* ((hash (plist-get event :raHash)))
        (puthash hash (if (equal (plist-get event :evaluationStrategy) "SENTINEL_EMPTY")
                          0
                        (or (plist-get event :resultSize) 0))
                 sizes)))
    sizes))

(defun codeql--performance-scale (event sizes)
  "Return the rows of the largest relation EVENT reads, or its own if larger.

Or nil if it reads none with rows, SIZES being those of each relation by
RA hash: a step making many times as many tuples blows up."
  (let ((input 0)
        (deps (plist-get event :dependencies)))
    (while deps
      (setq input (max input (gethash (cadr deps) sizes 0))
            deps (cddr deps)))
    (and (> input 0) (max input (or (plist-get event :resultSize) 0)))))

(defun codeql--performance-step-counts (event)
  "Return the tuples of each step of each pipeline of EVENT.

As a hash table by the reference of the pipeline of hash tables by the
0-based index of the step, summed over the iterations of a recursive
one.  The counts skip the return lines, -1 being no count."
  (let ((sums (make-hash-table :test #'equal)))
    (seq-doseq (run (plist-get event :pipelineRuns))
      (let ((sum (or (gethash (plist-get run :raReference) sums)
                     (puthash (plist-get run :raReference)
                              (make-hash-table :test #'eql) sums)))
            (i 0))
        (seq-doseq (n (plist-get run :counts))
          (when (and (numberp n) (>= n 0))
            (puthash i (+ n (gethash i sum 0)) sum))
          (cl-incf i))))
    sums))

(defun codeql--performance-pipelines (event)
  "Return the pipelines of EVENT, as conses of their references and lines, sorted."
  (let ((ra (plist-get event :ra))
        refs)
    (while ra
      (push (cons (substring (symbol-name (car ra)) 1) (cadr ra)) refs)
      (setq ra (cddr ra)))
    (sort refs (lambda (a b) (string< (car a) (car b))))))

(defun codeql--performance-return-p (line)
  "Return non-nil if LINE is the return of an RA pipeline."
  (string-match-p "\\`[ \t]*return" line))

(defun codeql--performance-step-line (event ref i)
  "Return the line of the 0-based I-th counted step of the pipeline REF of EVENT."
  (let ((n -1))
    (seq-some (lambda (line)
                (unless (codeql--performance-return-p line)
                  (cl-incf n)
                  (and (= n i) line)))
              (cdr (assoc ref (codeql--performance-pipelines event))))))

(defun codeql--performance-stable (name)
  "Return the relation NAME without the hashes a compile gives it.

To tell it in the runs of another compile of the query."
  (replace-regexp-in-string
   "#[[:xdigit:]]\\{8\\}\\'" ""
   (replace-regexp-in-string "#[[:xdigit:]]\\{8\\}#" "#" name t t)
   t t))

(cl-defstruct (codeql--hotspot (:constructor codeql--hotspot-create)
                               (:copier nil))
  "The relation NAME, KEY without hashes, as evaluated in a query run.

EVENT is its evaluation with the step making the most tuples, its PEAK,
the line STEP of the pipeline REF; BLOWUP is how many times as many tuples
as the relation reads or makes that is.  MILLIS and ROWS are summed over
its evaluations.  BEFORE is the same relation in the run before, of which
it is GONE when this run didn't compute it, CACHED when it read it from
the cache."
  name key event (millis 0) (rows 0) peak blowup ref step before gone cached)

(defun codeql--performance-cached (events)
  "Return the keys of the relations EVENTS read from the cache, as a hash table."
  (let ((cached (make-hash-table :test #'equal)))
    (seq-doseq (event events)
      (when (and (plist-get event :predicateName)
                 (member (plist-get event :evaluationStrategy) '("CACHE_HIT" "CACHACA")))
        (puthash (codeql--performance-stable (plist-get event :predicateName)) t cached)))
    cached))

(defun codeql--performance-blowups (events)
  "Return the hotspots of the relations computed in EVENTS, see `codeql--hotspot'.

After the join order metric of VS Code."
  (let ((sizes (codeql--performance-sizes events))
        (by (make-hash-table :test #'equal))
        rows)
    (seq-doseq (event events)
      (let ((name (plist-get event :predicateName)))
        (when (and name
                   (or (plist-get event :millis) (plist-get event :pipelineRuns))
                   (not (equal (plist-get event :evaluationStrategy) "SENTINEL_EMPTY")))
          (let* ((key (codeql--performance-stable name))
                 (row (or (gethash key by)
                          (let ((row (codeql--hotspot-create :name name :key key :event event)))
                            (push row rows)
                            (puthash key row by))))
                 (scale (codeql--performance-scale event sizes))
                 (sums (codeql--performance-step-counts event)))
            (cl-incf (codeql--hotspot-millis row) (or (plist-get event :millis) 0))
            (cl-incf (codeql--hotspot-rows row) (or (plist-get event :resultSize) 0))
            (dolist (ref (sort (hash-table-keys sums) #'string<))
              (let ((sum (gethash ref sums)))
                (dolist (i (sort (hash-table-keys sum) #'<))
                  (let* ((n (gethash i sum))
                         (blowup (and scale (/ (float n) scale))))
                    (when (or (> (or blowup -1) (or (codeql--hotspot-blowup row) -1))
                              (and (equal blowup (codeql--hotspot-blowup row))
                                   (> n (or (codeql--hotspot-peak row) -1))))
                      (setf (codeql--hotspot-peak row) n
                            (codeql--hotspot-blowup row) blowup
                            (codeql--hotspot-event row) event
                            (codeql--hotspot-ref row) ref
                            (codeql--hotspot-step row)
                            (codeql--performance-step-line event ref i)))))))))))
    (nreverse rows)))

(defun codeql--performance-against (rows before &optional cached)
  "Return the hotspots ROWS told the same relations in the run BEFORE.

With the relations of BEFORE this run didn't evaluate, `gone', after
them, `cached' when they are in the hash table CACHED."
  (let ((old (make-hash-table :test #'equal))
        (seen (make-hash-table :test #'equal))
        gone)
    (dolist (row before)
      (puthash (codeql--hotspot-key row) row old))
    (dolist (row rows)
      (setf (codeql--hotspot-before row) (gethash (codeql--hotspot-key row) old))
      (puthash (codeql--hotspot-key row) t seen))
    (dolist (row before)
      (unless (gethash (codeql--hotspot-key row) seen)
        (push (codeql--hotspot-create
               :name (codeql--hotspot-name row) :key (codeql--hotspot-key row)
               :event (codeql--hotspot-event row) :before row :gone t
               :millis nil :rows nil
               :cached (and cached (gethash (codeql--hotspot-key row) cached)))
              gone)))
    (append rows (nreverse gone))))

(defun codeql--performance-sort-key (row by)
  "Return what the hotspot ROW sorts BY, two numbers, the larger first."
  (let ((before (codeql--hotspot-before row)))
    (pcase by
      ('blowup (list (or (codeql--hotspot-blowup row)
                         (and before (codeql--hotspot-blowup before))
                         -1)
                     (or (codeql--hotspot-millis row) 0)))
      ('time (list (or (codeql--hotspot-millis row)
                       (and before (codeql--hotspot-millis before))
                       0)
                   (or (codeql--hotspot-blowup row) -1)))
      ('change (list (abs (- (or (codeql--hotspot-millis row) 0)
                             (or (and before (codeql--hotspot-millis before)) 0)))
                     (or (codeql--hotspot-blowup row) -1))))))

(defun codeql--performance-sort (rows by)
  "Return the hotspots ROWS sorted by the largest `blowup', `time' or `change'.

The relations not evaluated come last, but by the change in time."
  (sort rows
        (lambda (a b)
          (if (and (not (eq by 'change))
                   (not (eq (codeql--hotspot-gone a) (codeql--hotspot-gone b))))
              (not (codeql--hotspot-gone a))
            (let ((ka (codeql--performance-sort-key a by))
                  (kb (codeql--performance-sort-key b by)))
              (cond ((/= (car ka) (car kb)) (> (car ka) (car kb)))
                    ((/= (cadr ka) (cadr kb)) (> (cadr ka) (cadr kb)))
                    (t (string< (codeql--hotspot-name a) (codeql--hotspot-name b)))))))))

(defun codeql--query-runs (src)
  "Return the runs of the whole query of buffer SRC with an evaluator log.

As its query history entries, the newest first."
  (let ((path (buffer-file-name src))
        runs)
    (when-let* ((history (and path (buffer-local-value 'codeql--completed-query-history src))))
      (maphash (lambda (_ entry)
                 (when (and (not (plist-get entry :quick-eval))
                            (plist-get entry :log-path)
                            (plist-get entry :query-path)
                            (equal (expand-file-name (plist-get entry :query-path))
                                   (expand-file-name path)))
                   (push entry runs)))
               history))
    ;; the history keeps the order of the runs, the same second or not
    (setq runs (nreverse runs))
    (reverse (sort runs (lambda (a b)
                          (time-less-p (date-to-time (plist-get a :timestamp))
                                       (date-to-time (plist-get b :timestamp))))))))

(defun codeql--same-run-p (a b)
  "Return non-nil if the query runs A and B are the same, by their logs."
  (and a b (plist-get a :log-path)
       (equal (plist-get a :log-path) (plist-get b :log-path))))

(defvar codeql--performance-baseline nil
  "The query run pinned for the later runs of its query to compare with.")

(defvar codeql-performance-baseline-functions nil
  "Functions called with the query run pinned or unpinned as the baseline.")

(defun codeql--performance-baseline-p (entry)
  "Return non-nil if the query run ENTRY is the pinned baseline."
  (codeql--same-run-p codeql--performance-baseline entry))

(defun codeql-performance-pin (entry)
  "Pin the query run ENTRY as the baseline of its query, or unpin it.

The later runs of the query compare with the baseline rather than with
the run before them."
  (if (codeql--performance-baseline-p entry)
      (progn
        (setq codeql--performance-baseline nil)
        (message "Unpinned the baseline: runs compare with the one before again"))
    (setq codeql--performance-baseline entry)
    (message "Pinned the run of %s at %s as the baseline to compare with"
             (file-name-nondirectory (plist-get entry :query-path))
             (codeql--hotspots-clock entry)))
  (run-hook-with-args 'codeql-performance-baseline-functions entry))

(defun codeql--previous-run (src entry)
  "Return the run the run ENTRY of the query of buffer SRC compares with.

The pinned baseline of the query, or else the run of it before ENTRY,
with an evaluator log."
  (let ((runs (codeql--query-runs src))
        (baseline codeql--performance-baseline))
    (if (and baseline
             (buffer-file-name src)
             (plist-get baseline :query-path)
             (equal (expand-file-name (plist-get baseline :query-path))
                    (expand-file-name (buffer-file-name src)))
             (not (codeql--same-run-p baseline entry))
             (file-exists-p (plist-get baseline :log-path)))
        baseline
      (when-let* ((at (seq-position runs entry #'codeql--same-run-p)))
        (setq runs (nthcdr (1+ at) runs)))
      (seq-find (lambda (run) (not (codeql--same-run-p run entry))) runs))))

(defface codeql-hotspots-blowup
  '((t :inherit warning))
  "A blowup worth telling in the hotspots of a query run, and in the x-ray."
  :group 'emacs-codeql)

(defface codeql-hotspots-faster
  '((t :inherit success))
  "The time of a relation faster than in the run before."
  :group 'emacs-codeql)

(defface codeql-hotspots-slower
  '((t :inherit error))
  "The time of a relation slower than in the run before."
  :group 'emacs-codeql)

(defvar-local codeql--hotspots nil
  "The plist of the hotspots shown in this buffer.

Its :rows, the :by they are sorted by, the run :entry and the run :before,
their :events and :before-events, and the :src buffer of the query.")

(defvar codeql-hotspots-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'codeql-hotspots-visit)
    (define-key map (kbd "r") #'codeql-hotspots-show-step)
    (define-key map (kbd "s") #'codeql-hotspots-sort)
    (define-key map (kbd "b") #'codeql-hotspots-pin)
    map)
  "Keymap for `codeql-hotspots-mode'.")

(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) codeql-hotspots-mode-map
                    (kbd "RET") #'codeql-hotspots-visit
                    "r" #'codeql-hotspots-show-step
                    "s" #'codeql-hotspots-sort
                    "b" #'codeql-hotspots-pin
                    "q" #'quit-window))

(define-derived-mode codeql-hotspots-mode tabulated-list-mode "CodeQL-Hotspots"
  "Major mode for the relations of a query run by how their tuples blow up.

\\{codeql-hotspots-mode-map}"
  (setq-local revert-buffer-function (lambda (&rest _) (codeql--hotspots-render))))

(defun codeql--hotspot-cells (row before)
  "Return the cells of the hotspot ROW, with those of the run BEFORE if any."
  (let* ((threshold codeql-performance-blowup)
         (blowup-face (lambda (b) (and b (>= b threshold) 'codeql-hotspots-blowup)))
         (cell (lambda (text &optional face) (if face (propertize text 'face face) text)))
         cells)
    (if (codeql--hotspot-gone row)
        (setq cells (list (funcall cell (if (codeql--hotspot-cached row) "cached" "gone")
                                   'font-lock-comment-face)
                          "" "" ""))
      (let* ((millis (codeql--hotspot-millis row))
             (was (and (codeql--hotspot-before row)
                       (codeql--hotspot-millis (codeql--hotspot-before row))))
             (face (and was (>= (abs (- millis was)) 5)
                        (cond ((< millis (* was 0.8)) 'codeql-hotspots-faster)
                              ((> millis (* was 1.25)) 'codeql-hotspots-slower)))))
        (setq cells (list (funcall cell (if (codeql--hotspot-blowup row)
                                            (codeql--performance-times (codeql--hotspot-blowup row))
                                          "-")
                                   (funcall blowup-face (codeql--hotspot-blowup row)))
                          (if (codeql--hotspot-peak row)
                              (codeql--performance-count (codeql--hotspot-peak row))
                            "-")
                          (codeql--performance-count (codeql--hotspot-rows row))
                          (funcall cell (codeql--performance-milliseconds millis) face)))))
    (when before
      (let ((b (codeql--hotspot-before row))
            (bar (propertize "│" 'face 'font-lock-comment-face)))
        (setq cells
              (append cells
                      (list bar)
                      (if b
                          (list (funcall cell (if (codeql--hotspot-blowup b)
                                                  (codeql--performance-times (codeql--hotspot-blowup b))
                                                "-")
                                         (or (funcall blowup-face (codeql--hotspot-blowup b))
                                             'font-lock-comment-face))
                                (funcall cell (if (codeql--hotspot-peak b)
                                                  (codeql--performance-count (codeql--hotspot-peak b))
                                                "-")
                                         'font-lock-comment-face)
                                (funcall cell (codeql--performance-milliseconds
                                               (codeql--hotspot-millis b))
                                         'font-lock-comment-face))
                        (list (funcall cell "new" 'font-lock-comment-face) "" ""))
                      (list bar)))))
    (vconcat cells (list (codeql--hotspot-name row)))))

(defun codeql--hotspots-total (events)
  "Return the milliseconds of the EVENTS of a run."
  (let ((sum 0))
    (seq-doseq (event events)
      (setq sum (+ sum (or (plist-get event :millis) 0))))
    sum))

(defun codeql--hotspots-clock (entry)
  "Return the time of day of the query run ENTRY, and whether it was cold."
  (concat (if-let* ((timestamp (plist-get entry :timestamp)))
              (format-time-string "%H:%M:%S" (date-to-time timestamp))
            "?")
          ;; a run with an empty cache, its times comparable with another's
          (if (plist-get entry :cold) " cold" "")))

(defun codeql--hotspots-render ()
  "Show the hotspots of this buffer, sorted as they are to be."
  (let* ((data codeql--hotspots)
         (rows (codeql--performance-sort (plist-get data :rows) (plist-get data :by)))
         (before (plist-get data :before-events))
         (events (plist-get data :events))
         (threshold codeql-performance-blowup)
         (right (lambda (name width) (list name width nil :right-align t :pad-right 2)))
         (shown (seq-take rows codeql-performance-max-predicates)))
    (setq codeql--hotspots (plist-put data :rows rows))
    (setq tabulated-list-format
          (vconcat (list (funcall right "Blowup" 7) (funcall right "Peak" 6)
                         (funcall right "Rows" 6) (funcall right "Time" 8))
                   (when before
                     (list (list "│" 1 nil :pad-right 1)
                           (funcall right "Before" 7) (funcall right "Peak" 6)
                           (funcall right "Time" 8)
                           (list "│" 1 nil :pad-right 1)))
                   (list (list "Relation" 0 nil)))
          tabulated-list-sort-key nil
          tabulated-list-entries
          (mapcar (lambda (row) (list row (codeql--hotspot-cells row before))) shown))
    (tabulated-list-init-header)
    (tabulated-list-print t)
    (let ((inhibit-read-only t)
          (entry (plist-get data :entry))
          (computed (seq-count (lambda (row) (not (codeql--hotspot-gone row))) rows))
          (cached (seq-count #'codeql--hotspot-cached rows)))
      (save-excursion
        (goto-char (point-min))
        (insert
         (format "Hotspots of %s at %s: %d of %d blow up %s or more, in %s"
                 (file-name-nondirectory (plist-get entry :query-path))
                 (codeql--hotspots-clock entry)
                 (seq-count (lambda (row) (and (codeql--hotspot-blowup row)
                                               (>= (codeql--hotspot-blowup row) threshold)))
                            rows)
                 computed
                 (codeql--performance-times threshold)
                 (codeql--performance-milliseconds (codeql--hotspots-total events)))
         (if before
             (concat (format ", %s at %s%s"
                             (codeql--performance-milliseconds (codeql--hotspots-total before))
                             (codeql--hotspots-clock (plist-get data :before))
                             (if (codeql--performance-baseline-p (plist-get data :before))
                                 " (baseline)"
                               ""))
                     ;; what it computed before, it reads now
                     (if (> cached 0)
                         (concat (format ", which computed %d read from the cache now" cached)
                                 (if (and (plist-get entry :cold)
                                          (plist-get (plist-get data :before) :cold))
                                     ""
                                   ;; with the keys of the query buffer
                                   (with-current-buffer (if (buffer-live-p (plist-get data :src))
                                                            (plist-get data :src)
                                                          (current-buffer))
                                     (substitute-command-keys
                                      " (\\[codeql-query-server-run-query-cold] for comparable times)"))))
                       ""))
           "")
         (format "  (sorted by %s)\n" (plist-get data :by)))
        (when (> (length rows) (length shown))
          (goto-char (point-max))
          (insert (format "... %d more relations\n" (- (length rows) (length shown)))))))))

(defun codeql-query-hotspots (&optional entry before)
  "Show the relations of the query run ENTRY by how their tuples blow up.

The blowup of a relation is the most tuples a step of it made, its peak,
over the larger of the rows of the largest relation it reads and its own,
like the warnings of bad join orders of VS Code, which those of
`codeql-performance-blowup' times or more get.  Beside them, the same
relations, hashes aside, in the run BEFORE, the run of the query before
ENTRY by default, with the times faster or slower than before.

Interactively, or without ENTRY, the last run of the query of the buffer,
or of its x-ray.  See `codeql-hotspots-mode'."
  (interactive)
  (let* ((xray (and (boundp 'codeql-xray--state) codeql-xray--state))
         (src (if xray (codeql-xray-src xray) (current-buffer)))
         (entry (or entry
                    (and xray
                         (not (codeql--query-runs src))
                         (not (with-current-buffer src (codeql--performance-history-entries)))
                         (user-error "No run of %s yet: %s runs it"
                                     (buffer-name src)
                                     (codeql-xray--command-key #'codeql-xray-run-query)))
                    (car (codeql--query-runs src))
                    (with-current-buffer src
                      (gethash (codeql--read-performance-history-entry "Hotspots of: ")
                               codeql--completed-query-history))))
         (before (if (eq before 'none) nil (or before (codeql--previous-run src entry))))
         (events (with-current-buffer src
                   (codeql--evaluator-log-summary (plist-get entry :log-path))))
         (before-events (and before
                             (with-current-buffer src
                               (codeql--evaluator-log-summary (plist-get before :log-path)))))
         (rows (codeql--performance-blowups events))
         (buffer (get-buffer-create
                  (format "*codeql-hotspots:%s*"
                          (file-name-nondirectory (plist-get entry :query-path))))))
    (when before-events
      (setq rows (codeql--performance-against rows (codeql--performance-blowups before-events)
                                              (codeql--performance-cached events))))
    (with-current-buffer buffer
      (codeql-hotspots-mode)
      (setq codeql--performance-events events
            codeql--hotspots (list :rows rows :by 'blowup :entry entry :before before
                                   :events events :before-events before-events :src src))
      (codeql--hotspots-render)
      (goto-char (point-min))
      (forward-line 1))
    (pop-to-buffer buffer)
    buffer))

(defun codeql-hotspots-pin ()
  "Pin the run of these hotspots as the baseline the later runs compare with.

Or unpin it."
  (interactive)
  (codeql-performance-pin (plist-get codeql--hotspots :entry)))

(defun codeql-hotspots-sort ()
  "Sort the hotspots by blowup, time, or change in time since the run before."
  (interactive)
  (let* ((order (if (plist-get codeql--hotspots :before-events)
                    '(blowup time change)
                  '(blowup time)))
         (by (plist-get codeql--hotspots :by))
         (next (or (cadr (memq by order)) (car order))))
    (setq codeql--hotspots (plist-put codeql--hotspots :by next))
    (codeql--hotspots-render)
    (message "Sorted by %s" next)))

(defun codeql--hotspot-at-point ()
  "Return the hotspot at point."
  (or (tabulated-list-get-id)
      (user-error "No relation here")))

(defun codeql-hotspots-visit ()
  "Go to the QL of the relation at point, in a window showing its file if any."
  (interactive)
  (let* ((row (codeql--hotspot-at-point))
         (position (plist-get (codeql--hotspot-event row) :position)))
    (unless (and position
                 (string-match "\\`\\(.*\\):\\([0-9]+\\),[0-9]+-[0-9]+,[0-9]+\\'" position))
      (user-error "No source position for %s" (codeql--hotspot-name row)))
    (let* ((file (codeql--tramp-wrap (match-string 1 position)))
           (line (string-to-number (match-string 2 position)))
           (win (seq-find (lambda (w)
                            (when-let* ((name (buffer-file-name (window-buffer w))))
                              (equal (expand-file-name name) (expand-file-name file))))
                          (window-list nil 'no-minibuf))))
      (if win
          (select-window win)
        (switch-to-buffer-other-window (find-file-noselect file)))
      (goto-char (point-min))
      (forward-line (1- line)))))

(defun codeql-hotspots-show-step ()
  "Go to the step of the relation at point making the most tuples.

In the RA of the x-ray of the query, or else in the RA it was evaluated
with."
  (interactive)
  (let* ((row (codeql--hotspot-at-point))
         (name (plist-get (codeql--hotspot-event row) :predicateName))
         (step (codeql--hotspot-step row))
         (query (plist-get (plist-get codeql--hotspots :entry) :query-path)))
    (unless (codeql-xray-reveal query name step)
      (codeql-performance-show-ra name step))))

;;; Database history, by project

(declare-function consult--read "ext:consult")
(declare-function consult--type-group "ext:consult")
(declare-function consult--type-narrow "ext:consult")
(defvar embark-keymap-alist)

(defun codeql--database-history-file ()
  "Return the file that the database history is kept in."
  (or codeql-database-history-file
      (let ((default-directory "~/"))
        (expand-file-name "database-history.eld" (expand-file-name codeql-state-dir)))))

(defun codeql--database-history ()
  "Return the database history, reading it from its file if need be."
  (when (eq codeql--database-history 'unloaded)
    (setq codeql--database-history
          (let ((file (codeql--database-history-file)))
            (when (file-readable-p file)
              (condition-case err
                  (with-temp-buffer
                    (insert-file-contents file)
                    (seq-filter (lambda (entry) (plist-get entry :path))
                                (read (current-buffer))))
                (error
                 (message "Could not read the database history %s: %s"
                          file (error-message-string err))
                 nil))))))
  codeql--database-history)

(defun codeql--database-history-save ()
  "Write the database history to its file."
  (let ((file (codeql--database-history-file))
        (entries (codeql--database-history)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file
      (let ((print-length nil)
            (print-level nil))
        (insert ";; -*- mode: lisp-data -*-\n"
                ";; The CodeQL databases registered in each project, by emacs-codeql.\n")
        (prin1 entries (current-buffer))
        (insert "\n")))))

(defun codeql--database-history-project ()
  "Return the project that databases registered in the current buffer belong to.

This is the root of the version controlled project of the buffer, or the
root of its CodeQL pack, or else its directory."
  (abbreviate-file-name
   (file-name-as-directory
    (expand-file-name
     (or (when-let ((project (let ((project-find-functions
                                    (remq #'project-codeql project-find-functions)))
                               (project-current nil default-directory))))
           (project-root project))
         (codeql--find-project-root default-directory)
         default-directory)))))

(defun codeql--database-history-path (database-path)
  "Return DATABASE-PATH the way it is kept in the database history."
  (directory-file-name (expand-file-name database-path)))

(defun codeql--database-history-add (database-path language)
  "Record that DATABASE-PATH, of LANGUAGE, was registered in the current project."
  ;; pick up what other Emacs sessions recorded meanwhile
  (setq codeql--database-history 'unloaded)
  (let* ((path (codeql--database-history-path database-path))
         (project (codeql--database-history-project))
         (now (float-time))
         (entries (codeql--database-history))
         (old (seq-find (lambda (entry)
                          (and (equal (plist-get entry :path) path)
                               (equal (plist-get entry :project) project)))
                        entries)))
    (setq codeql--database-history
          (cons (list :path path
                      :project project
                      :language (or language (plist-get old :language))
                      :added (or (plist-get old :added) now)
                      :used now)
                (delq old entries)))
    (condition-case err
        (codeql--database-history-save)
      (error (message "Could not save the database history: %s" (error-message-string err))))))

(defun codeql-database-history-remove (database-path)
  "Remove DATABASE-PATH from the database history of all projects.

This only forgets about the database, it stays on disk."
  (interactive (list (codeql--read-database "Remove from database history: ")))
  (setq codeql--database-history 'unloaded)
  (let ((path (codeql--database-history-path database-path)))
    (setq codeql--database-history
          (seq-remove (lambda (entry) (equal (plist-get entry :path) path))
                      (codeql--database-history)))
    (codeql--database-history-save)
    (message "Removed %s from the database history" path)))

(defun codeql--database-history-entries ()
  "Return the database history entries offered in the current buffer.

These are the databases on the host of the current buffer, those of its
project first, most recently used first, and then those only registered
in other projects.  Each database is listed once."
  (let* ((project (codeql--database-history-project))
         (remote (file-remote-p default-directory))
         (entries (seq-sort-by (lambda (entry) (or (plist-get entry :used) 0)) #'>
                               (seq-filter (lambda (entry)
                                             (equal (file-remote-p (plist-get entry :path))
                                                    remote))
                                           (codeql--database-history))))
         (ours (seq-filter (lambda (entry) (equal (plist-get entry :project) project))
                           entries))
         (seen (mapcar (lambda (entry) (plist-get entry :path)) ours))
         (others (seq-filter (lambda (entry)
                               (unless (member (plist-get entry :path) seen)
                                 (push (plist-get entry :path) seen)))
                             entries)))
    (list ours others)))

(defun codeql--database-annotation (entry other)
  "Return the completion annotation of the database history ENTRY.

OTHER is non-nil when ENTRY belongs to another project."
  (let ((path (plist-get entry :path)))
    (concat
     (propertize " " 'display '(space :align-to (max 50 (+ left 2))))
     (propertize (format "%-12s" (or (plist-get entry :language) "?"))
                 'face 'font-lock-type-face)
     (propertize (format-time-string "%Y-%m-%d %H:%M" (plist-get entry :used))
                 'face 'completions-annotations)
     (when other
       (propertize (format "  %s" (plist-get entry :project))
                   'face 'completions-annotations))
     ;; checking remote databases would be slow
     (unless (or (file-remote-p path) (file-directory-p path))
       (propertize "  missing" 'face 'error)))))

(defun codeql--read-database (prompt)
  "Read a database from the database history with PROMPT, and return its path.

With consult installed, the databases of the current project and of other
projects can be narrowed to with p and o."
  (pcase-let* ((`(,ours ,others) (codeql--database-history-entries))
               (annotations (make-hash-table :test #'equal))
               (candidates
                (append
                 (mapcar (lambda (entry)
                           (let ((cand (abbreviate-file-name (plist-get entry :path))))
                             (puthash cand (codeql--database-annotation entry nil) annotations)
                             (propertize cand 'consult--type ?p)))
                         ours)
                 (mapcar (lambda (entry)
                           (let ((cand (abbreviate-file-name (plist-get entry :path))))
                             (puthash cand (codeql--database-annotation entry t) annotations)
                             (propertize cand 'consult--type ?o)))
                         others)))
               (annotate (lambda (cand) (gethash cand annotations)))
               (types '((?p . "This project") (?o . "Other projects"))))
    (unless candidates
      (user-error "No databases in the history yet, register one with `codeql-query-server-register-database'"))
    (expand-file-name
     (if (require 'consult nil t)
        (consult--read candidates
                       :prompt prompt
                       :category 'codeql-database
                       :require-match t
                       :sort nil
                       :annotate annotate
                       :group (consult--type-group types)
                       :narrow (consult--type-narrow types))
      (completing-read
       prompt
       (lambda (string predicate action)
         (if (eq action 'metadata)
             `(metadata (category . codeql-database)
                        (display-sort-function . identity)
                        (annotation-function . ,annotate)
                        (group-function
                         . ,(lambda (cand transform)
                              (if transform
                                  cand
                                (alist-get (if (member (expand-file-name cand)
                                                       (mapcar (lambda (entry)
                                                                 (plist-get entry :path))
                                                               ours))
                                               ?p ?o)
                                           types)))))
           (complete-with-action action candidates string predicate)))
       nil t)))))

(defun codeql-database-history ()
  "Register a database from the database history.

The history is kept across sessions in `codeql-database-history-file'.
The databases registered in the project of the query buffer are offered
first, most recently used first, followed by those registered in other
projects.  Only databases on the host of the query buffer are offered.
A project is a version controlled directory tree, or else a CodeQL pack."
  (interactive)
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (codeql-query-server-register-database (codeql--read-database "Database: ")))

(defun codeql--last-database ()
  "Return the database last registered in the project of the current buffer.

Databases that no longer exist are skipped."
  (when-let* ((entry (seq-find (lambda (entry)
                                 (let ((path (plist-get entry :path)))
                                   (or (file-remote-p path) (file-directory-p path))))
                               (car (codeql--database-history-entries)))))
    (plist-get entry :path)))

(defun codeql--register-last-database ()
  "Register the database last registered in the project of the current buffer."
  (unless codeql--active-database
    (when-let* ((path (codeql--last-database)))
      (message "Registering the last database of this project: %s" path)
      (codeql-query-server-register-database path))))

(defun codeql--database-unbundle (archive)
  "Unbundle the database ARCHIVE into `codeql-state-dir' and return its path.

An archive that was unbundled before is reused."
  (let* ((target (expand-file-name (codeql--tramp-wrap (concat codeql-state-dir "/databases"))))
         (name (file-name-base archive))
         (database (expand-file-name name target)))
    (if (file-exists-p (expand-file-name "codeql-database.yml" database))
        (message "Using %s, unbundled from %s before" database archive)
      (make-directory target t)
      (message "Unbundling %s ..." archive)
      (unless (codeql--cli-command-to-string
               (list "database" "unbundle"
                     (format "--name=%s" name)
                     (format "--target=%s" (codeql--tramp-unwrap target))
                     "--" (codeql--tramp-unwrap (expand-file-name archive))))
        (user-error "Could not unbundle %s" archive))
      (unless (file-exists-p (expand-file-name "codeql-database.yml" database))
        (user-error "%s is not a CodeQL database archive" archive))
      (message "Unbundled %s into %s" archive database))
    database))

(defun codeql-database-dired (database-path)
  "Open the directory of DATABASE-PATH."
  (interactive (list (codeql--read-database "Open database directory: ")))
  (dired (expand-file-name database-path)))

(defun codeql-database-copy-path (database-path)
  "Copy DATABASE-PATH to the kill ring."
  (interactive (list (codeql--read-database "Copy database path: ")))
  (kill-new (expand-file-name database-path))
  (message "Copied %s" (expand-file-name database-path)))

(defun codeql--database-lock-files (database-path)
  "Return the evaluation cache lock files of the database at DATABASE-PATH."
  (seq-filter #'file-exists-p
              (file-expand-wildcards
               (expand-file-name "db-*/default/cache/.lock" database-path))))

(defun codeql--database-users (database-path)
  "Return the QL buffers whose running query server uses DATABASE-PATH."
  (let ((database (file-name-as-directory (expand-file-name database-path))))
    (seq-filter
     (lambda (buffer)
       (with-current-buffer buffer
         (and (eq major-mode 'ql-tree-sitter-mode)
              codeql--active-database
              codeql--query-server
              (jsonrpc-running-p codeql--query-server)
              (equal (file-name-as-directory
                      (expand-file-name (codeql--tramp-wrap codeql--active-database)))
                     database))))
     (buffer-list))))

(defun codeql--lock-file-holders (file)
  "Return the PIDs of the processes that have FILE open, if that can be told."
  (when (and (not (file-remote-p file)) (executable-find "lsof"))
    (with-temp-buffer
      (when (eql 0 (call-process "lsof" nil t nil "-t" "--" file))
        (split-string (buffer-string) nil t)))))

(defun codeql-database-delete-lock (database-path)
  "Delete the evaluation cache lock files of the database at DATABASE-PATH.

A query server that crashed or was killed can leave its database locked,
so that other query servers fail to evaluate queries against it.  This
deletes the db-LANGUAGE/default/cache/.lock files of the database, after
confirmation.

Interactively, this is the active database of the current QL buffer.
With a prefix argument, or without an active database, the database is
read from the database history, or as a directory when it's empty."
  (interactive
   (list (if (and (not current-prefix-arg)
                  (eq major-mode 'ql-tree-sitter-mode)
                  codeql--active-database)
             (codeql--tramp-wrap codeql--active-database)
           (if (or (car (codeql--database-history-entries))
                   (cadr (codeql--database-history-entries)))
               (codeql--read-database "Delete the lock of database: ")
             (read-directory-name "Delete the lock of database: " nil nil t)))))
  (let* ((database (expand-file-name database-path))
         (locks (codeql--database-lock-files database))
         (users (codeql--database-users database))
         (holders (delete-dups (mapcan #'codeql--lock-file-holders locks))))
    (unless (file-exists-p (expand-file-name "codeql-database.yml" database))
      (user-error "Not a CodeQL database: %s" database))
    (if (not locks)
        (message "No lock files in %s" database)
      (when (yes-or-no-p
             (concat
              (format "Delete %s? "
                      (mapconcat (lambda (lock) (file-relative-name lock database))
                                 locks ", "))
              (cond
               (users
                (format "The query server of %s uses this database, deleting its lock \
can corrupt the cache.  Delete anyway? "
                        (mapconcat #'buffer-name users ", ")))
               (holders
                (format "Process%s %s still %s it open.  Delete anyway? "
                        (if (cdr holders) "es" "")
                        (string-join holders ", ")
                        (if (cdr holders) "have" "has")))
               (t ""))))
        (dolist (lock locks)
          (delete-file lock))
        (message "Deleted %d lock file%s of %s"
                 (length locks) (if (cdr locks) "s" "") database)))))

(defvar codeql-database-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'codeql-query-server-register-database)
    (define-key map (kbd "r") #'codeql-query-server-register-database)
    (define-key map (kbd "k") #'codeql-database-history-remove)
    (define-key map (kbd "d") #'codeql-database-dired)
    (define-key map (kbd "w") #'codeql-database-copy-path)
    (define-key map (kbd "u") #'codeql-database-delete-lock)
    map)
  "Embark actions for databases in the database history.")

(with-eval-after-load 'embark
  (add-to-list 'embark-keymap-alist '(codeql-database . codeql-database-map)))

;;; Checking the health of the setup

(declare-function eglot-current-server "eglot")

(defun codeql--doctor-run (program &rest args)
  "Run PROGRAM with ARGS in `default-directory'.

Return (EXIT-CODE . FIRST-LINE-OF-OUTPUT), or nil when it can't run."
  (condition-case nil
      (with-temp-buffer
        (let ((code (apply #'process-file program nil (list (current-buffer) nil) nil args)))
          (cons code (car (split-string (buffer-string) "\n" t "[ \t\r]+")))))
    (error nil)))

(defun codeql--doctor-line (status label &optional detail)
  "Return a report line of STATUS for LABEL, with optional DETAIL.

STATUS is one of the symbols ok, info, warn or error."
  (format "  %s %s%s\n"
          (propertize (format "%-7s" (format "[%s]" status))
                      'face (pcase status
                              ('ok 'success)
                              ('warn 'warning)
                              ('error 'error)
                              (_ 'shadow)))
          label
          (if detail (format ": %s" detail) "")))

(defun codeql--doctor-cli-checks (cli)
  "Return the `codeql-doctor' checks of the CodeQL CLI command CLI."
  (let ((remote (file-remote-p default-directory))
        (gh (executable-find "gh" (file-remote-p default-directory)))
        (version (and (car cli)
                      (apply #'codeql--doctor-run
                             (codeql--tramp-unwrap (car cli))
                             (append (cdr cli) '("version" "--format=terse"))))))
    (append
     (list
      (cond
       ((null (car cli))
        '(error "CLI" "not found, set `codeql-cli' or install the gh codeql extension"))
       ((eql 0 (car-safe version))
        (list 'ok "CLI" (format "%s, version %s"
                                (mapconcat #'identity cli " ") (cdr version))))
       (t (list 'error "CLI" (format "%s doesn't run: %s"
                                     (mapconcat #'identity cli " ")
                                     (or (cdr-safe version) "no output")))))
      (if gh
          (list 'ok "gh" gh)
        '(info "gh" "not found, it's only needed for the gh codeql extension")))
     (when gh
       (list
        (cond
         ((not (codeql--gh-codeql-cli-available-p))
          '(info "gh codeql" "not installed"))
         (codeql-use-gh-codeql-extension-when-available
          '(ok "gh codeql" "installed and preferred"))
         (t '(info "gh codeql" "disabled by `codeql-use-gh-codeql-extension-when-available'")))
        (if (and (not remote) (eql 0 (car-safe (codeql--doctor-run gh "mrva" "--help"))))
            '(ok "gh mrva" "installed")
          '(info "gh mrva" "not installed, it's needed for `codeql-mrva'"))))
     (mapcar (lambda (path)
               (if (codeql--file-exists-p path)
                   (list 'ok "Search path" path)
                 (list 'warn "Search path" (format "%s doesn't exist" path))))
             codeql-search-paths)
     (when remote
       (list (list 'info "Host" remote))))))

(defun codeql--doctor-tool-checks ()
  "Return the `codeql-doctor' checks of the external tools."
  (let ((remote (file-remote-p default-directory)))
    (list
     (if-let ((unzip (executable-find "unzip" remote)))
         (list 'ok "unzip" unzip)
       '(error "unzip" "not found, database source archives can't be extracted"))
     (if-let ((zipinfo (executable-find "zipinfo" remote)))
         (list 'ok "zipinfo" zipinfo)
       '(info "zipinfo" "not found, unzip is used to list source archives"))
     (cond
      ((not codeql-graph-format)
       '(info "dot" "graph results are shown as dot files, see `codeql-graph-format'"))
      ((executable-find "dot" remote)
       (list 'ok "dot" (executable-find "dot" remote)))
      (t '(warn "dot" "graphviz not found, graph results are shown as dot files"))))))

(defun codeql--doctor-buffer-checks ()
  "Return the `codeql-doctor' checks of the state of the current QL buffer."
  (list
   (if (and codeql--query-server (jsonrpc-running-p codeql--query-server))
       (list 'ok "Query server" (format "running (%s)" codeql-query-server))
     '(info "Query server" "not running"))
   (if codeql--active-database
       (list 'ok "Database" codeql--active-database)
     '(info "Database" "none registered"))
   (cond
    ((not (featurep 'eglot)) '(info "Language server" "no eglot"))
    ((eglot-current-server) '(ok "Language server" "connected"))
    (t '(info "Language server" "not connected")))
   (list 'info "Search paths" (format "%d configured"
                                      (length codeql--search-paths-buffer-local)))))

(defun codeql--doctor-checks (ql-buffer)
  "Return the sections of the `codeql-doctor' report.

Each is a (TITLE . CHECKS) cons, where CHECKS are (STATUS LABEL DETAIL)
lists.  QL-BUFFER is the QL buffer whose state is checked, or nil."
  (let ((cli (or (and ql-buffer (buffer-local-value 'codeql--cli-buffer-local ql-buffer))
                 (ignore-errors (codeql--cli-for-host))))
        (live-cli-servers (cl-loop for proc being the hash-values of codeql--cli-servers
                                   count (codeql--cli-server-live-p proc))))
    (append
     (list
      (list "Emacs"
            (list 'info "Emacs" emacs-version)
            (cond
             ((and (fboundp 'treesit-ready-p) (treesit-ready-p 'ql t))
              '(ok "Tree-sitter" "builtin treesit with the ql grammar"))
             ((featurep 'tree-sitter)
              '(ok "Tree-sitter" "elisp-tree-sitter"))
             (t '(error "Tree-sitter" "no ql grammar available")))
            (cond
             ((not codeql-configure-eglot-lsp)
              '(info "Eglot" "the language server is disabled by `codeql-configure-eglot-lsp'"))
             ((featurep 'eglot) '(ok "Eglot" "configured for the CodeQL language server"))
             (t '(warn "Eglot" "not available, there is no language server support"))))
      (cons "CodeQL CLI" (codeql--doctor-cli-checks cli))
      (cons "Tools" (codeql--doctor-tool-checks)))
     (when ql-buffer
       (list (cons (format "Buffer %s" (buffer-name ql-buffer))
                   (with-current-buffer ql-buffer
                     (codeql--doctor-buffer-checks)))))
     (list
      (list "CLI servers"
            (list 'info "Running"
                  (format "%d%s" live-cli-servers
                          (if codeql-use-cli-server
                              ""
                            ", disabled by `codeql-use-cli-server'"))))))))

(defun codeql-doctor ()
  "Report on the health of the emacs-codeql setup, like nvim's :checkhealth.

This checks the CodeQL CLI and the tools emacs-codeql depends on for the
host of the current buffer, and the query server, database and language
server state of the current QL buffer."
  (interactive)
  (let* ((ql-buffer (and (eq major-mode 'ql-tree-sitter-mode) (current-buffer)))
         (sections (codeql--doctor-checks ql-buffer))
         (checks (apply #'append (mapcar #'cdr sections)))
         (errors (cl-count 'error checks :key #'car))
         (warnings (cl-count 'warn checks :key #'car)))
    (with-current-buffer (get-buffer-create "*codeql-doctor*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "emacs-codeql doctor, %s: %d error%s, %d warning%s\n"
                        (format-time-string "%F %T")
                        errors (if (= errors 1) "" "s")
                        warnings (if (= warnings 1) "" "s")))
        (pcase-dolist (`(,title . ,section-checks) sections)
          (insert "\n" (propertize title 'face 'bold) "\n")
          (dolist (check section-checks)
            (insert (apply #'codeql--doctor-line check))))
        (goto-char (point-min)))
      (special-mode)
      (display-buffer (current-buffer)))))

;;; Query server connections

(defun codeql--query-server-live ()
  "Return the running query servers, with what they were started with."
  (let (servers)
    (maphash (lambda (server info)
               (if (jsonrpc-running-p server)
                   (push (cons server info) servers)
                 (remhash server codeql--query-servers)))
             codeql--query-servers)
    servers))

(defun codeql--query-server-annotation (server info)
  "Return the completion annotation of query SERVER, started with INFO."
  (let* ((all (codeql--query-server-buffers server))
         (buffers (codeql--query-server-user-buffers server))
         (database (and all (buffer-local-value 'codeql--active-database (car all))))
         (minutes (round (- (float-time) (plist-get info :started)) 60)))
    (concat
     (propertize " " 'display '(space :align-to (max 50 (+ left 2))))
     (propertize (format "%-24s" (if database
                                     (file-name-base (directory-file-name database))
                                   "no database"))
                 'face (if database 'font-lock-type-face 'shadow))
     (if buffers
         (propertize (format "%-11s" (format "%d buffer%s" (length buffers)
                                             (if (= (length buffers) 1) "" "s")))
                     'face 'completions-annotations)
       (propertize (format "%-11s" "detached") 'face 'warning))
     (propertize (if (< minutes 60)
                     (format "up %dm" minutes)
                   (format "up %dh%02dm" (/ minutes 60) (% minutes 60)))
                 'face 'completions-annotations)
     (when (and buffers (memq (current-buffer) buffers))
       (propertize "  this buffer" 'face 'success)))))

(defun codeql--read-query-server (prompt)
  "Read a running query server with PROMPT, and return its connection.

The servers of the current project come first, and the server of the
current buffer first of all.  With consult installed, the servers of
the current project and of other projects can be narrowed to with p
and o."
  (let* ((current (and (eq major-mode 'ql-tree-sitter-mode) codeql--query-server))
         (project (codeql--database-history-project))
         (remote (file-remote-p default-directory))
         (servers (seq-sort-by
                   (lambda (entry)
                     (list (if (eq (car entry) current) 0 1)
                           (- (plist-get (cdr entry) :started))))
                   (lambda (a b) (or (< (car a) (car b))
                                     (and (= (car a) (car b)) (< (cadr a) (cadr b)))))
                   (codeql--query-server-live)))
         (servers (append (seq-filter (lambda (entry)
                                        (or (eq (car entry) current)
                                            (and (equal (plist-get (cdr entry) :project) project)
                                                 (equal (plist-get (cdr entry) :remote) remote))))
                                      servers)
                          (seq-remove (lambda (entry)
                                        (or (eq (car entry) current)
                                            (and (equal (plist-get (cdr entry) :project) project)
                                                 (equal (plist-get (cdr entry) :remote) remote))))
                                      servers)))
         (lookup (make-hash-table :test #'equal))
         (annotations (make-hash-table :test #'equal))
         (groups (make-hash-table :test #'equal))
         (candidates
          (mapcar
           (lambda (entry)
             (pcase-let* ((`(,server . ,info) entry)
                          (ours (or (eq server current)
                                    (and (equal (plist-get info :project) project)
                                         (equal (plist-get info :remote) remote))))
                          (label (concat (or (plist-get info :remote) "")
                                         (plist-get info :project)))
                          (buffers (codeql--query-server-user-buffers server)))
               ;; per buffer servers can share a project
               (when (and (gethash label lookup) buffers)
                 (setq label (format "%s [%s]" label (buffer-name (car buffers)))))
               (let ((base label) (n 1))
                 (while (gethash label lookup)
                   (setq label (format "%s <%d>" base (cl-incf n)))))
               (puthash label server lookup)
               (puthash label (codeql--query-server-annotation server info) annotations)
               (puthash label (if ours ?p ?o) groups)
               (propertize label 'consult--type (if ours ?p ?o))))
           servers))
         (annotate (lambda (cand) (gethash cand annotations)))
         (types '((?p . "This project") (?o . "Other projects"))))
    (unless candidates
      (user-error "No query servers are running"))
    (gethash
     (if (require 'consult nil t)
         (consult--read candidates
                        :prompt prompt
                        :category 'codeql-query-server
                        :require-match t
                        :sort nil
                        :annotate annotate
                        :group (consult--type-group types)
                        :narrow (consult--type-narrow types))
       (completing-read
        prompt
        (lambda (string predicate action)
          (if (eq action 'metadata)
              `(metadata (category . codeql-query-server)
                         (display-sort-function . identity)
                         (annotation-function . ,annotate)
                         (group-function
                          . ,(lambda (cand transform)
                               (if transform
                                   cand
                                 (alist-get (gethash cand groups) types)))))
            (complete-with-action action candidates string predicate)))
        nil t))
     lookup)))

(defun codeql--query-server-buffers-or-error (server)
  "Return the QL buffers that use query SERVER, hidden ones last.
Signal an error when there are none."
  (or (append (codeql--query-server-user-buffers server)
              (seq-filter (lambda (buffer)
                            (buffer-local-value 'codeql--query-server-holder buffer))
                          (codeql--query-server-buffers server)))
      (user-error "No QL buffer uses this query server")))

(defun codeql-query-server-switch-to-buffer (server)
  "Switch to a QL buffer that uses query SERVER."
  (interactive (list (codeql--read-query-server "Switch to a buffer of query server: ")))
  (let ((buffers (or (codeql--query-server-user-buffers server)
                     (user-error "No QL buffer uses this query server, it is detached"))))
    (pop-to-buffer-same-window
     (if (cdr buffers)
         (read-buffer "Buffer: " (car buffers) t
                      (lambda (cand)
                        (memq (get-buffer (if (consp cand) (car cand) cand)) buffers)))
       (car buffers)))))

(defun codeql-query-server-shutdown (server)
  "Shut down query SERVER, for all the QL buffers that use it."
  (interactive (list (codeql--read-query-server "Shut down query server: ")))
  (codeql--query-server-stop server))

(defun codeql-query-server-shutdown-all ()
  "Shut down all running query servers."
  (interactive)
  (let ((servers (mapcar #'car (codeql--query-server-live))))
    (if (not servers)
        (message "No query servers are running")
      (when (y-or-n-p (format "Shut down %d query server%s? "
                              (length servers) (if (cdr servers) "s" "")))
        (mapc #'codeql--query-server-stop servers)))))

(defun codeql-query-server-restart (server)
  "Restart query SERVER with the options it was started with.

The QL buffers that used it use the new server, keep their query history
and get their active database registered again."
  (interactive (list (codeql--read-query-server "Restart query server: ")))
  (let* ((info (gethash server codeql--query-servers))
         (buffers (codeql--query-server-buffers-or-error server))
         (buffer (car buffers))
         (database (buffer-local-value 'codeql--active-database buffer)))
    (let ((codeql--query-server-restarting t))
      (codeql--query-server-stop server))
    (with-current-buffer buffer
      (let ((codeql-register-last-database (and (not database)
                                                codeql-register-last-database)))
        (codeql--query-server-start (plist-get info :args)))
      (dolist (other (cdr buffers))
        (when (buffer-live-p other)
          (with-current-buffer other
            (unless codeql--query-server
              (codeql--query-server-copy-state buffer)))))
      (when database
        (codeql-query-server-register-database (codeql--tramp-wrap database))))))

(defun codeql-query-server-events-buffer (server)
  "Display the JSON-RPC events buffer of query SERVER."
  (interactive (list (codeql--read-query-server "Events of query server: ")))
  (display-buffer (jsonrpc-events-buffer server)))

(defun codeql-query-server-stderr-buffer (server)
  "Display the standard error buffer of query SERVER."
  (interactive (list (codeql--read-query-server "Stderr of query server: ")))
  (display-buffer
   (or (and (fboundp 'jsonrpc-stderr-buffer)
            (buffer-live-p (jsonrpc-stderr-buffer server))
            (jsonrpc-stderr-buffer server))
       ;; jsonrpc hides the stderr buffer that the server was started with
       (get-buffer (format " *%s stderr*" (jsonrpc-name server)))
       (get-buffer (format "*%s stderr*" (jsonrpc-name server)))
       (user-error "Query server %s has no stderr buffer" (jsonrpc-name server)))))

(defun codeql-query-server-use (server)
  "Use query SERVER, its database and query history in the current QL buffer."
  (interactive
   (progn
     (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
     (list (codeql--read-query-server "Use query server: "))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (cond
   ((eq server codeql--query-server)
    (message "This buffer already uses that query server"))
   (codeql--query-server
    (user-error "This buffer already has a query server, stop it first"))
   (t
    (codeql-query-server-inherit (car (codeql--query-server-buffers-or-error server))))))

(defun codeql-query-servers ()
  "Pick a running query server and act on it.

The servers of the current project come first, annotated with their
active database, the number of QL buffers that use them, and how long
they have been running.  Then choose to switch to one of its buffers,
restart it, shut it down, show its JSON-RPC events or stderr, or use
it in the current QL buffer.  With embark, the same actions are in
`codeql-query-server-map'."
  (interactive)
  (let* ((server (codeql--read-query-server "Query server: "))
         (choices `((?b "buffer" "switch to one of its buffers")
                    (?r "restart" "restart it, keeping the database")
                    (?k "kill" "shut it down")
                    (?e "events" "show its JSON-RPC events")
                    (?l "log" "show its stderr")
                    ,@(when (and (eq major-mode 'ql-tree-sitter-mode)
                                 (not codeql--query-server))
                        '((?u "use" "use it in this buffer")))))
         (choice (car (read-multiple-choice (format "%s: " (jsonrpc-name server)) choices))))
    (pcase choice
      (?b (codeql-query-server-switch-to-buffer server))
      (?r (codeql-query-server-restart server))
      (?k (codeql-query-server-shutdown server))
      (?e (codeql-query-server-events-buffer server))
      (?l (codeql-query-server-stderr-buffer server))
      (?u (codeql-query-server-use server)))))

(defvar codeql-query-server-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'codeql-query-server-switch-to-buffer)
    (define-key map (kbd "b") #'codeql-query-server-switch-to-buffer)
    (define-key map (kbd "r") #'codeql-query-server-restart)
    (define-key map (kbd "k") #'codeql-query-server-shutdown)
    (define-key map (kbd "e") #'codeql-query-server-events-buffer)
    (define-key map (kbd "l") #'codeql-query-server-stderr-buffer)
    (define-key map (kbd "u") #'codeql-query-server-use)
    map)
  "Embark actions for running query servers.")

(with-eval-after-load 'embark
  (add-to-list 'embark-keymap-alist '(codeql-query-server . codeql-query-server-map)))

;;; transient ui for buffer-local server state management

(transient-define-argument codeql-transient-query-server:--threads ()
  "Use this many threads to evaluate queries."
  :description "threads"
  :class 'transient-option
  :shortarg "t"
  :argument "--threads=")

(transient-define-argument codeql-transient-query-server:--max-disk-cache ()
  :description "disk cache"
  :class 'transient-option
  :shortarg "c"
  :argument "--max-disk-cache=")

(transient-define-argument codeql-transient-query-server:--logdir ()
  :description "log dir"
  :class 'transient-option
  :shortarg "d"
  :argument "--logdir=")

(transient-define-argument codeql-transient-query-server:--verbose ()
  :description "verbosity"
  :class 'transient-switches
  :key "v"
  :argument-format "--%s"
  :argument-regexp "\\(--\\(quiet\\|verbose\\)\\)"
  :choices '("quiet" "verbose"))

;; helpers for the query server transient

(defun codeql--query-server-resolve-ram (&optional max-ram)
  "Resolve ram options for jvm, optionally bounding to MAX-RAM in MB."
  (let ((options (codeql--cli-command-to-string
                  (append (list "resolve" "ram")
                          (when max-ram (list (format "-M=%s" max-ram)))
                          (list "--")))))
    (when options
      ;; errr ... it's late
      (split-string (string-trim-right options) "\n"))))

(defconst codeql--remote-server-ready-marker "CODEQL-SERVER-READY"
  "Printed by a remote server command once its tty is in raw mode.")

(defvar tramp-use-connection-share)
(defvar tramp-use-ssh-controlmaster-options)

(defun codeql--make-server-process (coding &rest args)
  "Start a server process with `make-process' ARGS and CODING, and return it.

The process is started in the remote context of `default-directory'.

TRAMP ignores the :coding argument of `make-process' and uses its own
connection coding, which encodes newlines as carriage returns when the
remote host is Darwin.  Since `codeql--query-server-cmd' puts the
remote tty in raw mode, those carriage returns would reach the server
untranslated and corrupt the JSON-RPC headers, so CODING is set after
the process is started.

A remote server gets its own ssh connection.  When it shares the
connection of TRAMP, server output that is not read while TRAMP waits
for one of its own commands stalls that connection, and Emacs hangs.

TRAMP also returns a remote process before its command has started, and
input sent before the tty is in raw mode can be lost.  For remote
processes, wait until `codeql--query-server-cmd' signals readiness."
  (let* ((share (if (boundp 'tramp-use-connection-share) 'suppress nil))
         (tramp-use-connection-share share)
         (proc (with-suppressed-warnings
                   ((obsolete tramp-use-ssh-controlmaster-options))
                 ;; older TRAMP versions only know this name
                 (let ((tramp-use-ssh-controlmaster-options share))
                   (apply #'make-process :coding coding :file-handler t args)))))
    (set-process-coding-system proc coding coding)
    (when (file-remote-p default-directory)
      (let ((filter (process-filter proc))
            (output "")
            (ready nil)
            (deadline (+ (float-time) codeql-remote-server-ready-timeout)))
        (set-process-filter
         proc (lambda (_proc string) (setq output (concat output string))))
        (unwind-protect
            (while (and (not (setq ready (string-search
                                          codeql--remote-server-ready-marker output)))
                        (process-live-p proc)
                        (< (float-time) deadline))
              (accept-process-output proc 0.1 nil t))
          (set-process-filter proc filter))
        (if (not ready)
            (message "Remote server process did not become ready: %s" output)
          (let ((rest (substring output (+ ready (length codeql--remote-server-ready-marker)))))
            (unless (string-empty-p rest)
              (funcall filter proc rest))))))
    proc))

(defun codeql--jsonrpc-events-buffer-args ()
  "Initargs that bound the size of a query server's jsonrpc events buffer."
  ;; newer jsonrpc replaced :events-buffer-scrollback-size and warns about it
  (if (slot-exists-p 'jsonrpc-process-connection '-events-buffer-config)
      (list :events-buffer-config
            (list :size codeql-query-server-events-buffer-size))
    (list :events-buffer-scrollback-size codeql-query-server-events-buffer-size)))

;; workaround from eglot.el, disable line buffering if in remote context
(defun codeql--query-server-cmd (contact)
  "Helper for codeql query server connection."
  (if (file-remote-p default-directory)
      (list "sh" "-c"
            (string-join (append (list "stty raw > /dev/null;"
                                       "printf %s" codeql--remote-server-ready-marker ";")
                                 (mapcar #'shell-quote-argument contact))
                         " "))
    contact))

(defun codeql--query-server-start (args)
  "Start a query server for the current buffer with the user ARGS.

The server is shared with the buffers that `codeql-share-query-server'
says should share it."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  ;; prefer query-server2 when available, known before its options are
  (unless codeql-query-server
    (setq codeql-query-server (codeql--resolve-query-server)))
  (let* ((ram-options (codeql--query-server-resolve-ram codeql--query-server-max-ram))
         (server-args (append
                       args
                       ram-options
                       ;; non-user arguments go here
                       (cond
                        ;; old query-server options
                        ((string= codeql-query-server "query-server")
                         '("--require-db-registration"))
                        ;; new query-server options
                        ((string= codeql-query-server "query-server2")
                         ;; without tuple counting and a server-wide
                         ;; structured log, the logs of the query runs carry
                         ;; no tuple counts
                         (when codeql-evaluator-log
                           (list "--tuple-counting"
                                 "--evaluator-log"
                                 (codeql--tramp-unwrap
                                  (make-temp-name
                                   (expand-file-name "codeql-server-"
                                                     (temporary-file-directory))))
                                 "--evaluator-log-minify"))))))
         (project (codeql--query-server-project)))
    (cl-assert ram-options t)
    ;; spawn the server process
    (let* ((name (format "CODEQL Query Server (%s%s)"
                         ;; add remote prefix if its there to dedicate event buffer
                         (or (file-remote-p default-directory) "")
                         (if codeql-share-query-server
                             ;; name shared servers after what they are shared by
                             (if (eq codeql-share-query-server 'project)
                                 (file-name-nondirectory (directory-file-name project))
                               "shared")
                           ;; show query file name for this server if available
                           (format "%s -> %s"
                                   (file-name-base (directory-file-name default-directory))
                                   (or (file-name-nondirectory (buffer-file-name))
                                       "(no file name)")))))
           (cmd (append
                 codeql--cli-buffer-local
                 (list "execute"
                       ;; don't confuse this with codeql--query-server, which is the rpc connection
                       codeql-query-server)
                 server-args)))
      (message "Starting query server.")
      ;; manage these buffer local
      (setq codeql--query-server
            (apply
             #'make-instance
             'jsonrpc-process-connection
             :process
             ;; spawn in the remote context if need be
             (let* ((default-directory default-directory)
                    (cmd (codeql--query-server-cmd cmd)))
               (when codeql-verbose-commands
                 (message "Starting query server with: %s" cmd))
               (codeql--make-server-process
                'utf-8-emacs-unix
                :name name
                :command cmd
                :connection-type 'pipe
                :noquery t
                :stderr (get-buffer-create (format "*%s stderr*" name))))
             :name name
             :notification-dispatcher #'codeql--query-server-handle-notification
             :request-dispatcher #'codeql--query-server-handle-request
             :on-shutdown
             (let ((buffer-context (current-buffer)))
               (lambda (obj)
                 (codeql--query-server-on-shutdown obj buffer-context)))
             (codeql--jsonrpc-events-buffer-args)))
      (puthash codeql--query-server
               (list :project project
                     :remote (file-remote-p default-directory)
                     :args args
                     :started (float-time))
               codeql--query-servers)
      ;; created up front so that buffers sharing this server share it too
      (unless codeql--completed-query-history
        (setq codeql--completed-query-history (make-hash-table :test #'equal)))
      (codeql--query-server-share)
      (message "Started query server.")
      (when codeql-register-last-database
        (codeql--register-last-database)))))

(defun codeql--query-server-shareable ()
  "Return a QL buffer whose query server the current buffer should share."
  (when codeql-share-query-server
    (let ((key (codeql--query-server-share-key)))
      (seq-find (lambda (buffer)
                  (and (not (eq buffer (current-buffer)))
                       (buffer-local-value 'codeql--query-server buffer)
                       (equal (with-current-buffer buffer
                                (codeql--query-server-share-key))
                              key)))
                (codeql--ql-buffers)))))

(defun codeql-query-server-start (&optional arg)
  "Start a query server for the current QL buffer.

The server is started with `codeql-query-server-default-args'.  With a
prefix ARG, pick the server options in a transient instead.

When another buffer of the same project already has a query server, and
`codeql-share-query-server' says to share it, that server is used."
  (interactive "P")
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (cond
   (codeql--query-server
    (message "There is already a query server running"))
   ((codeql--query-server-shareable)
    (codeql--query-server-adopt))
   (arg
    (transient-setup 'codeql-transient-query-server-init-start))
   (t
    (codeql--query-server-start codeql-query-server-default-args))))

(transient-define-suffix codeql-transient-query-server-start ()
  "Start a CodeQL query server."
  :description "start"
  :transient nil
  (interactive)
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (if codeql--query-server
      (message "There is already a query server running")
    (codeql--query-server-start (transient-args transient-current-command))))

(transient-define-suffix codeql-transient-query-server-stop ()
  "Stop a CodeQL query server."
  :description "stop"
  :transient nil
  (interactive)
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (if (not codeql--query-server)
      (message "No active query server found.")
    (codeql--query-server-stop codeql--query-server)))

(transient-define-prefix codeql-transient-query-server-init-start ()
  "Start a CodeQL query server."
  :value (list "--threads=0" "--quiet" "--log-to-stderr")
  :incompatible '(("--logdir=" "--log-to-stderr"))
  [:class transient-columns
          ["Options"
           (codeql-transient-query-server:--threads)
           (codeql-transient-query-server:--verbose)
           (codeql-transient-query-server:--logdir)
           ("e" "log stderr" "--log-to-stderr")
           (codeql-transient-query-server:--max-disk-cache)]
          ["Server"
           ("s" codeql-transient-query-server-start)]]
  ;; only make this transient available inside ql mode
  (interactive)
  (when (eq major-mode 'ql-tree-sitter-mode)
    (transient-setup 'codeql-transient-query-server-init)))

(transient-define-prefix codeql-transient-query-server-init ()
  "Start|Stop a CodeQL query server, pending on buffer-local state."
  (interactive)
  (when (eq major-mode 'ql-tree-sitter-mode)
    (if codeql--query-server
        ;; just go straight to stopping the server in this case
        (call-interactively #'codeql-transient-query-server-stop)
      (transient-setup 'codeql-transient-query-server-init-start))))

(defun codeql-set-max-paths (max-paths)
  "Configure the buffer-local value for path problem max paths."
  (interactive "n--max-paths=")
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (setq codeql--path-problem-max-paths max-paths))

(defun codeql--database-open-file (filename)
  "Visit FILENAME of the active database source archive.

The file is associated with the current query buffer, so that e.g.
`codeql-view-ast' and `codeql-view-cfg' work in it."
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (when-let ((query-buffer (current-buffer))
             (src-buffer (find-file filename)))
    (with-current-buffer src-buffer
      (setq codeql--org-query-buffer query-buffer)
      (setq buffer-read-only t)
      ;; enable our xref backend, this kicks in templated queries for refs and defs
      (codeql-xref-backend))))

(defun codeql-database-open-source-archive-file ()
  "Open a file from the active database source archive."
  (interactive)
  (codeql--require-database)
  (if (and codeql--database-source-archive-root
           codeql--database-source-archive-zip)
      (let* ((relative-file-path
              (completing-read "Source archive file: "
                               (codeql--database-archive-zipinfo)))
             (full-file-path
              (codeql--tramp-wrap
               (format "%s/%s"
                       codeql--database-source-archive-root
                       relative-file-path))))
        (unless (codeql--file-exists-p full-file-path)
          (user-error "%s isn't extracted from the source archive; registering the database again extracts it"
                      relative-file-path))
        (codeql--database-open-file full-file-path))
    (user-error "The database %s has no source archive (src.zip), so it has no files to show"
                (file-name-nondirectory (directory-file-name codeql--active-database)))))

(declare-function xref-matches-in-directory "xref")
(declare-function xref-show-xrefs "xref")
(defvar xref-after-jump-hook)

(defvar codeql--database-grep-query-buffers nil
  "Alist of (SOURCE-ARCHIVE-ROOT . QUERY-BUFFER) of `codeql-database-grep'.")

(defun codeql--database-grep-after-jump ()
  "Set up a source archive file visited from `codeql-database-grep' matches.

Like files visited from results, it is associated with the query buffer
that searched it, made read-only and gets the codeql xref backend."
  (when-let* ((file (buffer-file-name))
              ((not (buffer-live-p codeql--org-query-buffer)))
              (entry (cl-find-if (lambda (entry)
                                   (and (buffer-live-p (cdr entry))
                                        (string-prefix-p (file-name-as-directory (car entry))
                                                         file)))
                                 codeql--database-grep-query-buffers)))
    (setq codeql--org-query-buffer (cdr entry))
    (setq buffer-read-only t)
    (codeql-xref-backend)))

(defun codeql-database-grep (regexp &optional files)
  "Search the source archive of the active database for REGEXP.

Matches are shown with `xref-show-xrefs', and the files visited from
them are set up like those of result locations, see
`codeql--database-grep-after-jump'.  With a prefix argument, prompt for
the FILES wildcard to search, which defaults to all files."
  (interactive
   (progn
     (codeql--require-database)
     (list (read-regexp "Search database source for regexp: " 'find-tag-default-as-regexp)
           (when current-prefix-arg
             (read-string "In files matching wildcard: " "*")))))
  (cl-assert (eq major-mode 'ql-tree-sitter-mode) t)
  (unless (and codeql--active-database
               codeql--database-source-archive-root
               (codeql--file-exists-p codeql--database-source-archive-root))
    (user-error "No active database with an extracted source archive"))
  (require 'xref)
  (let ((root (codeql--tramp-wrap codeql--database-source-archive-root)))
    (setf (alist-get root codeql--database-grep-query-buffers nil nil #'equal)
          (current-buffer))
    (add-hook 'xref-after-jump-hook #'codeql--database-grep-after-jump)
    (xref-show-xrefs
     (lambda ()
       (or (xref-matches-in-directory regexp (or files "*") root nil)
           (user-error "No matches for %s in the database source archive" regexp)))
     nil)))

(defun codeql--control-panel-status ()
  "Return the status lines of the control panel of the current QL buffer."
  (let ((server codeql--query-server))
    (list
     (format "Server:   %s"
             (cond ((not server) (propertize "not running" 'face 'warning))
                   ((codeql--query-server-buffers server (current-buffer))
                    (format "%s (shared)" codeql-query-server))
                   (t codeql-query-server)))
     (format "Database: %s"
             (if codeql--active-database
                 (format "%s (%s)"
                         (abbreviate-file-name codeql--active-database)
                         (or codeql--active-database-language "?"))
               (propertize "none" 'face 'warning))))))

(transient-define-prefix codeql-transient-query-server-interact ()
  "Control panel of the query server, database and settings of a QL buffer.

Queries are run with the commands of `codeql-command-map', which fail
with a message saying what to set up here when a query server or
database is missing."
  [:description
   (lambda () (string-join (codeql--control-panel-status) "\n"))
   :class transient-columns
   ["Server"
    ("s" codeql-transient-query-server-init
     :description
     (lambda ()
       (cond ((not codeql--query-server) "start")
             ((codeql--query-server-buffers codeql--query-server (current-buffer))
              "stop (shared)")
             (t "stop"))))
    ("i" "inherit" codeql-query-server-inherit)
    ("m" "manage" codeql-query-servers)]
   ["Database"
    ("d" codeql-query-server-register-database
     :description
     (lambda ()
       (if codeql--active-database "change" "register")))
    ("k" "known" codeql-database-history)
    ("u" "unlock" codeql-database-delete-lock)]
   ["Config"
    ("P" codeql-set-max-paths
     :description
     (lambda ()
       (format "--max-paths=%s"
               codeql--path-problem-max-paths)))
    ("D" "doctor" codeql-doctor)]]
  (interactive)
  (codeql--require-query-buffer)
  (transient-setup 'codeql-transient-query-server-interact))

(defvar codeql-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map "r" #'codeql-query-server-run-query)
    (define-key map "e" #'codeql-query-server-quick-eval)
    (define-key map "p" #'codeql-query-server-quick-eval-predicate)
    (define-key map "n" #'codeql-query-server-quick-eval-count)
    (define-key map "c" #'codeql-query-server-cancel-query)
    (define-key map "h" #'codeql-query-history)
    (define-key map "C" #'codeql-query-history-compare)
    (define-key map "t" #'codeql-query-performance)
    (define-key map "T" #'codeql-query-performance-compare)
    (define-key map "l" #'codeql-load-sarif)
    (define-key map "v" #'codeql-mrva)
    (define-key map "f" #'codeql-database-open-source-archive-file)
    (define-key map "g" #'codeql-database-grep)
    (define-key map "R" #'codeql-repl)
    (define-key map "E" #'codeql-repl-send-region)
    (define-key map "x" #'codeql-xray)
    (define-key map "H" #'codeql-query-hotspots)
    (define-key map "P" #'codeql-query-server-run-query-cold)
    (define-key map "u" #'codeql-test-run)
    map)
  "Keymap of the commands that run queries in QL buffers.

It is bound to `codeql-command-binding' in QL buffers.")

(defun codeql--install-bindings ()
  "Bind the control panel and `codeql-command-map' in the QL buffer."
  (local-set-key (kbd codeql-transient-binding)
                 #'codeql-transient-query-server-interact)
  (when codeql-command-binding
    (local-set-key (kbd codeql-command-binding) codeql-command-map)))

(add-hook 'ql-tree-sitter-mode-hook #'codeql--install-bindings)

(defun codeql--query-key (command)
  "Return the keys of COMMAND in QL buffers, as text for a message.
That is, under `codeql-command-binding', or else M-x COMMAND."
  (let ((keys (and codeql-command-binding
                   (where-is-internal command codeql-command-map t))))
    (if keys
        (concat codeql-command-binding " " (key-description keys))
      (format "M-x %s" command))))

;;; QL tests

;; `codeql test run' in a report: which tests pass, why the others fail,
;; their compiler messages linking to their position and the diff of their
;; results, as the tests complete, with keys to accept, compare and rerun.

(defface codeql-test-pass
  '((t :inherit success :weight bold))
  "The PASS of a passing QL test."
  :group 'emacs-codeql)

(defface codeql-test-fail
  '((t :inherit error :weight bold))
  "The FAIL of a failing QL test."
  :group 'emacs-codeql)

(defface codeql-test-accepted
  '((t :inherit warning :weight bold))
  "A QL test whose results were accepted as the expected ones."
  :group 'emacs-codeql)

(declare-function dired-get-marked-files "dired")

(defvar-local codeql--test-state nil
  "The test run shown in this `codeql-test-mode' buffer, a plist.

:targets the tests and test directories run, :root the directory the
tests are named relative to, :query the query whose tests they are, if
any, :dir the `default-directory' of the run, :command the CLI command,
:process the running process, :pending its unparsed output, :started the
tests started, :results the testCompleted events in the order they
arrived, :problems other events telling of a failure, :accepted the
tests whose results were accepted, :start the time it started, and,
once done, :exit its exit status, :stderr its error output and :elapsed
its seconds.")

(defun codeql--test-set (key value)
  "Set KEY of `codeql--test-state' to VALUE."
  (setq codeql--test-state (plist-put codeql--test-state key value)))

(defun codeql--test-parse-events (text)
  "Parse the complete events at the start of TEXT, output of a test run.

The output is a JSON array streamed one object at a time.  Return
\(EVENTS . REST), REST being the text after them, not complete yet."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (let ((events nil)
          (done (point-min)))
      (catch 'incomplete
        (while (progn (skip-chars-forward "][, \t\r\n")
                      (setq done (point))
                      (not (eobp)))
          (if (not (eq (char-after) ?{))
              ;; not JSON, such as a line of a warning
              (forward-line 1)
            (condition-case nil
                (push (json-parse-buffer :object-type 'plist
                                         :array-type 'list
                                         :null-object nil
                                         :false-object nil)
                      events)
              (json-end-of-file (throw 'incomplete nil))
              (json-error (forward-line 1))))
          (setq done (point))))
      (cons (nreverse events)
            (buffer-substring-no-properties done (point-max))))))

(defun codeql--test-pack-file (dir)
  "Return the pack file of the QL pack holding DIR, or nil."
  (when-let ((root (codeql--find-project-root dir)))
    (seq-find #'file-exists-p
              (list (expand-file-name "qlpack.yml" root)
                    (expand-file-name "codeql-pack.yml" root)))))

(defun codeql--test-pack-p (dir)
  "Return the root of the QL test pack holding DIR, or nil.
A test pack names the `extractor' of its test databases."
  (when-let ((pack (codeql--test-pack-file dir)))
    (with-temp-buffer
      (insert-file-contents pack)
      (and (re-search-forward "^extractor:" nil t)
           (file-name-directory pack)))))

(defun codeql--test-workspace (dir)
  "Return the directory to look for the tests of a query in DIR in."
  (or (locate-dominating-file dir "codeql-workspace.yml")
      (locate-dominating-file dir ".git")
      (when-let ((root (codeql--find-project-root dir)))
        (file-name-directory (directory-file-name root)))
      dir))

(defun codeql--test-qlref-query (qlref)
  "Return the query the QLREF file refers to, as written in it."
  (with-temp-buffer
    (insert-file-contents qlref)
    (goto-char (point-min))
    (if (re-search-forward "^query:[ \t]*\\(.+?\\)[ \t]*$" nil t)
        (string-trim (match-string 1) "[\"']" "[\"']")
      (string-trim (buffer-string)))))

(defun codeql--test-qlrefs (query)
  "Return the .qlref tests in the workspace of QUERY that refer to it."
  (let* ((root (codeql--find-project-root query))
         (relative (and root (file-relative-name query root)))
         (skip (lambda (dir)
                 (not (string-match-p
                       "/\\(\\.git\\|node_modules\\|\\.codeql\\|[^/]*\\.testproj\\)\\'"
                       dir)))))
    (seq-filter
     (lambda (qlref)
       (let ((ref (codeql--test-qlref-query qlref)))
         (and (not (string-empty-p ref))
              (or (equal ref relative)
                  (string-suffix-p (concat "/" ref) query)))))
     (directory-files-recursively
      (codeql--test-workspace (file-name-directory query))
      "\\.qlref\\'" nil skip))))

(defun codeql--test-sibling-test (file)
  "Return the test whose .expected or .actual file is FILE, or nil."
  (when (string-match-p "\\.\\(expected\\|actual\\)\\'" file)
    (seq-find #'file-exists-p
              (list (concat (file-name-sans-extension file) ".ql")
                    (concat (file-name-sans-extension file) ".qlref")))))

(defun codeql--test-targets ()
  "Return the tests to run for the current buffer, a plist.

:targets the tests or test directories, :root the directory to name
them relative to and :query the query they test, if any.  Signal a
`user-error' saying why when there are none."
  (let ((file (and buffer-file-name (expand-file-name buffer-file-name))))
    (cond
     ((derived-mode-p 'dired-mode)
      (let ((files (dired-get-marked-files)))
        (list :targets files
              :root (or (codeql--test-pack-p default-directory)
                        default-directory))))
     ((null file)
      (if-let ((root (codeql--test-pack-p default-directory)))
          (list :targets (list default-directory) :root root)
        (user-error "No QL tests here: %s is in no test pack (a pack with an `extractor'); C-u M-x codeql-test-run picks the tests"
                    (abbreviate-file-name default-directory))))
     ((codeql--test-pack-p file)
      (list :targets
            (list (cond ((string-match-p "\\.ql\\(ref\\)?\\'" file) file)
                        ((codeql--test-sibling-test file))
                        (t (file-name-directory file))))
            :root (codeql--test-pack-p file)))
     ((not (codeql--find-project-root file))
      (user-error "No QL tests for %s: it is in no QL pack; C-u M-x codeql-test-run picks the tests"
                  (file-name-nondirectory file)))
     (t
      (let ((qlrefs (and (string-match-p "\\.ql\\'" file)
                         (codeql--test-qlrefs file))))
        (unless qlrefs
          (user-error "No QL test refers to %s: no .qlref under %s names it; C-u M-x codeql-test-run picks the tests"
                      (file-name-nondirectory file)
                      (abbreviate-file-name
                       (codeql--test-workspace (file-name-directory file)))))
        (list :targets qlrefs
              :root (codeql--test-workspace (file-name-directory file))
              :query file))))))

(defun codeql--test-local (file)
  "Return FILE as the CLI sees it: a local name, its links resolved."
  (file-local-name (file-truename file)))

(defun codeql--test-file (file)
  "Return the file name of FILE, a name the CLI gave, for Emacs."
  (codeql--tramp-wrap file))

(defun codeql--test-find-file (file)
  "Return a buffer visiting FILE, a name the CLI gave, quietly.
The CLI names files by their true names, which an open buffer may
visit under another name."
  (let ((find-file-suppress-same-file-warnings t))
    (find-file-noselect (codeql--test-file file))))

(defun codeql--test-name (file)
  "Return the name of the test FILE, relative to the root of the run."
  (let ((root (plist-get codeql--test-state :root)))
    (if (and root (string-prefix-p root file))
        (substring file (length root))
      file)))

(defvar codeql-test-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'codeql-test-visit)
    (define-key map (kbd "n") #'codeql-test-next)
    (define-key map (kbd "p") #'codeql-test-previous)
    (define-key map (kbd "a") #'codeql-test-accept)
    (define-key map (kbd "A") #'codeql-test-accept-all)
    (define-key map (kbd "e") #'codeql-test-ediff)
    (define-key map (kbd "r") #'codeql-test-rerun)
    (define-key map (kbd "f") #'codeql-test-rerun-failed)
    (define-key map (kbd "C-c C-k") #'codeql-test-stop)
    map)
  "Keymap for `codeql-test-mode'.")

(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) codeql-test-mode-map
                    (kbd "RET") #'codeql-test-visit
                    "n" #'codeql-test-next
                    "p" #'codeql-test-previous
                    "a" #'codeql-test-accept
                    "A" #'codeql-test-accept-all
                    "e" #'codeql-test-ediff
                    "r" #'codeql-test-rerun
                    "f" #'codeql-test-rerun-failed
                    "q" #'quit-window))

(define-derived-mode codeql-test-mode special-mode "CodeQL-Tests"
  "Major mode for the report of a run of QL tests, see `codeql-test-run'.

\\{codeql-test-mode-map}"
  (setq-local revert-buffer-function (lambda (&rest _) (codeql-test-rerun)))
  (setq-local truncate-lines t)
  (add-hook 'kill-buffer-hook #'codeql--test-kill-process nil t))

(defun codeql--test-kill-process ()
  "Stop the test run of this report, if it is running."
  (when-let ((process (plist-get codeql--test-state :process)))
    (when (process-live-p process)
      (process-put process 'codeql-stopped t)
      (delete-process process))))

(defun codeql--test-status (result)
  "Return the status of the testCompleted RESULT: pass, fail or accepted."
  (cond ((plist-get result :pass) 'pass)
        ((member (plist-get result :test)
                 (plist-get codeql--test-state :accepted))
         'accepted)
        (t 'fail)))

(defun codeql--test-failures ()
  "Return the failing tests of this report, not accepted yet."
  (seq-filter (lambda (r) (eq (codeql--test-status r) 'fail))
              (plist-get codeql--test-state :results)))

(defun codeql--test-summary ()
  "Return a line summing up the test run of this report."
  (let* ((state codeql--test-state)
         (results (plist-get state :results))
         (count (lambda (status)
                  (seq-count (lambda (r) (eq (codeql--test-status r) status))
                             results)))
         (failed (funcall count 'fail))
         (passed (funcall count 'pass))
         (accepted (funcall count 'accepted))
         (counts (string-join
                  (delq nil
                        (list (and (> failed 0)
                                   (propertize (format "%d failed" failed)
                                               'face 'codeql-test-fail))
                              (and (> accepted 0) (format "%d accepted" accepted))
                              (format "%d passed" passed)))
                  ", ")))
    (if (plist-member state :exit)
        (format "%s in %.1f s" counts (plist-get state :elapsed))
      (format "running: %d of %d done (%s), %.0f s"
              (length results)
              (max (length results) (length (plist-get state :started)))
              counts
              (- (float-time) (plist-get state :start))))))

(defun codeql--test-stage (result)
  "Return what went wrong with the failing test RESULT."
  (let ((stage (plist-get result :failureStage))
        (expected (file-name-nondirectory (or (plist-get result :expected) ""))))
    (pcase stage
      ("COMPILATION" "does not compile")
      ("EXTRACTION" "its test database could not be extracted")
      ("RESULT"
       (if (and (plist-get result :expected)
                (not (file-exists-p (codeql--test-file
                                     (plist-get result :expected)))))
           (format "has no %s yet" expected)
         (format "results differ from %s" expected)))
      ((pred stringp) (format "fails at %s" (downcase stage)))
      (_ "fails"))))

(defun codeql--test-insert-diff (lines)
  "Insert the diff LINES of a test, fontified."
  (require 'diff-mode)
  (dolist (line lines)
    (insert "      "
            (propertize line 'face
                        (cond ((string-match-p "\\`\\(---\\|\\+\\+\\+\\)" line)
                               'diff-header)
                              ((string-prefix-p "@@" line) 'diff-hunk-header)
                              ((string-prefix-p "-" line) 'diff-removed)
                              ((string-prefix-p "+" line) 'diff-added)
                              (t 'diff-context)))
            "\n")))

(defun codeql--test-visit-position (file line column)
  "Visit FILE, a name the CLI gave, at LINE and COLUMN in another window."
  (let ((buffer (codeql--test-find-file file)))
    (pop-to-buffer buffer '(nil (inhibit-same-window . t)))
    (goto-char (point-min))
    (forward-line (1- (or line 1)))
    (forward-char (min (max 0 (1- (or column 1)))
                       (- (line-end-position) (point))))))

(defun codeql--test-insert-message (message)
  "Insert the compiler MESSAGE of a test, linking to its position."
  (let* ((position (plist-get message :position))
         (file (plist-get position :fileName))
         (line (plist-get position :line))
         (column (plist-get position :column))
         (dir (plist-get codeql--test-state :dir)))
    (insert "      ")
    (when file
      (insert-text-button
       (format "%s:%s:%s" (file-name-nondirectory file) line column)
       'action (lambda (_)
                 (let ((default-directory dir))
                   (codeql--test-visit-position file line column)))
       'help-echo (format "Visit %s at line %s" file line)
       'follow-link t)
      (insert "  "))
    (insert (propertize (downcase (or (plist-get message :severity) "error"))
                        'face (if (equal (plist-get message :severity) "WARNING")
                                  'warning
                                'error))
            ": " (or (plist-get message :message) "") "\n")))

(defun codeql--test-insert-result (result)
  "Insert the testCompleted RESULT."
  (let ((start (point))
        (status (codeql--test-status result))
        (name (codeql--test-name (plist-get result :test))))
    (pcase status
      ('pass
       (insert (propertize "PASS" 'face 'codeql-test-pass) "  " name
               (propertize
                (format "  compiled in %s ms, evaluated in %s ms"
                        (or (plist-get result :compilationMs) "?")
                        (or (plist-get result :evaluationMs) "?"))
                'face 'shadow)
               "\n"))
      ('accepted
       (insert (propertize "ACCEPTED" 'face 'codeql-test-accepted) "  " name
               (propertize
                (format "  its results are now %s"
                        (file-name-nondirectory (plist-get result :expected)))
                'face 'shadow)
               "\n"))
      (_
       (insert (propertize "FAIL" 'face 'codeql-test-fail) "  " name "  "
               (codeql--test-stage result) "\n")
       (when-let ((description (plist-get result :failureDescription)))
         (unless (and (equal (plist-get result :failureStage) "RESULT")
                      (string-prefix-p "Cannot find" description))
           (insert "      " (propertize description 'face 'shadow) "\n")))
       (mapc #'codeql--test-insert-message (plist-get result :messages))
       (codeql--test-insert-diff (plist-get result :diff))))
    (put-text-property start (point) 'codeql-test (plist-get result :test))
    (insert "\n")))

(defun codeql--test-position (pos)
  "Return where POS is, relative to the test it is in, to restore it."
  (if-let ((test (get-text-property pos 'codeql-test)))
      (list test (- pos (or (previous-single-property-change
                             (1+ pos) 'codeql-test)
                            (point-min))))
    (list nil pos)))

(defun codeql--test-restore (position)
  "Return the point of POSITION, from `codeql--test-position'."
  (pcase-let ((`(,test ,offset) position))
    (let ((start (and test (text-property-any (point-min) (point-max)
                                              'codeql-test test))))
      (min (point-max)
           (if test (+ (or start (point-min)) (if start offset 0)) offset)))))

(defun codeql--test-render ()
  "Render the test run of this report, keeping the tests at point."
  (let* ((inhibit-read-only t)
         (state codeql--test-state)
         (windows (get-buffer-window-list nil nil t))
         (here (codeql--test-position (point)))
         (positions (mapcar (lambda (w)
                              (cons w (codeql--test-position (window-point w))))
                            windows))
         (results (plist-get state :results))
         (done (mapcar (lambda (r) (plist-get r :test)) results))
         (running (seq-remove (lambda (test) (member test done))
                              (plist-get state :started))))
    (erase-buffer)
    (insert (propertize "QL tests" 'face 'bold)
            (if-let ((query (plist-get state :query)))
                (format " of %s" (file-name-nondirectory query))
              "")
            " in " (abbreviate-file-name (plist-get state :root)) "\n"
            (codeql--test-summary) "\n"
            (propertize
             "a accept  A accept all  e ediff  RET visit  n/p next/previous  r rerun  f rerun failed  C-c C-k stop"
             'face 'shadow)
            "\n\n")
    (dolist (status '(fail accepted pass))
      (dolist (result results)
        (when (eq (codeql--test-status result) status)
          (codeql--test-insert-result result))))
    (dolist (test running)
      (let ((start (point)))
        (insert (propertize "...." 'face 'shadow) "  "
                (codeql--test-name test)
                (propertize "  running" 'face 'shadow) "\n")
        (put-text-property start (point) 'codeql-test test)))
    (dolist (problem (plist-get state :problems))
      (insert (propertize (format "%s" (plist-get problem :type)) 'face 'error)
              "  "
              (codeql--test-name (or (plist-get problem :testDirectory) ""))
              "\n")
      (mapc #'codeql--test-insert-message (plist-get problem :messages)))
    (when (and (plist-member state :exit) (null results))
      (insert (propertize (if (eql 0 (plist-get state :exit))
                              "No tests found in: "
                            "codeql test run failed for: ")
                          'face 'error)
              (mapconcat #'codeql--test-name (plist-get state :targets) ", ")
              "\n\n"))
    (when-let ((stderr (plist-get state :stderr)))
      ;; the CLI exits with 1 when tests fail, and with more on errors
      (when (and (not (string-empty-p stderr))
                 (or (null results)
                     (not (memql (plist-get state :exit) '(0 1)))))
        (insert stderr "\n")))
    (goto-char (codeql--test-restore here))
    (dolist (position positions)
      (set-window-point (car position) (codeql--test-restore (cdr position))))))

(defun codeql--test-output (buffer output)
  "Handle the OUTPUT of the test run of the report BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (pcase-let ((`(,events . ,rest)
                   (codeql--test-parse-events
                    (concat (plist-get codeql--test-state :pending) output))))
        (codeql--test-set :pending rest)
        (dolist (event events)
          (pcase (plist-get event :type)
            ("testStarted"
             (codeql--test-set :started
                               (append (plist-get codeql--test-state :started)
                                       (list (plist-get event :test)))))
            ("testCompleted"
             (codeql--test-set :results
                               (append (plist-get codeql--test-state :results)
                                       (list event))))
            ((and type (pred stringp) (guard (string-suffix-p "Failed" type)))
             (codeql--test-set :problems
                               (append (plist-get codeql--test-state :problems)
                                       (list event))))))
        (when events
          (codeql--test-render))))))

(defun codeql--test-finish (buffer process stderr)
  "Finish the test run PROCESS of the report BUFFER, with STDERR its errors."
  (let ((errors (if (buffer-live-p stderr)
                    (with-current-buffer stderr
                      (string-trim
                       (replace-regexp-in-string
                        "^Process codeql tests stderr .*\n?" "" (buffer-string))))
                  "")))
    (when-let ((stderr-process (and (buffer-live-p stderr)
                                    (get-buffer-process stderr))))
      (delete-process stderr-process))
    (when (buffer-live-p stderr)
      (kill-buffer stderr))
    (when (and (buffer-live-p buffer)
               (not (process-get process 'codeql-stopped)))
      (with-current-buffer buffer
        (when (eq process (plist-get codeql--test-state :process))
          (codeql--test-set :process nil)
          (codeql--test-set :exit (process-exit-status process))
          (codeql--test-set :stderr errors)
          (codeql--test-set :elapsed (- (float-time)
                                        (plist-get codeql--test-state :start)))
          (codeql--test-render)
          (message "QL tests: %s (%s)"
                   (substring-no-properties (codeql--test-summary))
                   (buffer-name)))))))

(defun codeql--test-start ()
  "Start the test run of this report, as `codeql--test-state' describes."
  (codeql--test-kill-process)
  (let* ((buffer (current-buffer))
         (state codeql--test-state)
         (default-directory (plist-get state :dir))
         (stderr (generate-new-buffer " *codeql tests stderr*")))
    (dolist (key '(:exit :stderr :elapsed))
      (cl-remf codeql--test-state key))
    (dolist (key '(:started :results :problems :accepted))
      (codeql--test-set key nil))
    (codeql--test-set :pending "")
    (codeql--test-set :start (float-time))
    (condition-case err
        (codeql--test-set
         :process
         (make-process
          :name "codeql tests"
          :buffer nil
          :stderr stderr
          :command (plist-get state :command)
          :connection-type 'pipe
          :noquery t
          :file-handler t
          :filter (lambda (_process output) (codeql--test-output buffer output))
          :sentinel (lambda (process _event)
                      (unless (process-live-p process)
                        (codeql--test-finish buffer process stderr)))))
      (error
       (kill-buffer stderr)
       (codeql--test-set :exit -1)
       (codeql--test-set :elapsed 0)
       (codeql--test-set
        :stderr (format "Could not run %s: %s\nSet `codeql-cli' to the CodeQL CLI."
                        (car (plist-get state :command))
                        (error-message-string err)))))
    (codeql--test-render)))

(defun codeql--test-command (targets)
  "Return the CLI command running the QL tests TARGETS, local file names."
  (append (or (and (derived-mode-p 'ql-tree-sitter-mode) codeql--cli-buffer-local)
              (codeql--cli-for-host))
          (list "test" "run" "--format=betterjson" "--threads=0")
          (and (derived-mode-p 'ql-tree-sitter-mode)
               codeql--search-paths-buffer-local
               (list (format "--additional-packs=%s" (codeql--search-path))))
          (list "--")
          targets))

;;;###autoload
(defun codeql-test-run (&optional ask)
  "Run the QL tests of the current buffer and report how they go.

In a test pack, the pack of a test database `extractor', that is the
test of the current file, or the tests of its directory.  For a query of
another pack, the tests that refer to it from a .qlref file in the same
workspace.  In Dired, the marked tests and directories.  With prefix
ASK, read the test or directory to run.

The report lists the failing tests first, why they fail, their compiler
messages and the diff of their results, as the tests complete.  There,
\\<codeql-test-mode-map>\\[codeql-test-accept] accepts the results of the test at point, \\[codeql-test-ediff] compares
them with the expected ones and \\[codeql-test-rerun-failed] reruns the failing tests."
  (interactive "P")
  (let* ((spec (if ask
                   (let ((file (expand-file-name
                                (read-file-name "Run QL tests (test or directory): "
                                                nil nil t))))
                     (list :targets (list file)
                           :root (or (codeql--test-pack-p file)
                                     (file-name-directory
                                      (directory-file-name file)))))
                 (codeql--test-targets)))
         (root (file-name-as-directory
                (codeql--test-local (plist-get spec :root))))
         (targets (mapcar #'codeql--test-local (plist-get spec :targets)))
         (command (codeql--test-command targets))
         (dir default-directory)
         (buffer (get-buffer-create
                  (format "*codeql-tests: %s*"
                          (file-name-nondirectory (directory-file-name root))))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'codeql-test-mode)
        (codeql-test-mode))
      (setq default-directory dir)
      (setq codeql--test-state
            (list :targets targets :root root :query (plist-get spec :query)
                  :dir dir :command command))
      (codeql--test-start))
    (pop-to-buffer buffer '(nil (inhibit-same-window . t)))
    (message "Running %d QL test%s%s... (%s)"
             (length targets)
             (if (and (= (length targets) 1)
                      (not (file-directory-p (codeql--test-file (car targets)))))
                 ""
               "s")
             (if-let ((query (plist-get spec :query)))
                 (format " of %s" (file-name-nondirectory query))
               "")
             (buffer-name buffer))))

(defun codeql--test-report ()
  "Signal a `user-error' unless in a report of QL tests."
  (unless (and (derived-mode-p 'codeql-test-mode) codeql--test-state)
    (user-error "Not in a report of QL tests: M-x codeql-test-run runs them")))

(defun codeql-test-rerun ()
  "Run the tests of this report again."
  (interactive)
  (codeql--test-report)
  (codeql--test-start)
  (message "Running the QL tests again..."))

(defun codeql-test-rerun-failed ()
  "Run the failing tests of this report again, and only those."
  (interactive)
  (codeql--test-report)
  (let ((failures (mapcar (lambda (r) (plist-get r :test)) (codeql--test-failures))))
    (unless failures
      (user-error (if (plist-get codeql--test-state :process)
                      "No test failed yet: the run is still going"
                    "No test fails: r reruns them all")))
    (let ((command (plist-get codeql--test-state :command)))
      (codeql--test-set :targets failures)
      (codeql--test-set :command
                        (append (seq-take command (1+ (seq-position command "--")))
                                failures)))
    (codeql--test-start)
    (message "Running the %d failing QL test%s again..."
             (length failures) (if (cdr failures) "s" ""))))

(defun codeql-test-stop ()
  "Stop the test run of this report."
  (interactive)
  (codeql--test-report)
  (unless (plist-get codeql--test-state :process)
    (user-error "The tests are not running: r runs them again"))
  (codeql--test-kill-process)
  (codeql--test-set :process nil)
  (codeql--test-set :exit -1)
  (codeql--test-set :elapsed (- (float-time) (plist-get codeql--test-state :start)))
  (codeql--test-render)
  (message "Stopped the QL tests"))

(defun codeql--test-result-at-point ()
  "Return the testCompleted event of the test at point, or signal why not."
  (codeql--test-report)
  (let ((test (get-text-property (point) 'codeql-test)))
    (unless test
      (user-error "No test at point: n moves to the next one"))
    (or (seq-find (lambda (r) (equal (plist-get r :test) test))
                  (plist-get codeql--test-state :results))
        (user-error "%s is still running" (codeql--test-name test)))))

(defun codeql-test-next (&optional n)
  "Move to the Nth next test of this report."
  (interactive "p")
  (dotimes (_ (abs (or n 1)))
    (let ((pos (if (and n (< n 0))
                   (previous-single-property-change
                    (or (previous-single-property-change (1+ (point)) 'codeql-test)
                        (point-min))
                    'codeql-test)
                 (next-single-property-change (point) 'codeql-test))))
      (while (and pos (< pos (point-max))
                  (not (get-text-property pos 'codeql-test)))
        (setq pos (if (and n (< n 0))
                      (previous-single-property-change pos 'codeql-test)
                    (next-single-property-change pos 'codeql-test))))
      (if (and pos (get-text-property pos 'codeql-test))
          (goto-char pos)
        (user-error "No %s test" (if (and n (< n 0)) "previous" "next"))))))

(defun codeql-test-previous (&optional n)
  "Move to the Nth previous test of this report."
  (interactive "p")
  (codeql-test-next (- (or n 1))))

(defun codeql-test-visit ()
  "Visit the compiler message or the test at point."
  (interactive)
  (codeql--test-report)
  (if-let ((button (or (button-at (point))
                       (let ((next (next-button (line-beginning-position))))
                         (and next (<= (button-start next) (line-end-position))
                              next)))))
      (push-button (button-start button))
    (let ((test (get-text-property (point) 'codeql-test)))
      (unless test
        (user-error "No test at point: n moves to the next one"))
      (pop-to-buffer (codeql--test-find-file test)
                     '(nil (inhibit-same-window . t))))))

(defun codeql--test-accept (result)
  "Accept the results of the failing test RESULT as the expected ones."
  (let ((actual (codeql--test-file (plist-get result :actual)))
        (expected (codeql--test-file (plist-get result :expected))))
    (unless (and (plist-get result :actual) (file-exists-p actual))
      (user-error "%s has no results to accept: it %s"
                  (codeql--test-name (plist-get result :test))
                  (codeql--test-stage result)))
    (rename-file actual expected t)
    (codeql--test-set :accepted (cons (plist-get result :test)
                                      (plist-get codeql--test-state :accepted)))))

(defun codeql-test-accept ()
  "Accept the results of the failing test at point as its expected ones.
That is, its .actual file becomes its .expected file, as with
`codeql test accept'."
  (interactive)
  (let ((result (codeql--test-result-at-point)))
    (pcase (codeql--test-status result)
      ('pass (user-error "%s passes: nothing to accept"
                         (codeql--test-name (plist-get result :test))))
      ('accepted (user-error "%s was accepted already"
                             (codeql--test-name (plist-get result :test)))))
    (codeql--test-accept result)
    (codeql--test-render)
    (message "Accepted the results of %s as %s"
             (codeql--test-name (plist-get result :test))
             (file-name-nondirectory (plist-get result :expected)))))

(defun codeql-test-accept-all ()
  "Accept the results of all failing tests of this report."
  (interactive)
  (codeql--test-report)
  (let ((failures (seq-filter
                   (lambda (r)
                     (and (plist-get r :actual)
                          (file-exists-p (codeql--test-file (plist-get r :actual)))))
                   (codeql--test-failures))))
    (unless failures
      (user-error "No failing test has results to accept"))
    (when (or (not (called-interactively-p 'any))
              (y-or-n-p (format "Accept the results of %d failing test%s? "
                                (length failures)
                                (if (cdr failures) "s" ""))))
      (mapc #'codeql--test-accept failures)
      (codeql--test-render)
      (message "Accepted the results of %d test%s"
               (length failures) (if (cdr failures) "s" "")))))

(defun codeql-test-ediff ()
  "Compare the expected results of the test at point with its actual ones."
  (interactive)
  (let* ((result (codeql--test-result-at-point))
         (actual (and (plist-get result :actual)
                      (codeql--test-file (plist-get result :actual))))
         (expected (and (plist-get result :expected)
                        (codeql--test-file (plist-get result :expected)))))
    (cond ((not (and actual (file-exists-p actual)))
           (user-error "%s has no actual results to compare: it %s"
                       (codeql--test-name (plist-get result :test))
                       (if (plist-get result :pass) "passes"
                         (codeql--test-stage result))))
          ((not (file-exists-p expected))
           (pop-to-buffer (codeql--test-find-file (plist-get result :actual))
                          '(nil (inhibit-same-window . t)))
           (message "No %s yet to compare with: a accepts these results as it"
                    (file-name-nondirectory expected)))
          (t (ediff-files expected actual)))))

;;; Query x-ray

;; An x-ray of a query, like Compiler Explorer: the DIL and RA the
;; definitions of the query compile to, beside it, each definition and its
;; code in the same color.  The relations of the dumps are matched to the
;; definitions by their names, so only the query is outlined, by a small
;; tokenizer, and not the libraries it imports.

(defcustom codeql-xray-layout 'columns
  "How `codeql-xray' shows the dumps of a query.

`columns' shows the query, its DIL and its RA side by side, `single'
one dump beside the query, see `codeql-xray-kind'."
  :type '(choice (const :tag "The query, its DIL and its RA" columns)
                 (const :tag "One dump beside the query" single))
  :group 'emacs-codeql)

(defcustom codeql-xray-kind "DIL"
  "The dump beside the query, or the one shown first in the single layout."
  :type '(choice (const "DIL") (const "RA"))
  :group 'emacs-codeql)

(defface codeql-xray-1
  '((((background light)) :background "#dbe8f6" :extend t)
    (t :background "#1f3548" :extend t))
  "The first color of the definitions of a query and their code."
  :group 'emacs-codeql)

(defface codeql-xray-2
  '((((background light)) :background "#ecdff6" :extend t)
    (t :background "#3d2a48" :extend t))
  "The second color of the definitions of a query and their code."
  :group 'emacs-codeql)

(defface codeql-xray-3
  '((((background light)) :background "#dcf3e4" :extend t)
    (t :background "#21402f" :extend t))
  "The third color of the definitions of a query and their code."
  :group 'emacs-codeql)

(defface codeql-xray-4
  '((((background light)) :background "#f6ecd8" :extend t)
    (t :background "#463a22" :extend t))
  "The fourth color of the definitions of a query and their code."
  :group 'emacs-codeql)

(defface codeql-xray-5
  '((((background light)) :background "#f7dde4" :extend t)
    (t :background "#48262f" :extend t))
  "The fifth color of the definitions of a query and their code."
  :group 'emacs-codeql)

(defface codeql-xray-6
  '((((background light)) :background "#e8f3d6" :extend t)
    (t :background "#2f3f1f" :extend t))
  "The sixth color of the definitions of a query and their code."
  :group 'emacs-codeql)

(defconst codeql-xray--palette
  '((light "#dbe8f6" "#ecdff6" "#dcf3e4" "#f6ecd8" "#f7dde4" "#e8f3d6")
    (dark "#1f3548" "#3d2a48" "#21402f" "#463a22" "#48262f" "#2f3f1f"))
  "The colors of `codeql-xray-1' to `codeql-xray-6' for each background.

Past those, more are made with the hues spread by the golden ratio.")

(defvar codeql-xray--made-colors
  (mapcar (lambda (p) (cons (car p) (copy-sequence (cdr p)))) codeql-xray--palette)
  "The colors of the definitions made so far, for each background.")

(defvar codeql-xray--defined-colors 6
  "The number of faces of the colors of the definitions, `codeql-xray-1' and on.")

(defun codeql-xray--hsl (h s l)
  "Return the color of the hue H, saturation S and lightness L, from 0 to 1."
  (cl-flet ((channel (n)
              (let* ((k (mod (+ n (* h 12)) 12))
                     (a (* s (min l (- 1 l)))))
                (floor (+ (* (- l (* a (max -1 (min (- k 3) (- 9 k) 1)))) 255) 0.5)))))
    (format "#%02x%02x%02x" (channel 0) (channel 8) (channel 4))))

(defun codeql-xray--color (i background)
  "Return the I-th color, from 1, for the BACKGROUND, `light' or `dark'.

Each is different from those before it."
  (let ((colors (alist-get background codeql-xray--made-colors)))
    (while (< (length colors) i)
      (let ((n (length colors))
            (bg nil))
        (while (or (not bg) (member bg colors))
          (setq n (1+ n))
          (let ((hue (mod (+ 0.58 (* n 0.618034)) 1)))
            (setq bg (if (eq background 'light)
                         (codeql-xray--hsl hue 0.6 0.91)
                       (codeql-xray--hsl hue 0.4 0.21)))))
        (setq colors (append colors (list bg)))
        (setf (alist-get background codeql-xray--made-colors) colors)))
    (nth (1- i) colors)))

(defun codeql-xray--define-colors (n)
  "Make the faces of the colors of the definitions up to `codeql-xray-N'."
  (while (< codeql-xray--defined-colors n)
    (let* ((i (cl-incf codeql-xray--defined-colors))
           (face (intern (format "codeql-xray-%d" i))))
      (face-spec-set face `((((background light))
                             :background ,(codeql-xray--color i 'light) :extend t)
                            (t :background ,(codeql-xray--color i 'dark) :extend t)))
      (put face 'face-documentation
           (format "Color %d of the definitions of a query and their code." i)))))

(defface codeql-xray-active
  '((t :inherit region :weight bold :extend t))
  "The definition at point and its code in the x-ray."
  :group 'emacs-codeql)

(defface codeql-xray-none
  '((t :inherit font-lock-comment-face))
  "The notes of the definitions without code in the x-ray."
  :group 'emacs-codeql)

(defface codeql-xray-new
  '((t :inherit success))
  "The blocks of the x-ray of relations new since the last compile."
  :group 'emacs-codeql)

(defface codeql-xray-changed
  '((t :inherit warning))
  "The blocks of the x-ray whose code changed since the last compile."
  :group 'emacs-codeql)

(defface codeql-xray-peer
  '((t :inherit font-lock-builtin-face))
  "The bar beside the block of the relation at point, and of the same relation."
  :group 'emacs-codeql)

(defface codeql-xray-cost
  '((t :inherit font-lock-doc-face))
  "What the last run of the query cost, beside the code of the x-ray."
  :group 'emacs-codeql)

(defface codeql-xray-was
  '((t :inherit font-lock-comment-face))
  "What the run of the query before the last one cost, in the x-ray."
  :group 'emacs-codeql)

(defface codeql-xray-evaluated
  '((t :inherit font-lock-comment-face))
  "The steps of the plan the last run of the query evaluated, in the x-ray."
  :group 'emacs-codeql)

(cl-defstruct (codeql-xray--token (:constructor codeql-xray--token-create (v row &optional id))
                                  (:copier nil))
  "A token of a query: its text V, its 0-based ROW, and whether it is an ID."
  v row id)

(cl-defstruct (codeql-xray-def (:constructor codeql-xray-def-create)
                               (:copier nil))
  "A definition of a query.

KEYS name its compiled relations, like \"M::C.p/1\", KIND is one of
`predicate', `class', `newtype', `select' and `instance', SROW and EROW
are its 0-based rows, and the instantiation of a parameterized module has
its EXPR, like \"TaintTracking::Global<Config>\", and SHAPE, like
\"Global<Config>\"."
  keys kind name srow erow expr shape)

(cl-defstruct (codeql-xray-block (:constructor codeql-xray-block-create)
                                 (:copier nil))
  "The 0-based lines FIRST to LAST of a dump, defining the relations NAMES.

DIFF is `new' or `changed' when it is since the last compile."
  first last names diff)

(cl-defstruct (codeql-xray--span (:constructor codeql-xray--span-create)
                                 (:copier nil))
  "The 0-based lines FIRST to LAST of a view, showing BLOCK of DEF.

COST is the milliseconds its relations took in the last run of the query."
  first last def block cost)

(cl-defstruct (codeql-xray--fold (:constructor codeql-xray--fold-create)
                                 (:copier nil))
  "The COUNT blocks of the instance DEF, lines FIRST to LAST of a view.

CHANGED and NEW count those blocks changed and new since the last compile,
COST is the milliseconds they took in the last run of the query."
  def first last count overlay changed new cost)

(cl-defstruct (codeql-xray--view (:constructor codeql-xray--view-create)
                                 (:copier nil))
  "A buffer BUF showing the dump of KIND, as its LINES, SPANS and FOLDS.

CURRENT is the span at point, as last followed, COST the milliseconds the
code of the query took in the last run of it, and COST-BEFORE in the run
before.  BLOWUPS are the rows of the steps blowing up, STEP-ROWS the row
each evaluated step was matched with, by its line.  REGIONS are the parts
of the code of their users the definitions inlined went into, see
`codeql-xray--find-regions', and HOT the rows of the steps with their
counts, the most tuples first."
  kind buf spans lines starts comments folds current cost cost-before blowups step-rows
  regions hot)

(cl-defstruct (codeql-xray (:constructor codeql-xray--create)
                           (:copier nil))
  "The x-ray of the query in buffer SRC.

COSTS are those of the last run of the query, see `codeql-xray--costs',
BEFORE those of the run before it.  REGIONED are the definitions with
regions in the views.  SAVED is the `float-time' the query was last saved
at since the x-ray opened, so costs of runs requested before are stale."
  src path module views defs users coded mapped blocks result error unused
  index peeks active compiling elapsed proc map-cache timer last gone costs before
  regioned saved)

(defvar-local codeql-xray--state nil
  "The x-ray of the query of this buffer, or of the one it is a view of.")

(defvar-local codeql-xray--this-view nil
  "The view of the x-ray this buffer is.")

(defconst codeql-xray--not-types
  '("and" "or" "not" "exists" "forall" "forex" "if" "then" "else" "implies"
    "in" "instanceof" "any" "none" "count" "sum" "min" "max" "avg"
    "strictcount" "strictsum" "rank" "concat" "strictconcat" "unique"
    "result" "this" "super" "as" "from" "where" "select" "order" "by" "asc"
    "desc" "import" "module" "class" "newtype" "extends" "private" "cached"
    "pragma" "bindingset" "language" "deprecated" "abstract" "final"
    "override" "external" "transient" "library" "query" "additional"
    "signature" "default" "implements" "overlay" "true" "false")
  "The words that can't be the type of a predicate.")

(defconst codeql-xray--annotations
  '("private" "cached" "deprecated" "abstract" "final" "override" "external"
    "transient" "library" "query" "additional" "signature" "default"
    "extensible")
  "The annotations of definitions.")

(defconst codeql-xray--bracketed-annotations
  '("pragma" "bindingset" "language" "overlay")
  "The annotations of definitions with arguments in brackets.")

(defconst codeql-xray--clause-end
  '("class" "module" "predicate" "import" "newtype" "private" "cached" "pragma"
    "bindingset" "query" "deprecated" "abstract" "final" "additional"
    "signature" "overlay" "language")
  "The words ending the select clause of a query.")

(defun codeql-xray--word-char-p (c)
  "Return non-nil if C can be part of a QL word."
  (or (<= ?a c ?z) (<= ?A c ?Z) (<= ?0 c ?9) (eq c ?_) (eq c ?@)))

(defun codeql-xray--tokenize (lines)
  "Return a vector of the tokens of the QL source LINES, without comments."
  (let ((tokens nil)
        (in-comment nil)
        (row 0))
    (seq-doseq (line lines)
      (let ((i 0)
            (n (length line)))
        (while (< i n)
          (if in-comment
              (let ((e (string-search "*/" line i)))
                (setq in-comment (not e)
                      i (if e (+ e 2) n)))
            (let ((c (aref line i))
                  (two (substring line i (min n (+ i 2)))))
              (cond
               ((memq c '(?\s ?\t ?\n ?\r ?\f ?\v))
                (setq i (1+ i)))
               ((equal two "//")
                (setq i n))
               ((equal two "/*")
                (setq in-comment t
                      i (+ i 2)))
               ((eq c ?\")
                (let ((j (1+ i)))
                  (while (and (< j n) (/= (aref line j) ?\"))
                    (setq j (+ j (if (eq (aref line j) ?\\) 2 1))))
                  (push (codeql-xray--token-create "\"\"" row) tokens)
                  (setq i (1+ j))))
               ((codeql-xray--word-char-p c)
                (let ((j i))
                  (while (and (< j n) (codeql-xray--word-char-p (aref line j)))
                    (setq j (1+ j)))
                  (push (codeql-xray--token-create
                         (substring line i j) row (not (<= ?0 c ?9)))
                        tokens)
                  (setq i j)))
               ((equal two "::")
                (push (codeql-xray--token-create "::" row) tokens)
                (setq i (+ i 2)))
               (t
                (push (codeql-xray--token-create (string c) row) tokens)
                (setq i (1+ i)))))))
        (setq row (1+ row))))
    (vconcat (nreverse tokens))))

(defun codeql-xray--closing (tokens i)
  "Return the index of the bracket of TOKENS closing the one at index I."
  (let* ((open (codeql-xray--token-v (aref tokens i)))
         (close (cdr (assoc open '(("(" . ")") ("[" . "]") ("{" . "}") ("<" . ">")))))
         (n (length tokens))
         (depth 0)
         (j i)
         found)
    (while (and (not found) (< j n))
      (let ((v (codeql-xray--token-v (aref tokens j))))
        (cond ((equal v open) (setq depth (1+ depth)))
              ((equal v close)
               (setq depth (1- depth))
               (when (= depth 0) (setq found j)))))
      (setq j (1+ j)))
    (or found (1- n))))

(defun codeql-xray--shapes (s)
  "Return the shapes of the parameterized modules instantiated along S.

S is a module path, like \"TaintTracking::Global<Lib::Config>::Flow::p/0\",
and a shape is the last name of an instantiated module with the shapes of
its arguments, like \"Global<Config>\".  Return a cons of all the shapes,
those along S first and then those within the arguments, and the ones
along S."
  (let ((case-fold-search nil)
        (i 0)
        (n (length s))
        (nested nil))
    (cl-labels
        ((path ()
           (let ((found nil) (last nil) (result nil))
             (while (not result)
               (string-match "[^:<>,]*" s i)
               (let ((name (match-string 0 s)))
                 (setq i (match-end 0)
                       last name)
                 (when (and (< i n) (eq (aref s i) ?<))
                   (setq i (1+ i))
                   (let ((args nil) (more t))
                     (while more
                       (let ((inner (path)))
                         (push (cdr inner) args)
                         (setq nested (append nested (car inner))))
                       (setq more (and (< i n) (eq (aref s i) ?,))
                             i (1+ i)))
                     (setq last (concat name "<" (string-join (nreverse args) ",") ">")
                           found (append found (list last)))))
                 (if (and (<= (+ i 2) n) (string= (substring s i (+ i 2)) "::"))
                     (setq i (+ i 2))
                   (setq result (cons found last)))))
             result)))
      (let ((found (car (path))))
        (cons (append found nested) found)))))

(defun codeql-xray--shape (expr)
  "Return the shape of the instantiation of a parameterized module EXPR.

Like \"Global<Config>\" for \"TaintTracking::Global<Config>\"."
  (car (last (cdr (codeql-xray--shapes
                   (replace-regexp-in-string "[ \t\n\r\f\v]" "" expr))))))

(defun codeql-xray--outline (lines)
  "Return the definitions of the QL source LINES, see `codeql-xray-def'."
  (let* ((tokens (codeql-xray--tokenize lines))
         (n (length tokens))
         (defs nil)
         (scopes (list (list :prefix "")))
         (start nil)
         (query nil)
         (i 0))
    (cl-labels ((tok (k) (and (<= 0 k) (< k n) (aref tokens k)))
                (v (k) (and (tok k) (codeql-xray--token-v (aref tokens k))))
                (row (k) (codeql-xray--token-row (aref tokens k)))
                (add (def)
                  (setf (codeql-xray-def-srow def) (or start (codeql-xray-def-srow def)))
                  (push def defs)
                  (setq start nil query nil)))
      (while (< i n)
        (let* ((token (aref tokens i))
               (tv (codeql-xray--token-v token))
               (scope (car scopes))
               (prefix (plist-get scope :prefix))
               (nxt (tok (1+ i))))
          (cond
           ((equal tv "}")
            (when (cdr scopes) (pop scopes))
            (setq start nil query nil i (1+ i)))
           ((equal tv ";")
            (setq start nil query nil i (1+ i)))
           ((and (member tv codeql-xray--bracketed-annotations) (equal (v (1+ i)) "["))
            (setq start (or start (row i))
                  i (1+ (codeql-xray--closing tokens (1+ i)))))
           ((member tv codeql-xray--annotations)
            (setq start (or start (row i))
                  query (or query (equal tv "query"))
                  i (1+ i)))
           ((equal tv "import")
            (let ((j (1+ i)))
              (while (and (tok j) (= (row j) (row i)))
                (setq j (1+ j)))
              (setq start nil query nil i j)))
           ((and (member tv '("module" "class")) nxt (codeql-xray--token-id nxt))
            (let ((name (codeql-xray--token-v nxt))
                  (j (+ i 2)))
              (while (and (tok j) (not (member (v j) '("{" ";" "="))))
                (setq j (if (equal (v j) "<") (1+ (codeql-xray--closing tokens j)) (1+ j))))
              (if (equal (v j) "{")
                  (let ((key (concat prefix name))
                        (class (equal tv "class")))
                    (when class
                      (add (codeql-xray-def-create
                            :keys (list key) :kind 'class :name name :srow (row i)
                            :erow (row (codeql-xray--closing tokens j)))))
                    (setq start nil query nil)
                    (push (list :prefix (concat key (if class "." "::"))
                                :class (and class name))
                          scopes)
                    (setq i (1+ j)))
                ;; an alias, like `module M = N;', or an instantiation, like
                ;; `module F = TaintTracking::Global<Config>;'
                (let ((from (1+ j)))
                  (while (and (tok j) (not (equal (v j) ";")))
                    (setq j (1+ j)))
                  (let ((expr (mapconcat #'v (number-sequence from (1- j)) "")))
                    (when (and (equal tv "module") (string-search "<" expr))
                      ;; its relations are named after the instantiation
                      ;; in the libraries, but after NAME in the query
                      (add (codeql-xray-def-create
                            :keys (list (concat prefix name))
                            :kind 'instance :name name :expr expr
                            :shape (codeql-xray--shape expr) :srow (row i)
                            :erow (row (min j (1- n)))))))
                  (setq start nil query nil i (1+ j))))))
           ((and (equal tv "newtype") nxt (codeql-xray--token-id nxt))
            (let ((def (codeql-xray-def-create
                        :keys (list (concat prefix (codeql-xray--token-v nxt)))
                        :kind 'newtype :name (codeql-xray--token-v nxt)
                        :srow (row i) :erow (row i)))
                  (j (+ i 2)))
              (while (and (tok j)
                          (not (member (v j) codeql-xray--clause-end))
                          (not (member (v j) '("}" "from"))))
                (when (and (codeql-xray--token-id (tok j))
                           (equal (v (1+ j)) "(")
                           (member (v (1- j)) '("=" "or")))
                  (setf (codeql-xray-def-keys def)
                        (append (codeql-xray-def-keys def) (list (concat prefix (v j))))))
                (let ((last (if (member (v j) '("(" "{" "["))
                                (codeql-xray--closing tokens j)
                              j)))
                  (setf (codeql-xray-def-erow def) (row last))
                  (setq j (1+ last))))
              (add def)
              (setq i j)))
           ((and (member tv '("from" "where" "select")) (null (cdr scopes)))
            (let ((def (codeql-xray-def-create
                        :keys (list "#select") :kind 'select :name "select"
                        :srow (row i) :erow (row i)))
                  (j (1+ i)))
              (while (and (tok j) (not (member (v j) codeql-xray--clause-end)))
                (let ((last (if (member (v j) '("(" "{" "["))
                                (codeql-xray--closing tokens j)
                              j)))
                  (setf (codeql-xray-def-erow def) (row last))
                  (setq j (1+ last))))
              (add def)
              (setq i j)))
           ((and (codeql-xray--token-id token) (equal (v (1+ i)) "(") (> i 0))
            (let* ((prev (aref tokens (1- i)))
                   (charpred (equal (plist-get scope :class) tv))
                   (typed (or (and (codeql-xray--token-id prev)
                                   (not (member (codeql-xray--token-v prev)
                                                codeql-xray--not-types)))
                              (member (codeql-xray--token-v prev) '(">" "predicate"))))
                   (close (codeql-xray--closing tokens (1+ i)))
                   (after (v (1+ close))))
              (if (and (or charpred typed) (member after '("{" ";")))
                  (let ((arity 0) (depth 0)
                        (end (if (equal after "{")
                                 (codeql-xray--closing tokens (1+ close))
                               (1+ close))))
                    (cl-loop for j from (+ i 2) below close
                             for t-v = (v j)
                             do (when (= arity 0) (setq arity 1))
                             (cond ((member t-v '("(" "<" "[")) (setq depth (1+ depth)))
                                   ((member t-v '(")" ">" "]")) (setq depth (1- depth)))
                                   ((and (equal t-v ",") (= depth 0)) (setq arity (1+ arity)))))
                    (if charpred
                        ;; a class compiles to one relation with its characteristic
                        ;; predicate and its supertypes, so that belongs to the class
                        (setq start nil query nil)
                      (add (codeql-xray-def-create
                            :keys (append (list (format "%s%s/%d" prefix tv arity))
                                          (and query (list (concat "query:" tv))))
                            :kind 'predicate :name tv :srow (row i) :erow (row end))))
                    (setq i (1+ end)))
                (setq i (1+ i)))))
           (t (setq i (1+ i)))))))
    (nreverse defs)))

(defun codeql-xray--key (name module)
  "Return the key of the compiled relation NAME if it comes from MODULE.

Like \"C.p/1\" for \"#M::C.p/1#dispred#1234Merge\" of the query module M,
nil for a relation of the libraries."
  (let ((case-fold-search nil)
        (name (string-replace "`" "" name))
        (re (concat (regexp-quote module) "#?[[:xdigit:]]*::"))
        (from 0)
        (done nil)
        (key nil))
    (while (and (not done) (string-match re name from))
      (let ((s (match-beginning 0))
            (e (match-end 0)))
        ;; the query module starts the name, but for prefixes like
        ;; "project#", and is not a library module of the same name, like
        ;; "Lib::Query::p"
        (if (or (= s 0) (eq (aref name (1- s)) ?#))
            (let ((rest (substring name e)))
              ;; instantiations of parameterized modules
              (while (string-match "<[^<>]*>" rest)
                (setq rest (replace-match "" t t rest)))
              (setq done t
                    key (and (string-match "\\`[^#]+" rest) (match-string 0 rest))))
          (setq from e))))
    (cond (done key)
          ((string-prefix-p "#select" name) "#select")
          ((or (string-match "\\`\\([[:alnum:]_]+\\)#query" name)
               (string-match "\\`\\([[:alnum:]_]+\\)\\'" name))
           (concat "query:" (match-string 1 name))))))

(defun codeql-xray--relation-name (line)
  "Return the name of the relation defined by the head LINE of a dump."
  (let ((case-fold-search nil)
        (tick (string-search "`" line))
        (paren (string-search "(" line)))
    (if (and tick (or (not paren) (< tick paren)))
        (and (string-match "`\\([^`]+\\)`" line tick) (match-string 1 line))
      (and (string-match "\\([^ \t\n\r\f\v(]+\\)(" line) (match-string 1 line)))))

(defun codeql-xray--blocks (lines kind)
  "Return the blocks of the DIL or RA dump LINES, of KIND \"DIL\" or \"RA\".

A block of the DIL is a definition, separated from the others by blank
lines, and one of the RA a step of the plan, with all the relations of a
recursive layer."
  (let ((case-fold-search nil)
        (blocks nil)
        (current nil)
        (i 0))
    (seq-doseq (line lines)
      (if (equal kind "RA")
          (cond ((and (not (string-empty-p line))
                      (not (string-match-p "\\`[ \t\r\f\v]" line)))
                 (setq current (codeql-xray-block-create :first i :last i))
                 (push current blocks))
                ((and current (not (string-empty-p line)))
                 (setf (codeql-xray-block-last current) i)
                 (when (and (string-match-p "\\`  [^ \t]" line)
                            (string-match-p ":-[ \t]*\\'" line))
                   (setf (codeql-xray-block-names current)
                         (append (codeql-xray-block-names current)
                                 (list (codeql-xray--relation-name line)))))))
        (if (string-empty-p line)
            (setq current nil)
          (unless current
            (setq current (codeql-xray-block-create :first i :last i))
            (push current blocks))
          (setf (codeql-xray-block-last current) i)
          (when (and (null (codeql-xray-block-names current))
                     (not (string-match-p "\\`[ \t\r\f\v]" line))
                     (string-search "(" line))
            (setf (codeql-xray-block-names current)
                  (list (codeql-xray--relation-name line))))))
      (setq i (1+ i)))
    (nreverse blocks)))

(defun codeql-xray--lookup (by-key key)
  "Return the definition of BY-KEY of KEY, or of the longest prefix of it."
  (let ((case-fold-search nil)
        (found nil))
    (while (and (not found) key (not (string-empty-p key)))
      (setq found (gethash key by-key))
      (unless found
        (setq key (cond ((string-match "\\`\\(.*\\)\\.[^.]*\\'" key) (match-string 1 key))
                        ((string-match "\\`\\(.*\\)::[^:]*\\'" key) (match-string 1 key))))))
    found))

(defun codeql-xray--map (blocks module defs)
  "Return the BLOCKS of a dump defining the relations of the query MODULE.

Each is a cons of a block and the definition of DEFS it comes from."
  (let ((case-fold-search nil)
        (by-key (make-hash-table :test #'equal))
        (by-shape (make-hash-table :test #'equal))
        (mapped nil))
    (dolist (def defs)
      (dolist (key (codeql-xray-def-keys def))
        (unless (gethash key by-key) (puthash key def by-key)))
      (when-let* ((shape (codeql-xray-def-shape def)))
        (unless (gethash shape by-shape) (puthash shape def by-shape))))
    (dolist (block blocks)
      (let ((names (codeql-xray-block-names block))
            (def nil))
        (while (and names (not def))
          (let* ((name (pop names))
                 (key (codeql-xray--key name module)))
            (setq def (and key (codeql-xray--lookup by-key key)))
            (when (and (not def) (> (hash-table-count by-shape) 0) (string-search "<" name))
              ;; the relations of a module the query instantiates, named
              ;; after the module and its fully qualified arguments
              (dolist (shape (car (codeql-xray--shapes
                                   (replace-regexp-in-string
                                    "\\`[a-z_]*#" "" (string-replace "`" "" name)))))
                (setq def (or def (gethash shape by-shape)))))))
        (when def
          (push (cons block def) mapped))))
    (nreverse mapped)))

(defun codeql-xray--def-at (defs row)
  "Return the innermost definition of DEFS at the 0-based ROW."
  (let ((best nil))
    (dolist (def defs)
      (when (and (<= (codeql-xray-def-srow def) row (codeql-xray-def-erow def))
                 (or (not best)
                     (<= (- (codeql-xray-def-erow def) (codeql-xray-def-srow def))
                         (- (codeql-xray-def-erow best) (codeql-xray-def-srow best)))))
        (setq best def)))
    best))

(defun codeql-xray--users (lines defs)
  "Return the definitions of DEFS using each by name in the QL source LINES.

A hash table of each definition to the innermost definitions around its
uses, but itself."
  (let ((by-name (make-hash-table :test #'equal))
        (users (make-hash-table :test #'eq)))
    (dolist (def defs)
      (let ((name (codeql-xray-def-name def)))
        (puthash name (append (gethash name by-name) (list def)) by-name)))
    (seq-doseq (token (codeql-xray--tokenize lines))
      (let* ((named (and (codeql-xray--token-id token)
                         (gethash (codeql-xray--token-v token) by-name)))
             (user (and named (codeql-xray--def-at defs (codeql-xray--token-row token)))))
        (when user
          (dolist (def named)
            (when (or (< (codeql-xray-def-srow user) (codeql-xray-def-srow def))
                      (> (codeql-xray-def-erow user) (codeql-xray-def-erow def)))
              (unless (memq user (gethash def users))
                (puthash def (append (gethash def users) (list user)) users)))))))
    users))

(defun codeql-xray--bare (name)
  "Return the relation NAME without the prefixes, hashes and suffixes.

The DIL and the RA name a relation differently by those, like \"M::p/1\"
for \"num#M::p/1#dom#1234\"."
  (let ((case-fold-search nil)
        (depth 0)
        (end nil))
    (setq name (replace-regexp-in-string "\\`#" "" name))
    (setq name (replace-regexp-in-string "\\`[a-z_]+#" "" name))
    (dotimes (i (length name))
      (let ((c (aref name i)))
        (setq depth (+ depth (cond ((eq c ?<) 1) ((eq c ?>) -1) (t 0))))
        (when (and (not end) (eq c ?#) (= depth 0))
          (setq end i))))
    (if end (substring name 0 end) name)))

(defun codeql-xray--other-kind (kind)
  "Return the kind of the dump other than KIND."
  (if (equal kind "DIL") "RA" "DIL"))

(defun codeql-xray--kinds-alist (&optional value)
  "Return an alist of the kinds of dumps to VALUE, or to fresh hash tables."
  (mapcar (lambda (kind)
            (cons kind (if (eq value 'hash) (make-hash-table :test #'eq) value)))
          '("DIL" "RA")))

(defmacro codeql-xray--of (place kind)
  "The value of KIND in the alist of kinds PLACE."
  `(alist-get ,kind ,place nil nil #'equal))

;;;; Showing the x-ray

(defun codeql-xray--window (buffer)
  "Return a window showing BUFFER, if any."
  (and (buffer-live-p buffer) (get-buffer-window buffer t)))

(defun codeql-xray--row-pos (row &optional starts)
  "Return the position of the 0-based ROW of the current buffer.

STARTS is a vector of the positions of the lines, when they're known."
  (if (and starts (< row (length starts)))
      (aref starts row)
    (save-excursion
      (goto-char (point-min))
      (forward-line row)
      (point))))

(defun codeql-xray--mark (buffer kind first last face priority &optional starts)
  "Color the 0-based lines FIRST to LAST of BUFFER with FACE.

The overlay is of KIND, `base' or `active', and has PRIORITY.  STARTS
are the positions of the lines of BUFFER, when they're known."
  (with-current-buffer buffer
    (let ((ov (make-overlay (codeql-xray--row-pos first starts)
                            (codeql-xray--row-pos (1+ last) starts))))
      (overlay-put ov 'codeql-xray kind)
      (overlay-put ov 'face face)
      (overlay-put ov 'priority priority)
      ov)))

(defun codeql-xray--reveal (buffer row &optional starts)
  "Scroll a window of BUFFER to the 0-based ROW when it's out of view."
  (when-let* ((win (codeql-xray--window buffer)))
    (with-current-buffer buffer
      (let ((pos (codeql-xray--row-pos row starts)))
        (unless (pos-visible-in-window-p pos win)
          (set-window-point win pos)
          (set-window-start win pos))))))

(defun codeql-xray--comments (view)
  "Return the comments of the code of VIEW naming instantiated modules.

Each is a plist of the 0-based :row, the columns :first and :last, the
:def of its code and the :shapes of the modules instantiated along it."
  (or (codeql-xray--view-comments view)
      (setf (codeql-xray--view-comments view)
            (let ((lines (codeql-xray--view-lines view))
                  (found nil))
              (dolist (span (codeql-xray--view-spans view))
                (cl-loop for row from (codeql-xray--span-first span)
                         to (codeql-xray--span-last span)
                         for line = (if (< row (length lines)) (aref lines row) "")
                         do (let ((from 0))
                              (while (string-match "/\\*\\(.*?\\)\\*/" line from)
                                (let ((body (match-string 1 line))
                                      (first (match-beginning 0))
                                      (last (match-end 0)))
                                  (when (string-search "<" body)
                                    (push (list :row row :first first :last last
                                                :def (codeql-xray--span-def span)
                                                :shapes (cdr (codeql-xray--shapes
                                                              (replace-regexp-in-string
                                                               "[ \t]" "" body))))
                                          found))
                                  (setq from last))))))
              (or (nreverse found) (list nil))))))

(defun codeql-xray--clear (buffer kind)
  "Delete the overlays of KIND of the x-ray in BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (remove-overlays nil nil 'codeql-xray kind))))

(defun codeql-xray--mark-text (view row first last)
  "Highlight the columns FIRST to LAST of the 0-based ROW of VIEW."
  (with-current-buffer (codeql-xray--view-buf view)
    (let* ((bol (codeql-xray--row-pos row (codeql-xray--view-starts view)))
           (ov (make-overlay (+ bol first) (+ bol last))))
      (overlay-put ov 'codeql-xray 'active)
      (overlay-put ov 'face 'codeql-xray-active)
      (overlay-put ov 'priority 5000))))

(defun codeql-xray--activate (state def origin)
  "Highlight DEF of STATE in the query and its code in every view.

Reveal them in the windows but the one of ORIGIN, `source' or the view
DEF was picked in."
  (codeql-xray--clear (codeql-xray-src state) 'active)
  (dolist (view (codeql-xray-views state))
    (codeql-xray--clear (codeql-xray--view-buf view) 'active))
  (setf (codeql-xray-active state) def)
  (when def
    (codeql-xray--mark (codeql-xray-src state) 'active
                       (codeql-xray-def-srow def) (codeql-xray-def-erow def)
                       'codeql-xray-active 5000)
    (unless (eq origin 'source)
      (codeql-xray--reveal (codeql-xray-src state) (codeql-xray-def-srow def)))
    (dolist (view (codeql-xray-views state))
      (let* ((starts (codeql-xray--view-starts view))
             (first nil)
             (marked (make-hash-table :test #'equal))
             (mark (lambda (row col end)
                     (unless (gethash (cons row col) marked)
                       (puthash (cons row col) t marked)
                       (codeql-xray--mark-text view row col end))
                     (setq first (or first row)))))
        (dolist (span (codeql-xray--view-spans view))
          (when (eq (codeql-xray--span-def span) def)
            (codeql-xray--mark (codeql-xray--view-buf view) 'active
                               (codeql-xray--span-first span) (codeql-xray--span-last span)
                               'codeql-xray-active 5000 starts)
            (setq first (or first (codeql-xray--span-first span)))))
        ;; the code of its users it went into
        (dolist (region (codeql-xray--view-regions view))
          (when (eq (plist-get region :def) def)
            (funcall mark (plist-get region :row) (plist-get region :first)
                     (plist-get region :last))))
        ;; the DIL names a class inlined into its users in the types of
        ;; their variables
        (let ((mentions (mapcar (lambda (key)
                                  (format "/* %s::%s */" (codeql-xray-module state) key))
                                (codeql-xray-def-keys def)))
              (row 0))
          (when mentions
            (seq-doseq (line (codeql-xray--view-lines view))
              (dolist (mention mentions)
                (when-let* ((col (string-search mention line)))
                  (funcall mark row col (+ col (length mention)))))
              (setq row (1+ row)))))
        ;; and the types of the modules the query instantiates, in other code
        (when-let* ((shape (codeql-xray-def-shape def)))
          (dolist (c (codeql-xray--comments view))
            (when (and c (not (eq (plist-get c :def) def))
                       (member shape (plist-get c :shapes)))
              (funcall mark (plist-get c :row) (plist-get c :first) (plist-get c :last)))))
        (when (and first (not (eq origin view)))
          (codeql-xray--reveal (codeql-xray--view-buf view) first starts)))))
  (codeql-xray--refresh-folds state))

(defun codeql-xray--uncoded (state def)
  "Return the kinds of the views of STATE DEF has no code in, nor its inner ones."
  (let ((kinds nil))
    (dolist (view (codeql-xray-views state))
      (let ((coded (codeql-xray--of (codeql-xray-coded state) (codeql-xray--view-kind view))))
        (unless (cl-some (lambda (other)
                           (and (gethash other coded)
                                (>= (codeql-xray-def-srow other) (codeql-xray-def-srow def))
                                (<= (codeql-xray-def-erow other) (codeql-xray-def-erow def))))
                         (codeql-xray-defs state))
          (push (codeql-xray--view-kind view) kinds))))
    (nreverse kinds)))

(defun codeql-xray--inlined-into (state def kinds)
  "Return the definitions of STATE DEF was inlined into.

Those with code in any of KINDS, through the ones without code using it."
  (let ((users nil)
        (seen (list def)))
    (cl-labels ((visit (d)
                  (dolist (user (gethash d (codeql-xray-users state)))
                    (unless (memq user seen)
                      (push user seen)
                      (let ((missing (codeql-xray--uncoded state user)))
                        (if (cl-some (lambda (kind) (not (member kind missing))) kinds)
                            (push user users)
                          (visit user)))))))
      (visit def))
    (nreverse users)))

(defun codeql-xray--names-in (line)
  "Return the relation names in a LINE of a dump, with their columns.

Each is a plist of the :name and the columns :first and :last, the quotes
of a quoted one included, outside comments."
  (let ((case-fold-search nil)
        (out nil)
        (quoted nil)
        (from 0))
    (while (string-match "/\\*\\(?:.\\|\n\\)*?\\*/" line from)
      (push (cons (match-beginning 0) (match-end 0)) quoted)
      (setq from (match-end 0)))
    (setq from 0)
    (while (string-match "`\\([^`]+\\)`" line from)
      (push (list :first (match-beginning 0) :last (match-end 0) :name (match-string 1 line)) out)
      (push (cons (match-beginning 0) (match-end 0)) quoted)
      (setq from (match-end 0)))
    (setq from 0)
    (while (string-match "[[:alnum:]_#@$][[:alnum:]_#:.@$/]*" line from)
      (let ((first (match-beginning 0))
            (name (match-string 0 line)))
        (when (and (not (cl-some (lambda (q) (and (<= (car q) first) (< first (cdr q)))) quoted))
                   (or (string-search "::" name) (string-search "#" name)
                       (string-match-p "/[0-9]" name)))
          (push (list :first first :last (match-end 0) :name name) out))
        (setq from (match-end 0))))
    (nreverse out)))

(defun codeql-xray--component (name)
  "Return the name of the predicate or class the relation NAME is of.

Like \"getFile\" of \"#AST::AstNode.getFile/0#dispred#dec40f60Merge\"."
  (let* ((name (replace-regexp-in-string "\\`#+" "" name))
         (name (replace-regexp-in-string "<.*>" "" name))
         (name (if (string-match "\\`[^/#]*" name) (match-string 0 name) name)))
    (and (string-match "[[:alnum:]_]+\\'" name) (match-string 0 name))))

(defconst codeql-xray--not-calls
  '("exists" "forall" "forex" "count" "strictcount" "sum" "strictsum" "min" "max"
    "avg" "concat" "strictconcat" "rank" "any" "not" "if" "unique" "pragma"
    "bindingset" "language")
  "The words followed by a parenthesis that aren't calls of predicates.")

(defun codeql-xray--calls (state lines def)
  "Return the names of the predicates DEF of STATE calls in the QL LINES.

In its own code, not in the definitions inside it."
  (let* ((srow (codeql-xray-def-srow def))
         (tokens (codeql-xray--tokenize
                  (seq-subseq lines (min srow (length lines))
                              (min (1+ (codeql-xray-def-erow def)) (length lines)))))
         (names nil))
    (dotimes (i (1- (length tokens)))
      (let ((token (aref tokens i))
            (next (aref tokens (1+ i))))
        (when (and (codeql-xray--token-id token)
                   (equal (codeql-xray--token-v next) "(")
                   (not (equal (codeql-xray--token-v token) (codeql-xray-def-name def)))
                   (not (member (codeql-xray--token-v token) codeql-xray--not-calls))
                   (eq (codeql-xray--def-at (codeql-xray-defs state)
                                            (+ srow (codeql-xray--token-row token)))
                       def))
          (cl-pushnew (codeql-xray--token-v token) names :test #'equal))))
    names))

(defun codeql-xray--find-regions (state)
  "Find the code of their users the definitions of STATE inlined went into.

Where a definition without code in a dump went: its relation, those of
the predicates it calls, and for a class the types naming it in the DIL
and the columns of the variables of those types in the RA.  Set the
regions of each view, plists of the 0-based :row, the columns :first and
:last, and the :def, and the definitions of STATE with any."
  (let ((regioned (make-hash-table :test #'eq))
        (by-kind nil))
    (dolist (view (codeql-xray-views state))
      (setf (codeql-xray--view-regions view) nil)
      (push (cons (codeql-xray--view-kind view) view) by-kind))
    (when (and (codeql-xray-result state) (buffer-live-p (codeql-xray-src state)))
      (let ((lines (with-current-buffer (codeql-xray-src state)
                     (vconcat (split-string (buffer-substring-no-properties (point-min) (point-max))
                                            "\n"))))
            (module (codeql-xray-module state)))
        (dolist (def (codeql-xray-defs state))
          (let ((kinds (codeql-xray--uncoded state def)))
            (when (and kinds (not (gethash (codeql-xray-def-name def) (codeql-xray-unused state))))
              (let ((into (codeql-xray--inlined-into state def kinds))
                    (called (codeql-xray--calls state lines def))
                    (keys (codeql-xray-def-keys def))
                    (vars nil)
                    (mentions (and (eq (codeql-xray-def-kind def) 'class)
                                   (mapcar (lambda (key) (format "/* %s::%s */" module key))
                                           (codeql-xray-def-keys def)))))
                (dolist (kind '("DIL" "RA"))
                  (when-let* ((view (and (member kind kinds) (cdr (assoc kind by-kind)))))
                    (dolist (span (codeql-xray--view-spans view))
                      (when-let* ((user (codeql-xray--span-def span)))
                        (when (cl-some (lambda (into)
                                         (and (>= (codeql-xray-def-srow user) (codeql-xray-def-srow into))
                                              (<= (codeql-xray-def-erow user) (codeql-xray-def-erow into))))
                                       into)
                          (cl-loop
                           for row from (codeql-xray--span-first span)
                           to (codeql-xray--span-last span)
                           for line = (let ((lines (codeql-xray--view-lines view)))
                                        (if (< row (length lines)) (aref lines row) ""))
                           do (cl-flet ((add (first last)
                                          (push (list :row row :first first :last last :def def)
                                                (codeql-xray--view-regions view))
                                          (puthash def t regioned)))
                                (dolist (mention mentions)
                                  (let ((from 0))
                                    (while-let ((col (string-search mention line from)))
                                      (let ((end (+ col (length mention))))
                                        (add col end)
                                        ;; the variable of the type, like input of
                                        ;; /* Q::RouteInput */ DataFlowNode#4b85de1 input,
                                        (let ((decl (substring line end)))
                                          (setq decl (substring decl 0 (string-match "[,)|]" decl)))
                                          (when (string-match "\\([[:alnum:]_]+\\)[ \t]*\\'" decl)
                                            (cl-pushnew (match-string 1 decl) vars :test #'equal)))
                                        (setq from end)))))
                                (dolist (n (codeql-xray--names-in line))
                                  (when (or (member (codeql-xray--key (plist-get n :name) module) keys)
                                            (member (codeql-xray--component (plist-get n :name)) called))
                                    (add (plist-get n :first) (plist-get n :last))))
                                (when (equal kind "RA")
                                  (let ((head (string-match-p ":-[ \t]*\\'" line))
                                        (case-fold-search nil))
                                    (dolist (var vars)
                                      (let ((from 0))
                                        (while (string-match (concat "'" (regexp-quote var) "'") line from)
                                          (add (match-beginning 0) (match-end 0))
                                          (setq from (match-end 0))))
                                      (when head
                                        (let ((from 0))
                                          (while (string-match (concat "\\_<" (regexp-quote var) "\\_>")
                                                               line from)
                                            (add (match-beginning 0) (match-end 0))
                                            (setq from (match-end 0)))))))))))))))))))
        (dolist (view (codeql-xray-views state))
          (setf (codeql-xray--view-regions view) (nreverse (codeql-xray--view-regions view))))))
    (setf (codeql-xray-regioned state) regioned)))

(defun codeql-xray--region-at (view row col)
  "Return the definition of the region of VIEW at ROW and COL, if any."
  (plist-get (seq-find (lambda (region)
                         (and (= (plist-get region :row) row)
                              (<= (plist-get region :first) col)
                              (< col (plist-get region :last))))
                       (codeql-xray--view-regions view))
             :def))

(defun codeql-xray--colors (state)
  "Return a hash table of the definitions of STATE with code to their colors.

One color each."
  (let ((numbers (make-hash-table :test #'eq))
        (n 0))
    (dolist (def (codeql-xray-defs state))
      (when (and (not (gethash def numbers))
                 (or (cl-some (lambda (kind)
                                (gethash def (codeql-xray--of (codeql-xray-coded state) kind)))
                              '("DIL" "RA"))
                     (and (codeql-xray-regioned state)
                          (gethash def (codeql-xray-regioned state)))))
        (setq n (1+ n))
        (puthash def n numbers)))
    (codeql-xray--define-colors n)
    numbers))

(defun codeql-xray--face (n)
  "Return the face of the color number N."
  (intern (format "codeql-xray-%d" n)))

(defun codeql-xray--paint (state)
  "Color the definitions of the query of STATE and their code in the views."
  (codeql-xray--find-regions state)
  (let ((src (codeql-xray-src state))
        (numbers (codeql-xray--colors state)))
    (codeql-xray--clear src 'base)
    (dolist (def (codeql-xray-defs state))
      (when-let* ((n (gethash def numbers)))
        ;; inner definitions outshine the ones around them
        (codeql-xray--mark src 'base (codeql-xray-def-srow def) (codeql-xray-def-erow def)
                           (codeql-xray--face n)
                           (- 4096 (min (- (codeql-xray-def-erow def) (codeql-xray-def-srow def))
                                        4000)))))
    (dolist (view (codeql-xray-views state))
      (codeql-xray--clear (codeql-xray--view-buf view) 'base)
      (dolist (span (codeql-xray--view-spans view))
        (when-let* ((n (and (codeql-xray--span-def span)
                            (gethash (codeql-xray--span-def span) numbers))))
          (codeql-xray--mark (codeql-xray--view-buf view) 'base
                             (codeql-xray--span-first span) (codeql-xray--span-last span)
                             (codeql-xray--face n) 100 (codeql-xray--view-starts view))))
      (with-current-buffer (codeql-xray--view-buf view)
        (dolist (region (codeql-xray--view-regions view))
          (let* ((bol (codeql-xray--row-pos (plist-get region :row) (codeql-xray--view-starts view)))
                 (ov (make-overlay (+ bol (plist-get region :first)) (+ bol (plist-get region :last)))))
            (overlay-put ov 'codeql-xray 'base)
            (overlay-put ov 'codeql-xray-region t)
            (overlay-put ov 'face (codeql-xray--face (gethash (plist-get region :def) numbers)))
            (overlay-put ov 'priority 200)))))
    (when (codeql-xray-result state)
      (dolist (def (codeql-xray-defs state))
        (when-let* ((kinds (codeql-xray--uncoded state def)))
          (let* ((why (if (gethash (codeql-xray-def-name def) (codeql-xray-unused state))
                          "unused"
                        "inlined"))
                 (into (and (equal why "inlined")
                            (mapcar #'codeql-xray-def-name
                                    (codeql-xray--inlined-into state def kinds)))))
            (when into
              (setq why (concat why " into " (string-join into ", "))))
            (with-current-buffer src
              (save-excursion
                (goto-char (point-min))
                (when (= 0 (forward-line (codeql-xray-def-srow def)))
                  (let ((ov (make-overlay (line-end-position) (line-end-position))))
                    (overlay-put ov 'codeql-xray 'base)
                    (overlay-put ov 'codeql-xray-note t)
                    (overlay-put ov 'after-string
                                 (concat "  " (propertize
                                               (format "no %s: %s"
                                                       (string-join kinds " or ") why)
                                               'face 'codeql-xray-none)))))))))))))

;;;; What the last run of the query cost

(cl-defstruct (codeql-xray--cost (:constructor codeql-xray--cost-create)
                                 (:copier nil))
  "What evaluating a relation cost: MILLIS, ROWS and the evaluated PIPELINES.

HOW it came by its rows without computing them, `cached' or `empty' when
it was skipped as it reads an empty relation, and whether it was ever
COMPUTED.  Each pipeline is a plist of its :ref, its :lines, each a cons
of the line and its tuple count, its :steps, plists of the :skeleton,
:relations, :line and :count of each step, and its :scale, the rows a
step making many times as many tuples blows up, see
`codeql--performance-scale'.  BLOWUP is the largest of its steps."
  (millis 0) (rows 0) pipelines how computed blowup)

(cl-defstruct (codeql-xray--costs (:constructor codeql-xray--costs-create)
                                  (:copier nil))
  "The costs of the relations of a query run BY name, and by BARE name.

A bare name had by more than one relation has `ambiguous' for its cost.
TOTAL is the milliseconds of the whole run, ENTRY the run."
  (by (make-hash-table :test #'equal))
  (bare (make-hash-table :test #'equal))
  (total 0)
  entry)

(defun codeql-xray--unquote (line &optional regexps)
  "Return LINE without its quoted strings, the ones of REGEXPS by default."
  (dolist (re (or regexps '("'[^']*'" "`[^`]*`" "\"[^\"]*\"")) line)
    (setq line (replace-regexp-in-string re "" line t t))))

(defun codeql-xray--tokens (regexp line)
  "Return the matches of REGEXP in LINE."
  (let ((from 0) tokens)
    (while (string-match regexp line from)
      (push (match-string 0 line) tokens)
      (setq from (match-end 0)))
    (nreverse tokens)))

(defun codeql-xray--skeleton (line)
  "Return the shape of the RA step LINE: its arity, registers and operators.

Without the names the compiled and the evaluated plans call the same
relations by."
  (let ((case-fold-search nil))
    (string-join
     (seq-filter (lambda (token)
                   (or (string-match-p "\\`\\(?:{[0-9]+}\\|r[0-9]+\\|[A-Z][A-Z]+\\)\\'" token)
                       (member token '("|" "="))))
                 (codeql-xray--tokens "[{}[:alnum:]_#@:./|=]+" (codeql-xray--unquote line)))
     " ")))

(defun codeql-xray--step-p (line)
  "Return non-nil if LINE is a step of an RA pipeline."
  (string-match-p "\\`[ \t]*{[0-9]+}" line))

(defalias 'codeql-xray--return-p #'codeql--performance-return-p)

(defun codeql-xray--step-relations (line)
  "Return the bare names of the relations the RA step LINE reads, sorted."
  (let* ((line (codeql-xray--unquote line '("'[^']*'" "\"[^\"]*\"")))
         (names (mapcar (lambda (quoted) (substring quoted 1 -1))
                        (codeql-xray--tokens "`[^`]*`" line))))
    (dolist (token (codeql-xray--tokens "[[:alnum:]_#@:./]+"
                                        (codeql-xray--unquote line '("`[^`]*`"))))
      (when (or (string-search "::" token) (string-search "#" token))
        (push token names)))
    (string-join (sort (mapcar (lambda (name)
                                 (codeql-xray--bare (string-remove-prefix "cached_" name)))
                               names)
                       #'string<)
                 " ")))

(defun codeql-xray--costs (events)
  "Return the costs of the relations of the EVENTS of an evaluator log summary.

See `codeql-xray--costs' and `codeql-xray--cost'."
  (let* ((costs (codeql-xray--costs-create))
         (by (codeql-xray--costs-by costs))
         (bare (codeql-xray--costs-bare costs))
         (sizes (codeql--performance-sizes events)))
    (seq-doseq (event events)
      (when-let* ((name (plist-get event :predicateName)))
        (let ((millis (or (plist-get event :millis) 0))
              (strategy (plist-get event :evaluationStrategy))
              (cost (or (gethash name by)
                        (puthash name (codeql-xray--cost-create) by)))
              (sums (codeql--performance-step-counts event))
              ;; the rows of the relation a step making many times as many
              ;; tuples blows up
              (scale (codeql--performance-scale event sizes)))
          (cl-incf (codeql-xray--costs-total costs) millis)
          (cl-incf (codeql-xray--cost-millis cost) millis)
          (cl-incf (codeql-xray--cost-rows cost) (or (plist-get event :resultSize) 0))
          (if (member strategy '("CACHACA" "CACHE_HIT" "SENTINEL_EMPTY"))
              (unless (codeql-xray--cost-how cost)
                (setf (codeql-xray--cost-how cost)
                      (if (equal strategy "SENTINEL_EMPTY") 'empty 'cached)))
            (setf (codeql-xray--cost-computed cost) t))
          (progn
            (dolist (ref (codeql--performance-pipelines event))
              (let ((sum (gethash (car ref) sums))
                    (i 0)
                    lines steps)
                (seq-doseq (line (cdr ref))
                  (let ((n (unless (codeql-xray--return-p line)
                             (prog1 (and sum (gethash i sum))
                               (cl-incf i)))))
                    (push (cons line n) lines)
                    (when (and n scale (> (/ (float n) scale)
                                          (or (codeql-xray--cost-blowup cost) 0)))
                      (setf (codeql-xray--cost-blowup cost) (/ (float n) scale)))
                    (when (codeql-xray--step-p line)
                      (push (list :skeleton (codeql-xray--skeleton line)
                                  :relations (codeql-xray--step-relations line)
                                  :line line :count n)
                            steps))))
                (setf (codeql-xray--cost-pipelines cost)
                      (append (codeql-xray--cost-pipelines cost)
                              (list (list :ref (car ref) :lines (nreverse lines)
                                          :steps (nreverse steps) :scale scale)))))))
          ;; the evaluator names a cached relation after the cache
          (let* ((b (codeql-xray--bare (string-remove-prefix "cached_" name)))
                 (had (gethash b bare)))
            (cond ((null had) (puthash b cost bare))
                  ((not (eq had cost)) (puthash b 'ambiguous bare)))))))
    costs))

(defalias 'codeql-xray--milliseconds #'codeql--performance-milliseconds)

(defalias 'codeql-xray--count #'codeql--performance-count)

(defun codeql-xray--pad (text indent)
  "Return TEXT right-aligned in INDENT columns, a space short if it fits.

Or nil if it doesn't fit."
  (let ((width (string-width text)))
    (unless (> width indent)
      (let ((gap (if (< width indent) 1 0)))
        (concat (make-string (- indent width gap) ?\s) text (make-string gap ?\s))))))

(defun codeql-xray--indent (line)
  "Return the width of the indentation of LINE."
  (string-match "\\`[ \t]*" line)
  (match-end 0))

(defun codeql-xray--cost-of (costs name)
  "Return the cost of the relation NAME in COSTS, if known."
  (or (gethash name (codeql-xray--costs-by costs))
      (let ((cost (gethash (codeql-xray--bare name) (codeql-xray--costs-bare costs))))
        (and (codeql-xray--cost-p cost) cost))))

(defun codeql-xray--sum-costs (costs names)
  "Return the time, rows and blowup of the relations NAMES in COSTS.

As a plist of the :millis, :rows, whether any was :computed, :how the
others came by their rows, the largest :blowup, and the costs :found, or
nil if none is in COSTS."
  (let (found (millis 0) (rows 0) computed how (blowup 0))
    (dolist (name names)
      (when-let* ((c (codeql-xray--cost-of costs name)))
        (unless (memq c found)
          (push c found)
          (setq millis (+ millis (codeql-xray--cost-millis c))
                rows (+ rows (codeql-xray--cost-rows c))
                computed (or computed (codeql-xray--cost-computed c))
                how (or how (codeql-xray--cost-how c))
                blowup (max blowup (or (codeql-xray--cost-blowup c) 0))))))
    (when found
      (list :millis millis :rows rows :computed computed :how how :blowup blowup
            :found (nreverse found)))))

(defun codeql-xray--cost-text (sum)
  "Return the text of the costs SUM, see `codeql-xray--sum-costs'."
  (cond ((plist-get sum :computed)
         (format "%s · %s rows" (codeql-xray--milliseconds (plist-get sum :millis))
                 (codeql-xray--count (plist-get sum :rows))))
        ((eq (plist-get sum :how) 'cached)
         (format "cached · %s rows" (codeql-xray--count (plist-get sum :rows))))
        (t "skipped: an input is empty")))

(defun codeql-xray--blowup-text (sum)
  "Return the text of the blowup of the costs SUM, if it blows up."
  (if (>= (plist-get sum :blowup) codeql-performance-blowup)
      (format " · %s blowup" (codeql--performance-times (plist-get sum :blowup)))
    ""))

(defun codeql-xray--cost-chunks (sum before)
  "Return the text of the costs SUM with its blowup, beside the costs BEFORE."
  (concat (propertize (concat "⏱ " (codeql-xray--cost-text sum)) 'face 'codeql-xray-cost)
          (propertize (codeql-xray--blowup-text sum) 'face 'codeql-hotspots-blowup)
          (if before
              (propertize (concat "  was " (codeql-xray--cost-text before)
                                  (codeql-xray--blowup-text before))
                          'face 'codeql-xray-was)
            "")))

(defun codeql-xray--decorate-source (state)
  "Tell at the end of each definition of the query of STATE what it cost.

What its relations cost in the last run, and in the run before."
  (let ((src (codeql-xray-src state)))
    (when (buffer-live-p src)
      (with-current-buffer src
        (remove-overlays nil nil 'codeql-xray 'cost)
        (when (and (codeql-xray-costs state) (codeql-xray-result state)
                   (not (codeql-xray-error state)))
          (let ((names (make-hash-table :test #'eq)))
            (dolist (kind '("DIL" "RA"))
              (dolist (m (codeql-xray--of (codeql-xray-mapped state) kind))
                (puthash (cdr m) (append (gethash (cdr m) names)
                                         (codeql-xray-block-names (car m)))
                         names)))
            (save-excursion
              (dolist (def (codeql-xray-defs state))
                (when-let* ((sum (codeql-xray--sum-costs (codeql-xray-costs state)
                                                         (gethash def names))))
                  (let ((before (and (codeql-xray-before state)
                                     (codeql-xray--sum-costs (codeql-xray-before state)
                                                             (gethash def names))))
                        (ov nil))
                    ;; at its end, like at the ends of the blocks in the dumps
                    (goto-char (point-min))
                    (forward-line (codeql-xray-def-erow def))
                    (setq ov (make-overlay (line-end-position) (line-end-position)))
                    (overlay-put ov 'codeql-xray 'cost)
                    (overlay-put ov 'after-string
                                 (concat "  " (codeql-xray--cost-chunks sum before)))))))))))))

(defun codeql-xray--count-face (n pipeline)
  "Return the face of the tuple count N of a step of PIPELINE."
  (let ((scale (plist-get pipeline :scale)))
    (if (and scale (>= (/ (float n) scale) codeql-performance-blowup))
        'codeql-hotspots-blowup
      'codeql-xray-cost)))

(defun codeql-xray--shaped (seg pipelines used)
  "Return the first of PIPELINES not in USED with steps of the shapes of SEG.

SEG is a list of the rows of steps of a dump with their skeletons."
  (seq-find (lambda (pipeline)
              (and (not (memq pipeline used))
                   (equal (mapcar (lambda (step) (plist-get step :skeleton))
                                  (plist-get pipeline :steps))
                          (mapcar #'cdr seg))))
            pipelines))

(defun codeql-xray--decorate (state view)
  "Tell the time, rows and tuples the relations of VIEW took to evaluate.

In the last run of the query of STATE, showing the plan it evaluated
where it isn't the dumped one."
  (let ((buf (codeql-xray--view-buf view))
        (costs (codeql-xray-costs state))
        (starts (codeql-xray--view-starts view))
        (lines (codeql-xray--view-lines view))
        (rows (make-hash-table :test #'eql)))
    (with-current-buffer buf
      (remove-overlays nil nil 'codeql-xray 'cost))
    (setf (codeql-xray--view-cost view) nil
          (codeql-xray--view-cost-before view) nil
          (codeql-xray--view-blowups view) nil
          (codeql-xray--view-hot view) nil
          (codeql-xray--view-step-rows view) (make-hash-table :test #'equal))
    (dolist (span (codeql-xray--view-spans view))
      (setf (codeql-xray--span-cost span) nil))
    (dolist (fold (codeql-xray--view-folds view))
      (setf (codeql-xray--fold-cost fold) nil))
    (when (and costs (codeql-xray-result state) (not (codeql-xray-error state)))
      (setf (codeql-xray--view-cost view) 0
            (codeql-xray--view-cost-before view) (and (codeql-xray-before state) 0))
      (cl-flet* ((at (row key value)
                   ;; the decorations of ROW: an :over its indentation, :eol
                   ;; texts and :below lines
                   (let ((deco (gethash row rows)))
                     (puthash row (if (eq key :over)
                                      (plist-put deco key value)
                                    (plist-put deco key (append (plist-get deco key)
                                                                (list value))))
                              rows)))
                 (cost (text) (propertize text 'face 'codeql-xray-cost))
                 (code (text) (propertize text 'face 'codeql-xray-evaluated))
                 (gutter (row text face)
                   (let ((padded (codeql-xray--pad text (codeql-xray--indent (aref lines row)))))
                     (if padded
                         (at row :over (propertize padded 'face face))
                       (at row :eol (propertize text 'face face)))))
                 (blew-up (row)
                   (unless (eq (car (codeql-xray--view-blowups view)) row)
                     (push row (codeql-xray--view-blowups view)))))
        (dolist (span (codeql-xray--view-spans view))
          (let* ((names (codeql-xray-block-names (codeql-xray--span-block span)))
                 (sum (codeql-xray--sum-costs costs names))
                 (before (and (codeql-xray-before state)
                              (codeql-xray--sum-costs (codeql-xray-before state) names)))
                 (found (plist-get sum :found)))
            (when sum
              (setf (codeql-xray--span-cost span) (plist-get sum :millis)))
            (when (codeql-xray--span-def span)
              (cl-incf (codeql-xray--view-cost view) (or (plist-get sum :millis) 0))
              (when before
                (cl-incf (codeql-xray--view-cost-before view) (plist-get before :millis))))
            (when sum
              ;; at the end of the block, as its first line is too long to
              ;; see the end of in a column
              (at (codeql-xray--span-last span) :eol (codeql-xray--cost-chunks sum before)))
            (when (and found (equal (codeql-xray--view-kind view) "RA"))
              (let ((pipelines (apply #'append (mapcar #'codeql-xray--cost-pipelines found)))
                    (pipelines-before (apply #'append (mapcar #'codeql-xray--cost-pipelines
                                                              (plist-get before :found))))
                    (segments nil) (segment nil) (used nil) (used-before nil))
                ;; the runs of steps up to each return, each told the counts
                ;; of the evaluated pipeline of the same shape
                (cl-loop for row from (codeql-xray--span-first span)
                         to (codeql-xray--span-last span)
                         for line = (aref lines row)
                         do (cond ((codeql-xray--step-p line)
                                   (push (cons row (codeql-xray--skeleton line)) segment))
                                  ((and segment (codeql-xray--return-p line))
                                   (push (nreverse segment) segments)
                                   (setq segment nil))))
                (when segment
                  (push (nreverse segment) segments))
                (dolist (seg (nreverse segments))
                  (when-let* ((match (codeql-xray--shaped seg pipelines used)))
                    (push match used)
                    (cl-loop with was = (codeql-xray--shaped seg pipelines-before used-before)
                             initially (when was (push was used-before))
                             for (row . _) in seg
                             for step in (plist-get match :steps)
                             for i from 0
                             do (unless (gethash (plist-get step :line)
                                                 (codeql-xray--view-step-rows view))
                                  (puthash (plist-get step :line) row
                                           (codeql-xray--view-step-rows view)))
                             do (when-let* ((n (plist-get step :count)))
                                  (let ((face (codeql-xray--count-face n match))
                                        (before (and was (plist-get (nth i (plist-get was :steps))
                                                                    :count))))
                                    (gutter row (codeql-xray--count n) face)
                                    (push (cons row n) (codeql-xray--view-hot view))
                                    (when (eq face 'codeql-hotspots-blowup)
                                      (blew-up row))
                                    ;; the tuples of the same step in the run
                                    ;; compared with
                                    (when (and before (/= before n))
                                      (at row :eol (propertize
                                                    (concat "was " (codeql-xray--count before))
                                                    'face 'codeql-xray-was)))))
                             ;; the same step on other relations
                             do (unless (equal (plist-get step :relations)
                                               (codeql-xray--step-relations (aref lines row)))
                                  (let* ((line (plist-get step :line))
                                         (indent (codeql-xray--indent line)))
                                    (at row :below
                                        (concat (cost (or (codeql-xray--pad "≠" indent) "≠ "))
                                                (code (substring line indent)))))))))
                ;; the pipelines the dump has no steps of the shape of
                (when-let* ((unused (seq-remove (lambda (pipeline) (memq pipeline used))
                                                pipelines)))
                  (let ((last (codeql-xray--span-last span)))
                    (at last :below (cost "    evaluated with the statistics of the database:"))
                    (dolist (pipeline unused)
                      (when (cdr unused)
                        (at last :below (cost (format "    [%s]" (plist-get pipeline :ref)))))
                      (pcase-dolist (`(,line . ,n) (plist-get pipeline :lines))
                        (unless (equal line "")
                          (let* ((indent (codeql-xray--indent line))
                                 (text (if n (codeql-xray--count n) ""))
                                 (face (if n (codeql-xray--count-face n pipeline) 'codeql-xray-cost))
                                 (padded (codeql-xray--pad text indent)))
                            (when (eq face 'codeql-hotspots-blowup)
                              (blew-up last))
                            (at last :below
                                (if padded
                                    (concat (propertize padded 'face face)
                                            (code (substring line indent)))
                                  (concat (code line)
                                          (propertize (concat "  " text) 'face face))))))))))))))
        (setf (codeql-xray--view-blowups view)
              (sort (codeql-xray--view-blowups view) #'<))
        (setf (codeql-xray--view-hot view)
              (sort (codeql-xray--view-hot view)
                    (lambda (a b) (or (> (cdr a) (cdr b))
                                      (and (= (cdr a) (cdr b)) (< (car a) (car b)))))))
        (dolist (fold (codeql-xray--view-folds view))
          (setf (codeql-xray--fold-cost fold)
                (cl-loop for span in (codeql-xray--view-spans view)
                         when (and (>= (codeql-xray--span-first span) (codeql-xray--fold-first fold))
                                   (<= (codeql-xray--span-last span) (codeql-xray--fold-last fold)))
                         sum (or (codeql-xray--span-cost span) 0))))
        (with-current-buffer buf
          (maphash
           (lambda (row deco)
             (let ((bol (codeql-xray--row-pos row starts))
                   (eol (1- (codeql-xray--row-pos (1+ row) starts))))
               (when-let* ((over (plist-get deco :over)))
                 (let ((ov (make-overlay bol (+ bol (length over)))))
                   (overlay-put ov 'codeql-xray 'cost)
                   (overlay-put ov 'display over)))
               (when (or (plist-get deco :eol) (plist-get deco :below))
                 (let ((ov (make-overlay eol eol)))
                   (overlay-put ov 'codeql-xray 'cost)
                   (overlay-put ov 'priority 5)
                   (overlay-put ov 'codeql-xray-after
                                (concat (mapconcat (lambda (text) (concat "  " text))
                                                   (plist-get deco :eol) "")
                                        (mapconcat (lambda (line) (concat "\n" line))
                                                   (plist-get deco :below) "")))
                   (overlay-put ov 'after-string (overlay-get ov 'codeql-xray-after))))))
           rows))))))

(defun codeql-xray--load-costs (state entry)
  "Show where the time of a run of the query of STATE went.

Beside the costs of the run of the query before it.  ENTRY is the outcome
of the run, or its entry in the query history, see
`codeql-query-run-functions'."
  (let ((src (codeql-xray-src state))
        (log-path (plist-get entry :log-path))
        (query-path (plist-get entry :query-path)))
    (when (and log-path query-path (not (plist-get entry :quick-eval))
               (buffer-live-p src) (codeql-xray-path state)
               (equal (expand-file-name query-path)
                      (expand-file-name (codeql-xray-path state)))
               (file-exists-p log-path))
      (cl-flet* ((live-p ()
                   (and (buffer-live-p src)
                        (eq (buffer-local-value 'codeql-xray--state src) state)))
                 (load (before)
                   (with-current-buffer src
                     (codeql--evaluator-log-summary-async
                      log-path
                      (lambda (events)
                        (when (and events (live-p))
                          (let ((costs (codeql-xray--costs events)))
                            (setf (codeql-xray--costs-entry costs) entry
                                  (codeql-xray-costs state) costs
                                  (codeql-xray-before state) before))
                          (dolist (view (codeql-xray-views state))
                            (when (buffer-live-p (codeql-xray--view-buf view))
                              (codeql-xray--decorate state view)))
                          (codeql-xray--refresh-folds state)
                          (codeql-xray--decorate-source state)
                          (codeql-xray--update-header-lines state)))))))
        (let ((previous (codeql--previous-run src entry))
              (costs (codeql-xray-costs state))
              (before (codeql-xray-before state)))
          (cond ((not (and previous (file-exists-p (plist-get previous :log-path))))
                 (load nil))
                ((and costs (codeql--same-run-p (codeql-xray--costs-entry costs) previous))
                 (load costs))
                ((and before (codeql--same-run-p (codeql-xray--costs-entry before) previous))
                 (load before))
                (t
                 (with-current-buffer src
                   (codeql--evaluator-log-summary-async
                    (plist-get previous :log-path)
                    (lambda (events)
                      (when (live-p)
                        (load (and events
                                   (let ((costs (codeql-xray--costs events)))
                                     (setf (codeql-xray--costs-entry costs) previous)
                                     costs))))))))))))))

(defun codeql-xray--query-run (outcome)
  "Show where the time of the query run of OUTCOME went, in its x-ray."
  (when-let* ((path (plist-get outcome :query-path))
              (src (find-buffer-visiting path))
              (state (buffer-local-value 'codeql-xray--state src)))
    (codeql-xray--load-costs state outcome)))

(add-hook 'codeql-query-run-functions #'codeql-xray--query-run)

(defun codeql-xray--baseline-changed (_entry)
  "Compare the costs shown in the x-rays with the runs they compare with now."
  (dolist (buffer (buffer-list))
    (when-let* ((state (buffer-local-value 'codeql-xray--state buffer))
                (costs (and (eq (codeql-xray-src state) buffer) (codeql-xray-costs state))))
      (codeql-xray--load-costs state (codeql-xray--costs-entry costs)))))

(add-hook 'codeql-performance-baseline-functions #'codeql-xray--baseline-changed)

(defun codeql-xray--fold-text (state fold)
  "Return the line showing the closed FOLD of STATE."
  (let* ((def (codeql-xray--fold-def fold))
         (n (gethash def (codeql-xray--colors state))))
    (let ((face (cond ((eq def (codeql-xray-active state)) 'codeql-xray-active)
                      (n (codeql-xray--face n))
                      (t 'shadow))))
      (concat
       (propertize (format "▸ %s  ·  %d blocks" (codeql-xray-def-name def)
                           (codeql-xray--fold-count fold))
                   'face face)
       (mapconcat (lambda (diff)
                    (when-let* ((count (if (eq diff 'new)
                                           (codeql-xray--fold-new fold)
                                         (codeql-xray--fold-changed fold))))
                      (concat (propertize "  ·  " 'face face)
                              (propertize (format "%d %s" count diff)
                                          'face (codeql-xray--diff-face diff)))))
                  '(changed new) "")
       (when-let* ((cost (codeql-xray--fold-cost fold)))
         (concat (propertize "  ·  " 'face face)
                 (propertize (concat "⏱ " (codeql-xray--milliseconds cost))
                             'face 'codeql-xray-cost)))
       (propertize
        (format "  ·  %s  ·  %s opens"
                (codeql-xray-def-expr def)
                (codeql-xray--command-key #'codeql-xray-toggle-fold))
        'face face)))))

(defun codeql-xray--diff-face (diff)
  "Return the face of the DIFF of a block, `new' or `changed'."
  (if (eq diff 'new) 'codeql-xray-new 'codeql-xray-changed))

(defun codeql-xray--fold-closed-p (fold)
  "Return non-nil if FOLD is closed."
  (overlay-get (codeql-xray--fold-overlay fold) 'display))

(defun codeql-xray--set-fold (state fold closed)
  "Close FOLD of STATE when CLOSED, open it otherwise."
  (let* ((ov (codeql-xray--fold-overlay fold))
         (start (overlay-start ov))
         (end (overlay-end ov)))
    (overlay-put ov 'display (and closed (codeql-xray--fold-text state fold)))
    ;; the texts after the lines of a closed fold would show after its line
    (with-current-buffer (overlay-buffer ov)
      (dolist (o (overlays-in start (min (1+ end) (point-max))))
        (when (and (overlay-get o 'codeql-xray-after) (<= (overlay-start o) end))
          (overlay-put o 'after-string (unless closed (overlay-get o 'codeql-xray-after))))))))

(defun codeql-xray--refresh-folds (state)
  "Redraw the closed folds of the views of STATE."
  (dolist (view (codeql-xray-views state))
    (dolist (fold (codeql-xray--view-folds view))
      (when (codeql-xray--fold-closed-p fold)
        (codeql-xray--set-fold state fold t)))))

(defun codeql-xray--fold-at (view row)
  "Return the fold of VIEW at the 0-based ROW, if any."
  (seq-find (lambda (fold)
              (<= (codeql-xray--fold-first fold) row (codeql-xray--fold-last fold)))
            (codeql-xray--view-folds view)))

(defun codeql-xray--windows-rows (buffer)
  "Return the windows showing BUFFER with the rows and columns of their points."
  (mapcar (lambda (win)
            (with-current-buffer buffer
              (save-excursion
                (goto-char (window-point win))
                (list win (1- (line-number-at-pos)) (current-column)
                      (progn (goto-char (window-start win)) (1- (line-number-at-pos)))))))
          (get-buffer-window-list buffer nil t)))

(defun codeql-xray--draw (state view)
  "Draw the code of the definitions of the query of STATE in VIEW.

Then the blocks peeked at."
  (let* ((kind (codeql-xray--view-kind view))
         (dump (and (codeql-xray-result state)
                    (codeql-xray--of (codeql-xray-result state) kind)))
         (lines nil)
         (count 0)
         (spans nil)
         (groups nil))
    (cl-flet ((add (block def)
                (when (> count 0)
                  (push "" lines)
                  (setq count (1+ count)))
                (let ((first count))
                  (cl-loop for i from (codeql-xray-block-first block)
                           to (codeql-xray-block-last block)
                           do (push (aref dump i) lines))
                  (setq count (+ count (1+ (- (codeql-xray-block-last block)
                                              (codeql-xray-block-first block)))))
                  (push (codeql-xray--span-create :first first :last (1- count)
                                                  :def def :block block)
                        spans))))
      (if (codeql-xray-error state)
          (setq lines (reverse (codeql-xray-error state)))
        ;; the code of each definition together, in the order of the query
        (let ((order (make-hash-table :test #'eq))
              (i 0))
          (dolist (def (codeql-xray-defs state))
            (puthash def (setq i (1+ i)) order))
          (dolist (m (sort (copy-sequence (codeql-xray--of (codeql-xray-mapped state) kind))
                           (lambda (a b) (< (gethash (cdr a) order 0)
                                            (gethash (cdr b) order 0)))))
            (let ((group (car groups)))
              (unless (and group (eq (codeql-xray--fold-def group) (cdr m)))
                (setq group (codeql-xray--fold-create
                             :def (cdr m) :first (+ count (if (> count 0) 1 0)) :count 0))
                (push group groups))
              (add (car m) (cdr m))
              (setf (codeql-xray--fold-last group) (1- count))
              (cl-incf (codeql-xray--fold-count group))
              (pcase (codeql-xray-block-diff (car m))
                ('new (setf (codeql-xray--fold-new group)
                            (1+ (or (codeql-xray--fold-new group) 0))))
                ('changed (setf (codeql-xray--fold-changed group)
                                (1+ (or (codeql-xray--fold-changed group) 0))))))))
        (dolist (block (codeql-xray--of (codeql-xray-peeks state) kind))
          (add block nil))
        (when (and (codeql-xray-result state) (= count 0))
          (setq lines (list (format "-- no %s comes from %s.ql" kind (codeql-xray-module state)))))))
    (setq lines (nreverse lines))
    (let* ((buf (codeql-xray--view-buf view))
           (open (mapcar (lambda (fold) (codeql-xray-def-name (codeql-xray--fold-def fold)))
                         (seq-remove #'codeql-xray--fold-closed-p
                                     (codeql-xray--view-folds view))))
           (folded (codeql-xray--view-folds view))
           (windows (codeql-xray--windows-rows buf))
           (starts nil))
      (setf (codeql-xray--view-spans view) (nreverse spans)
            (codeql-xray--view-lines view) (vconcat lines)
            (codeql-xray--view-comments view) nil
            (codeql-xray--view-current view) nil)
      (with-current-buffer buf
        (let ((inhibit-read-only t)
              (point-row (1- (line-number-at-pos)))
              (point-col (current-column)))
          (remove-overlays)
          (erase-buffer)
          (dolist (line lines)
            (push (point) starts)
            (insert line "\n"))
          (setq starts (vconcat (nreverse starts)))
          (setf (codeql-xray--view-starts view) starts)
          ;; the blocks new or changed since the last compile
          (dolist (span (codeql-xray--view-spans view))
            (when-let* ((diff (codeql-xray-block-diff (codeql-xray--span-block span)))
                        (face (codeql-xray--diff-face diff))
                        (bol (codeql-xray--row-pos (codeql-xray--span-first span) starts))
                        (eol (1- (codeql-xray--row-pos (1+ (codeql-xray--span-first span))
                                                       starts))))
              (let ((sign (make-overlay bol bol))
                    (tag (make-overlay eol eol)))
                (overlay-put sign 'codeql-xray 'diff)
                (overlay-put sign 'priority 10)
                (overlay-put sign 'before-string
                             (propertize " " 'display
                                         `((margin left-margin)
                                           ,(propertize (if (eq diff 'new) "+" "~") 'face face))))
                (overlay-put tag 'codeql-xray 'diff)
                (overlay-put tag 'codeql-xray-after
                             (concat "  " (propertize (symbol-name diff) 'face face)))
                (overlay-put tag 'after-string (overlay-get tag 'codeql-xray-after)))))
          ;; the many relations of a module the query instantiates fold into
          ;; one line, kept open when they were
          (setf (codeql-xray--view-folds view)
                (mapcar (lambda (group)
                          (let ((ov (make-overlay
                                     (codeql-xray--row-pos (codeql-xray--fold-first group) starts)
                                     (1- (codeql-xray--row-pos
                                          (1+ (codeql-xray--fold-last group)) starts)))))
                            (overlay-put ov 'codeql-xray 'fold)
                            (setf (codeql-xray--fold-overlay group) ov)
                            group))
                        (seq-filter (lambda (group)
                                      (eq (codeql-xray-def-kind (codeql-xray--fold-def group))
                                          'instance))
                                    (nreverse groups))))
          (codeql-xray--decorate state view)
          (dolist (fold (codeql-xray--view-folds view))
            (codeql-xray--set-fold
             state fold
             (not (and folded (member (codeql-xray-def-name (codeql-xray--fold-def fold))
                                      open)))))
          (goto-char (codeql-xray--row-pos (min point-row (max 0 (1- (length lines)))) starts))
          (move-to-column point-col)
          (set-buffer-modified-p nil)))
      (dolist (w windows)
        (pcase-let ((`(,win ,row ,col ,start) w))
          (with-current-buffer buf
            (let ((last (max 0 (1- (length lines)))))
              (set-window-start win (codeql-xray--row-pos (min start last) starts) t)
              (set-window-point win (save-excursion
                                      (goto-char (codeql-xray--row-pos (min row last) starts))
                                      (move-to-column col)
                                      (point))))))))))

(defun codeql-xray--render (state)
  "Draw the views of STATE and color them and the query."
  (dolist (view (codeql-xray-views state))
    (codeql-xray--draw state view))
  (codeql-xray--paint state)
  (codeql-xray--decorate-source state)
  (codeql-xray--activate state (codeql-xray-active state) 'source)
  (codeql-xray--update-header-lines state))

(defun codeql-xray--source-lines (buffer)
  "Return the lines of BUFFER as a vector."
  (with-current-buffer buffer
    (vconcat (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n"))))

(defun codeql-xray--remap (state)
  "Map the blocks of both dumps of STATE to the definitions of the query."
  (let* ((lines (codeql-xray--source-lines (codeql-xray-src state)))
         (defs (codeql-xray--outline lines))
         ;; an edit seldom changes what the blocks map to, the keys of the
         ;; definitions
         (signature (mapconcat (lambda (def)
                                 (format "%s %s %s" (codeql-xray-def-kind def)
                                         (string-join (codeql-xray-def-keys def) " ")
                                         (or (codeql-xray-def-shape def) "")))
                               defs "\n"))
         (cache (codeql-xray-map-cache state))
         (same (and cache
                    (eq (nth 0 cache) (codeql-xray-blocks state))
                    (equal (nth 1 cache) signature)))
         (index (make-hash-table :test #'eq))
         (new (vconcat defs)))
    (when same
      (cl-loop for def in (nth 2 cache) for i from 0 do (puthash def i index)))
    (setf (codeql-xray-defs state) defs
          (codeql-xray-users state) (codeql-xray--users lines defs)
          (codeql-xray-coded state) (codeql-xray--kinds-alist 'hash))
    (dolist (kind '("DIL" "RA"))
      (setf (codeql-xray--of (codeql-xray-mapped state) kind)
            (if same
                (mapcar (lambda (m) (cons (car m) (aref new (gethash (cdr m) index))))
                        (codeql-xray--of (codeql-xray-mapped state) kind))
              (let ((blocks (codeql-xray--of (codeql-xray-blocks state) kind)))
                (and blocks (codeql-xray--map blocks (codeql-xray-module state) defs)))))
      (dolist (m (codeql-xray--of (codeql-xray-mapped state) kind))
        (puthash (cdr m) t (codeql-xray--of (codeql-xray-coded state) kind))))
    (setf (codeql-xray-map-cache state) (list (codeql-xray-blocks state) signature defs))
    ;; the active definition is the one at the same place
    (when-let* ((active (codeql-xray-active state)))
      (setf (codeql-xray-active state)
            (codeql-xray--def-at defs (codeql-xray-def-srow active))))))

(defun codeql-xray--body (lines block)
  "Return the code of BLOCK of the dump LINES without the hashes.

Hashes change with any edit."
  (let ((case-fold-search nil))
    (replace-regexp-in-string
     "#[[:xdigit:]]+\\([^[:alnum:]_]\\|\\'\\)" "\\1"
     (mapconcat (lambda (i) (aref lines i))
                (number-sequence (codeql-xray-block-first block) (codeql-xray-block-last block))
                "\n")
     t)))

(defun codeql-xray--identity (block)
  "Return the relations of BLOCK by their names without hashes."
  (string-join (sort (mapcar #'codeql-xray--bare (codeql-xray-block-names block)) #'string<)
               " "))

(defun codeql-xray--diff (old-lines old-blocks lines blocks)
  "Mark the BLOCKS of LINES new or changed since the OLD-BLOCKS of OLD-LINES.

Telling the relations by their names without hashes.  Return how many
of the old ones are gone."
  (let ((old (make-hash-table :test #'equal))
        (seen (make-hash-table :test #'equal))
        (gone 0))
    (dolist (block old-blocks)
      (let ((id (codeql-xray--identity block)))
        (puthash id (cons (codeql-xray--body old-lines block) (gethash id old)) old)))
    (dolist (block blocks)
      (let* ((id (codeql-xray--identity block))
             (bodies (gethash id old 'none)))
        (puthash id t seen)
        (setf (codeql-xray-block-diff block)
              (cond ((eq bodies 'none) 'new)
                    ((not (member (codeql-xray--body lines block) bodies)) 'changed)))))
    (dolist (block old-blocks)
      (unless (gethash (codeql-xray--identity block) seen)
        (setq gone (1+ gone))))
    gone))

(defun codeql-xray--mapped-blocks (state kind)
  "Return the blocks of the dump of KIND of STATE mapped to the query."
  (mapcar #'car (codeql-xray--of (codeql-xray-mapped state) kind)))

(defun codeql-xray--compare (state)
  "Mark the blocks of STATE changed since the last time the query compiled."
  (when-let* ((result (codeql-xray-result state)))
    (let ((last (codeql-xray-last state)))
      (setf (codeql-xray-gone state) (codeql-xray--kinds-alist))
      (when last
        (dolist (kind '("DIL" "RA"))
          (setf (codeql-xray--of (codeql-xray-gone state) kind)
                (codeql-xray--diff (codeql-xray--of (car last) kind)
                                   (codeql-xray--of (cdr last) kind)
                                   (codeql-xray--of result kind)
                                   (codeql-xray--mapped-blocks state kind)))))
      (setf (codeql-xray-last state)
            (cons result (mapcar (lambda (kind)
                                   (cons kind (codeql-xray--mapped-blocks state kind)))
                                 '("DIL" "RA")))))))

(defun codeql-xray-show (state result)
  "Show the decoded RESULT of `codeql query compile' in the x-ray STATE.

RESULT is a plist, with the :success of the compilation, its :messages,
and the lines of its :DIL and :RA."
  (setf (codeql-xray-result state) nil
        (codeql-xray-error state) nil
        (codeql-xray-blocks state) (codeql-xray--kinds-alist)
        (codeql-xray-unused state) (make-hash-table :test #'equal)
        (codeql-xray-index state) (codeql-xray--kinds-alist)
        (codeql-xray-peeks state) (codeql-xray--kinds-alist))
  (if (not (and result (plist-get result :success)))
      (setf (codeql-xray-error state)
            (cons (format "-- %s.ql doesn't compile" (codeql-xray-module state))
                  (seq-map (lambda (message)
                             (let ((p (plist-get message :position)))
                               (format "%s:%s:%s: %s"
                                       (downcase (or (plist-get message :severity) ""))
                                       (or (plist-get p :line) "?")
                                       (or (plist-get p :column) "?")
                                       (or (plist-get message :message) ""))))
                           (plist-get result :messages))))
    (setf (codeql-xray-result state)
          (list (cons "DIL" (vconcat (plist-get result :DIL)))
                (cons "RA" (vconcat (plist-get result :RA)))))
    ;; the compiler warns about what it drops for being unused
    (seq-doseq (message (plist-get result :messages))
      (let ((case-fold-search nil)
            (text (or (plist-get message :message) "")))
        (when (string-match "\\`unused [[:alpha:]]+ '\\([^']+\\)'" text)
          (puthash (match-string 1 text) t (codeql-xray-unused state)))))
    (dolist (kind '("DIL" "RA"))
      (setf (codeql-xray--of (codeql-xray-blocks state) kind)
            (codeql-xray--blocks (codeql-xray--of (codeql-xray-result state) kind) kind))))
  (codeql-xray--remap state)
  (codeql-xray--compare state)
  (codeql-xray--render state))

(defun codeql-xray--decode (output errors)
  "Return the result of `codeql query compile' from its JSON OUTPUT.

Or a failed one with the message ERRORS when OUTPUT isn't JSON."
  (let ((decoded (condition-case nil
                     (json-parse-string output :object-type 'plist :array-type 'array
                                        :null-object nil :false-object nil)
                   (error nil))))
    (if (and (vectorp decoded) (> (length decoded) 0))
        (aref decoded 0)
      (list :success nil
            :messages (vector (list :severity "ERROR" :message (string-trim errors)))))))

(defun codeql-xray--compile (state)
  "Compile the query of STATE and show its dumps."
  (when-let* ((proc (codeql-xray-proc state)))
    (setf (codeql-xray-proc state) nil)
    (delete-process proc))
  (with-current-buffer (codeql-xray-src state)
    (unless codeql--cli-buffer-local
      (user-error "The CodeQL CLI of this buffer isn't known yet"))
    (codeql--await-search-paths)
    (let* ((paths (codeql--search-path))
           (command (append codeql--cli-buffer-local
                            (list "query" "compile" "--dump-dil" "--dump-ra"
                                  "--format=json" "--threads=0")
                            (unless (string-empty-p paths)
                              (list (format "--additional-packs=%s" paths)))
                            (list "--" (codeql--tramp-unwrap (codeql-xray-path state)))))
           (stdout (generate-new-buffer " *codeql xray*"))
           (stderr (generate-new-buffer " *codeql xray stderr*"))
           (src (current-buffer)))
      (when codeql-verbose-commands
        (message "Running x-ray cmd: %s" (string-join command " ")))
      (setf (codeql-xray-compiling state) (float-time))
      (codeql-xray--update-header-lines state)
      (setf (codeql-xray-proc state)
            (make-process
             :name "codeql xray"
             :buffer stdout
             :stderr stderr
             :command command
             :connection-type 'pipe
             :noquery t
             :file-handler t
             :sentinel
             (lambda (proc _event)
               (unless (process-live-p proc)
                 (let ((output (with-current-buffer stdout (buffer-string)))
                       (errors (with-current-buffer stderr (buffer-string))))
                   (when-let* ((stderr-proc (get-buffer-process stderr)))
                     (delete-process stderr-proc))
                   (kill-buffer stdout)
                   (kill-buffer stderr)
                   (when (and (eq (codeql-xray-proc state) proc)
                              (buffer-live-p src)
                              (eq (buffer-local-value 'codeql-xray--state src) state))
                     (setf (codeql-xray-proc state) nil
                           (codeql-xray-elapsed state) (- (float-time)
                                                          (codeql-xray-compiling state))
                           (codeql-xray-compiling state) nil)
                     (codeql-xray-show state (codeql-xray--decode output errors)))))))))))

(defun codeql-xray--costs-stale-p (state)
  "Return non-nil when the costs of STATE come from a run of older code.
That is, the query was saved after the run was requested."
  (when-let* ((costs (codeql-xray-costs state))
              (saved (codeql-xray-saved state))
              (requested (plist-get (codeql-xray--costs-entry costs) :requested)))
    (< requested saved)))

(defun codeql-xray--header-line ()
  "Return the header line of an x-ray view."
  (when-let* ((view codeql-xray--this-view)
              (state codeql-xray--state))
    (let* ((kind (codeql-xray--view-kind view))
           (parts (list (concat " " kind))))
      (cond ((codeql-xray-compiling state)
             (push "compiling…" parts))
            ((codeql-xray-result state)
             (push (format "%d of %d blocks"
                           (length (codeql-xray--of (codeql-xray-mapped state) kind))
                           (length (codeql-xray--of (codeql-xray-blocks state) kind)))
                   parts)
             (push (format "%.1fs" (or (codeql-xray-elapsed state) 0)) parts)
             (when (and (buffer-live-p (codeql-xray-src state))
                        (buffer-modified-p (codeql-xray-src state)))
               (push (format "modified: %s compiles it"
                             (with-current-buffer (codeql-xray-src state)
                               (substitute-command-keys "\\[save-buffer]")))
                     parts))
             (let ((changed 0) (new 0)
                   (gone (or (codeql-xray--of (codeql-xray-gone state) kind) 0)))
               (dolist (m (codeql-xray--of (codeql-xray-mapped state) kind))
                 (pcase (codeql-xray-block-diff (car m))
                   ('changed (cl-incf changed))
                   ('new (cl-incf new))))
               (when-let* ((diffs (delq nil (list (and (> changed 0) (format "%d changed" changed))
                                                  (and (> new 0) (format "%d new" new))
                                                  (and (> gone 0) (format "%d gone" gone))))))
                 (push (string-join diffs ", ") parts)))
             (when-let* ((cost (codeql-xray--view-cost view))
                         (costs (codeql-xray-costs state)))
               (push (concat (format "⏱ %s of %s" (codeql-xray--milliseconds cost)
                                     (codeql-xray--milliseconds (codeql-xray--costs-total costs)))
                             (if (plist-get (codeql-xray--costs-entry costs) :cold) " cold" "")
                             (if-let* ((was (codeql-xray--view-cost-before view))
                                       (before (codeql-xray-before state)))
                                 (format ", %s %s of %s%s"
                                         (if (codeql--performance-baseline-p
                                              (codeql-xray--costs-entry before))
                                             "baseline"
                                           "was")
                                         (codeql-xray--milliseconds was)
                                         (codeql-xray--milliseconds
                                          (codeql-xray--costs-total before))
                                         (if (plist-get (codeql-xray--costs-entry before) :cold)
                                             " cold"
                                           ""))
                               "")
                             (if (codeql-xray--costs-stale-p state)
                                 (format " (a run before the last save: %s runs it again)"
                                         (codeql-xray--command-key #'codeql-xray-run-query))
                               ""))
                     parts))))
      (push (format "%s %s"
                    (codeql-xray--command-key #'codeql-xray-other)
                    (codeql-xray--other-kind kind))
            parts)
      (string-replace "%" "%%" (string-join (nreverse parts) "  ·  ")))))

(defun codeql-xray--update-header-lines (state)
  "Redraw the header lines of the views of STATE."
  (dolist (view (codeql-xray-views state))
    (when (buffer-live-p (codeql-xray--view-buf view))
      (with-current-buffer (codeql-xray--view-buf view)
        (force-mode-line-update)))))

;;;; Commands of the views

(defun codeql-xray--current ()
  "Return the x-ray state and view of the current buffer."
  (unless (and codeql-xray--state codeql-xray--this-view)
    (user-error "Not an x-ray of a query"))
  (list codeql-xray--state codeql-xray--this-view))

(defun codeql-xray--current-row ()
  "Return the 0-based row of point."
  (1- (line-number-at-pos)))

(defun codeql-xray--span-at (view row)
  "Return the span of VIEW at the 0-based ROW."
  (seq-find (lambda (span) (<= (codeql-xray--span-first span) row (codeql-xray--span-last span)))
            (codeql-xray--view-spans view)))

(defun codeql-xray--goto-row (state view row)
  "Go to the 0-based ROW of VIEW of STATE, opening the fold around it."
  (when-let* ((fold (codeql-xray--fold-at view row)))
    (codeql-xray--set-fold state fold nil))
  (goto-char (codeql-xray--row-pos row (codeql-xray--view-starts view))))

(defun codeql-xray--name-at-point ()
  "Return the name of the relation at point of a view."
  (let* ((line (buffer-substring-no-properties (line-beginning-position) (line-end-position)))
         (col (- (point) (line-beginning-position)))
         (from 0)
         (found nil))
    (while (and (not found) (string-match "`\\([^`]+\\)`" line from))
      (when (and (<= (match-beginning 0) col) (< col (match-end 0)))
        (setq found (match-string 1 line)))
      (setq from (match-end 0)))
    (or found
        (let ((s (min col (length line)))
              (delimiters '(?\s ?\t ?\( ?\) ?, ?`)))
          (while (and (> s 0) (not (memq (aref line (1- s)) delimiters)))
            (setq s (1- s)))
          (when (eql (string-match "[^ \t(),`]+" line s) s)
            (let ((name (match-string 0 line)))
              (unless (string-match-p "\\`#*\\'" name)
                name)))))))

(defun codeql-xray--find-block (state kind name &optional similar)
  "Return the block of the dump of KIND of STATE defining the relation NAME.

Or else, when SIMILAR, one defining a relation of the same bare name."
  (let ((index (or (codeql-xray--of (codeql-xray-index state) kind)
                   (setf (codeql-xray--of (codeql-xray-index state) kind)
                         (let ((index (make-hash-table :test #'equal)))
                           (dolist (block (codeql-xray--of (codeql-xray-blocks state) kind))
                             (dolist (n (codeql-xray-block-names block))
                               (unless (gethash n index) (puthash n block index))
                               (let ((bare (concat "bare:" (codeql-xray--bare n))))
                                 (unless (gethash bare index) (puthash bare block index)))))
                           index)))))
    (or (gethash name index)
        (gethash (replace-regexp-in-string
                  "#prev\\'" "" (replace-regexp-in-string "#prev_delta\\'" "" name))
                 index)
        (and similar (gethash (concat "bare:" (codeql-xray--bare name)) index)))))

(defun codeql-xray--show-block (state view block)
  "Go to BLOCK in VIEW of STATE, showing it below the others if it's not shown."
  (cl-flet ((jump ()
              (when-let* ((span (seq-find (lambda (span) (eq (codeql-xray--span-block span) block))
                                          (codeql-xray--view-spans view))))
                (push-mark nil t)
                (codeql-xray--goto-row state view (codeql-xray--span-first span))
                t)))
    (unless (jump)
      (setf (codeql-xray--of (codeql-xray-peeks state) (codeql-xray--view-kind view))
            (append (codeql-xray--of (codeql-xray-peeks state) (codeql-xray--view-kind view))
                    (list block)))
      (codeql-xray--render state)
      (jump))))

(defun codeql-xray--not-ready-reason (state)
  "Say why the x-ray STATE has no compiled relations to go to, or return nil."
  (cond ((codeql-xray-compiling state)
         "The query is still compiling; its relations are shown when it's done")
        ((codeql-xray-error state)
         (with-current-buffer (codeql-xray-src state)
           (substitute-command-keys
            "The last compile of the query failed; fix it and save it (\\[save-buffer]) to compile again")))
        ((not (codeql-xray-result state))
         "The query hasn't compiled yet")))

(defun codeql-xray-peek ()
  "Go to the block defining the relation at point.

A relation of the libraries is shown below the others, and
\\<codeql-xray-mode-map>\\[codeql-xray-other] then shows it in the other column too."
  (interactive)
  (pcase-let* ((`(,state ,view) (codeql-xray--current))
               (name (codeql-xray--name-at-point))
               (block (and name (codeql-xray-result state)
                           (codeql-xray--find-block state (codeql-xray--view-kind view) name))))
    (cond (block (codeql-xray--show-block state view block))
          ((codeql-xray--not-ready-reason state)
           (message "%s" (codeql-xray--not-ready-reason state)))
          (t (message "No %s defines %s" (codeql-xray--view-kind view) (or name "anything here"))))))

(defun codeql-xray-visit-definition ()
  "Go to the definition of the query the block at point comes from."
  (interactive)
  (pcase-let* ((`(,state ,view) (codeql-xray--current))
               (span (codeql-xray--span-at view (codeql-xray--current-row)))
               (src (codeql-xray-src state)))
    (if (not (and span (codeql-xray--span-def span)))
        (message "This block doesn't come from the query")
      (let ((win (or (codeql-xray--window src)
                     (display-buffer src))))
        (select-window win)
        (push-mark nil t)
        (goto-char (point-min))
        (forward-line (codeql-xray-def-srow (codeql-xray--span-def span)))))))

(defun codeql-xray--counterpart (spans here &optional strict)
  "Return the span of SPANS with the code of the definition of the span HERE.

Preferring the one of the same relation, then of the same bare relation.
When STRICT, only those."
  (let* ((names (codeql-xray-block-names (codeql-xray--span-block here)))
         (bares (mapcar #'codeql-xray--bare names))
         (first nil)
         (similar nil)
         (same nil))
    (dolist (span spans)
      (when (and (not same) (eq (codeql-xray--span-def span) (codeql-xray--span-def here)))
        (dolist (name (codeql-xray-block-names (codeql-xray--span-block span)))
          (cond ((member name names) (setq same (or same span)))
                ((and (not similar) (member (codeql-xray--bare name) bares))
                 (setq similar span))))
        (setq first (or first span))))
    (or same similar (and (not strict) first))))

(defun codeql-xray--mark-peer (view span)
  "Mark the lines of SPAN of VIEW with a bar in the margin."
  (with-current-buffer (codeql-xray--view-buf view)
    (let ((starts (codeql-xray--view-starts view))
          (bar (propertize " " 'display `((margin left-margin)
                                          ,(propertize "▌" 'face 'codeql-xray-peer)))))
      (cl-loop for row from (codeql-xray--span-first span) to (codeql-xray--span-last span)
               for pos = (codeql-xray--row-pos row starts)
               do (let ((ov (make-overlay pos pos)))
                    (overlay-put ov 'codeql-xray 'peer)
                    (overlay-put ov 'before-string bar))))))

(defun codeql-xray--follow (state view span)
  "Mark SPAN of VIEW of STATE, and the block of the same relation in the others.

Show that block, opening its fold."
  (dolist (v (codeql-xray-views state))
    (codeql-xray--clear (codeql-xray--view-buf v) 'peer))
  (when span
    (codeql-xray--mark-peer view span)
    (dolist (v (codeql-xray-views state))
      (when-let* ((target (and (not (eq v view))
                               (codeql-xray--counterpart (codeql-xray--view-spans v) span t))))
        (codeql-xray--mark-peer v target)
        (when-let* ((buf (codeql-xray--view-buf v))
                    (win (codeql-xray--window buf)))
          (let ((fold (codeql-xray--fold-at v (codeql-xray--span-first target))))
            (when (and fold (codeql-xray--fold-closed-p fold))
              (codeql-xray--set-fold state fold nil)))
          (codeql-xray--reveal buf (codeql-xray--span-first target)
                               (codeql-xray--view-starts v)))))))

(defun codeql-xray-other ()
  "Go to the other column at the code of the same relation.

Or else at the code of the same definition, or show the other dump in
the single layout."
  (interactive)
  (pcase-let* ((`(,state ,view) (codeql-xray--current))
               (kind (codeql-xray--other-kind (codeql-xray--view-kind view)))
               (other (seq-find (lambda (v)
                                  (and (equal (codeql-xray--view-kind v) kind)
                                       (codeql-xray--window (codeql-xray--view-buf v))))
                                (codeql-xray-views state))))
    (if (not other)
        (progn
          (setf (codeql-xray--view-kind view) kind)
          (codeql-xray--render state))
      (let* ((here (codeql-xray--span-at view (codeql-xray--current-row)))
             (target nil))
        (cond
         ((and here (codeql-xray--span-def here))
          (setq target (codeql-xray--counterpart (codeql-xray--view-spans other) here)))
         ((and here (codeql-xray-result state))
          ;; a block of the libraries peeked at, peeked at in the other dump too
          (let ((block nil))
            (dolist (similar '(nil t))
              (dolist (name (codeql-xray-block-names (codeql-xray--span-block here)))
                (setq block (or block (codeql-xray--find-block state kind name similar)))))
            (when block
              (cl-flet ((shown ()
                          (seq-find (lambda (span) (eq (codeql-xray--span-block span) block))
                                    (codeql-xray--view-spans other))))
                (unless (shown)
                  (setf (codeql-xray--of (codeql-xray-peeks state) kind)
                        (append (codeql-xray--of (codeql-xray-peeks state) kind) (list block)))
                  (codeql-xray--render state))
                (setq target (shown)))))))
        (unless target
          (setq target (and (codeql-xray-active state)
                            (seq-find (lambda (span) (eq (codeql-xray--span-def span)
                                                         (codeql-xray-active state)))
                                      (codeql-xray--view-spans other)))))
        (select-window (codeql-xray--window (codeql-xray--view-buf other)))
        (if target
            (codeql-xray--goto-row state other (codeql-xray--span-first target))
          (message "%s" (or (codeql-xray--not-ready-reason state)
                            (format "No %s code of the relation here" kind))))))))

(defun codeql-xray--jump-block (direction)
  "Go to the next block when DIRECTION is positive, else the previous one.

A closed fold counts as one block."
  (pcase-let ((`(,_state ,view) (codeql-xray--current)))
    (cl-flet ((shown (row)
                (let ((fold (codeql-xray--fold-at view row)))
                  (if (and fold (codeql-xray--fold-closed-p fold))
                      (codeql-xray--fold-first fold)
                    row))))
      (let ((row (shown (codeql-xray--current-row)))
            (target nil))
        (dolist (span (codeql-xray--view-spans view))
          (let ((first (shown (codeql-xray--span-first span))))
            (cond ((and (> direction 0) (> first row) (not target))
                   (setq target first))
                  ((and (< direction 0) (< first row))
                   (setq target first)))))
        (if target
            (goto-char (codeql-xray--row-pos target (codeql-xray--view-starts view)))
          (message (if (> direction 0) "No block below" "No block above")))))))

(defun codeql-xray--jump-changed (direction)
  "Go to the next block changed since the last compile when DIRECTION is positive.

Else to the previous one, opening its fold."
  (pcase-let ((`(,state ,view) (codeql-xray--current)))
    (let ((row (codeql-xray--current-row))
          (target nil))
      (dolist (span (codeql-xray--view-spans view))
        (when (codeql-xray-block-diff (codeql-xray--span-block span))
          (let ((first (codeql-xray--span-first span)))
            (cond ((and (> direction 0) (> first row) (not target))
                   (setq target first))
                  ((and (< direction 0) (< first row))
                   (setq target first))))))
      (if target
          (codeql-xray--goto-row state view target)
        (message "No %s block changed since the last compile"
                 (if (> direction 0) "next" "previous"))))))

(defun codeql-xray--jump-blowup (direction)
  "Go to the next step blowing up in the last run when DIRECTION is positive.

Else to the previous one."
  (pcase-let ((`(,state ,view) (codeql-xray--current)))
    (let* ((row (codeql-xray--current-row))
           (rows (codeql-xray--view-blowups view))
           (target (if (> direction 0)
                       (seq-find (lambda (r) (> r row)) rows)
                     (seq-find (lambda (r) (< r row)) (reverse rows)))))
      (if target
          (progn
            (push-mark nil t)
            (codeql-xray--goto-row state view target))
        (message "%s"
                 (cond (rows (if (> direction 0) "No more steps blow up below" "No more steps blow up above"))
                       ((null (codeql-xray--view-hot view))
                        (codeql-xray--no-counts-reason state view))
                       (t (format "No step of the last run makes %s times as many tuples as it reads"
                                  codeql-performance-blowup))))))))

(defun codeql-xray-next-blowup ()
  "Go to the next step making many times as many tuples as its relation reads.

Or makes, in the last run of the query, see `codeql-performance-blowup'."
  (interactive)
  (codeql-xray--jump-blowup 1))

(defun codeql-xray-previous-blowup ()
  "Go to the previous step blowing up in the last run of the query."
  (interactive)
  (codeql-xray--jump-blowup -1))

(defun codeql-xray--no-counts-reason (state view)
  "Say why VIEW of x-ray STATE has no tuple counts of steps to go to."
  (cond ((null (codeql-xray-costs state))
         (format "No counts of the steps: %s runs the query"
                 (codeql-xray--command-key #'codeql-xray-run-query)))
        ((not (equal (codeql-xray--view-kind view) "RA"))
         (format "The steps and their counts are in the RA: %s goes there"
                 (codeql-xray--command-key #'codeql-xray-other)))
        (t
         (format "No step of the last run counted tuples, as it read them from the cache: %s runs it cold"
                 (codeql-xray--command-key #'codeql-xray-run-query-cold)))))

(defun codeql-xray--jump-hot (direction)
  "Go to the step making the most tuples after the one at point.

In DIRECTION, by their number: fewer when it is positive, more else."
  (pcase-let ((`(,state ,view) (codeql-xray--current)))
    (let* ((hot (codeql-xray--view-hot view))
           (row (codeql-xray--current-row))
           (at (cl-position row hot :key #'car))
           (i (if at (+ at direction) (if (> direction 0) 0 (1- (length hot))))))
      (cond ((null hot)
             (message "%s" (codeql-xray--no-counts-reason state view)))
            ((not (< -1 i (length hot)))
             (message (if (> direction 0) "No step makes fewer tuples" "No step makes more tuples")))
            (t
             (push-mark nil t)
             (codeql-xray--goto-row state view (car (nth i hot)))
             (message "Step %d of %d by tuples: %s" (1+ i) (length hot)
                      (codeql-xray--count (cdr (nth i hot)))))))))

(defun codeql-xray-next-hot ()
  "Go to the step making the most tuples after the one at point, by their number."
  (interactive)
  (codeql-xray--jump-hot 1))

(defun codeql-xray-previous-hot ()
  "Go to the step making the fewest tuples more than the one at point."
  (interactive)
  (codeql-xray--jump-hot -1))

(defun codeql-xray-reveal (query name &optional step)
  "Go to the block of the relation NAME in the RA of an x-ray of QUERY.

At the line of its evaluated step STEP, if it has it: the step it was
matched with, the same step, or one of its shape.  Return nil without an
RA of the query in a window."
  (catch 'done
    (dolist (buf (buffer-list))
      (when-let* ((view (buffer-local-value 'codeql-xray--this-view buf))
                  (state (buffer-local-value 'codeql-xray--state buf))
                  (win (and (equal (codeql-xray--view-kind view) "RA")
                            (codeql-xray--window buf))))
        (when (and (codeql-xray-path state) (codeql-xray-result state)
                   (equal (expand-file-name (codeql-xray-path state))
                          (expand-file-name query)))
          (let ((block (or (codeql-xray--find-block state "RA" name t)
                           (throw 'done nil))))
            (cl-flet ((span-of ()
                        (seq-find (lambda (span) (eq (codeql-xray--span-block span) block))
                                  (codeql-xray--view-spans view))))
              (unless (span-of)
                (setf (codeql-xray--of (codeql-xray-peeks state) "RA")
                      (append (codeql-xray--of (codeql-xray-peeks state) "RA") (list block)))
                (codeql-xray--render state))
              (let* ((span (or (span-of) (throw 'done nil)))
                     (first (codeql-xray--span-first span))
                     (last (codeql-xray--span-last span))
                     (lines (codeql-xray--view-lines view))
                     (row (and step (codeql-xray--view-step-rows view)
                               (gethash step (codeql-xray--view-step-rows view)))))
                (unless (and row (<= first row last))
                  (setq row nil))
                (when step
                  (setq row (or row
                                (cl-loop for r from first to last
                                         when (equal (aref lines r) step) return r)
                                (let ((skeleton (codeql-xray--skeleton step)))
                                  (cl-loop for r from first to last
                                           when (and (codeql-xray--step-p (aref lines r))
                                                     (equal (codeql-xray--skeleton (aref lines r))
                                                            skeleton))
                                           return r)))))
                (select-window win)
                (push-mark nil t)
                (codeql-xray--goto-row state view (or row first))
                (throw 'done t)))))))
    nil))

(defun codeql-xray-next-change ()
  "Go to the next block changed since the last compile."
  (interactive)
  (codeql-xray--jump-changed 1))

(defun codeql-xray-previous-change ()
  "Go to the previous block changed since the last compile."
  (interactive)
  (codeql-xray--jump-changed -1))

(defun codeql-xray-next-block ()
  "Go to the next block, a closed fold counting as one."
  (interactive)
  (codeql-xray--jump-block 1))

(defun codeql-xray-previous-block ()
  "Go to the previous block, a closed fold counting as one."
  (interactive)
  (codeql-xray--jump-block -1))

(defun codeql-xray-toggle-fold ()
  "Open or close the fold of the relations of an instantiated module at point."
  (interactive)
  (pcase-let* ((`(,state ,view) (codeql-xray--current))
               (fold (codeql-xray--fold-at view (codeql-xray--current-row))))
    (if (not fold)
        (message "No instantiated module here")
      (codeql-xray--set-fold state fold (not (codeql-xray--fold-closed-p fold)))
      (goto-char (codeql-xray--row-pos (codeql-xray--fold-first fold)
                                       (codeql-xray--view-starts view))))))

(defun codeql-xray-recompile ()
  "Compile the query of the x-ray again."
  (interactive)
  (codeql-xray--compile (car (codeql-xray--current))))

(defun codeql-xray-run-query ()
  "Run the query of the x-ray, to see what its code costs."
  (interactive)
  (let ((src (codeql-xray-src (car (codeql-xray--current)))))
    (unless (buffer-live-p src)
      (user-error "The query of this x-ray is gone"))
    (with-current-buffer src
      (let ((mark-active nil))
        (codeql-query-server-run-query)))))

(defun codeql-xray-run-query-cold ()
  "Run the query of the x-ray with an empty cache, for times to compare.

See `codeql-query-server-run-query-cold'."
  (interactive)
  (let ((src (codeql-xray-src (car (codeql-xray--current)))))
    (unless (buffer-live-p src)
      (user-error "The query of this x-ray is gone"))
    (with-current-buffer src
      (codeql-query-server-run-query-cold))))

(defun codeql-xray-pin-baseline ()
  "Pin the last run of the query as the baseline the later runs compare with.

Or unpin it."
  (interactive)
  (let ((src (codeql-xray-src (car (codeql-xray--current)))))
    (cond ((not (buffer-live-p src))
           (message "The query of this x-ray was killed, so it has no runs: %s closes the x-ray"
                         (codeql-xray--command-key #'codeql-xray-quit)))
          ((car (codeql--query-runs src))
           (codeql-performance-pin (car (codeql--query-runs src))))
          (t
           (message "No run of the query to pin yet: %s runs it"
                         (codeql-xray--command-key #'codeql-xray-run-query))))))

(defun codeql-xray-quit ()
  "Close the x-ray."
  (interactive)
  (codeql-xray-close (car (codeql-xray--current))))

(defvar codeql-xray-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "TAB") #'codeql-xray-other)
    (define-key map (kbd "RET") #'codeql-xray-visit-definition)
    (define-key map (kbd "M-.") #'codeql-xray-peek)
    (define-key map (kbd ".") #'codeql-xray-peek)
    (define-key map (kbd "n") #'codeql-xray-next-block)
    (define-key map (kbd "p") #'codeql-xray-previous-block)
    (define-key map (kbd "M-n") #'codeql-xray-next-change)
    (define-key map (kbd "M-p") #'codeql-xray-previous-change)
    (define-key map (kbd "]") #'codeql-xray-next-blowup)
    (define-key map (kbd "[") #'codeql-xray-previous-blowup)
    (define-key map (kbd "}") #'codeql-xray-next-hot)
    (define-key map (kbd "{") #'codeql-xray-previous-hot)
    (define-key map (kbd "H") #'codeql-query-hotspots)
    (define-key map (kbd "B") #'codeql-xray-pin-baseline)
    (define-key map (kbd "P") #'codeql-xray-run-query-cold)
    (define-key map (kbd "o") #'codeql-xray-toggle-fold)
    (define-key map (kbd "g") #'codeql-xray-recompile)
    (define-key map (kbd "r") #'codeql-xray-run-query)
    (define-key map (kbd "q") #'codeql-xray-quit)
    map)
  "Keymap for `codeql-xray-mode'.")

(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) codeql-xray-mode-map
                    (kbd "TAB") #'codeql-xray-other
                    (kbd "RET") #'codeql-xray-visit-definition
                    "gd" #'codeql-xray-peek
                    "]]" #'codeql-xray-next-block
                    "[[" #'codeql-xray-previous-block
                    "]c" #'codeql-xray-next-change
                    "[c" #'codeql-xray-previous-change
                    "]x" #'codeql-xray-next-blowup
                    "[x" #'codeql-xray-previous-blowup
                    "]h" #'codeql-xray-next-hot
                    "[h" #'codeql-xray-previous-hot
                    "H" #'codeql-query-hotspots
                    "B" #'codeql-xray-pin-baseline
                    "P" #'codeql-xray-run-query-cold
                    "o" #'codeql-xray-toggle-fold
                    "zo" #'codeql-xray-toggle-fold
                    "zc" #'codeql-xray-toggle-fold
                    "za" #'codeql-xray-toggle-fold
                    "gr" #'codeql-xray-recompile
                    "r" #'codeql-xray-recompile
                    "p" #'codeql-xray-run-query
                    "q" #'codeql-xray-quit))

(defun codeql-xray--command-key (command)
  "Return the key of COMMAND in the x-ray columns, as text for a message.
With evil, the key in the evil state of the columns, as `p' runs the
query there rather than `r'.  Else M-x COMMAND."
  (let* ((state (and (bound-and-true-p evil-mode)
                     (fboundp 'evil-initial-state)
                     (evil-initial-state 'codeql-xray-mode
                                         (bound-and-true-p evil-default-state))))
         (evil-map (and (memq state '(normal motion))
                        (fboundp 'evil-get-auxiliary-keymap)
                        (evil-get-auxiliary-keymap codeql-xray-mode-map state)))
         (keys (or (and evil-map (where-is-internal command evil-map t))
                   (let ((keys (where-is-internal command codeql-xray-mode-map t)))
                     ;; unless evil binds those keys to another command
                     (and keys
                          (not (and evil-map
                                    (let ((other (lookup-key evil-map keys)))
                                      (and other (not (numberp other))
                                           (not (eq other command))))))
                          keys)))))
    (if keys (key-description keys) (format "M-x %s" command))))

(defconst codeql-xray-font-lock-keywords
  `((,(regexp-opt '("EVALUATE" "NONRECURSIVE" "RECURSIVE" "RELATION" "LAYER" "JOIN"
                    "WITH" "ON" "FIRST" "OUTPUT" "SCAN" "AND" "NOT" "REWRITE" "TEST"
                    "KEEPING" "SENTINEL" "return" "rec" "SYNTHETIC" "UNION" "EMPTY"
                    "PROJECT" "STREAM" "DEDUP" "AGGREGATE" "INVOKE" "HIGHER-ORDER"
                    "exists" "and" "or" "not" "forall" "forex" "if" "then" "else"
                    "none" "any" "result" "this")
                  'words)
     . font-lock-keyword-face)
    ("`[^`\n]+`" . font-lock-variable-name-face)
    ("/\\*.*?\\*/" 0 font-lock-comment-face t)
    ("\\[\\[\\[.*\\]\\]\\]" . font-lock-comment-face)
    ("{[0-9]+}" . font-lock-constant-face)
    ("\"\\(?:[^\"\\\n]\\|\\\\.\\)*\"" . font-lock-string-face))
  "The highlighting of the DIL and RA in `codeql-xray-mode'.")

(define-derived-mode codeql-xray-mode special-mode "CodeQL-X-Ray"
  "Major mode for the DIL or RA of a query, beside it.

\\{codeql-xray-mode-map}"
  (setq-local truncate-lines t)
  (setq-local left-margin-width 2)
  (setq-local font-lock-defaults '(codeql-xray-font-lock-keywords t))
  (setq-local header-line-format '(:eval (codeql-xray--header-line)))
  (setq-local revert-buffer-function (lambda (&rest _) (codeql-xray-recompile))))

(defun codeql-xray--view-post-command ()
  "Highlight the definition of the block at point of a view.

And follow the relation of the block at point across the views."
  (when-let* ((state codeql-xray--state)
              (view codeql-xray--this-view))
    (let* ((row (codeql-xray--current-row))
           (span (codeql-xray--span-at view row))
           (def (or (codeql-xray--region-at view row (- (point) (line-beginning-position)))
                    (and span (codeql-xray--span-def span))))
           (fold (codeql-xray--fold-at view row)))
      (when (and def (not (eq def (codeql-xray-active state))))
        (codeql-xray--activate state def view))
      ;; a closed fold stands for all of its blocks
      (when (and fold (codeql-xray--fold-closed-p fold))
        (setq span nil))
      (unless (eq span (codeql-xray--view-current view))
        (setf (codeql-xray--view-current view) span)
        (codeql-xray--follow state view span)))))

(defun codeql-xray--source-post-command ()
  "Highlight the definition at point of the query and its code."
  (when-let* ((state codeql-xray--state))
    (let ((def (codeql-xray--def-at (codeql-xray-defs state) (codeql-xray--current-row))))
      (unless (eq def (codeql-xray-active state))
        (codeql-xray--activate state def 'source)))))

(defun codeql-xray--source-changed (&rest _)
  "Map the code to the definitions of the edited query, once idle."
  (when-let* ((state codeql-xray--state))
    (when (codeql-xray-timer state)
      (cancel-timer (codeql-xray-timer state)))
    (setf (codeql-xray-timer state)
          (run-with-idle-timer
           0.3 nil
           (lambda ()
             (setf (codeql-xray-timer state) nil)
             (when (and (buffer-live-p (codeql-xray-src state))
                        (eq (buffer-local-value 'codeql-xray--state (codeql-xray-src state))
                            state))
               (codeql-xray--remap state)
               (codeql-xray--render state)
               ;; "modified" in the header lines
               (codeql-xray--update-header-lines state)))))))

(defun codeql-xray--source-saved ()
  "Compile the saved query again."
  (when codeql-xray--state
    (setf (codeql-xray-saved codeql-xray--state) (float-time))
    (codeql-xray--compile codeql-xray--state)))

(defun codeql-xray--source-killed ()
  "Close the x-ray of the killed query."
  (when codeql-xray--state
    (codeql-xray-close codeql-xray--state)))

(defun codeql-xray--view-killed ()
  "Forget the killed view, closing the x-ray with the last one."
  (when-let* ((state codeql-xray--state)
              (view codeql-xray--this-view))
    (dolist (win (get-buffer-window-list (current-buffer) nil t))
      (unless (one-window-p t (window-frame win))
        (delete-window win)))
    (setf (codeql-xray-views state) (delq view (codeql-xray-views state)))
    (cond ((null (codeql-xray-views state))
           (codeql-xray--teardown state))
          ((buffer-live-p (codeql-xray-src state))
           (run-at-time 0 nil (lambda ()
                                (when (eq (buffer-local-value 'codeql-xray--state
                                                              (codeql-xray-src state))
                                          state)
                                  (codeql-xray--paint state))))))))

(defun codeql-xray--teardown (state)
  "Stop the x-ray STATE, leaving its views alone."
  (let ((src (codeql-xray-src state)))
    (when-let* ((proc (codeql-xray-proc state)))
      (setf (codeql-xray-proc state) nil)
      (delete-process proc))
    (when (codeql-xray-timer state)
      (cancel-timer (codeql-xray-timer state)))
    (when (buffer-live-p src)
      (with-current-buffer src
        (when (eq codeql-xray--state state)
          (remove-overlays nil nil 'codeql-xray 'base)
          (remove-overlays nil nil 'codeql-xray 'active)
          (remove-overlays nil nil 'codeql-xray 'cost)
          (remove-hook 'post-command-hook #'codeql-xray--source-post-command t)
          (remove-hook 'after-change-functions #'codeql-xray--source-changed t)
          (remove-hook 'after-save-hook #'codeql-xray--source-saved t)
          (remove-hook 'kill-buffer-hook #'codeql-xray--source-killed t)
          (setq codeql-xray--state nil))))))

(defun codeql-xray-close (state)
  "Close the x-ray STATE and its views.

If no window showed its query, as another buffer took its window, the
query is shown in the window left selected."
  (let* ((views (codeql-xray-views state))
         (src (codeql-xray-src state))
         (shown (and views (seq-some (lambda (view)
                                       (get-buffer-window (codeql-xray--view-buf view)))
                                     views))))
    (codeql-xray--teardown state)
    (setf (codeql-xray-views state) nil)
    (dolist (view views)
      (let ((buf (codeql-xray--view-buf view)))
        (when (buffer-live-p buf)
          (dolist (win (get-buffer-window-list buf nil t))
            (unless (one-window-p t (window-frame win))
              (delete-window win)))
          (with-current-buffer buf
            (setq codeql-xray--state nil))
          (kill-buffer buf))))
    (when (and shown (buffer-live-p src) (not (get-buffer-window src)))
      (switch-to-buffer src nil t))))

(defun codeql-xray--add-view (state kind name)
  "Add a view of the dump of KIND to STATE, in a buffer named NAME."
  (let* ((buf (generate-new-buffer name))
         (view (codeql-xray--view-create :kind kind :buf buf)))
    (with-current-buffer buf
      (codeql-xray-mode)
      (setq codeql-xray--state state
            codeql-xray--this-view view)
      (add-hook 'post-command-hook #'codeql-xray--view-post-command nil t)
      (add-hook 'kill-buffer-hook #'codeql-xray--view-killed nil t))
    (setf (codeql-xray-views state) (append (codeql-xray-views state) (list view)))
    view))

(defun codeql-xray-attach (src &optional kinds)
  "Return a new x-ray of the query in buffer SRC, without compiling it.

It has a view of each of KINDS, \"DIL\" and \"RA\" by default."
  (let* ((path (buffer-file-name src))
         (state (codeql-xray--create
                 :src src :path path :module (file-name-base path)
                 :coded (codeql-xray--kinds-alist 'hash)
                 :mapped (codeql-xray--kinds-alist)
                 :blocks (codeql-xray--kinds-alist)
                 :peeks (codeql-xray--kinds-alist)
                 :index (codeql-xray--kinds-alist)
                 :unused (make-hash-table :test #'equal)))
         (kinds (or kinds '("DIL" "RA")))
         (name (format "*codeql-xray: %s" (file-name-nondirectory path))))
    (with-current-buffer src
      (setq codeql-xray--state state)
      (add-hook 'post-command-hook #'codeql-xray--source-post-command nil t)
      (add-hook 'after-change-functions #'codeql-xray--source-changed nil t)
      (add-hook 'after-save-hook #'codeql-xray--source-saved nil t)
      (add-hook 'kill-buffer-hook #'codeql-xray--source-killed nil t))
    (dolist (kind kinds)
      ;; the columns are named after their dumps, the single view after the query
      (codeql-xray--add-view state kind (if (cdr kinds)
                                            (format "%s/%s*" name kind)
                                          (concat name "*"))))
    (when-let* ((entry (car (codeql--query-runs src))))
      (codeql-xray--load-costs state entry))
    state))

(defun codeql-xray ()
  "Show the DIL and RA the query of the buffer compiles to beside it.

Or close them when they're shown.  Like Compiler Explorer, the
definitions of the query and their code have the same color, and moving
point over either highlights both.  Saving the query compiles it again.
See `codeql-xray-layout' and `codeql-xray-mode'."
  (interactive)
  (if codeql-xray--state
      (codeql-xray-close codeql-xray--state)
    (unless (and buffer-file-name (string-suffix-p ".ql" buffer-file-name))
      (user-error "The x-ray shows what a query compiles to, open a .ql file"))
    (unless codeql--cli-buffer-local
      (user-error "The CodeQL CLI of this buffer isn't known yet"))
    (when (buffer-modified-p)
      (save-buffer))
    (let* ((first (if (equal codeql-xray-kind "RA") "RA" "DIL"))
           (kinds (if (eq codeql-xray-layout 'single)
                      (list first)
                    (list first (codeql-xray--other-kind first))))
           (state (codeql-xray-attach (current-buffer) kinds))
           (win (selected-window))
           (w win))
      (dolist (view (codeql-xray-views state))
        (setq w (split-window w nil 'right))
        (set-window-buffer w (codeql-xray--view-buf view))
        ;; weakly, so the results of running the query don't cover a dump
        (set-window-dedicated-p w 'codeql-xray))
      ;; the query and its views side by side, as wide as each other
      (balance-windows (window-parent win))
      (select-window win)
      (codeql-xray--remap state)
      (codeql-xray--render state)
      (codeql-xray--compile state))))

;;; Sessions

;; A session evaluates snippets of CodeQL, entered one after another,
;; against the database of a project: definitions made in a snippet are
;; kept for the snippets that follow.  It does so by writing a query
;; module to a hidden buffer of the CodeQL pack, which runs like any
;; other query, so the REPL and org-babel share the query server and
;; results of the project.

(defcustom codeql-session-directory ".codeql-session"
  "Directory of a CodeQL pack in which sessions keep their query module.

Sessions write the snippets they evaluate, along with the definitions
made in the session so far, to a query module in this directory of the
pack they run in, so that the module can use the dependencies of the
pack.  The directory ignores itself for git."
  :type 'string
  :group 'emacs-codeql)

(defcustom codeql-session-check-definitions nil
  "Whether sessions compile new definitions right away.

When non-nil, input that only makes definitions is checked by running a
trivial query with them, so that errors in them are reported when they
are entered, and they are only kept when they have none.  This costs a
compilation of the query module, which can take seconds.

When nil, such definitions are kept right away, and compiled with the
input that follows.  When that has errors in definitions that were never
compiled successfully before, those definitions are dropped again."
  :type 'boolean
  :group 'emacs-codeql)

(defcustom codeql-session-timeout 60
  "Seconds to wait for the query server and database of a session."
  :type 'number
  :group 'emacs-codeql)

(cl-defstruct (codeql--session (:constructor codeql--session-make)
                               (:copier nil))
  "A CodeQL session, see `codeql--session-get'.

NAME and ROOT, the root of its CodeQL pack, identify it.  BUFFER visits
its query module.  DEFINITIONS are those made so far, see
`codeql--session-definition'.  EVALUATIONS counts the evaluations that
were requested, and PENDING is the handler of the outcome of the one
that runs, if any."
  name root buffer definitions (evaluations 0) pending)

(defvar codeql--sessions (make-hash-table :test #'equal)
  "The live sessions, by (ROOT . NAME).")

(defvar-local codeql--session nil
  "The session whose query module the current buffer visits.")

(declare-function ql-tree-sitter-mode "ext:ql-tree-sitter")

(defconst codeql--session-formula-types
  '("comp_term" "quantified" "negation" "conjunction" "disjunction" "implication"
    "in_expr" "instance_of" "if_term" "special_call")
  "Types of the tree-sitter ql nodes that are formulas rather than expressions.")

(defconst codeql--session-module-start-regexp
  (concat "\\`\\(?:[ \t\n]+\\|//[^\n]*\\|/\\*\\(?:[^*]\\|\\*+[^*/]\\)*\\*+/\\)*"
          (regexp-opt '("from" "select" "import" "predicate" "class" "module" "newtype"
                        "private" "deprecated" "abstract" "final" "cached" "pragma"
                        "bindingset" "language" "query" "signature" "extensible"
                        "external" "additional" "override" "library" "transient")
                      'symbols))
  "Matches CodeQL that starts like a module member rather than a term.")

(defun codeql--session-treesit-p ()
  "Return non-nil if sessions can parse CodeQL with the builtin tree-sitter."
  (and (fboundp 'treesit-ready-p) (treesit-ready-p 'ql t)))

(defun codeql--session-parse-root (text)
  "Parse TEXT as CodeQL in the current buffer and return the root node.

Return nil when TEXT doesn't parse."
  (erase-buffer)
  (insert text)
  (let ((root (treesit-parser-root-node (treesit-parser-create 'ql))))
    (unless (treesit-search-subtree
             root (lambda (node) (or (equal (treesit-node-type node) "ERROR")
                                     (treesit-node-check node 'missing))))
      root)))

(defun codeql--session-child (node type)
  "Return the first named child of NODE of TYPE."
  (seq-find (lambda (child) (equal (treesit-node-type child) type))
            (treesit-node-children node t)))

(defun codeql--session-definition (node text)
  "Return the definition that the module member NODE makes with TEXT.

This is a plist with the :text of the definition, a :key that a later
definition replacing it has too, and the :kind and :name of what is
defined.  Predicates have an :arity, and :result is non-nil for those
with a result."
  (let ((name-of (lambda (type) (when-let ((child (codeql--session-child node type)))
                                  (treesit-node-text child t)))))
    (pcase (treesit-node-type node)
      ("classlessPredicate"
       (let ((name (funcall name-of "predicateName"))
             (arity (seq-count (lambda (child) (equal (treesit-node-type child) "varDecl"))
                               (treesit-node-children node t))))
         (list :kind 'predicate :name name :arity arity
               :result (not (codeql--session-child node "predicate"))
               :key (list 'predicate name arity) :text text)))
      ((and (or "dataclass" "datatype") type)
       (let ((name (funcall name-of "className")))
         (list :kind (if (equal type "dataclass") 'class 'newtype) :name name
               :key (list 'type name) :text text)))
      ("module"
       (let ((name (funcall name-of "moduleName")))
         (list :kind 'module :name name :key (list 'module name) :text text)))
      ("importDirective"
       (let ((import (replace-regexp-in-string "[ \t\n]+" " " (treesit-node-text node t))))
         (list :kind 'import :name import :key (list 'import import) :text text)))
      (type
       (list :kind (intern type) :key (list 'other text) :text text)))))

(defun codeql--session-callee (node)
  "Return the name of the predicate that the call NODE calls."
  (when-let* ((callee (codeql--session-child node "aritylessPredicateExpr"))
              (name (codeql--session-child callee "literalId")))
    (treesit-node-text name t)))

(defun codeql--session-term-kind (node definitions)
  "Return whether NODE is a `formula' or an `expression', and if that is a guess.

The result is (KIND . GUESS).  Calls are formulas when they call
predicates without a result among DEFINITIONS, but calls of other
predicates can't be told apart."
  (let ((type (treesit-node-type node)))
    (cond
     ((member type codeql--session-formula-types) '(formula))
     ((and (equal type "par_expr") (= (treesit-node-child-count node t) 1))
      (codeql--session-term-kind (treesit-node-child node 0 t) definitions))
     ((equal type "call_or_unqual_agg_expr")
      (let* ((name (codeql--session-callee node))
             (callees (seq-filter (lambda (definition)
                                    (and (eq (plist-get definition :kind) 'predicate)
                                         (equal (plist-get definition :name) name)))
                                  definitions)))
        (cond ((null callees) '(expression . t))
              ((seq-every-p (lambda (definition) (plist-get definition :result)) callees)
               '(expression))
              ((seq-some (lambda (definition) (plist-get definition :result)) callees)
               '(expression . t))
              (t '(formula)))))
     ((equal type "qualified_expr") '(expression . t))
     (t '(expression)))))

(defun codeql--session-overloads (definitions name)
  "Return the predicates NAME among DEFINITIONS, by increasing arity."
  (sort (seq-filter (lambda (definition)
                      (and (eq (plist-get definition :kind) 'predicate)
                           (equal (plist-get definition :name) name)))
                    definitions)
        (lambda (a b) (< (plist-get a :arity) (plist-get b :arity)))))

(defun codeql--session-signature (definition)
  "Return the head of DEFINITION, such as \"predicate p(int x)\".
This leaves out its QLDoc, comments and body."
  (let ((text (plist-get definition :text)))
    (while (string-match "\\`[ \t\n]*\\(?:/\\*\\(?:.\\|\n\\)*?\\*/\\|//.*\\)" text)
      (setq text (substring text (match-end 0))))
    (string-trim (replace-regexp-in-string "[ \t\n]+" " " (car (split-string text "[{;]"))))))

(defun codeql--session-parse-predicate (input definitions)
  "Return what INPUT asks for when it names a predicate of DEFINITIONS.

INPUT names a predicate as NAME, or as NAME/ARITY to pick one of the
predicates NAME with different arities.  See `codeql--session-parse'."
  (when (string-match (concat "\\`[ \t\n]*\\([A-Za-z_][A-Za-z0-9_]*\\)"
                              "\\(?:[ \t\n]*/[ \t\n]*\\([0-9]+\\)\\)?[ \t\n]*\\'")
                      input)
    (let* ((name (match-string 1 input))
           (arity (and (match-beginning 2) (string-to-number (match-string 2 input))))
           (overloads (seq-filter (lambda (definition)
                                    (or (null arity) (eql (plist-get definition :arity) arity)))
                                  (codeql--session-overloads definitions name))))
      (cond
       ((cdr overloads)
        (user-error "Predicate %s is overloaded, enter one of %s" name
                    (mapconcat #'codeql--session-definition-name overloads ", ")))
       (overloads (list :action (cons 'predicate (cons name (plist-get (car overloads) :arity)))))
       ;; an identifier divided by a number is no expression
       (arity (user-error "Predicate %s/%d is not defined in this session" name arity))))))

(defun codeql--session-parse (input definitions)
  "Return what INPUT, entered in a session with DEFINITIONS, asks for.

This is a plist with the :definitions INPUT makes, see
`codeql--session-definition', and the :action it requests, which is
nil or a cons (TYPE . TEXT) of one of these types, but for predicates:

- `select': run the query that the select clause TEXT, along with the
  definitions of the session and of INPUT, makes.
- `expression' or `formula': show the values of the expression TEXT,
  or whether the formula TEXT holds.  :guess is non-nil when INPUT could
  be either, the action holds the more likely one.
- `predicate': (predicate NAME . ARITY) quick evaluates that predicate
  of the session, entered as NAME, or NAME/ARITY when it is overloaded.
- `type': select the values of the type named TEXT, a class of the
  session or of its imports.

Input that isn't valid CodeQL is evaluated as an expression, so that
the compiler explains what is wrong with it."
  (unless (codeql--session-treesit-p)
    (user-error "CodeQL sessions need Emacs 29 or newer with the tree-sitter ql grammar"))
  (let ((input (string-trim-right input)))
    (with-temp-buffer
      (cond
       ((string-empty-p (string-trim input)) nil)
       ((codeql--session-parse-predicate input definitions))
       ;; a type by name, which can't be an expression
       ((let ((case-fold-search nil))
          (string-match (concat "\\`[ \t\n]*\\(\\(?:[A-Za-z_][A-Za-z0-9_]*::\\)*"
                                "[A-Z][A-Za-z0-9_]*\\)[ \t\n]*\\'")
                        input))
        (list :action (cons 'type (match-string 1 input))))
       ;; definitions, and maybe a select clause
       ((when-let ((root (codeql--session-parse-root input)))
          (let ((start (point-min))
                (new nil)
                (select nil))
            (dolist (member (treesit-node-children root t))
              (when (equal (treesit-node-type member) "moduleMember")
                (let ((main (seq-find (lambda (child)
                                        (not (member (treesit-node-type child)
                                                     '("annotation" "qldoc"))))
                                      (treesit-node-children member t))))
                  ;; qldoc and comments go with the member that follows them
                  (when main
                    (let ((text (string-trim (buffer-substring-no-properties
                                              start (treesit-node-end member)))))
                      (setq start (treesit-node-end member))
                      (if (equal (treesit-node-type main) "select")
                          (if select
                              (user-error "Only one select clause can be evaluated at a time")
                            (setq select text))
                        (push (codeql--session-definition main text) new)))))))
            (when (or new select)
              (list :definitions (nreverse new)
                    :action (and select (cons 'select select)))))))
       ;; malformed definitions or queries, for the compiler to explain
       ((string-match-p codeql--session-module-start-regexp input)
        (list :action (cons 'select input)))
       ;; an expression or a formula
       (t
        (let* ((root (codeql--session-parse-root (concat "predicate p() {\n" input "\n}")))
               (body (and root (treesit-search-subtree
                                root (lambda (node) (equal (treesit-node-type node) "body")))))
               (terms (and body (seq-remove
                                 (lambda (node)
                                   (member (treesit-node-type node)
                                           '("line_comment" "block_comment" "qldoc")))
                                 (treesit-node-children body t))))
               (kind (if (= (length terms) 1)
                         (codeql--session-term-kind (car terms) definitions)
                       '(expression))))
          (list :action (cons (car kind) input) :guess (cdr kind))))))))

(defun codeql--session-merge (definitions new)
  "Return DEFINITIONS with the NEW definitions made after them.

A new definition replaces the one with the same key in place, the
others are added at the end.  A replacement remembers the last
replaced definition that compiled as its :previous."
  (let ((merged (copy-sequence definitions)))
    (dolist (definition new)
      (let ((old (seq-find (lambda (d) (equal (plist-get d :key) (plist-get definition :key)))
                           merged)))
        (if old
            (let ((replacement (plist-put (copy-sequence definition) :previous
                                          (if (plist-get old :verified)
                                              old
                                            (plist-get old :previous)))))
              (setq merged (mapcar (lambda (d) (if (eq d old) replacement d)) merged)))
          (setq merged (append merged (list definition))))))
    merged))

(defun codeql--session-changes (definitions entered)
  "Return how the ENTERED definitions change the session DEFINITIONS.

This is a plist of the :new definitions to merge, see
`codeql--session-merge', which leaves out those that are among
DEFINITIONS as they are, and of the names of the entered definitions
that are :redefined, :unchanged, or :repeated within ENTERED.
Definitions are the same when they have the same key: classes and
other types by name, and predicates by name and arity."
  (let ((normal (lambda (definition)
                  (replace-regexp-in-string "[ \t\n]+" " " (plist-get definition :text))))
        (same (lambda (key) (lambda (definition) (equal (plist-get definition :key) key))))
        (unchanged-keys nil)
        (redefined nil)
        (unchanged nil)
        (repeated nil))
    (dolist (definition entered)
      (let* ((key (plist-get definition :key))
             (name (codeql--session-definition-name definition))
             (last (car (last (seq-filter (funcall same key) entered))))
             (old (seq-find (funcall same key) definitions)))
        (cond
         ((not (eq definition last))
          (when name (cl-pushnew name repeated :test #'equal)))
         ((and old (equal (funcall normal old) (funcall normal definition)))
          (push key unchanged-keys)
          (when name (push name unchanged)))
         ((and old name)
          (push name redefined)))))
    (list :new (seq-remove (lambda (definition)
                             (member (plist-get definition :key) unchanged-keys))
                           entered)
          :redefined (nreverse redefined)
          :unchanged (nreverse unchanged)
          :repeated (nreverse repeated))))

(defun codeql--session-definition-notes (outcome)
  "Return what OUTCOME of `codeql--session-eval' says about definitions.

This is a list of (TEXT . WARNING) lines, WARNING being non-nil for
redefinitions."
  (let* ((dropped (plist-get outcome :dropped))
         (redefined (seq-difference (plist-get outcome :redefined) dropped))
         (unchanged (plist-get outcome :unchanged))
         (repeated (plist-get outcome :repeated))
         (defined (seq-difference (plist-get outcome :definitions)
                                  (append dropped redefined unchanged)))
         (names (lambda (names) (string-join names ", ")))
         (lines nil))
    (when defined
      (push (cons (format "Defined %s." (funcall names defined)) nil) lines))
    (when redefined
      (push (cons (format "Redefined %s, which replaces the previous definition%s."
                          (funcall names redefined) (if (cdr redefined) "s" ""))
                  t)
            lines))
    (when unchanged
      (push (cons (format "%s %s already defined like that." (funcall names unchanged)
                          (if (cdr unchanged) "were" "was"))
                  nil)
            lines))
    (when repeated
      (push (cons (format "%s %s defined more than once in the input, the last definition counts."
                          (funcall names repeated) (if (cdr repeated) "are" "is"))
                  t)
            lines))
    (nreverse lines)))

(defun codeql--session-verified (definition)
  "Return DEFINITION marked as compiled successfully."
  (let ((verified (copy-sequence definition)))
    (cl-remf verified :previous)
    (plist-put verified :verified t)))

(defun codeql--session-default-definitions (language)
  "Return the definitions a new session for a database of LANGUAGE starts with."
  (when language
    (let ((import (format "import %s" language)))
      (list (list :kind 'import :name import :key (list 'import import) :text import)))))

(defconst codeql--session-keywords
  '("and" "any" "as" "asc" "avg" "boolean" "by" "class" "concat" "count" "date"
    "desc" "else" "exists" "extends" "false" "float" "forall" "forex" "from" "if"
    "implies" "import" "in" "instanceof" "int" "max" "min" "module" "newtype" "none"
    "not" "or" "order" "predicate" "rank" "result" "select" "strictconcat"
    "strictcount" "strictsum" "string" "sum" "super" "then" "this" "true" "where")
  "CodeQL keywords, which the CodeQL REPL completes.")

(defun codeql--session-type-variable (type)
  "Return the name of a variable of TYPE, which names its column of results."
  (let* ((name (car (last (split-string type "::"))))
         (variable (concat (downcase (substring name 0 1)) (substring name 1))))
    (if (member variable codeql--session-keywords)
        (concat variable "_")
      variable)))

(defun codeql--session-module (name definitions action &optional count)
  "Return the query module of session NAME that evaluates ACTION with DEFINITIONS.

ACTION is that of `codeql--session-parse', or (check) for a module
that only checks the definitions.  With COUNT, the values of a type
are counted.  The module is a string, whose `codeql-session-action'
text property marks the code of ACTION."
  (let ((code (pcase action
                (`(select . ,text) text)
                (`(type . ,type)
                 (let ((variable (codeql--session-type-variable type)))
                   (if count
                       (format "select count(%s %s)" type variable)
                     (format "from %s %s\nselect %s" type variable variable))))
                (`(expression . ,text) (concat "select\n" text))
                (`(formula . ,text)
                 (concat "from boolean holds\nwhere\n  if (\n" text
                         "\n  ) then holds = true else holds = false\nselect holds"))
                ;; a query module needs a query, also to quick evaluate in it
                ((or '(check) `(predicate . ,_)) "select 1")
                (_ nil))))
    (concat (format "// The query module of CodeQL session %s, rewritten for each evaluation\n\n"
                    name)
            (mapconcat (lambda (definition)
                         (concat (propertize (plist-get definition :text)
                                             'codeql-session-definition
                                             (plist-get definition :key))
                                 "\n\n"))
                       definitions "")
            (when code
              (concat (propertize code 'codeql-session-action t) "\n")))))

(defun codeql--session-definition-lines ()
  "Return the (KEY FIRST-LINE LAST-LINE) of the session definitions in this buffer."
  (let ((pos (point-min))
        (lines nil))
    (while (< pos (point-max))
      (let ((key (get-text-property pos 'codeql-session-definition))
            (next (next-single-property-change pos 'codeql-session-definition nil (point-max))))
        (when key
          (push (list key (line-number-at-pos pos) (line-number-at-pos (1- next))) lines))
        (setq pos next)))
    (nreverse lines)))

(defconst codeql--session-location-regexp
  "(\\([^()\n]+\\):\\([0-9]+\\),[0-9]+-\\(?:[0-9]+,\\)?[0-9]+)"
  "Matches the (FILE:LINE,COLUMN-[LINE,]COLUMN) location of a compiler message.")

(defun codeql--session-error-keys (message file lines)
  "Return the keys of the definitions that the errors in MESSAGE are in.

FILE is the query module that was compiled, and LINES are where its
definitions are, see `codeql--session-definition-lines'."
  (let ((keys nil)
        (start 0)
        (suffix (concat "/" (file-name-nondirectory file))))
    (while (string-match (concat "^ERROR: .*" codeql--session-location-regexp "$")
                         (or message "") start)
      (setq start (match-end 0))
      (when (string-suffix-p suffix (match-string 1 message))
        (let ((line (string-to-number (match-string 2 message))))
          (dolist (entry lines)
            (when (<= (nth 1 entry) line (nth 2 entry))
              (cl-pushnew (car entry) keys :test #'equal))))))
    (nreverse keys)))

(defun codeql--session-describe-errors (message file definitions lines)
  "Return MESSAGE with its locations in FILE described in terms of the session.

FILE is the query module that was compiled with DEFINITIONS, which are
at LINES, see `codeql--session-definition-lines'.  Locations in a
definition name it, the others are in the evaluated input."
  (let ((suffix (concat "/" (file-name-nondirectory file))))
    (replace-regexp-in-string
     (concat codeql--session-location-regexp "$")
     (lambda (match)
       (let ((path (match-string 1 match))
             (line (string-to-number (match-string 2 match))))
         (if (not (string-suffix-p suffix path))
             match
           (if-let ((entry (seq-find (lambda (entry) (<= (nth 1 entry) line (nth 2 entry)))
                                     lines)))
               (format "(in %s%s)"
                       (or (codeql--session-definition-name
                            (seq-find (lambda (definition)
                                        (equal (plist-get definition :key) (car entry)))
                                      definitions))
                           "a definition")
                       (if (= (nth 1 entry) (nth 2 entry))
                           ""
                         (format ", line %d" (1+ (- line (nth 1 entry))))))
             "(in the input)"))))
     message t t)))

(defun codeql--session-kept-definitions (definitions error-keys)
  "Return the definitions a session keeps after an evaluation failed.

The evaluation used DEFINITIONS, and the compiler reported errors in
those with ERROR-KEYS, see `codeql--session-error-keys'.

Definitions that never compiled successfully are rolled back when they
have errors: they are dropped, or a redefinition leaves the definition
it replaced, see `codeql--session-merge'.  Errors in definitions that
did compile can only come from those that never did, so they are all
rolled back then."
  (let* ((broken (lambda (definition) (member (plist-get definition :key) error-keys)))
         (verified-broken (seq-some (lambda (definition)
                                      (and (plist-get definition :verified)
                                           (funcall broken definition)))
                                    definitions)))
    (delq nil
          (mapcar (lambda (definition)
                    (if (and (not (plist-get definition :verified))
                             (or verified-broken (funcall broken definition)))
                        (plist-get definition :previous)
                      definition))
                  definitions))))

(defun codeql--session-clean-message (message)
  "Return the compiler MESSAGE without warnings that sessions always cause."
  (and message
       (replace-regexp-in-string "^WARNING: unused \\(?:predicate\\|class\\|datatype\\) .*\n?"
                                 "" message)))

(defun codeql--session-definition-name (definition)
  "Return the name of DEFINITION to show to users."
  (when-let ((name (plist-get definition :name)))
    (if (plist-get definition :arity)
        (format "%s/%s" name (plist-get definition :arity))
      name)))

(defun codeql--session-predicate-name-bounds (name arity)
  "Return the bounds of the name of the last predicate NAME/ARITY in this buffer."
  (let ((root (treesit-parser-root-node (treesit-parser-create 'ql)))
        (found nil))
    (dolist (member (treesit-node-children root t))
      (when-let* ((predicate (codeql--session-child member "classlessPredicate"))
                  (node (codeql--session-child predicate "predicateName")))
        (when (and (equal (treesit-node-text node t) name)
                   (= (seq-count (lambda (child) (equal (treesit-node-type child) "varDecl"))
                                 (treesit-node-children predicate t))
                      arity))
          (setq found (cons (treesit-node-start node) (treesit-node-end node))))))
    found))

(defun codeql--session-file-name (name)
  "Return the file name of the query module of session NAME."
  (concat (replace-regexp-in-string "[^A-Za-z0-9_]" "_" name) ".ql"))

(defun codeql--session-on-kill ()
  "Forget the session of the current buffer, which is killed."
  (when codeql--session
    (let ((session codeql--session))
      (remhash (cons (codeql--session-root session) (codeql--session-name session))
               codeql--sessions)
      (when (and buffer-file-name (file-exists-p buffer-file-name))
        (delete-file buffer-file-name)))))

(defun codeql--session-open (root name)
  "Return a new session NAME in the CodeQL pack at ROOT."
  (unless (codeql--session-treesit-p)
    (user-error "CodeQL sessions need Emacs 29 or newer with the tree-sitter ql grammar"))
  (unless (codeql--find-project-root root)
    (user-error "%s is not in a CodeQL pack" root))
  (let* ((dir (expand-file-name codeql-session-directory root))
         (file (expand-file-name (codeql--session-file-name name) dir))
         (ignore (expand-file-name ".gitignore" dir))
         (session (codeql--session-make :name name :root root)))
    (make-directory dir t)
    (unless (file-exists-p ignore)
      (write-region "*\n" nil ignore nil 0))
    (write-region (codeql--session-module name nil nil) nil file nil 0)
    ;; the hidden buffer of a session must not join the language server
    ;; of the project, nor start one of its own
    (let ((buffer (let ((codeql--inhibit-lsp t)
                        (find-file-hook nil))
                    (find-file-noselect file t))))
      (with-current-buffer buffer
        (unless (eq major-mode 'ql-tree-sitter-mode)
          (let ((codeql--inhibit-lsp t))
            (ql-tree-sitter-mode)))
        (rename-buffer (format " *codeql-session %s: %s*" name (abbreviate-file-name root)) t)
        (buffer-disable-undo)
        (setq-local create-lockfiles nil)
        (auto-save-mode -1)
        (setq codeql--session session)
        (add-hook 'kill-buffer-hook #'codeql--session-on-kill nil t))
      (setf (codeql--session-buffer session) buffer)
      (puthash (cons root name) session codeql--sessions)
      session)))

(defun codeql--session-get (root &optional name)
  "Return the session NAME (default: \"default\") in the CodeQL pack at ROOT.

The session is created when there is none yet.  Its query module lives
in `codeql-session-directory' of the pack, and is visited by a hidden
QL buffer that uses the query server and database of the project, see
`codeql--session-ensure'."
  (let* ((root (file-name-as-directory (expand-file-name root)))
         (name (or name "default"))
         (session (gethash (cons root name) codeql--sessions)))
    (if (and session (buffer-live-p (codeql--session-buffer session)))
        session
      (codeql--session-open root name))))

(defun codeql--database-language (database)
  "Return the primary language of the CodeQL DATABASE directory, or nil."
  (let ((metadata (expand-file-name "codeql-database.yml" database)))
    (when (file-readable-p metadata)
      (with-temp-buffer
        (insert-file-contents metadata)
        (when (re-search-forward "^primaryLanguage:[ \t]*[\"']?\\([A-Za-z0-9_-]+\\)" nil t)
          (match-string 1))))))

(defun codeql--session-fallback-root (language)
  "Return the root of the CodeQL pack for sessions of LANGUAGE outside of packs.

The pack is in the sessions directory of `codeql-state-dir', and depends
on the standard CodeQL library of LANGUAGE, which `codeql pack install'
installs the first time."
  (let* ((root (file-name-as-directory
                (expand-file-name (format "sessions/%s" language) codeql-state-dir)))
         (lock (expand-file-name "codeql-pack.lock.yml" root)))
    (unless (file-exists-p lock)
      (make-directory root t)
      (write-region (format "name: emacs-codeql/%s-session\nversion: 0.0.1\ndependencies:\n  codeql/%s-all: \"*\"\n"
                            language language)
                    nil (expand-file-name "qlpack.yml" root) nil 0)
      (message "Installing the CodeQL library for %s sessions..." language)
      (let ((default-directory root)
            (cli (if (and codeql-use-gh-codeql-extension-when-available
                          (codeql--gh-codeql-cli-available-p))
                     (list (executable-find "gh") "codeql")
                   (list codeql-cli))))
        (unless (and (codeql--shell-command-to-string
                      (mapconcat #'shell-quote-argument
                                 (append cli (list "pack" "install" root))
                                 " "))
                     (file-exists-p lock))
          (user-error "Could not install the CodeQL library for %s in %s" language root))))
    root))

(defun codeql--session-wait (predicate what)
  "Wait until PREDICATE returns non-nil, for `codeql-session-timeout' seconds.

WHAT describes what is waited for."
  (with-timeout (codeql-session-timeout
                 (user-error "Timed out waiting for %s" what))
    (while (not (funcall predicate))
      (accept-process-output nil 0.05))))

(defun codeql--session-database (session)
  "Return the database of SESSION, or nil if it has none."
  (buffer-local-value 'codeql--active-database (codeql--session-buffer session)))

(defun codeql--session-database-holder (database)
  "Return a QL buffer whose query server has DATABASE registered, or nil."
  (let ((path (codeql--database-history-path database)))
    (seq-find (lambda (buffer)
                (with-current-buffer buffer
                  (and codeql--query-server
                       (jsonrpc-running-p codeql--query-server)
                       codeql--active-database
                       (equal (codeql--database-history-path codeql--active-database)
                              path))))
              (codeql--ql-buffers))))

(defun codeql--session-ensure (session &optional database)
  "Make sure that SESSION has a query server and a database, and return SESSION.

The query server of the project is used, or one is started, unless the
database is in use by another query server already.  DATABASE is
registered when it is given, else the database of the project, or the
one last registered in it.  When there is none, one is read from the
database history, or as a directory when the history is empty."
  (with-current-buffer (codeql--session-buffer session)
    (let ((started nil))
      (unless codeql--query-server
        (cond
         ;; a database can be used by one query server only
         ((when-let* ((wanted (or database
                                  (and (not (codeql--query-server-shareable))
                                       (codeql--last-database))))
                      (holder (codeql--session-database-holder wanted)))
            (codeql--query-server-copy-state holder)
            (message "Using the query server of %s, which has %s."
                     (buffer-name holder) (abbreviate-file-name wanted))
            t))
         ((codeql--query-server-shareable)
          (codeql--query-server-adopt))
         (t
          (codeql--query-server-start codeql-query-server-default-args)
          (setq started t))))
      (let* ((last (codeql--last-database))
             (target (or database
                         codeql--active-database
                         last
                         (if noninteractive
                             (user-error "No database for CodeQL session %s"
                                         (codeql--session-name session))
                           (let ((prompt (format "Database for CodeQL session %s: "
                                                 (codeql--session-name session))))
                             (if (seq-some #'identity (codeql--database-history-entries))
                                 (codeql--read-database prompt)
                               (read-directory-name prompt nil nil t))))))
             (target (codeql--database-history-path target))
             (active-p (lambda ()
                         (and codeql--active-database
                              (equal (codeql--database-history-path codeql--active-database)
                                     target)))))
        (unless (funcall active-p)
          ;; starting the server registers the last database already
          (unless (and started codeql-register-last-database (equal target last))
            (codeql-query-server-register-database target))
          (codeql--session-wait active-p (format "database %s" target))))
      (unless (codeql--session-definitions session)
        (setf (codeql--session-definitions session)
              (codeql--session-default-definitions codeql--active-database-language)))))
  session)

(defun codeql--session-write (text)
  "Make TEXT the content of the current buffer, and save it to its file."
  (set-visited-file-modtime)
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert text))
  (let ((inhibit-message t)
        (coding-system-for-write 'utf-8-unix))
    (write-region nil nil buffer-file-name nil t)))

(cl-defun codeql--session-eval (session input callback &key frontend count)
  "Evaluate INPUT in SESSION and call CALLBACK with the outcome when done.

INPUT can make definitions, which the following input of the session can
use, and ask for a select clause, an expression or a formula to be
evaluated, for a predicate of the session to be quick evaluated, or
for the values of a type, see `codeql--session-parse'.  With COUNT,
a quick evaluation or the values of a type are only counted.  FRONTEND
names what INPUT was entered in, e.g. \"REPL\", for the Query Source
section of results and query history.

Definitions are kept right away, unless `codeql-session-check-definitions'
says to compile them first, and are rolled back when the compiler
reports errors before an evaluation succeeded with them, see
`codeql--session-kept-definitions'.

The outcome is that of `codeql--query-result-handler', with the
:session, the :action of INPUT, the names of the :definitions it made,
of those that were :redefined, :unchanged or :repeated, see
`codeql--session-changes', and of the definitions that were :dropped
for errors.  When INPUT only makes definitions, the outcome's :status
is `defined'.  This returns right away, while the evaluation runs."
  (when (codeql--session-pending session)
    (user-error "CodeQL session %s is busy" (codeql--session-name session)))
  (let* ((parsed (or (codeql--session-parse input (codeql--session-definitions session))
                     (user-error "Nothing to evaluate")))
         (entered (plist-get parsed :definitions))
         (changes (codeql--session-changes (codeql--session-definitions session) entered))
         (new (plist-get changes :new))
         (definitions (codeql--session-merge (codeql--session-definitions session) new))
         (action (or (plist-get parsed :action)
                     (and new codeql-session-check-definitions '(check))))
         (finish
          (lambda (outcome)
            (let* ((kept (pcase (plist-get outcome :status)
                           ((or 'results 'empty)
                            (mapcar #'codeql--session-verified definitions))
                           ('defined (if (plist-get outcome :verified)
                                         (mapcar #'codeql--session-verified definitions)
                                       definitions))
                           (_ (codeql--session-kept-definitions
                               definitions (plist-get outcome :error-keys)))))
                   (dropped (when (eq (plist-get outcome :status) 'error)
                              (seq-remove (lambda (definition) (memq definition kept))
                                          definitions))))
              (setf (codeql--session-definitions session) kept)
              (funcall callback
                       (append (list :session session
                                     ;; a retried expression runs as a formula
                                     :action (or (plist-get (plist-get outcome :provenance) :action)
                                                 (car (plist-get parsed :action)))
                                     :definitions (delete-dups
                                                   (delq nil (mapcar #'codeql--session-definition-name
                                                                     entered)))
                                     :redefined (plist-get changes :redefined)
                                     :unchanged (plist-get changes :unchanged)
                                     :repeated (plist-get changes :repeated)
                                     :dropped (delq nil (mapcar #'codeql--session-definition-name dropped)))
                               (if (plist-get outcome :message)
                                   (plist-put (copy-sequence outcome) :message
                                              (codeql--session-clean-message
                                               (plist-get outcome :message)))
                                 outcome)))))))
    (cl-incf (codeql--session-evaluations session))
    (if (not action)
        (funcall finish (list :status 'defined))
      (codeql--session-run
       session definitions action input frontend count
       (lambda (outcome)
         (cond
          ;; calls and member calls can be expressions or formulas
          ((and (eq (plist-get outcome :status) 'error)
                (not (plist-get outcome :cancelled))
                (plist-get parsed :guess)
                (eq (car action) 'expression))
           (codeql--session-run
            session definitions (cons 'formula (cdr action)) input frontend count
            (lambda (retry)
              (funcall finish (if (eq (plist-get retry :status) 'error) outcome retry)))))
          ((and (equal action '(check)) (not (eq (plist-get outcome :status) 'error)))
           (funcall finish (list :status 'defined :verified t)))
          (t (funcall finish outcome))))))))

(defun codeql--session-run (session definitions action input frontend count callback)
  "Run ACTION of INPUT with DEFINITIONS in SESSION.

CALLBACK is called with the outcome.  When it is an error, its
:error-keys are the keys of the definitions with errors, and its
:message tells where they are in terms of the session, see
`codeql--session-describe-errors', unlike its :compiler-message.  See
`codeql--session-eval' for FRONTEND and COUNT."
  (let ((buffer (codeql--session-buffer session))
        (name (codeql--session-name session)))
    (with-current-buffer buffer
      (unless (and codeql--query-server codeql--active-database)
        (codeql--session-ensure session))
      (codeql--session-write (codeql--session-module name definitions action count))
      (let* ((quick-eval (and (eq (car action) 'predicate) (if count 'count t)))
             (codeql--quick-eval-region
              (if quick-eval
                  (or (codeql--session-predicate-name-bounds (cadr action) (cddr action))
                      (error "Predicate %s/%d is not defined in session %s"
                             (cadr action) (cddr action) name))
                (when-let ((start (text-property-any (point-min) (point-max)
                                                     'codeql-session-action t)))
                  (cons start (or (next-single-property-change start 'codeql-session-action)
                                  (point-max))))))
             (lines (codeql--session-definition-lines))
             (file buffer-file-name)
             (provenance
              (list :kind 'session
                    :session name
                    :frontend frontend
                    :input input
                    :action (car action)
                    :count (or (eq quick-eval 'count) (and count (eq (car action) 'type)))
                    :module (buffer-substring-no-properties (point-min) (point-max))
                    :check (equal action '(check))))
             (handler nil))
        (setq handler
              (lambda (outcome)
                ;; a canceled run may still report its outcome
                (when (eq (codeql--session-pending session) handler)
                  (setf (codeql--session-pending session) nil)
                  (funcall callback
                           (if (eq (plist-get outcome :status) 'error)
                               (let ((message (plist-get outcome :message)))
                                 (append (list :error-keys
                                               (codeql--session-error-keys message file lines)
                                               :message
                                               (and message
                                                    (codeql--session-describe-errors
                                                     message file definitions lines))
                                               :compiler-message message)
                                         outcome))
                             outcome)))))
        (setf (codeql--session-pending session) handler)
        (condition-case err
            (let ((codeql--query-result-handler handler))
              (codeql--query-server-run-query-from-path
               file quick-eval nil nil nil provenance))
          ((error quit)
           (setf (codeql--session-pending session) nil)
           (signal (car err) (cdr err))))))))

(defun codeql--session-cancel (session)
  "Cancel the evaluation that runs in SESSION.

Its outcome is an error whose :cancelled is non-nil."
  (when-let ((handler (codeql--session-pending session)))
    (when (buffer-live-p (codeql--session-buffer session))
      (with-current-buffer (codeql--session-buffer session)
        (let ((inhibit-message t))
          (codeql-query-server-cancel-query))))
    (funcall handler (list :status 'error :message "Evaluation canceled" :cancelled t))))

(defun codeql--session-kill (session)
  "Kill SESSION, which forgets its definitions."
  (when (buffer-live-p (codeql--session-buffer session))
    (kill-buffer (codeql--session-buffer session))))

(defun codeql--session-undefine (session name)
  "Remove the definitions NAME from SESSION, and return them.

NAME is that of `codeql--session-definition-name', or the name of
predicates of any arity."
  (let ((removed (seq-filter (lambda (definition)
                               (or (equal (codeql--session-definition-name definition) name)
                                   (and (plist-get definition :arity)
                                        (equal (plist-get definition :name) name))))
                             (codeql--session-definitions session))))
    (setf (codeql--session-definitions session)
          (seq-difference (codeql--session-definitions session) removed #'eq))
    removed))

(defun codeql--session-reset (session)
  "Make SESSION forget its definitions, except the default ones."
  (setf (codeql--session-definitions session)
        (codeql--session-default-definitions
         (buffer-local-value 'codeql--active-database-language
                             (codeql--session-buffer session)))))

(defun codeql--session-decode (session bqrs-path rows)
  "Return the (COLUMNS TUPLES TOTAL) of the first ROWS results at BQRS-PATH.

The results are those of the #select result set, or of the first one,
as decoded by SESSION's CLI.  TOTAL is the number of results."
  (with-current-buffer (codeql--session-buffer session)
    (let* ((info (or (codeql--bqrs-info bqrs-path (max rows 1))
                     (error "No result sets in %s" bqrs-path)))
           (sets (append (alist-get 'result-sets info) nil))
           (set (or (seq-find (lambda (s) (equal (alist-get 'name s) "#select")) sets)
                    (car sets)))
           (offsets (alist-get 'offsets (alist-get 'pagination set)))
           (start (and (> (length offsets) 0) (aref offsets 0)))
           (json (codeql--bqrs-to-json bqrs-path "string,url" (alist-get 'name set)
                                       (and start (max rows 1)) start))
           (data (json-parse-string json :object-type 'alist))
           ;; a single result set isn't keyed by its name
           (data (if (assq 'columns data) data (cdar data))))
      (list (append (alist-get 'columns data) nil)
            (seq-take (append (alist-get 'tuples data) nil) rows)
            (or (alist-get 'rows set) 0)))))

(defun codeql--session-value-node (value)
  "Return a result node for the decoded result VALUE when it has a location.

The node is visitable, see `codeql--result-node-link'."
  (when-let* (((consp value))
              (url (codeql--location-url (alist-get 'url value))))
    (codeql--result-node-create
     :label (codeql--printable-label (alist-get 'label value))
     :filename (codeql--uri-to-filename (alist-get 'uri url))
     :line (alist-get 'startLine url)
     :column (alist-get 'startColumn url)
     :visitable t
     :url url)))

(defun codeql--session-eval-sync (session input &rest args)
  "Evaluate INPUT in SESSION like `codeql--session-eval', and return the outcome.

ARGS are passed on.  Quitting cancels the evaluation."
  (let* ((outcome nil)
         (done nil))
    (apply #'codeql--session-eval session input
           (lambda (result) (setq outcome result done t))
           args)
    (condition-case err
        (while (not done)
          (accept-process-output nil 0.05))
      (quit
       (codeql--session-cancel session)
       (signal (car err) (cdr err))))
    outcome))

;;; REPL

;; The CodeQL REPL is a comint front end to a session: each input is
;; evaluated with `codeql--session-eval', and the first rows of its
;; results are printed below it, with a button to open all of them in
;; an org results buffer.

;; comint is loaded when a REPL starts, see `codeql-repl--start'
(eval-when-compile (require 'comint))
(declare-function comint-check-proc "comint")
(declare-function comint-fontify-input-mode "comint")
(declare-function comint-mode "comint")
(declare-function comint-output-filter "comint")
(declare-function comint-read-input-ring "comint")
(declare-function comint-send-input "comint")
(declare-function ring-empty-p "ring")
(declare-function ring-length "ring")
(declare-function ring-ref "ring")

(defcustom codeql-repl-prompt "ql> "
  "The prompt of the CodeQL REPL."
  :type 'string
  :group 'emacs-codeql)

(defcustom codeql-repl-max-rows 10
  "The number of result rows that the CodeQL REPL prints.

All results can be opened in a results buffer from the REPL."
  :type 'natnum
  :group 'emacs-codeql)

(defcustom codeql-repl-max-column-width 60
  "The width that the CodeQL REPL truncates result values to."
  :type 'natnum
  :group 'emacs-codeql)

(defcustom codeql-repl-history-file (locate-user-emacs-file "codeql-repl-history")
  "The file that keeps the input history of the CodeQL REPL, or nil for none."
  :type '(choice file (const :tag "No history file" nil))
  :group 'emacs-codeql)

(defcustom codeql-repl-fontify-input t
  "Non-nil means that the CodeQL REPL highlights its input as CodeQL."
  :type 'boolean
  :group 'emacs-codeql)

(defface codeql-repl-error '((t :inherit error))
  "Face of errors in the CodeQL REPL."
  :group 'emacs-codeql)

(defface codeql-repl-note '((t :inherit shadow))
  "Face of notes, such as the number of results, in the CodeQL REPL."
  :group 'emacs-codeql)

(defface codeql-repl-column '((t :inherit bold))
  "Face of the names of result columns in the CodeQL REPL."
  :group 'emacs-codeql)

(defvar-local codeql-repl--session nil
  "The session that the CodeQL REPL buffer evaluates input in.")

(defvar-local codeql-repl--outcome nil
  "The outcome of the last evaluation with results in the CodeQL REPL buffer.")

(defvar-local codeql-repl--started nil
  "When the running evaluation of the CodeQL REPL buffer started, or nil.")

(defconst codeql-repl--commands
  '(("help" codeql-repl--command-help nil "list the REPL commands")
    ("defs" codeql-repl--command-defs "[NAME]"
     "list the definitions of the session, or show those named NAME")
    ("undef" codeql-repl--command-undef "NAME" "remove the definitions named NAME")
    ("reset" codeql-repl--command-reset nil "remove all definitions but the default import")
    ("count" codeql-repl--command-count "PREDICATE[/ARITY]|TYPE"
     "count the results of a predicate of the session, or the values of a type")
    ("results" codeql-repl--command-results nil "open the last results in a results buffer")
    ("module" codeql-repl--command-module nil "show the query module of the last evaluation")
    ("db" codeql-repl--command-db "[PATH]"
     "show the database, or register the one at PATH for the project")
    ("cancel" codeql-repl--command-cancel nil "cancel the running evaluation")
    ("clear" codeql-repl--command-clear nil "clear the REPL buffer"))
  "The commands of the CodeQL REPL: (NAME FUNCTION ARGUMENTS DESCRIPTION).

FUNCTION is called with the arguments of the command, a string, and
returns the text to print, or nil when it prints by itself.")

(defvar codeql-repl--syntax-table
  (let ((table (make-syntax-table)))
    (modify-syntax-entry ?_ "w" table)
    (modify-syntax-entry ?/ ". 124" table)
    (modify-syntax-entry ?\n ">" table)
    (modify-syntax-entry ?* ". 23b" table)
    (modify-syntax-entry ?@ "_" table)
    table)
  "Syntax table of the CodeQL REPL, as for CodeQL code.")

(defvar codeql-repl-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'codeql-repl-return)
    (define-key map (kbd "C-j") #'codeql-repl-newline)
    (define-key map (kbd "C-c C-c") #'codeql-repl-cancel)
    (define-key map (kbd "C-c C-v") #'codeql-repl-show-results)
    (define-key map (kbd "TAB") #'completion-at-point)
    map)
  "Keymap of `codeql-repl-mode'.")

(define-derived-mode codeql-repl-mode comint-mode "CodeQL-REPL"
  "Major mode of the CodeQL REPL, see `codeql-repl'.

\\{codeql-repl-mode-map}"
  :syntax-table codeql-repl--syntax-table
  (setq comint-prompt-regexp (concat "^" (regexp-quote codeql-repl-prompt)))
  (setq-local comint-prompt-read-only t)
  (setq-local comint-input-sender #'codeql-repl--send)
  (setq-local comint-process-echoes nil)
  (setq-local comint-inhibit-carriage-motion t)
  (setq-local comint-input-ignoredups t)
  ;; inputs span lines
  (setq-local comint-input-ring-separator "\n\0\n")
  (setq-local comint-input-ring-file-name codeql-repl-history-file)
  (setq-local comment-start "// ")
  (setq-local comment-start-skip "\\(?://+\\|/\\*+\\)\\s *")
  (setq-local mode-line-process '(codeql-repl--started ":running"))
  (add-hook 'completion-at-point-functions #'codeql-repl--completion-at-point nil t)
  (add-hook 'kill-buffer-hook #'codeql-repl--on-kill nil t)
  (when (and codeql-repl-fontify-input (codeql--session-treesit-p))
    (setq-local comint-indirect-setup-function #'ql-tree-sitter-mode)
    (comint-fontify-input-mode))
  (comint-read-input-ring t))

(defun codeql-repl--write-history ()
  "Save the input history of the current REPL buffer.

Unlike `comint-write-input-ring', this separates the inputs by the
`comint-input-ring-separator' of the REPL, so that multi-line inputs
are read back whole."
  (let ((file comint-input-ring-file-name)
        (ring comint-input-ring)
        (separator comint-input-ring-separator))
    (when (and file (not (string-empty-p file))
               ring (not (ring-empty-p ring))
               (file-writable-p file))
      (with-temp-buffer
        (dotimes (index (ring-length ring))
          (insert (ring-ref ring (- (ring-length ring) index 1)) separator))
        (write-region nil nil file nil 'silent)))))

(defun codeql-repl--on-kill ()
  "Save the input history of this killed REPL buffer, and end its session."
  (when codeql-repl--session
    (codeql-repl--write-history)
    (codeql--session-kill codeql-repl--session)))

(defun codeql-repl--save-histories ()
  "Save the input history of all CodeQL REPL buffers."
  (dolist (buffer (buffer-list))
    (when (eq (buffer-local-value 'major-mode buffer) 'codeql-repl-mode)
      (with-current-buffer buffer
        (codeql-repl--write-history)))))

(add-hook 'kill-emacs-hook #'codeql-repl--save-histories)

(defun codeql-repl--root ()
  "Return the root of the CodeQL pack that the current buffer belongs to, or nil."
  (cond (codeql-repl--session (codeql--session-root codeql-repl--session))
        ((codeql--find-project-root (or buffer-file-name default-directory)))))

(defun codeql-repl--find (root name)
  "Return the live REPL buffer of session NAME in the CodeQL pack at ROOT, or nil."
  (seq-find (lambda (buffer)
              (with-current-buffer buffer
                (and (eq major-mode 'codeql-repl-mode)
                     codeql-repl--session
                     (equal (codeql--session-root codeql-repl--session) root)
                     (equal (codeql--session-name codeql-repl--session) name)
                     (comint-check-proc buffer))))
            (buffer-list)))

(defun codeql-repl--banner (session)
  "Return the text that a new REPL of SESSION starts with."
  (let ((buffer (codeql--session-buffer session)))
    (concat
     (format "CodeQL REPL, session %s of %s\n"
             (codeql--session-name session)
             (abbreviate-file-name (codeql--session-root session)))
     (format "Database: %s (%s)\n"
             (abbreviate-file-name (or (codeql--session-database session) "none"))
             (or (buffer-local-value 'codeql--active-database-language buffer) "?"))
     (substitute-command-keys
      (concat "Enter definitions, select queries, expressions or formulas.  "
              ":help lists the commands, \\<codeql-repl-mode-map>\\[codeql-repl-cancel] cancels.\n")))))

(defun codeql-repl--start (root name)
  "Return a new REPL buffer for session NAME in the CodeQL pack at ROOT."
  (require 'comint)
  (let* ((session (codeql--session-ensure (codeql--session-get root name)))
         (buffer (generate-new-buffer
                  (format "*codeql-repl %s%s*"
                          (file-name-nondirectory (directory-file-name root))
                          (if (equal name "default") "" (format "<%s>" name))))))
    (with-current-buffer buffer
      (codeql-repl-mode)
      (setq codeql-repl--session session)
      ;; result locations are visited like from results of the session
      (setq codeql--org-query-buffer (codeql--session-buffer session))
      (let ((process (make-pipe-process :name "codeql-repl" :buffer buffer :noquery t)))
        (set-process-filter process #'ignore)
        (set-marker (process-mark process) (point-max))
        (comint-output-filter process (concat (codeql-repl--banner session)
                                              codeql-repl-prompt))))
    buffer))

;;;###autoload
(defun codeql-repl (root &optional name)
  "Switch to the CodeQL REPL of the CodeQL pack at ROOT, starting it if needed.

The REPL evaluates CodeQL input in session NAME (default: \"default\")
of the pack, on the database of the project.  Input can make
definitions, which later input can use, and ask for a select query, an
expression, a formula, or the name of a predicate to quick evaluate,
see `codeql--session-eval'.  When predicates of that name have
different arities, which one to evaluate is asked for, or entered as
NAME/ARITY.  The first `codeql-repl-max-rows' rows of the
results are printed, and all of them can be opened in a results buffer.

Input that begins with a colon is a REPL command, :help lists them.

Interactively, ROOT is the pack of the current buffer, or read from the
minibuffer, and with a prefix argument, NAME is read as well."
  (interactive
   (list (or (codeql-repl--root)
             (read-directory-name "CodeQL pack: " nil nil t))
         (when current-prefix-arg
           (read-string "Session name (default \"default\"): " nil nil "default"))))
  (let* ((pack (or (codeql--find-project-root root)
                   (user-error "%s is not in a CodeQL pack" root)))
         (root (file-name-as-directory (expand-file-name pack)))
         (name (or name "default")))
    (pop-to-buffer (or (codeql-repl--find root name) (codeql-repl--start root name)))))

(defun codeql-repl--print (text)
  "Print TEXT as REPL output, followed by a new prompt."
  (comint-output-filter (get-buffer-process (current-buffer))
                        (concat text
                                (if (or (string-empty-p text) (string-suffix-p "\n" text))
                                    ""
                                  "\n")
                                codeql-repl-prompt)))

(defun codeql-repl--input-complete-p (input)
  "Return non-nil if INPUT is complete, rather than to be continued on a new line.

Input is incomplete while it has unclosed parentheses, brackets, braces,
strings or comments, when it ends in an operator, or when it is a from
or where clause without a select."
  (with-temp-buffer
    (set-syntax-table codeql-repl--syntax-table)
    (insert input)
    (let ((state (syntax-ppss (point-max)))
          (code (progn
                  ;; what the input ends with, but for comments
                  (insert "\n")
                  (forward-comment (- (point-max)))
                  (string-trim (buffer-substring-no-properties (point-min) (point))))))
      (and (<= (car state) 0)
           (not (nth 3 state))
           ;; a line comment ends with the input, unlike a block comment
           (not (and (nth 4 state) (nth 7 state)))
           (not (string-match-p
                 (concat "\\(?:[-+*/%=<>|,]\\|\\_<"
                         (regexp-opt '("and" "or" "implies" "not" "if" "then" "else"
                                       "from" "where" "select" "instanceof" "extends"
                                       "import" "as" "in"))
                         "\\)\\'")
                 code))
           (not (and (string-match-p "\\`\\(?:from\\|where\\)\\_>" code)
                     (not (string-match-p "\\_<select\\_>" code))))))))

(defun codeql-repl-return ()
  "Send the input to the CodeQL REPL when it is complete, else continue it.

See `codeql-repl--input-complete-p' for when input is complete."
  (interactive)
  (let ((process (get-buffer-process (current-buffer))))
    (if (and process
             (>= (point) (process-mark process))
             (not (codeql-repl--input-complete-p
                   (buffer-substring-no-properties (process-mark process) (point-max)))))
        (codeql-repl-newline)
      (comint-send-input))))

(defun codeql-repl-newline ()
  "Continue the input of the CodeQL REPL on a new line."
  (interactive)
  (let* ((process (get-buffer-process (current-buffer)))
         (start (if (and process (>= (point) (process-mark process)))
                    (process-mark process)
                  (line-beginning-position)))
         ;; earlier output may have unbalanced parentheses
         (depth (car (parse-partial-sexp start (point)))))
    (insert "\n" (make-string (* 2 (max depth 0)) ?\s))))

(defun codeql-repl--send (_process input)
  "Evaluate INPUT, which was entered in the current REPL buffer."
  (let ((input (string-trim input)))
    (cond ((string-empty-p input)
           (codeql-repl--print ""))
          ((string-prefix-p ":" input)
           (let* ((name (car (split-string (substring input 1) "[ \t\n]+")))
                  (arguments (string-trim (substring input (1+ (length name)))))
                  (commands (if-let ((exact (assoc name codeql-repl--commands)))
                                (list exact)
                              (seq-filter (lambda (c) (string-prefix-p name (car c)))
                                          codeql-repl--commands))))
             (cond
              ((null commands)
               (codeql-repl--print
                (codeql-repl--error (format "Unknown command :%s, :help lists them" name))))
              ((cdr commands)
               (codeql-repl--print
                (codeql-repl--error
                 (format "Ambiguous command :%s, it may be %s" name
                         (mapconcat (lambda (c) (concat ":" (car c))) commands " ")))))
              (t
               (condition-case err
                   (when-let ((text (funcall (nth 1 (car commands)) arguments)))
                     (codeql-repl--print text))
                 (error (codeql-repl--print (codeql-repl--error (error-message-string err)))))))))
          (t (codeql-repl--eval input)))))

(defun codeql-repl--error (message)
  "Return MESSAGE formatted as an error of the REPL."
  (propertize (string-trim-right message) 'font-lock-face 'codeql-repl-error))

(defun codeql-repl--note (message)
  "Return MESSAGE formatted as a note of the REPL."
  (propertize message 'font-lock-face 'codeql-repl-note))

(defun codeql-repl--resolve-overload (input)
  "Return INPUT, or the NAME/ARITY of the predicate that INPUT names.

When INPUT is the name of predicates of the session with different
arities, which one to evaluate is read from the minibuffer.  Quitting
that returns INPUT, whose evaluation then lists the predicates."
  (let ((overloads (and (string-match "\\`[ \t\n]*\\([A-Za-z_][A-Za-z0-9_]*\\)[ \t\n]*\\'" input)
                        (codeql--session-overloads
                         (codeql--session-definitions codeql-repl--session)
                         (match-string 1 input)))))
    (if (not (cdr overloads))
        input
      (let* ((choices (mapcar (lambda (definition)
                                (cons (codeql--session-definition-name definition) definition))
                              overloads))
             (completion-extra-properties
              (list :annotation-function
                    (lambda (choice)
                      (when-let ((definition (cdr (assoc choice choices))))
                        (concat "  " (codeql--session-signature definition)))))))
        (condition-case nil
            (completing-read (format "Predicate %s is overloaded, evaluate: "
                                     (plist-get (car overloads) :name))
                             choices nil t nil nil (caar choices))
          (quit input))))))

(defun codeql-repl--eval (input &rest args)
  "Evaluate INPUT in the session of the current REPL buffer, and print the outcome.

ARGS are passed on to `codeql--session-eval'."
  (let ((buffer (current-buffer)))
    (unless (codeql--session-pending codeql-repl--session)
      (let ((resolved (codeql-repl--resolve-overload input)))
        (unless (equal resolved input)
          (comint-output-filter (get-buffer-process buffer)
                                (concat (codeql-repl--note
                                         (format (if (plist-get args :count)
                                                     "Counting %s."
                                                   "Evaluating %s.")
                                                 resolved))
                                        "\n"))
          (setq input resolved))))
    (condition-case err
        (progn
          (setq codeql-repl--started (float-time))
          (apply #'codeql--session-eval codeql-repl--session input
                 (lambda (outcome)
                   (when (buffer-live-p buffer)
                     (with-current-buffer buffer
                       (codeql-repl--print (codeql-repl--format-outcome outcome)))))
                 :frontend "REPL" args))
      (error
       (setq codeql-repl--started nil)
       (codeql-repl--print
        (codeql-repl--error
         (if (codeql--session-pending codeql-repl--session)
             (substitute-command-keys
              "An evaluation is running, \\<codeql-repl-mode-map>\\[codeql-repl-cancel] cancels it")
           (error-message-string err))))))
    (force-mode-line-update)))

(defun codeql-repl--format-outcome (outcome)
  "Return the text that the REPL prints for the OUTCOME of an evaluation."
  (let* ((elapsed (and codeql-repl--started (- (float-time) codeql-repl--started)))
         (status (plist-get outcome :status))
         (dropped (plist-get outcome :dropped))
         (notes (codeql--session-definition-notes outcome))
         (lines nil))
    (setq codeql-repl--started nil)
    (force-mode-line-update)
    (dolist (note notes)
      (push (if (cdr note)
                (propertize (car note) 'font-lock-face 'warning)
              (codeql-repl--note (car note)))
            lines))
    (pcase status
      ('results
       (setq codeql-repl--outcome outcome)
       (push (condition-case err
                 (codeql-repl--format-results outcome elapsed)
               (error (codeql-repl--error (format "Could not read the results: %s"
                                                  (error-message-string err)))))
             lines))
      ('empty
       (push (codeql-repl--note (format "No results%s." (codeql-repl--elapsed elapsed))) lines))
      ('error
       (if (plist-get outcome :cancelled)
           (push (codeql-repl--note "Canceled.") lines)
         (push (codeql-repl--error (or (plist-get outcome :message) "Evaluation failed")) lines)
         (when dropped
           (push (propertize (format "Rolled back %s." (string-join dropped ", "))
                             'font-lock-face 'warning)
                 lines)))))
    (when (and (eq status 'defined) (not notes))
      (push (codeql-repl--note "Nothing new was defined.") lines))
    (mapconcat #'identity (nreverse lines) "\n")))

(defun codeql-repl--elapsed (elapsed)
  "Return the text for an evaluation that took ELAPSED seconds, or nil."
  (if elapsed (format " in %.1fs" elapsed) ""))

(defvar codeql-repl-button-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map button-map)
    ;; keymaps binding <return> shadow RET, as evil-collection's comint
    ;; bindings do in normal state
    (define-key map [return] #'push-button)
    map)
  "Keymap of the buttons in the output of the CodeQL REPL.

It precedes the keymaps of the REPL and of minor modes such as Evil's
at the buttons, so RET pushes them in any state.")

(define-button-type 'codeql-repl-button
  'keymap codeql-repl-button-map
  'follow-link t)

(defun codeql-repl--cell (value)
  "Return the text that the REPL shows for the result VALUE.

Locations become buttons that visit them.  This is called in the query
buffer of the results, which locates their source archive."
  (pcase value
    ('t "true")
    (:false "false")
    (:null "")
    ((pred numberp) (number-to-string value))
    ((pred stringp)
     (propertize (codeql--printable-label value) 'font-lock-face 'font-lock-string-face))
    ((pred listp)
     (if-let ((node (codeql--session-value-node value)))
         (make-text-button (codeql--result-node-label node) nil
                           'type 'codeql-repl-button
                           'action #'codeql-repl--visit
                           'codeql-link (codeql--result-node-link node)
                           'help-echo (format "Visit %s:%s"
                                              (file-name-nondirectory
                                               (codeql--result-node-filename node))
                                              (codeql--result-node-line node)))
       (codeql--printable-label (alist-get 'label value))))
    (_ (format "%s" value))))

(defun codeql-repl--visit (button)
  "Visit the result location of BUTTON."
  (codeql--org-open-file-link (button-get button 'codeql-link)))

(defun codeql-repl--table (columns rows)
  "Return a text table of ROWS of cell texts, under the names of COLUMNS."
  (let* ((names (cl-loop for column in columns
                         for i from 0
                         collect (or (alist-get 'name column)
                                     (if (= (length columns) 1) "" (format "[%d]" i)))))
         (numeric (mapcar (lambda (column)
                            (member (alist-get 'kind column) '("Integer" "Float")))
                          columns))
         (rows (mapcar (lambda (row)
                         (mapcar (lambda (cell)
                                   (truncate-string-to-width
                                    cell codeql-repl-max-column-width nil nil "…"))
                                 row))
                       rows))
         (widths (cl-loop for i from 0 below (length columns)
                          collect (apply #'max (string-width (nth i names))
                                         (mapcar (lambda (row) (string-width (nth i row)))
                                                 rows))))
         (line (lambda (cells)
                 (string-trim-right
                  (mapconcat #'identity
                             (cl-loop for cell in cells
                                      for width in widths
                                      for right in numeric
                                      for pad = (make-string (- width (string-width cell)) ?\s)
                                      collect (if right (concat pad cell) (concat cell pad)))
                             (codeql-repl--note " │ "))))))
    (concat
     ;; a single value needs no header
     (unless (or (seq-every-p #'string-empty-p names)
                 (and (= (length columns) 1) (<= (length rows) 1)))
       (concat (funcall line (mapcar (lambda (name)
                                       (propertize name 'font-lock-face 'codeql-repl-column))
                                     names))
               "\n"
               (codeql-repl--note (mapconcat (lambda (width) (make-string width ?─))
                                             widths "─┼─"))
               "\n"))
     (mapconcat (lambda (row) (funcall line row)) rows "\n"))))

(defun codeql-repl--format-results (outcome elapsed)
  "Return the text that the REPL prints for the results of OUTCOME.

The evaluation took ELAPSED seconds."
  (pcase-let* ((session (plist-get outcome :session))
               (`(,columns ,tuples ,total)
                (codeql--session-decode session (plist-get outcome :bqrs-path)
                                        codeql-repl-max-rows))
               (rows (with-current-buffer (codeql--session-buffer session)
                       (let ((codeql--source-link-prefix-box (list nil)))
                         (mapcar (lambda (tuple) (mapcar #'codeql-repl--cell tuple))
                                 tuples))))
               (button (make-text-button "[results]" nil
                                         'type 'codeql-repl-button
                                         'action #'codeql-repl--show-outcome
                                         'codeql-outcome outcome
                                         'help-echo "Open all results in a results buffer")))
    (concat
     (codeql-repl--table columns rows)
     "\n"
     (codeql-repl--note
      (format "%s%s%s "
              (if (= total 1) "1 result" (format "%d results" total))
              (if (> total (length rows)) (format ", %d shown" (length rows)) "")
              (codeql-repl--elapsed elapsed)))
     button)))

(defun codeql-repl--show-outcome (button)
  "Open the results of BUTTON's outcome in a results buffer."
  (codeql--query-run-show (button-get button 'codeql-outcome)))

(defun codeql-repl-show-results ()
  "Open the results of the last evaluation of the CodeQL REPL in a results buffer."
  (interactive)
  (if codeql-repl--outcome
      (codeql--query-run-show codeql-repl--outcome)
    (user-error "No results yet")))

(defun codeql-repl-cancel ()
  "Cancel the evaluation that runs in the CodeQL REPL."
  (interactive)
  (unless (and codeql-repl--session (codeql--session-pending codeql-repl--session))
    (user-error "No evaluation is running"))
  (codeql--session-cancel codeql-repl--session))

(defun codeql-repl--command-help (_arguments)
  "Return the help of the REPL commands."
  (concat
   (mapconcat (lambda (command)
                (format "  :%-28s %s"
                        (concat (car command) (if (nth 2 command) (concat " " (nth 2 command)) ""))
                        (nth 3 command)))
              codeql-repl--commands "\n")
   "\n"
   (codeql-repl--note
    (concat "Commands can be abbreviated.  Other input is CodeQL: definitions, a select query,\n"
            "an expression, a formula, or the name of a predicate to quick evaluate."))))

(defun codeql-repl--definition-label (definition)
  "Return how the REPL lists DEFINITION."
  (concat (pcase (plist-get definition :kind)
            ('import (plist-get definition :name))
            ('newtype (format "newtype %s" (plist-get definition :name)))
            (kind (format "%s %s" kind (codeql--session-definition-name definition))))
          (unless (or (eq (plist-get definition :kind) 'import)
                      (plist-get definition :verified))
            (codeql-repl--note " (not compiled yet)"))))

(defun codeql-repl--command-defs (arguments)
  "Return the definitions of the session, or the code of those named ARGUMENTS."
  (let ((definitions (codeql--session-definitions codeql-repl--session)))
    (if (string-empty-p arguments)
        (if definitions
            (mapconcat #'codeql-repl--definition-label definitions "\n")
          (codeql-repl--note "No definitions."))
      (let ((matching (seq-filter (lambda (definition)
                                    (or (equal (codeql--session-definition-name definition)
                                               arguments)
                                        (equal (plist-get definition :name) arguments)))
                                  definitions)))
        (if matching
            (mapconcat (lambda (definition) (plist-get definition :text)) matching "\n\n")
          (codeql-repl--error (format "No definition named %s" arguments)))))))

(defun codeql-repl--command-undef (arguments)
  "Remove the definitions named ARGUMENTS from the session."
  (when (string-empty-p arguments)
    (user-error "Usage: :undef NAME"))
  (if-let ((removed (codeql--session-undefine codeql-repl--session arguments)))
      (codeql-repl--note (format "Removed %s."
                                 (mapconcat #'codeql--session-definition-name removed ", ")))
    (codeql-repl--error (format "No definition named %s" arguments))))

(defun codeql-repl--command-reset (_arguments)
  "Remove the definitions of the session, except the default ones."
  (codeql--session-reset codeql-repl--session)
  (codeql-repl--note "Removed all definitions."))

(defun codeql-repl--command-count (arguments)
  "Count the results of the predicate, or the values of the type, ARGUMENTS."
  (when (string-empty-p arguments)
    (user-error "Usage: :count PREDICATE[/ARITY]|TYPE"))
  (codeql-repl--eval arguments :count t)
  nil)

(defun codeql-repl--command-results (_arguments)
  "Open the last results in a results buffer."
  (codeql-repl-show-results)
  "")

(defun codeql-repl--command-module (_arguments)
  "Return the query module of the last evaluation."
  (with-current-buffer (codeql--session-buffer codeql-repl--session)
    (string-trim-right (buffer-substring-no-properties (point-min) (point-max)))))

(defun codeql-repl--command-db (arguments)
  "Return the database of the session, after registering the one at ARGUMENTS."
  (unless (string-empty-p arguments)
    (when (codeql--session-pending codeql-repl--session)
      (user-error "An evaluation is running"))
    (codeql--session-ensure codeql-repl--session (expand-file-name arguments)))
  (format "%s (%s)"
          (abbreviate-file-name (or (codeql--session-database codeql-repl--session) "none"))
          (or (buffer-local-value 'codeql--active-database-language
                                  (codeql--session-buffer codeql-repl--session))
              "?")))

(defun codeql-repl--command-cancel (_arguments)
  "Cancel the running evaluation."
  (if (codeql--session-pending codeql-repl--session)
      (progn (codeql--session-cancel codeql-repl--session) nil)
    (codeql-repl--note "No evaluation is running.")))

(defun codeql-repl--command-clear (_arguments)
  "Clear the REPL buffer."
  (let ((inhibit-read-only t))
    (delete-region (point-min) (process-mark (get-buffer-process (current-buffer)))))
  "")

(defun codeql-repl--completions (session)
  "Return the names of the definitions of SESSION, to complete.
Predicates with several arities are also there as NAME/ARITY."
  (let ((definitions (seq-remove (lambda (definition) (eq (plist-get definition :kind) 'import))
                                 (codeql--session-definitions session))))
    (delete-dups
     (append (mapcar (lambda (definition) (plist-get definition :name)) definitions)
             (delq nil (mapcar (lambda (definition)
                                 (when (cdr (codeql--session-overloads
                                             definitions (plist-get definition :name)))
                                   (codeql--session-definition-name definition)))
                               definitions))))))

(defun codeql-repl--annotation (session candidate)
  "Return the annotation of the completion CANDIDATE in SESSION.
That is the signature of the definition it names, the names of the
predicates it names, or that it is a keyword."
  (let ((matching (seq-filter (lambda (definition)
                                (and (not (eq (plist-get definition :kind) 'import))
                                     (or (equal (plist-get definition :name) candidate)
                                         (equal (codeql--session-definition-name definition)
                                                candidate))))
                              (codeql--session-definitions session))))
    (cond ((cdr matching)
           (concat "  " (mapconcat #'codeql--session-definition-name matching ", ")))
          (matching (concat "  " (codeql--session-signature (car matching))))
          ((member candidate codeql--session-keywords) "  keyword"))))

(defun codeql-repl--completion-at-point ()
  "Complete CodeQL keywords, names of session definitions and REPL commands."
  (let ((process (get-buffer-process (current-buffer)))
        (session codeql-repl--session))
    (when (and process session (>= (point) (process-mark process)))
      (let* ((bounds (or (bounds-of-thing-at-point 'symbol) (cons (point) (point))))
             (start (car bounds))
             (command (and (eq (char-before start) ?:)
                           (= (1- start) (process-mark process)))))
        ;; NAME/ARITY of an overloaded predicate
        (when (and (looking-back "\\_<\\([A-Za-z_][A-Za-z0-9_]*\\)/[0-9]*"
                                 (process-mark process))
                   (cdr (codeql--session-overloads (codeql--session-definitions session)
                                                   (match-string 1))))
          (setq bounds (cons (match-beginning 0) (point))
                start (car bounds)))
        (list start (cdr bounds)
              (if command
                  (mapcar #'car codeql-repl--commands)
                (completion-table-dynamic
                 (lambda (_)
                   (append (codeql-repl--completions session) codeql--session-keywords))))
              :annotation-function (unless command
                                     (lambda (candidate)
                                       (codeql-repl--annotation session candidate)))
              :exclusive 'no)))))

(defun codeql-repl--member-bounds ()
  "Return the bounds of the top-level definition or query at point."
  (let ((node (treesit-node-at (point) 'ql))
        (member nil))
    (while node
      (when (equal (treesit-node-type node) "moduleMember")
        (setq member node))
      (setq node (treesit-node-parent node)))
    (unless member
      (user-error "No definition or query at point"))
    (list (treesit-node-start member) (treesit-node-end member))))

(defun codeql-repl-send-region (start end)
  "Evaluate the code from START to END in the CodeQL REPL of its pack.

Interactively, that is the active region, or the top-level definition
or query at point.  The code is entered in the REPL, which is displayed,
and started when there is none yet."
  (interactive (if (use-region-p)
                   (list (region-beginning) (region-end))
                 (codeql-repl--member-bounds)))
  (let ((code (string-trim (buffer-substring-no-properties start end)))
        (root (or (codeql-repl--root) (user-error "Not in a CodeQL pack"))))
    (save-selected-window
      (codeql-repl root)
      (codeql-repl--enter code))))

(defun codeql-repl--enter (code)
  "Enter CODE in the current REPL buffer, as if it was typed and sent."
  (let* ((process (get-buffer-process (current-buffer)))
         (pending (buffer-substring (process-mark process) (point-max))))
    (goto-char (point-max))
    (delete-region (process-mark process) (point-max))
    (insert code)
    (comint-send-input)
    (insert pending)))

;; cleanup on kill
(defun codeql--cli-server-release ()
  "Shut down the current buffer's CLI server unless another QL buffer uses it."
  (let* ((key (codeql--cli-server-key))
         (proc (gethash key codeql--cli-servers)))
    (when (and proc
               (not (cl-some (lambda (buffer)
                               (and (not (eq buffer (current-buffer)))
                                    (eq (buffer-local-value 'major-mode buffer)
                                        'ql-tree-sitter-mode)
                                    (equal (with-current-buffer buffer
                                             (codeql--cli-server-key))
                                           key)))
                             (buffer-list))))
      (codeql--cli-server-kill proc)
      (remhash key codeql--cli-servers))))

(add-hook 'kill-buffer-hook
          (lambda ()
            (when (eq major-mode 'ql-tree-sitter-mode)
              (codeql--cli-server-release)
              (codeql--query-server-release))))

(provide 'emacs-codeql)

;;; emacs-codeql.el ends here
