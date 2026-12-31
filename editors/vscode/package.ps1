$ErrorActionPreference = 'Stop'
$appDir = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))

if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'The official OpenEuphoria 4.1 release packages require an x64 build host.'
}
$platform = if ($IsWindows) { 'win32-x64' } elseif ($IsMacOS) { 'darwin-x64' } else { 'linux-x64' }
$suffix = if ($IsWindows) { '.exe' } else { '' }
$binder = (Get-Command "eubind$suffix" -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$backend = Join-Path (Split-Path $binder) "eub$suffix"
$bindOptions = @('-batch', '-eub', $backend)
if ($IsWindows) { $bindOptions += '-con' }

$package = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'package.json') | ConvertFrom-Json
$outputDir = Join-Path $appDir 'dist'
[IO.Directory]::CreateDirectory($outputDir) | Out-Null
$output = Join-Path $outputDir "$($package.name)-$($package.version)-$platform.vsix"
function New-EuphoriaBinary([string]$Name, [string]$Source) {
    $standalone = Join-Path $outputDir "$Name-$($package.version)$suffix"
    $staged = Join-Path $outputDir ("$Name-" + [guid]::NewGuid().ToString('N') + ".exe")
    try {
        & $binder @bindOptions -out $staged (Join-Path $appDir $Source) | Out-Host
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $staged -PathType Leaf)) {
            throw "eubind failed. Build with OpenEuphoria 4.1."
        }
        if (-not $IsWindows) {
            & chmod 755 $staged
            if ($LASTEXITCODE) { throw "Could not mark $Name executable." }
        }
        $start = [Diagnostics.ProcessStartInfo]::new($staged, '--version')
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        $check = [Diagnostics.Process]::Start($start)
        $reported = $check.StandardOutput.ReadToEnd().Trim()
        $check.WaitForExit()
        $status = $check.ExitCode
        $check.Dispose()
        if ($status -ne 0 -or $reported -ne "$Name $($package.version)") {
            throw "$Name and manifest versions differ or the executable failed to start."
        }
        Move-Item -LiteralPath $staged -Destination $standalone -Force
    } finally {
        if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged }
    }
    return $standalone
}

$server = New-EuphoriaBinary 'euphoria-lsp' 'src/server.ex'
$adapter = New-EuphoriaBinary 'euphoria-dap' 'src/adapter.ex'

$manifest = @"
<?xml version="1.0" encoding="utf-8"?>
<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011">
  <Metadata>
    <Identity Language="en-US" Id="$($package.name)" Version="$($package.version)" Publisher="$($package.publisher)" TargetPlatform="$platform" />
    <DisplayName>$($package.displayName)</DisplayName>
    <Description>$($package.description)</Description>
    <Categories>Programming Languages,Debuggers,Testing</Categories>
    <Properties>
      <Property Id="Microsoft.VisualStudio.Code.Engine" Value="$($package.engines.vscode)" />
      <Property Id="Microsoft.VisualStudio.Code.ExtensionKind" Value="workspace" />
    </Properties>
  </Metadata>
  <Installation><InstallationTarget Id="Microsoft.VisualStudio.Code" /></Installation>
  <Assets>
    <Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true" />
    <Asset Type="Microsoft.VisualStudio.Services.Content.Details" Path="extension/README.md" Addressable="true" />
  </Assets>
</PackageManifest>
"@
$contentTypes = @"
<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="json" ContentType="application/json" />
  <Default Extension="js" ContentType="application/javascript" />
  <Default Extension="exe" ContentType="application/octet-stream" />
  <Default Extension="e" ContentType="text/plain" />
  <Default Extension="ex" ContentType="text/plain" />
  <Default Extension="md" ContentType="text/markdown" />
  <Default Extension="png" ContentType="image/png" />
  <Default Extension="vsixmanifest" ContentType="text/xml" />
  <Override PartName="/extension/bin/euphoria-lsp$suffix" ContentType="application/octet-stream" />
  <Override PartName="/extension/bin/euphoria-dap$suffix" ContentType="application/octet-stream" />
</Types>
"@

$programs = @{ "euphoria-lsp$suffix" = $server; "euphoria-dap$suffix" = $adapter }
$runtime = @('src/tools.ex', 'src/toolchain.e', 'src/project.e',
    'src/debug_hook.e', 'src/debug_channel.e', 'src/debug_runtime.e', 'src/debug_values.e',
    'examples/depuracao.ex', 'examples/t_subtotal.e', 'README.md', 'MECHANICS.md',
    'README.pt-BR.md', 'shots/testing.png', 'shots/testing-failure.png', 'THIRD_PARTY_NOTICES.md')
Add-Type -AssemblyName System.IO.Compression
$stream = [IO.File]::Open($output, [IO.FileMode]::Create)
$archive = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($entry in @{ 'extension.vsixmanifest' = $manifest; '[Content_Types].xml' = $contentTypes }.GetEnumerator()) {
        $writer = [IO.StreamWriter]::new($archive.CreateEntry($entry.Key).Open())
        try { $writer.Write($entry.Value) } finally { $writer.Dispose() }
    }
    foreach ($name in @('package.json', 'package.nls.json', 'package.nls.pt-br.json',
            'extension.js', 'lsp.js', 'status.js', 'tasks.js', 'debugger.js', 'testing.js', 'testRunner.js',
            'language-configuration.json', 'syntaxes/euphoria.tmLanguage.json')) {
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $archive, (Join-Path $PSScriptRoot $name), "extension/$name"
        ) | Out-Null
    }
    foreach ($program in $programs.GetEnumerator()) {
        $entry = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $archive, $program.Value, "extension/bin/$($program.Key)"
        )
        if (-not $IsWindows) { $entry.ExternalAttributes = 0x81ED0000 } # regular file, mode 0755
    }
    foreach ($name in $runtime) {
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $archive, (Join-Path $appDir $name), "extension/$name"
        ) | Out-Null
    }
} finally {
    $archive.Dispose()
}
Write-Output $output

# Keep the debug hook in ../src, where the standalone adapter looks for it.
$baseName = "euphoria-tools-$($package.version)-$platform"
$stage = Join-Path $outputDir ("package-" + [guid]::NewGuid().ToString("N"))
try {
    $bin = [IO.Directory]::CreateDirectory((Join-Path $stage 'bin')).FullName
    foreach ($program in $programs.GetEnumerator()) {
        Copy-Item -LiteralPath $program.Value -Destination (Join-Path $bin $program.Key)
    }
    foreach ($name in $runtime) {
        $destination = Join-Path $stage $name
        [IO.Directory]::CreateDirectory((Split-Path $destination)) | Out-Null
        Copy-Item -LiteralPath (Join-Path $appDir $name) -Destination $destination
    }
    if ($IsWindows) {
        $bundle = Join-Path $outputDir "$baseName.zip"
        Compress-Archive -Path "$stage/*" -DestinationPath $bundle -Force
    } else {
        $bundle = Join-Path $outputDir "$baseName.tar.gz"
        & tar -czf $bundle -C $stage .
        if ($LASTEXITCODE) { throw "Could not archive $stage" }
    }
    Write-Output $bundle
} finally {
    $resolved = [IO.Path]::GetFullPath($stage)
    if ([IO.Path]::GetDirectoryName($resolved) -eq [IO.Path]::GetFullPath($outputDir) -and
            [IO.Path]::GetFileName($resolved) -match '^package-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
