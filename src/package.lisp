(defpackage #:asdf-wasm (:use #:cl)
  (:export #:wasm-file #:module-bytes #:module-path #:*allow-fetch* #:wasm-error
           #:*compile-hook* #:*fetch-hook* #:*compiler-id*))
