# Keep the original Windows entry point. The package script also runs on Linux and macOS.
& (Join-Path $PSScriptRoot 'package.ps1')
