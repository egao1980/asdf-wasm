(in-package #:asdf-wasm)

(define-condition wasm-error (error) ())

(defparameter *allow-fetch* nil)
