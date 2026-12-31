# Run the packaged extension in a disposable profile, never the user's profile.
param([switch] $SingleFile)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$manifest = Get-Content (Join-Path $root 'editors/vscode/package.json') -Raw | ConvertFrom-Json
$vsix = Join-Path $root "dist/$($manifest.name)-$($manifest.version)-win32-x64.vsix"
$cli = (Get-Command code.cmd).Source
$exe = Join-Path (Split-Path (Split-Path $cli)) 'Code.exe'
$testDir = Join-Path ([IO.Path]::GetTempPath()) ("euphoria-test-" + [guid]::NewGuid().ToString('N'))
$workspace = Join-Path $testDir 'euphoria-smoke-fixture'
$profile = Join-Path $testDir 'profile'
$extensions = Join-Path $testDir 'extensions'
[IO.Directory]::CreateDirectory($workspace) | Out-Null
Write-Output "Test profile $testDir"
& $cli --user-data-dir $profile --extensions-dir $extensions --install-extension $vsix --force
if ($LASTEXITCODE) { throw 'Could not install VSIX' }
$runner = [Diagnostics.ProcessStartInfo]::new($exe)
$open = $workspace
if ($SingleFile) {
    $open = Join-Path $workspace 'single.ex'
    [IO.File]::WriteAllText($open, "puts(1, `"ok`")")
    $runner.Environment['EUPHORIA_SINGLE_TEST'] = $open
}
$runner.UseShellExecute = $false
$runner.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
foreach ($argument in @('--user-data-dir', $profile, '--extensions-dir', $extensions,
    '--disable-workspace-trust', '--disable-updates', '--skip-welcome', '--skip-release-notes',
    '--disable-telemetry', '--disable-crash-reporter',
    '--disable-extension', 'vscode.git', '--disable-extension', 'vscode.github',
    "--extensionDevelopmentPath=$PSScriptRoot/vscode-harness",
    "--extensionTestsPath=$PSScriptRoot/vscode-smoke.js", $open)) {
    $runner.ArgumentList.Add($argument)
}
$process = [Diagnostics.Process]::Start($runner)
# A cold profile can spend several minutes starting and closing the editor
# in addition to the test run, especially when exercising both C compilers.
if (-not $process.WaitForExit(360000)) { throw "VS Code timeout. Inspect $profile/logs" }
if ($process.ExitCode -ne 0) { throw "VS Code test failure. Inspect $profile/logs" }
$outputs = @('ran-file.txt','ran-project.txt','ran-custom.txt','vscode.exe','debug-project.txt')
if ($SingleFile) { $outputs = @('single.txt','single.exe','debug-single.txt') }
foreach ($name in $outputs) {
    if (-not (Test-Path -LiteralPath (Join-Path $workspace $name))) { throw "Missing test output: $name" }
}
Write-Output 'VS Code smoke passed'
if ((Split-Path $testDir -Parent) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
    (Split-Path $testDir -Leaf) -match '^euphoria-test-[a-f0-9]{32}$') {
    try {
        Remove-Item -LiteralPath $testDir -Recurse -Force
    } catch {
        Write-Warning "Could not remove test profile $testDir. $($_.Exception.Message)"
    }
}
