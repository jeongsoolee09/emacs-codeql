(defun ex-vis ()
  "Point's row in the RA view, and whether it is visible."
  (with-current-buffer (xd-view "RA")
    (list (line-number-at-pos) (invisible-p (point))
          (buffer-substring-no-properties (line-beginning-position) (min (line-end-position) (+ 70 (line-beginning-position)))))))
(defun ex-hot-walk (n)
  (select-window (get-buffer-window (xd-view "RA")))
  (let (r) (dotimes (_ n) (demo-key "]h") (push (append (list (substring-no-properties (or (current-message) ""))) (ex-vis)) r)) (nreverse r)))
(defun xp-mark-src () t)
