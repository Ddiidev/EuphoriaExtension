# Exercise the contents of the archives, not the build directory.
param([Parameter(Mandatory)][ValidateSet('win32-x64','linux-x64','darwin-x64')][string] $Platform)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$pkg = Get-Content -LiteralPath "$root/editors/vscode/package.json" -Raw | ConvertFrom-Json
$version = $pkg.version
if ($env:GITHUB_REF_TYPE -eq 'tag' -and $env:GITHUB_REF_NAME -ne "v$version") {
    throw "Tag must match the extension version v$version"
}
$suffix = if ($IsWindows) { '.exe' } else { '' }
$archive = if ($IsWindows) { 'zip' } else { 'tar.gz' }
$vsix = "$root/dist/euphoria-lsp-$version-$Platform.vsix"
$tools = "$root/dist/euphoria-tools-$version-$Platform.$archive"
$stage = Join-Path $root ('dist/check-' + [guid]::NewGuid().ToString('N'))
$extension = Join-Path $stage 'extension'
$portable = Join-Path $stage 'portable'
[IO.Directory]::CreateDirectory($portable) | Out-Null
[IO.Compression.ZipFile]::ExtractToDirectory($vsix, $stage, $true)
if ($IsWindows) {
    [IO.Compression.ZipFile]::ExtractToDirectory($tools, $portable)
} else {
    & tar -xzf $tools -C $portable
    if ($LASTEXITCODE) { throw 'Could not extract the tools archive.' }
}
[xml] $xml = Get-Content -LiteralPath "$stage/extension.vsixmanifest" -Raw
if ($xml.PackageManifest.Metadata.Identity.TargetPlatform -ne $Platform) { throw 'Wrong VSIX platform.' }
foreach ($tool in 'euphoria-lsp', 'euphoria-dap') {
    $binary = "$extension/bin/$tool$suffix"
    if ((Get-FileHash $binary).Hash -ne (Get-FileHash "$portable/bin/$tool$suffix").Hash) {
        throw "Binary mismatch for $tool"
    }
    foreach ($dir in $extension, $portable) {
        # The Windows console backend needs redirected handles when run headless.
        $info = [Diagnostics.ProcessStartInfo]::new("$dir/bin/$tool$suffix", '--version')
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $process = [Diagnostics.Process]::Start($info)
        $reported = $process.StandardOutput.ReadToEnd().Trim()
        $process.WaitForExit()
        $status = $process.ExitCode
        $process.Dispose()
        if ($status -or $reported -ne "$tool $version") { throw "$tool did not start in $dir." }
    }
}
foreach ($path in 'extension.js','testRunner.js','testing.js','debugger.js','package.json') {
    if ((Get-FileHash "$extension/$path").Hash -ne (Get-FileHash "$root/editors/vscode/$path").Hash) {
        throw "Packaged file mismatch for $path"
    }
}
foreach ($path in 'README.md', 'README.pt-BR.md', 'shots/testing.png', 'shots/testing-failure.png',
        'examples/t_subtotal.e', 'examples/depuracao.ex', 'src/debug_hook.e', 'src/tools.ex', 'THIRD_PARTY_NOTICES.md') {
    $sourceHash = (Get-FileHash "$root/$path").Hash
    foreach ($dir in $extension, $portable) {
        if ((Get-FileHash "$dir/$path").Hash -ne $sourceHash) { throw "Missing or changed $path in $dir." }
    }
}
$env:EUPHORIA_LSP_SERVER = "$extension/bin/euphoria-lsp$suffix"
$env:EUPHORIA_DAP = "$portable/bin/euphoria-dap$suffix"
$env:EUPHORIA_DEBUG_HOOK = "$portable/src/debug_hook.e"
$failures = @()
foreach ($suite in 'testing', 'protocol', 'debug', 'lsp-status') {
    & node "$root/tests/$suite.js"
    if ($LASTEXITCODE) { $failures += $suite }
}
if ($failures) { throw "Failed test suites on $Platform - $($failures -join ', ')" }
$checked = [IO.Directory]::CreateDirectory("$root/dist/verified").FullName
Copy-Item -LiteralPath $vsix, $tools -Destination $checked
$resolved = [IO.Path]::GetFullPath($stage)
if ([IO.Path]::GetDirectoryName($resolved) -eq (Join-Path $root 'dist') -and
    [IO.Path]::GetFileName($resolved) -match '^check-[a-f0-9]{32}$') {
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
Write-Output "Verified the $Platform VSIX and standalone tools for $version."
