# Provision an isolated, pinned OpenEuphoria distribution on a GitHub runner.
param([Parameter(Mandatory)][ValidateSet('Windows','Linux','OSX')][string] $System)
$ErrorActionPreference = 'Stop'
$hashes = @{
    Windows = '445D39666B3B1BFFC1640D183DED1AC4A3400E20F0C00021E4B1D5BBD34E122B'
    Linux = 'FFEFA1A8592DD95684C3693CD817BCC8F3DA00004442CDCB50EA94342A55B155'
    OSX = '0C44C380A2A97E6121C285ADBBD3AB9D39BF8C3FBC542DBFBF6F79BB8850200B'
}
$extension = if ($System -eq 'Windows') { 'zip' } else { 'tar.gz' }
$name = "euphoria-4.1.0-$System-x64-57179171dbed.$extension"
$sdk = Join-Path $env:RUNNER_TEMP 'OpenEuphoria'
$file = Join-Path $env:RUNNER_TEMP $name
$bin = Join-Path $sdk 'bin'
if (-not (Test-Path -LiteralPath $file)) {
    Invoke-WebRequest "https://github.com/OpenEuphoria/euphoria/releases/download/4.1.0/$name" `
        -OutFile $file -MaximumRetryCount 3
}
if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $hashes[$System]) {
    throw "Unexpected SHA256 for $name"
}
New-Item -ItemType Directory -Path $sdk -ErrorAction Stop | Out-Null
& tar -xf $file --strip-components 1 -C $sdk
if ($LASTEXITCODE) { throw 'Unable to extract OpenEuphoria.' }

# The upstream archives contain absolute paths for the original install tree.
$suffix = if ($System -eq 'Windows') { '.exe' } else { '' }
$config = @('[all]', "-eudir $sdk", "-i $sdk/include", '[bind]', "-eub $bin/eub$suffix")
Set-Content -LiteralPath (Join-Path $bin 'eu.cfg') -Value $config -Encoding utf8NoBOM
$bin | Out-File -FilePath $env:GITHUB_PATH -Encoding utf8 -Append
@("EUDIR=$sdk", "EUPHORIA_LSP_TEST_DIR=$sdk", "EUI=$bin/eui$suffix", 'EUCONS=1') |
    Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
$env:EUCONS = '1'
& (Join-Path $bin "eui$suffix") -v | Out-Host
if ($LASTEXITCODE) { throw 'OpenEuphoria failed to start.' }
