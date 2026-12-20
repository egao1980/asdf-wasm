(defpackage #:asdf-wasm/tests
  (:use #:cl #:rove))
(in-package #:asdf-wasm/tests)

(defun fixture (name &rest options)
  (let ((dir (asdf:system-relative-pathname "asdf-wasm" "tests/data/")))
    (eval (list 'asdf:defsystem name :pathname (namestring dir)
                :components (list (list* :wasm-file "unit" options))))
    (asdf:load-system name :force t)))

(deftest local-file
  (fixture "wasm-test-local")
  (let ((path (asdf-wasm:module-path "wasm-test-local" "unit"))
        (bytes (asdf-wasm:module-bytes "wasm-test-local" "unit")))
    (ok (uiop:absolute-pathname-p path))
    (ok (equal (truename path)
               (truename (asdf:system-relative-pathname "asdf-wasm" "tests/data/unit.wasm"))))
    (ok (typep bytes '(simple-array (unsigned-byte 8) (*))))
    (ok (equalp bytes #(0 97 115 109 1 0 0 0)))
    (setf (aref bytes 0) 33)
    (ok (zerop (aref (asdf-wasm:module-bytes "wasm-test-local" "unit") 0)))
    (ok (null (asdf-wasm:module-path "wasm-test-local" "other")))
    (ok (null (asdf-wasm:module-bytes "wasm-no-system" "unit")))))

(deftest independent-systems
  (fixture "wasm-demo-system-a")
  (fixture "wasm-demo-system-b" :file "component.wasm")
  (ok (equalp (asdf-wasm:module-bytes "wasm-demo-system-a" "unit") #(0 97 115 109 1 0 0 0)))
  (ok (equalp (asdf-wasm:module-bytes "wasm-demo-system-b" "unit") #(0 97 115 109 13 0 1 0))))

(deftest local-recovery
  (let ((recovered nil))
    (handler-bind ((asdf-wasm:wasm-error
                     (lambda (e)
                       (when (find-restart 'use-value e)
                         (setf recovered t)
                         (use-value (asdf:system-relative-pathname "asdf-wasm" "tests/data/unit.wasm") e)))))
      (fixture "wasm-demo-missing" :file "does-not-exist.wasm"))
    (ok recovered)
    (ok (equalp (asdf-wasm:module-bytes "wasm-demo-missing" "unit") #(0 97 115 109 1 0 0 0)))))

(deftest reject-invalid-inputs
  (ok (signals (fixture "wasm-demo-bad" :file "invalid.wasm") 'asdf-wasm:wasm-error))
  (ok (null (asdf-wasm:module-bytes "wasm-demo-bad" "unit")))
  (ok (signals (fixture "wasm-demo-mixed" :file "unit.wasm" :source "source code.wat") 'asdf-wasm:wasm-error))
  (ok (signals (fixture "wasm-demo-bad-command" :command '("invalid" :input :output)) 'asdf-wasm:wasm-error)))

(deftest external-tools
  (ok (signals (fixture "wasm-demo-argv" :source "source code.wat" :command '("bad" :input)) 'asdf-wasm:wasm-error))
  (ok (signals (fixture "wasm-demo-tool" :source "source code.wat"
                        :command '("no-such-wasm-compiler-4e8c" :input :output)) 'asdf-wasm:wasm-error))
  (ok (null (asdf-wasm:module-bytes "wasm-demo-tool" "unit")))
  #+unix
  (progn
    (fixture "wasm-demo-copy" :source "component.wasm" :command '("cp" :input :output))
    (ok (equalp (asdf-wasm:module-bytes "wasm-demo-copy" "unit") #(0 97 115 109 13 0 1 0)))
    (ng (equal (truename (asdf-wasm:module-path "wasm-demo-copy" "unit"))
               (truename (asdf:system-relative-pathname "asdf-wasm" "tests/data/component.wasm"))))))

(deftest registry-pins
  (ok (null asdf-wasm:*allow-fetch*))
  (let ((asdf-wasm:*allow-fetch* nil))
    (ok (signals (fixture "wasm-demo-pin" :oci-blob "example.invalid/project:latest") 'asdf-wasm:wasm-error))
    (ok (signals (fixture "wasm-demo-offline" :oci-blob
                           (format nil "example.invalid/p@sha256:~64,'0d" 777)) 'asdf-wasm:wasm-error))
    (ok (null (asdf-wasm:module-bytes "wasm-demo-offline" "unit")))))

(defun put-wasm (output &optional (version '(1 0 0 0)))
  (with-open-file (out output :direction :output :element-type '(unsigned-byte 8)
                              :if-exists :supersede)
    (write-sequence (append '(0 97 115 109) version) out)))

(deftest compile-callback
  (let* ((calls 0)
         (asdf-wasm:*compiler-id* nil)
         (asdf-wasm:*compile-hook*
           (lambda (in out)
             (incf calls)
             (ok (uiop:absolute-pathname-p in))
             (ok (search "source code.wat" (namestring in)))
             (put-wasm out)
             nil)))
    (fixture "wasm-demo-compile-hook" :source "source code.wat")
    (ok (plusp calls))
    (ok (equalp (asdf-wasm:module-bytes "wasm-demo-compile-hook" "unit") #(0 97 115 109 1 0 0 0))))
  (let ((asdf-wasm:*compile-hook* (lambda (i o) (declare (ignore i)) (put-wasm o '(6 0 0 0)))))
    (ok (signals (fixture "wasm-demo-broken-hook" :source "source code.wat") 'asdf-wasm:wasm-error))
    (ok (null (asdf-wasm:module-path "wasm-demo-broken-hook" "unit")))))

(deftest fetch-callback
  (let* ((calls 0)
         (pin "example.invalid/assets@sha256:93a44bbb96c751218e4c00d479e4c14358122a389acca16205b1e4d0dc5f9476")
         (asdf-wasm:*fetch-hook*
           (lambda (ref out)
             (incf calls)
             (ok (string= pin ref))
             (put-wasm out))))
    (let ((asdf-wasm:*allow-fetch* t))
      (ok (signals (fixture "wasm-demo-float" :oci-blob "example.invalid/assets:latest")
                   'asdf-wasm:wasm-error))
      (ok (zerop calls))
      (fixture "wasm-demo-fetch" :oci-blob pin)
      (ok (equalp (asdf-wasm:module-bytes "wasm-demo-fetch" "unit") #(0 97 115 109 1 0 0 0))))
    (let ((asdf-wasm:*allow-fetch* nil) (previous calls))
      (fixture "wasm-demo-cached" :oci-blob pin)
      (ok (= calls previous))
      (ok (equalp (asdf-wasm:module-bytes "wasm-demo-cached" "unit") #(0 97 115 109 1 0 0 0)))
      (ok (signals (fixture "wasm-demo-denied" :oci-blob
                            (format nil "example.invalid/p@sha256:~64,'0d" 913)) 'asdf-wasm:wasm-error))
      (ok (= calls previous)))))
