---
system: asdf-wasm
test-system: asdf-wasm/tests
brief: CONTRACT.md
---
Implement asdf-wasm v0.1.0 per CONTRACT.md, starting from the empty package and component scaffold. The only runtime dependencies permitted are ASDF and UIOP. No cl-stack dependency. The coordinator owns the claim on cl-stack#1011, git, CI, demo and publication. This is a team-solve step inside that claim. Leave git operations to the coordinator.

Use scripts/run_cmd.sh from the workspace, with -C asdf-wasm. Read the workspace instructions at .lisp-workspace/AGENTS.md then AGENTS.md. All Lisp source and ASDF edits and reads via lisp-mcp only (skill lisp-mcp-tooling and rule lisp-mcp-edit). Use the existing live lisp-image connection wasm-explore (skill lisp-live-repair and rule lisp-mcp-image), recompile with repl-compile and use the debugger. Never print credentials. The coordinator runs the sealed tests. Do not delegate.
