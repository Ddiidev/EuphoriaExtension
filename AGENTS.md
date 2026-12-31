# AGENTS.md

OpenEuphoria language server, debugger (DAP), unit-test integration, and build tools for Visual Studio Code.

## Layout

- `src/` — Euphoria implementation of the LSP server (`server.ex`), DAP adapter (`adapter.ex`), syntax checker (`syntax.e`), Windows/POSIX child process & channel helpers (`debug_process.e`, `debug_channel.e`), document store (`documents.e`), and build tools (`tools.ex`, `toolchain.e`).
- `editors/vscode/` — VS Code extension host (`extension.js`, `lsp.js`, `status.js`, `debugger.js`, `testing.js`, `testRunner.js`, `tasks.js`, `package.json`, `package.ps1`).
- `tests/` — Euphoria unit tests (`json_test.ex`, `language_test.ex`), Node integration suites (`testing.js`, `protocol.js`, `debug.js`, `lsp-status.js`, `build.js`), and VS Code smoke test (`vscode-smoke.ps1`, `vscode-smoke.js`, `vscode-harness/`).
- `examples/` — Sample files used by docs and tests (`depuracao.ex`, `t_subtotal.e`).
- `shots/` — Screenshots embedded in `README.md` (`hover-function.png`, `hover-variable.png`, `debug.png`, `testing.png`, `testing-failure.png`).
- `.github/` — CI workflow (`workflows/release.yml`), pinned SDK setup (`scripts/setup-euphoria.ps1`), and release verification (`scripts/verify-release.ps1`).
- `legacy/` — Archived older implementations; not part of the VSIX build.
- `TASK/` and `dist/` — Local-only work artifacts and built packages (ignored by Git). Never commit them.

## Build & Package

Requires an x64 host with PowerShell 7 (`pwsh`), Node.js 22, and OpenEuphoria 4.1 (`bin/` on `PATH`, `EUDIR` set).

~~~powershell
pwsh -NoProfile -File editors/vscode/package.ps1
~~~

Outputs `dist/euphoria-lsp-<version>-<target>.vsix` and `dist/euphoria-tools-<version>-<target>.(zip|tar.gz)`.

### Why `eubind` instead of `euc`

`package.ps1` uses `eubind` on all platforms. Native translation with `euc` on Windows x64 hits a runtime crash (`0xC0000005`) in OpenEuphoria 4.1.0's `eu.a` on `c_func` calls with 7+ arguments (e.g., `CreateFileW`, `UpdateProcThreadAttribute`, `CreateProcessW` in `src/debug_process.e`). Because the bound server takes ~3–8 s to start under load, `editors/vscode/lsp.js` uses `INITIALIZE_TIMEOUT_MS = 30000` and logs elapsed startup ms. Do not lower this timeout below measured cold-start times or switch `package.ps1` to `euc` on Windows without replacing those `c_func` calls.

## Validation

Run Euphoria unit tests:

~~~powershell
$env:EUPHORIA_LSP_TEST_DIR = $env:EUDIR
eui -batch -d UNITTEST examples/t_subtotal.e -all
eui -batch -d UNITTEST tests/json_test.ex -all
eui -batch -d UNITTEST tests/language_test.ex -all
~~~

Verify both packaged archives (extracts VSIX + standalone tools and runs `testing`, `protocol`, `debug`, `lsp-status`):

~~~powershell
$target = if ($IsWindows) { "win32-x64" } elseif ($IsMacOS) { "darwin-x64" } else { "linux-x64" }
pwsh -NoProfile -File .github/scripts/verify-release.ps1 -Platform $target
~~~

Windows VS Code smoke test (uses a disposable profile — never the user's profile; run sequentially, do not share extensions folders concurrently):

~~~powershell
$env:EUPHORIA_TEST_GCC = "C:/Euphoria"
$env:EUPHORIA_TEST_WATCOM = "E:/Progs/Euportable"
pwsh -File tests/vscode-smoke.ps1
pwsh -File tests/vscode-smoke.ps1 -SingleFile
~~~

## Conventions & Guardrails

- Keep `README.md` concise and step-by-step (English); update `shots/` when UI screenshots change.
- Do not modify the user's personal VS Code profile or global settings during tests.
- Keep `src/` changes compatible with OpenEuphoria 4.1 across Windows x64, Linux x64, and macOS Intel x64 (no Apple Silicon SDK is available).
- Do not commit `ex.err`, `TASK/`, `dist/`, temporary profiles, or SDK archives.
- Match the version in `editors/vscode/package.json` with any release tag (`vX.Y.Z`); CI publishes GitHub releases only on version tag pushes.
