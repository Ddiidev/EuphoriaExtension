# Euphoria for VS Code

[![Build and release](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml/badge.svg)](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml) · [Leia em português](README.pt-BR.md)

Edit, run, debug and test OpenEuphoria programs in Visual Studio Code. The language server, debug adapter, test discovery, result parser and build tools are written in Euphoria. A small JavaScript extension connects them to VS Code. The VSIX includes the language server and debugger.

## Install

1. Install VS Code 1.74 or later. Install [OpenEuphoria 4.1](https://github.com/OpenEuphoria/euphoria/releases/tag/4.1.0) to run programs and tests, debug code, build executables and use the interpreter's syntax checker. Keep the SDK's `bin` and `include` folders together.
2. Download the `.vsix` for your **VS Code host** from [Releases](https://github.com/Ddiidev/EuphoriaExtension/releases). For a development build, sign in to GitHub, open a successful [Actions run](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml), download the matching `packages-…` artifact and unzip it once to find the VSIX.
3. Open **Extensions → … → Install from VSIX…**, select the `.vsix` and reload the window if prompted. You can also use the command line.

~~~sh
code --install-extension euphoria-lsp-0.3.5-win32-x64.vsix
~~~

| VS Code host | Package suffix | Standalone tools |
| --- | --- | --- |
| Windows x64 | `win32-x64.vsix` | `win32-x64.zip` |
| Linux x64 | `linux-x64.vsix` | `linux-x64.tar.gz` |
| macOS on Intel | `darwin-x64.vsix` | `darwin-x64.tar.gz` |

The macOS package targets Intel. There is no native Apple Silicon build. Only the VSIX is needed for VS Code.

4. In **User Settings**, search for **Euphoria LSP**. Set **Euphoria Dir** to the SDK root if `eui` is unavailable on `PATH`. Clear any older **Server Path** override to use the bundled version. For example, on Windows you can put these settings in your user `settings.json`.

~~~json
{
  "euphoriaLsp.euphoriaDir": "C:/Euphoria",
  "euphoriaLsp.serverPath": ""
}
~~~

5. Open a trusted project folder and a Euphoria file. **Euphoria LSP** appears in the status bar. Click it to restart the server or show its output. Restarting preserves unsaved buffers and leaves an active debug session running.

## Run your first tests

Open the folder containing [examples/t_subtotal.e](examples/t_subtotal.e), or save the following as `t_subtotal.e` in a trusted folder. Open **Testing** (the flask icon) and expand the file. Click the play button beside a file, a test or the entire tree.

~~~euphoria
include std/unittest.e

function subtotal(sequence item)
    return item[2] * item[3]
end function

test_equal("Two notebooks", 24, subtotal({"Notebook", 2, 12}))
test_equal("Three pens", 12, subtotal({"Pen", 3, 4}))
test_equal("Zero quantity", 0, subtotal({"Pencil", 0, 5}))

test_report()
~~~

[`std/unittest.e`](https://openeuphoria.org/docs/std_unittest.html) provides the assertions. Pass the name, expected value and actual value to `test_equal` in that order. Finish the file with `test_report()`. Try changing the first expected value from `24` to `25`. Run the file again and click the failed check to see the [expected and actual values at the failing line](shots/testing-failure.png).

![VS Code Testing view with five passing assertions in two Euphoria files](shots/testing.png)

Run the same example from the repository root, or use [`eutest`](https://openeuphoria.org/docs/eutest.html) to run the conventional `t_*.e` files in a directory.

~~~sh
eui -batch examples/t_subtotal.e -all
cd examples
eutest -all
~~~

- The extension looks for `t_*`, `test_*`, `*_test` and `*_tests` files with a Euphoria extension (`.e`, `.ex`, `.exw`, `.exu`, `.eu` or `.ew`) that include `std/unittest.e`. Open files can have other names. Use `eutest` for expected-crash files named `t_c_*.e`.
- Literal assertion names appear without executing your code. Names computed in a loop appear after a run. Repeated names are tracked separately.
- Selecting one assertion runs **its entire file once**. Tests can share setup and state. The view shows a result for each check. The extension saves the test file before running it. Save changes in included modules as well.
- Each file gets a temporary working directory for `unittest.log` and `ex.err`. To locate fixtures next to the test, use `sequence args = command_line()` and `pathname(args[2])` from `std/filesys.e`.

## Edit and navigate

| Action | Default shortcut or gesture |
| --- | --- |
| Complete names and add missing includes | Ctrl+Space |
| Read a signature and its documentation | Hover over a declaration or call |
| Open a declaration or included file | F12 or Ctrl+click |
| Find references | Shift+F12 |
| Rename resolved references | F2 |
| Open Problems | Ctrl+Shift+M |

Place one or more `--` lines or a standalone `/* … */` block immediately above a `function`, `procedure` or `type` to document it. A blank line breaks the association. Comments on imported routines also appear on hover.

The server checks open buffers as you type. After 350 ms of inactivity it can run `eui -batch -test` on a temporary copy without executing the program. The interpreter reads included files from disk and may stop at the first error. Set `euphoriaLsp.nativeSyntaxCheck` to `false` to use only the built-in checks.

~~~euphoria
1 + "ola"               -- Invalid as a stand-alone statement
? 1 + "ola"             -- Prints {112,109,98}
sequence s = 1 + "ola"  -- Adds one to each character code
~~~

Open the project folder to search unopened files. Rename skips comments and strings and can reject ambiguous names or library symbols. Dynamic calls, some scopes and conditional compilation can limit static analysis.

## Debug with F5

Open [examples/depuracao.ex](examples/depuracao.ex), press **F9** on line 11 and start with **F5**. The first stop has `total = 0` and `item[1] = "Caderno"`. Press **F11** to enter `subtotal` and **Shift+F11** to return. You should see `total = 24` at the call site. Press **F10** to step over the next line, **F5** to continue or **Shift+F5** to stop.

Expand **Variables** or pick a frame in **Call Stack**. **Watch** and **Debug Console** accept read-only names and one-based indices such as `item[2]`. At `end for` the interpreter may have released a local. A value marked `[last value]` is a snapshot from the preceding step.

F5 runs the source under `eui` with the OpenEuphoria 4.1 debug API (`include/euphoria/debug/debug.e`). It works independently of the build mode. Single-threaded debugging supports line breakpoints, stepping, pause and inspection. A breakpoint may move to the next traceable line. Disabling tracing in the program can prevent stops. For interactive terminal input use **Ctrl+F5**.

An active Euphoria file needs no launch configuration. To override the entry point or stop on entry, add a launch configuration to `.vscode/launch.json`.

~~~json
{
  "version": "0.2.0",
  "configurations": [
    {
      "type": "euphoria",
      "request": "launch",
      "name": "Debug Euphoria",
      "program": "${workspaceFolder}/src/main.ex",
      "cwd": "${workspaceFolder}",
      "stopOnEntry": true
    }
  ]
}
~~~

## Run and build

**Ctrl+F5** runs in the integrated terminal. **Ctrl+Shift+B** builds using `euphoriaLsp.buildMode`. To choose a compiler for just one build, open the Command Palette and choose **Euphoria: Build File With…** or **Euphoria: Build Project With…**.

| Mode | What it uses |
| --- | --- |
| `bind` (default) | `eubind` packages the program with the Euphoria runtime. No C compiler is required. |
| `gcc` | `euc -gcc`, GCC on `PATH` and a matching `eu.a` |
| `watcom` | `euc -wat` on Windows with Watcom and a matching `eu.lib` |
| `auto` | The default compiler configured for `euc` |

Use `euphoriaLsp.gccEuphoriaDir` or `euphoriaLsp.watcomEuphoriaDir` to select an SDK for a specific compiler. These settings point to **OpenEuphoria installations**. The SDK must include the libraries for your compiler and architecture.

An active `.ex`, `.exw` or `.exu` runs directly. From a module, the extension looks for a project entry point. Set `euphoriaLsp.entryPoint` to make the choice explicit for run, build and debug. For example, in the project's `.vscode/settings.json` use the following settings.

~~~json
{
  "euphoriaLsp.entryPoint": "src/main.ex",
  "euphoriaLsp.includePaths": ["lib"],
  "euphoriaLsp.args": ["first", "two words"],
  "euphoriaLsp.buildMode": "bind"
}
~~~

Project runs use the workspace folder as their working directory. File runs use the file's directory. Use **Euphoria: Run File** or **Euphoria: Run Project** to select explicitly.

## Standalone tools

Unpack `euphoria-tools-0.3.5-<target>` and keep `bin` and `src` together. Use `bin/euphoria-lsp --stdio` for LSP and `bin/euphoria-dap` for DAP. On Windows the binaries end in `.exe`. Launching a debug target still requires the SDK.

From a source checkout, run `eui -batch src/server.ex --stdio` or `eui -batch src/adapter.ex`. The VS Code extension uses the Euphoria implementation. The archived server in `legacy/rust` and the separate Zed integration under `editors/zed` are outside the VSIX build.

## Build and verify the extension

Use an x64 host with PowerShell 7, Node.js 22 and OpenEuphoria 4.1. Put the SDK's `bin` on `PATH` and set `EUDIR` to its root. From the repository root in PowerShell, run the following commands.

~~~powershell
$env:EUPHORIA_LSP_TEST_DIR = $env:EUDIR
eui -batch tests/json_test.ex -all
eui -batch tests/language_test.ex -all
pwsh -NoProfile -File editors/vscode/package.ps1
$target = if ($IsWindows) { "win32-x64" } elseif ($IsMacOS) { "darwin-x64" } else { "linux-x64" }
pwsh -NoProfile -File .github/scripts/verify-release.ps1 -Platform $target
~~~

The packager writes the VSIX and standalone tools to `dist/`. Verification extracts both archives, checks their binaries and exercises test discovery, real test runs, LSP, DAP and server restart. On Windows, `pwsh -File tests/vscode-smoke.ps1` installs the VSIX in a disposable VS Code profile and exercises the editor. Add `-SingleFile` to check a standalone file.

The [GitHub Actions workflow](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml) builds all three targets on pushes and pull requests to `main` and on manual runs. Pushing a tag such as `v0.3.5` that matches the extension and binary versions publishes a GitHub release after all three builds pass. It includes three VSIX packages, three tools archives and `SHA256SUMS.txt`.

See [third-party notices](THIRD_PARTY_NOTICES.md) for runtime attribution and [implementation notes in Portuguese](MECHANICS.md) for language and debugger internals.
