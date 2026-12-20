(in-package #:asdf-wasm)

(define-condition wasm-error (simple-error)
  ((cause :initarg :cause :initform nil :reader wasm-error-cause)))

(defvar *allow-fetch* nil
  "Bind to T to allow fetching a pinned blob on a cache miss.")

(defvar *compile-hook* nil
  "Optional function of absolute input and temporary output pathnames.")
(defvar *fetch-hook* nil
  "Optional function of pinned reference and temporary output, responsible for digest verification.")
(defvar *compiler-id* nil
  "String identifying the bound compile hook. NIL disables its cache.")

(defclass wasm-file (asdf:component)
  ((file :initarg :file :reader local-file)
   (source :initarg :source :reader source)
   (command :initarg :command :reader command)
   (blob :initarg :oci-blob :reader blob))
  (:documentation "An ASDF component supplying a local, compiled or pinned WebAssembly module."))

;; ASDF resolves keyword component types by name in its interface package.
(eval-when (:load-toplevel :execute)
  (import 'wasm-file :asdf))

(defstruct asset path bytes identity)

(defvar *assets* (make-hash-table :test 'equal))

(defun asset-key (component)
  (list (asdf:component-name (asdf:component-system component))
        (asdf:component-name component)))

(defun module-path (system component)
  "Return the absolute pathname of the loaded module or NIL."
  (let ((asset (gethash (list system component) *assets*)))
    (when asset (asset-path asset))))

(defun module-bytes (system component)
  "Return a fresh octet vector from the loaded image or NIL."
  (let ((asset (gethash (list system component) *assets*)))
    (when asset (copy-seq (asset-bytes asset)))))

(defun read-octets (path)
  (with-open-file (stream path :element-type '(unsigned-byte 8))
    (let ((bytes (make-array (file-length stream) :element-type '(unsigned-byte 8))))
      (unless (= (length bytes) (read-sequence bytes stream))
        (error 'wasm-error :format-control "Short read from ~A" :format-arguments (list path)))
      bytes)))

(defun checked-bytes (path)
  (let ((bytes (read-octets path)))
    (unless (and (>= (length bytes) 8)
                 (or (null (mismatch bytes #(0 97 115 109 1 0 0 0) :end1 8))
                     (null (mismatch bytes #(0 97 115 109 13 0 1 0) :end1 8))))
      (error 'wasm-error :format-control "Invalid WebAssembly header in ~A"
                         :format-arguments (list path)))
    bytes))

(defun existing-input (path)
  (loop until (uiop:file-exists-p path)
        do (setf path
                 (restart-case
                     (error 'wasm-error :format-control "Missing Wasm input ~A"
                                        :format-arguments (list path))
                   (use-value (replacement)
                     :report "Supply a replacement local pathname."
                     :interactive (lambda ()
                                    (write-string "Replacement file: " *query-io*)
                                    (finish-output *query-io*)
                                    (list (read-line *query-io*)))
                     (uiop:ensure-pathname replacement :want-pathname t :want-file t
                                                       :ensure-absolute t :want-non-wild t))))
        finally (return path)))

(defun valid-label-p (part &key host)
  (let ((alphabet (if host
                      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
                      "abcdefghijklmnopqrstuvwxyz0123456789")))
    (and (plusp (length part))
         (find (char part 0) alphabet)
         (find (char part (1- (length part))) alphabet)
         (loop for c across part
               always (or (find c alphabet) (char= c #\-) (and (not host) (find c "._"))))
         (or host
             (notany (lambda (bad) (search bad part))
                     '(".." "._" ".-" "_." "-." "_-" "-_" "___"))))))

(defun valid-host-p (host)
  (let ((parts (uiop:split-string host :separator ":")))
    (and (every (lambda (label) (valid-label-p label :host t))
                (uiop:split-string (first parts) :separator "."))
         (or (null (rest parts))
             (and (null (cddr parts))
                  (<= 1 (length (second parts)) 5)
                  (every (lambda (c) (find c "0123456789")) (second parts))
                  (<= 1 (parse-integer (second parts)) 65535))))))

(defun blob-digest (reference)
  (let* ((pin (and (stringp reference) (search "@sha256:" reference)))
         (digest (and pin (subseq reference (+ pin 8))))
         (parts (and pin (uiop:split-string (subseq reference 0 pin) :separator "/"))))
    (unless (and (= (length digest) 64)
                 (every (lambda (c) (find c "0123456789abcdef")) digest)
                 (rest parts) (valid-host-p (first parts))
                 (every #'valid-label-p (rest parts)))
      (error 'wasm-error :format-control "Expected a pinned host/repo@sha256:<digest>, got ~S"
                         :format-arguments (list reference)))
    digest))

(defun compiler-argv (component)
  (let ((argv (if (slot-boundp component 'command)
                  (command component)
                  '("wat2wasm" :input "-o" :output))))
    (unless (and (consp argv) (list-length argv)
                 (stringp (first argv)) (plusp (length (first argv)))
                 (every (lambda (x) (or (stringp x) (member x '(:input :output)))) argv)
                 (member :input argv) (member :output argv))
      (error 'wasm-error :format-control "Expected compiler argv with :input and :output, got ~S"
                         :format-arguments (list argv)))
    argv))

(defun input-path (component)
  (let ((relative (cond ((slot-boundp component 'source) (source component))
                        ((slot-boundp component 'file) (local-file component))
                        (t (concatenate 'string (asdf:component-name component) ".wasm")))))
    (uiop:ensure-pathname relative :want-pathname t :want-relative t :want-file t
                                   :want-non-wild t :ensure-absolute t :ensure-subpath t
                                   :defaults (asdf:component-pathname (asdf:component-parent component)))))

(defun validate-options (component)
  (when (or (> (count-if (lambda (slot) (slot-boundp component slot))
                         '(file source blob)) 1)
            (and (slot-boundp component 'command) (not (slot-boundp component 'source))))
    (error 'wasm-error :format-control "Choose one of :file, :source or :oci-blob. Only :source takes :command."))
  (when (slot-boundp component 'source)
    (compiler-argv component)
    (when (and *compile-hook* *compiler-id* (not (stringp *compiler-id*)))
      (error 'wasm-error :format-control "*compiler-id* must be a string or NIL."))))

(defun source-key (component input)
  ;; Store a canonical printed string and compare it as text. Never READ cache data.
  (with-standard-io-syntax
      (let ((*print-readably* nil))
        (prin1-to-string
         (list (namestring input) (file-write-date input)
               (if *compile-hook*
                   (list :hook *compiler-id* (unless *compiler-id* (asset-key component)))
                   (cons :argv (compiler-argv component))))))))

(defun cache-directory (key)
  ;; SXHASH selects a bucket only. A matching hash is never proof of a hit.
  (uiop:xdg-cache-home (format nil "asdf-wasm/source/~X/" (sxhash key))))

(defun sibling (path type)
  (make-pathname :type type :defaults path))

(defun current-source-p (path key snapshot)
  (let ((identity (sibling path "key"))
        (source (sibling path "input")))
    (and (uiop:file-exists-p identity)
         (string= key (uiop:read-file-string identity :external-format :utf-8))
         (uiop:file-exists-p source)
         (equalp snapshot (read-octets source)))))

(defun compile-source (component input output)
  (if *compile-hook*
      (funcall *compile-hook* input output)
      (uiop:run-program
       (loop for arg in (compiler-argv component)
             collect (case arg
                       (:input (uiop:native-namestring input))
                       (:output (uiop:native-namestring output))
                       (otherwise arg)))
       :error-output *error-output*)))

(defun install-compiled-output (temp key snapshot)
  ;; Reserve an unused basename even if two processes have the same random
  ;; seed. Only .wasm files are candidates, so install that file last.
  (let ((installed nil))
    (uiop:with-temporary-file (:pathname identity :prefix "out-" :type "key"
                               :directory (uiop:pathname-directory-pathname temp)
                               :stream stream :direction :output :external-format :utf-8
                               :keep (lambda () installed))
      (write-string key stream)
      :close-stream
      (let ((path (sibling identity "wasm"))
            (input (sibling identity "input"))
            (created nil))
        (unwind-protect
             (progn
               (with-open-file (out input :direction :output :if-exists :error
                                          :element-type '(unsigned-byte 8))
                 (setf created t)
                 (write-sequence snapshot out))
               (uiop:rename-file-overwriting-target temp path)
               (setf installed t)
               path)
          (when (and created (not installed))
            (uiop:delete-file-if-exists input)))))))

(defun compile-asset (component input)
  (let* ((key (source-key component input))
         (directory (cache-directory key))
         (cache-p (or (not *compile-hook*) *compiler-id*))
         (snapshot (and cache-p (read-octets input)))
         (hit (and cache-p
                   (find-if (lambda (path) (current-source-p path key snapshot))
                            (uiop:directory-files directory #p"out-*.wasm")))))
    (when hit
      (return-from compile-asset
        (make-asset :identity key :path hit :bytes (checked-bytes hit))))
    (ensure-directories-exist directory)
    (uiop:with-temporary-file (:pathname temp :directory directory :type "wasm")
      (compile-source component input temp)
      (let ((bytes (checked-bytes temp)))
        (when (and cache-p
                   (not (and (string= key (source-key component input))
                             (equalp snapshot (read-octets input)))))
          (error 'wasm-error :format-control "Source changed during compilation: ~A"
                             :format-arguments (list input)))
        (let ((path (if cache-p
                        (install-compiled-output temp key snapshot)
                        (let ((target (make-pathname :name "anonymous" :defaults temp)))
                          (uiop:rename-file-overwriting-target temp target)
                          target))))
          (make-asset :identity key :path path :bytes bytes))))))

(defun fetch-asset (reference)
  (let ((path (uiop:xdg-cache-home
               (format nil "asdf-wasm/blobs/~A.wasm" (blob-digest reference)))))
    (when (uiop:file-exists-p path)
      (return-from fetch-asset
        (make-asset :identity reference :path path :bytes (checked-bytes path))))
    (unless (eq *allow-fetch* t)
      (error 'wasm-error :format-control "Wasm blob ~A is not cached and fetching is disabled."
                         :format-arguments (list reference)))
    (ensure-directories-exist path)
    (uiop:with-temporary-file (:pathname temp :type "wasm"
                               :directory (uiop:pathname-directory-pathname path))
      (if *fetch-hook*
          (funcall *fetch-hook* reference temp)
          (uiop:run-program (list "oras" "blob" "fetch" "--output"
                                  (uiop:native-namestring temp) reference)
                            :error-output *error-output*))
      (let ((bytes (checked-bytes temp)))
        (uiop:rename-file-overwriting-target temp path)
        (make-asset :identity reference :path path :bytes bytes)))))

(defun materialize (component)
  (validate-options component)
  (if (slot-boundp component 'blob)
      (fetch-asset (blob component))
      (let ((input (existing-input (input-path component))))
        (if (slot-boundp component 'source)
            (compile-asset component input)
            (make-asset :path input :bytes (checked-bytes input))))))

(defun current-asset-p (component)
  (validate-options component)
  (let ((asset (gethash (asset-key component) *assets*)))
    (when asset
      (let ((path (asset-path asset)))
        (and (uiop:file-exists-p path)
             (cond ((slot-boundp component 'blob)
                    (blob-digest (blob component))
                    (equal (asset-identity asset) (blob component)))
                   ((slot-boundp component 'source)
                    (and (or (not *compile-hook*) *compiler-id*)
                         (let ((input (input-path component)))
                           (and (uiop:file-exists-p input)
                                (equal (asset-identity asset) (source-key component input))
                                (current-source-p path (asset-identity asset)
                                                  (read-octets input))))))
                   (t (and (null (asset-identity asset)) (equal path (input-path component)))))
             (equalp (asset-bytes asset) (read-octets path)))))))

(defun call-with-wasm-errors (component thunk)
  ;; Translate foreign I/O, process and callback conditions at the ASDF boundary.
  (handler-bind ((error (lambda (cause)
                          (unless (typep cause 'wasm-error)
                            (error 'wasm-error :cause cause
                                               :format-control "Cannot load Wasm ~S: ~A"
                                               :format-arguments (list (asset-key component) cause))))))
    (funcall thunk)))

(defun load-asset (component)
  (let ((key (asset-key component)))
    (remhash key *assets*)
    (setf (gethash key *assets*)
          (call-with-wasm-errors component (lambda () (materialize component))))))

;; Defer input errors to PERFORM. Only there can we invalidate a stale result
;; and offer USE-VALUE without changing the dependency plan.
(defun load-inputs (component)
  (handler-case
      (unless (slot-boundp component 'blob)
        (let ((path (call-with-wasm-errors component (lambda () (input-path component)))))
          (when (uiop:file-exists-p path) (list path))))
    (wasm-error () nil)))

(defun load-current-p (component)
  (handler-case
      (call-with-wasm-errors component (lambda () (current-asset-p component)))
    (wasm-error () nil)))

(defmethod asdf:component-relative-pathname ((component wasm-file)) nil)

(defmethod asdf:perform ((op asdf:compile-op) (component wasm-file)) nil)

(defmethod asdf:input-files ((op asdf:load-op) (component wasm-file))
  (load-inputs component))

(defmethod asdf:operation-done-p ((op asdf:load-op) (component wasm-file))
  (load-current-p component))

(defmethod asdf:perform ((op asdf:load-op) (component wasm-file))
  (load-asset component))

(defmethod asdf:input-files ((op asdf:load-source-op) (component wasm-file))
  (load-inputs component))

(defmethod asdf:operation-done-p ((op asdf:load-source-op) (component wasm-file))
  (load-current-p component))

(defmethod asdf:perform ((op asdf:load-source-op) (component wasm-file))
  (load-asset component))
