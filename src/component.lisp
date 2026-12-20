(in-package #:asdf-wasm)

(define-condition wasm-error (error) ())

(defparameter *allow-fetch* nil)

(defparameter *compile-hook* nil)
(defparameter *fetch-hook* nil)
(defparameter *compiler-id* nil)
