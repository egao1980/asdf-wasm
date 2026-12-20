(asdf:defsystem "asdf-wasm"
  :description "Make WebAssembly files available to a Common Lisp image through ASDF."
  :version "0.1.0"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ("uiop")
  :serial t
  :pathname "src"
  :components ((:file "package") (:file "component"))
  :in-order-to ((asdf:test-op (asdf:test-op "asdf-wasm/tests"))))

(asdf:defsystem "asdf-wasm/tests"
  :depends-on ("asdf-wasm" "rove")
  :pathname "tests"
  :components ((:file "main"))
  :perform (asdf:test-op (o c)
                         (let ((asdf/session:*asdf-session* nil))
                           ;; Fixture loads use :force and need their own ASDF sessions.
                           (unless (uiop:symbol-call :rove :run-suite :asdf-wasm/tests)
                             (error "Tests failed for ~A" (asdf:component-name c))))))
