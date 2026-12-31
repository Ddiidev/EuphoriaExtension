# Euphoria for VS Code

[![Build and release](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml/badge.svg)](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml) · [Leia em português](README.pt-BR.md)

Write, navigate, rename, test, run, debug, and build OpenEuphoria programs in VS Code. The language server and debugger are bundled inside the `.vsix`.

## Quick install

1. Install **VS Code 1.74+** and **[OpenEuphoria 4.1](https://github.com/OpenEuphoria/euphoria/releases/tag/4.1.0)**.
2. Download the `.vsix` for your OS from [Releases](https://github.com/Ddiidev/EuphoriaExtension/releases) (or unzip the matching `packages-…` artifact from a successful [Actions run](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml)):
   - Windows x64: `win32-x64.vsix`
   - Linux x64: `linux-x64.vsix`
   - macOS Intel x64: `darwin-x64.vsix` *(no native Apple Silicon build)*
3. Install it via **Extensions → … → Install from VSIX…** or the terminal:

   ~~~sh
   code --install-extension euphoria-lsp-0.3.5-win32-x64.vsix
   ~~~

4. If `eui` is not on your `PATH`, set your SDK path in VS Code's `settings.json`:

   ~~~json
   {
     "euphoriaLsp.euphoriaDir": "C:/Euphoria"
   }
   ~~~

5. Open a trusted folder and any Euphoria file. **Euphoria LSP** appears in the status bar — click it to restart the server or inspect its logs.

## Features

### Navigation, rename & editing

| Action | Shortcut |
| --- | --- |
| Autocomplete names & auto-add missing `include` | `Ctrl+Space` |
| Hover for signatures, types & doc comments | Mouse hover |
| Go to definition / included file | `F12` or `Ctrl+Click` |
| Find all references | `Shift+F12` |
| **Rename references across files** | **`F2`** |
| Open live syntax diagnostics (Problems) | `Ctrl+Shift+M` |

**Rename (`F2`)** updates all resolved references across open and project files, skipping comments and strings.

#### Hover over a function

Place `--` lines or a `/* ... */` block directly above a `function`, `procedure`, or `type` to see its documentation on hover — including across included files.

![Hovering over a function call showing its signature and documentation](shots/hover-function.png)

#### Hover over a variable

Hover over any variable or parameter to see its declared type.

![Hovering over a variable showing its declared type](shots/hover-variable.png)

#### Live syntax diagnostics

The server validates open buffers as you type (even before saving) and checks them with `eui -batch -test` after 350 ms of inactivity without running your code. Set `euphoriaLsp.nativeSyntaxCheck` to `false` to disable the interpreter check.

### Unit tests in VS Code

Save a file named `t_*.e` (or `*_test.ex`) that uses `std/unittest.e`, open the **Testing** flask icon, and click play on a file or test.

~~~euphoria
include std/unittest.e

function subtotal(sequence item)
    return item[2] * item[3]
end function

test_equal("Two notebooks", 24, subtotal({"Notebook", 2, 12}))
test_equal("Three pens", 12, subtotal({"Pen", 3, 4}))
test_report()
~~~

![VS Code Testing view with passing Euphoria tests](shots/testing.png)

- Click a failed assertion to see [expected vs. actual values at the failing line](shots/testing-failure.png).
- Static test names appear without executing code; names built in loops appear after a run.
- Running a single test executes its file once and reports every assertion result.

### Debug with F5

1. Open [examples/depuracao.ex](examples/depuracao.ex).
2. Press **F9** on line 11 to add a breakpoint.
3. Press **F5** to start debugging — no `launch.json` needed.
4. Use **F10** (step over), **F11** (step into), **Shift+F11** (step out), **F5** (continue), and **Shift+F5** (stop).

![Debugging Euphoria in VS Code showing Variables, Call Stack and a breakpoint](shots/debug.png)

Inspect **Variables**, **Call Stack**, **Watch**, and the **Debug Console** (read-only expressions and 1-based indices like `item[2]`). To customize the entry point or enable `stopOnEntry`, add a `type: "euphoria"` configuration in `.vscode/launch.json`.

### Run & build

- **Run:** `Ctrl+F5` runs in the integrated terminal.
- **Build:** `Ctrl+Shift+B` builds using `euphoriaLsp.buildMode` — `bind` (default, no C compiler needed), `gcc`, `watcom` (Windows), or `auto`.
- **One-off compiler:** Command Palette → **Euphoria: Build File With…** or **Euphoria: Build Project With…**.

Useful workspace settings in `.vscode/settings.json`:

~~~json
{
  "euphoriaLsp.entryPoint": "src/main.ex",
  "euphoriaLsp.includePaths": ["lib"],
  "euphoriaLsp.args": ["first", "two words"],
  "euphoriaLsp.buildMode": "bind"
}
~~~

## Standalone tools & building from source

- **Standalone tools:** Unpack `euphoria-tools-0.3.5-<target>` (keep `bin/` and `src/` together) and run `bin/euphoria-lsp --stdio` or `bin/euphoria-dap`.
- **Build locally** (PowerShell 7, Node.js 22, OpenEuphoria 4.1 on `PATH` with `EUDIR` set):

  ~~~powershell
  pwsh -NoProfile -File editors/vscode/package.ps1
  ~~~

- **Verify packages:** `pwsh -NoProfile -File .github/scripts/verify-release.ps1 -Platform win32-x64` (or `linux-x64` / `darwin-x64`).
- **Windows editor smoke test:** `pwsh -File tests/vscode-smoke.ps1` (add `-SingleFile` for standalone files).

More details: [Implementation notes (PT-BR)](MECHANICS.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)
