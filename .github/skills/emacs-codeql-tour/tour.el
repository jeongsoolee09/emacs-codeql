;;; tour.el --- captions and typed keys for the emacs-codeql tour  -*- lexical-binding: t; -*-

(require 'subr-x)

(defface tour-caption '((t :background "#1f2335" :foreground "#c0caf5" :height 1.15
                           :extend t))
  "Caption text.")
(defface tour-title '((t :inherit tour-caption :foreground "#ffc777" :weight bold :height 1.35))
  "Caption title.")
(defface tour-keys '((t :inherit tour-caption :foreground "#4fd6be" :weight bold))
  "Keys being typed.")
(defface tour-step '((t :inherit tour-caption :foreground "#737aa2"))
  "Act counter.")

(defvar tour-dir (or (getenv "TOUR") "/tmp/tour")
  "The playground of the tour.")

(defvar tour--title "")
(defvar tour--lines nil)
(defvar tour--keys "")
(defvar tour--act "")
(defvar tour--queue nil "Events still to be typed, as (EVENT . DELAY).")

(defun tour--render ()
  (with-current-buffer (get-buffer-create "*Tour*")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (propertize (format " %s" tour--title) 'face 'tour-title)
              (propertize (format "   %s\n" tour--act) 'face 'tour-step))
      (dolist (line tour--lines)
        (insert (propertize (format " %s\n" line) 'face 'tour-caption)))
      (insert (propertize (if (string-empty-p tour--keys) " \n"
                            (format " Keys: %s\n" tour--keys))
                          'face 'tour-keys))
      (setq-local mode-line-format nil
                  header-line-format nil
                  cursor-type nil
                  buffer-read-only t
                  window-size-fixed 'height)
      (when (fboundp 'evil-local-mode) (evil-local-mode -1))
      (unless (local-variable-p 'tour--remapped)
        (setq-local tour--remapped t)
        (face-remap-add-relative 'default 'tour-caption))
      (goto-char (point-min)))
    (let ((win (or (get-buffer-window "*Tour*")
                   (display-buffer-in-side-window
                    (current-buffer)
                    '((side . top) (slot . 0) (window-height . fit-window-to-buffer)
                      (window-parameters . ((no-other-window . t)
                                            (no-delete-other-windows . t))))))))
      (when win
        (set-window-dedicated-p win t)
        (let ((window-size-fixed nil))
          (fit-window-to-buffer win))))))

(defun tour-caption (act title &rest lines)
  "Show TITLE and LINES for ACT."
  (setq tour--act act tour--title title tour--lines lines tour--keys "")
  (tour--render)
  t)

(defun tour-say (&rest lines)
  "Replace the narration lines with LINES."
  (setq tour--lines lines tour--keys "")
  (tour--render)
  t)

(defun tour-echo (regexp &rest lines)
  "Narrate LINES, then the last message matching REGEXP, as the echo area said it.
Return the message, or nil when there is none."
  (let ((said (with-current-buffer (messages-buffer)
                (save-excursion
                  (goto-char (point-max))
                  (when (re-search-backward regexp nil t)
                    (buffer-substring-no-properties (line-beginning-position)
                                                    (line-end-position)))))))
    (apply #'tour-say
           (append lines
                   (when said
                     (cons "The echo area said:"
                           (with-temp-buffer
                             (insert said)
                             (let ((fill-column 110)) (fill-region (point-min) (point-max)))
                             (mapcar (lambda (l) (concat "   " l))
                                     (split-string (buffer-string) "\n" t)))))))
    said))

(defun tour--feed ()
  (if-let ((next (pop tour--queue)))
      (progn
        (when (stringp (car next))
          (setq tour--keys (car next))
          (tour--render))
        (unless (stringp (car next))
          (setq unread-command-events (append unread-command-events (list (car next)))))
        (run-at-time (cdr next) nil #'tour--feed))
    (setq tour--feeding nil)))

(defvar tour--feeding nil)

(defun tour--kick ()
  (unless tour--feeding
    (setq tour--feeding t)
    (run-at-time 0.1 nil #'tour--feed)))

(defun tour-keys (keys &optional label gap)
  "Type KEYS, a `kbd' string, showing LABEL (or KEYS) in the caption.
GAP is the time between keys."
  (let ((gap (or gap 0.35))
        (events (listify-key-sequence (kbd keys))))
    (setq tour--queue
          (append tour--queue
                  (list (cons (or label keys) 0.6))
                  (mapcar (lambda (e) (cons e gap)) events)))
    (tour--kick)
    t))

(defun tour-type (string &optional label gap)
  "Type STRING one character at a time."
  (let ((gap (or gap 0.07))
        (events (string-to-list string)))
    (setq tour--queue
          (append tour--queue
                  (list (cons (or label (format "typing \"%s\"" string)) 0.3))
                  (mapcar (lambda (e) (cons e gap)) events)))
    (tour--kick)
    t))

(defun tour-busy-p ()
  "Non-nil while keys are still being typed."
  (or tour--feeding unread-command-events))

(defun tour-select (name)
  "Select the window showing buffer NAME, a regexp."
  (when-let ((win (seq-find (lambda (w) (string-match-p name (buffer-name (window-buffer w))))
                            (window-list))))
    (select-window win)
    t))

(defun tour-buffer (name)
  "Return the name of a live buffer matching regexp NAME."
  (when-let ((buf (seq-find (lambda (b) (string-match-p name (buffer-name b))) (buffer-list))))
    (buffer-name buf)))

(defun tour-windows ()
  (mapcar (lambda (w) (buffer-name (window-buffer w))) (window-list)))

(defun tour-start-screen ()
  (setq frame-title-format "emacs-codeql — a guided tour")
  (set-frame-parameter nil 'fullscreen 'maximized)
  (delete-other-windows)
  (switch-to-buffer (find-file-noselect (expand-file-name "README.org" tour-dir)))
  (tour-caption "" "emacs-codeql — a guided tour"
                "Keep the guesswork out of CodeQL development. See how your query works right in front of you."
                "Sit back: everything you see is typed into this Emacs, key by key; the keys show on the last line.")
  (select-frame-set-input-focus (selected-frame)))

(provide 'tour)
;;; tour.el ends here

(defun tour-xray-header (kind)
  "The header line of the x-ray column KIND, \"DIL\" or \"RA\"."
  (when-let* ((buf (tour-buffer (format "codeql-xray: .*/%s" kind)))
              (win (get-buffer-window buf)))
    (with-selected-window win
      (format-mode-line header-line-format nil win))))

(defun tour-xray-costed-p ()
  (string-match-p "⏱" (or (tour-xray-header "RA") "")))

(defun tour-xray-compiled-p ()
  (string-match-p "blocks" (or (tour-xray-header "RA") "")))
