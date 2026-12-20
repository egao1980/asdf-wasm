# asdf-wasm

Ship WebAssembly with a Common Lisp application. ASDF loads each asset into
the Lisp image as bytes. Your application decides how to validate, inspect
or run it. Bundled files need only ASDF and UIOP.

## Bundle a module

Make `asdf-wasm` visible to ASDF, for example with `cl-repo install asdf-wasm:0.1.0`.
Put `minutes.wasm` next to `units.asd` and declare it before Lisp code that uses it.

```lisp
(asdf:defsystem "units"
  :defsystem-depends-on ("asdf-wasm")
  :serial t
  :components ((:wasm-file "minutes")
               (:file "app")))
```

After `(asdf:load-system "units")`, use either accessor.

```lisp
(asdf-wasm:module-bytes "units" "minutes") ; fresh (unsigned-byte 8) vector
(asdf-wasm:module-path "units" "minutes")  ; absolute pathname at load time
```

Unknown names return NIL. Reading bytes never reopens the file. A saved Lisp
image can use them even when the original path no longer exists. To override
the default filename, use `(:wasm-file "minutes" :file "assets/minutes.wasm")`.

## Compile from source

Choose one source per component. These examples use WABT and wasm-tools.

```lisp
(:wasm-file "minutes" :source "minutes.wat")
(:wasm-file "other" :source "other.wat"
 :command ("wasm-tools" "parse" :input "-o" :output))
```

The default command is `wat2wasm :input -o :output`. A custom command
is an argument list with both placeholders. UIOP runs it without a shell.
Only use trusted system definitions and commands. Generated files go in a
cache. The command arguments participate in the cache key.

ASDF prepares the asset when it loads the component, including when
compiling a later serial component that depends on it. To populate the
cache for a system containing only assets, use `asdf:load-system`.

## Pull a pinned OCI blob

Point to an individual Wasm layer by digest. For example, this WASI HTTP
artifact carries interface definitions as a component.

```lisp
(:wasm-file "wasi-http"
 :oci-blob "ghcr.io/webassembly/wasi/http@sha256:a2e003de97f144467a05a545d376207267e82abb18741505a6b87aa40f4b33db")
```

A cold cache requires explicit permission. By default the fetcher uses
`oras blob fetch` and its registry configuration. Subsequent loads can use
the digest cache offline. Tags and manifest references are unsuitable here.

```lisp
(asdf:load-system "asdf-wasm")
(let ((asdf-wasm:*allow-fetch* t))
  (asdf:load-system "my-interfaces"))
```

## Supply Lisp functions

Bind the hooks around the ASDF operation. Each function writes its result
to the supplied temporary pathname and signals an error on failure. Return
values are ignored. NIL selects the default external tool.

```lisp
;; In the application, after loading asdf-wasm and wasm-protocol
(defun compile-wat (input output)
  (let ((module (stack-wasm:read-wat (uiop:read-file-string input))))
    (stack-wasm:validate-module module)
    (stack-wasm:write-wasm module :stream output)))

(let ((asdf-wasm:*compile-hook* #'compile-wat)
      (asdf-wasm:*compiler-id* "my-wat-compiler/1"))
  (asdf:load-system "units-from-source"))
```

* `*compile-hook*` receives the absolute source pathname and output pathname.
  It takes precedence over the command. Set `*compiler-id*` to a stable string
  including the compiler version and options. Change it when output might
  change. NIL disables reuse when the compile hook is performed.
* `*fetch-hook*` receives the pinned reference string and output pathname.
  The hook **must verify the digest**. The same cache and `*allow-fetch*`
  gate apply to custom fetchers. Use a trusted cache directory.
* ASDF checks the eight-byte core v1 or component header before accepting
  the result. Full validation and execution belong to the consumer. Handle
  `asdf-wasm:wasm-error` for asset failures. For missing files, the
  `use-value` restart accepts a replacement local pathname.

The [runnable demo](https://github.com/egao1980/cl-stack-demos/tree/main/harness/wasm-assets)
implements both hooks with Lisp protocols, reloads offline and executes
the modules. See the [component contract](ASSETS.md) for details.
Run `(asdf:test-system "asdf-wasm")` with Rove available to test the library.
