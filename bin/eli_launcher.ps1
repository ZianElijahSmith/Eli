# Launcher for Eli on Windows (Windows PowerShell 5.1 or PowerShell 7).
# Run it through eli.cmd, which works whatever the PowerShell execution policy is.
#
#   eli                     start a shell
#   eli -d jason            ... with Hex packages installed first (Mix.install)
#   eli -S mix [args]       start inside the current Mix project (like iex -S mix)
#
# It builds Eli on first use (and again when the sources change); no Hex access
# is needed since Eli has no dependencies.

$ErrorActionPreference = 'Stop'

$root  = Split-Path -Parent $PSScriptRoot
$ebin  = Join-Path $root '_build\prod\lib\eli\ebin'
$stamp = Join-Path $root '_build\prod\.eli-built'

if (-not (Get-Command elixir.bat -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('eli: elixir not found in PATH')
    exit 127
}

# Rebuild when there is no build yet or a source file is newer than the last one.
$build = -not (Test-Path $stamp)
if (-not $build) {
    $built = (Get-Item $stamp).LastWriteTimeUtc
    $sources = @(Get-ChildItem (Join-Path $root 'lib') -Recurse -File) + @(Get-Item (Join-Path $root 'mix.exs'))
    $build = [bool]($sources | Where-Object { $_.LastWriteTimeUtc -gt $built } | Select-Object -First 1)
}

if ($build) {
    [Console]::Error.WriteLine('eli: building...')
    $oldEnv = $env:MIX_ENV
    $env:MIX_ENV = 'prod'
    Push-Location $root
    try {
        & mix.bat compile
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        $env:MIX_ENV = $oldEnv
    }
    if ($code -ne 0) { exit 1 }
    New-Item -ItemType Directory -Force (Split-Path $stamp) | Out-Null
    Set-Content -Path $stamp -Value '' -Encoding ascii
}

if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
    [Console]::Error.WriteLine('eli: needs an interactive terminal')
    exit 1
}

# Ctrl-C must reach Eli as a key press (to cancel input or stop running code),
# not as a console signal that would end the VM. Restored on the way out.
$savedCtrlC = [Console]::TreatControlCAsInput
$status = 1
$start = Join-Path $PSScriptRoot 'eli_start.exs'
$env:ELI_EBIN = $ebin
try {
    [Console]::TreatControlCAsInput = $true
    if ($args.Count -ge 2 -and $args[0] -eq '-S' -and $args[1] -eq 'mix') {
        $env:ELI_MIX = '1'
        $rest = @($args | Select-Object -Skip 2)
        & elixir.bat --erl '+Bi +sbwtdio none' -S mix run @rest $start
    } else {
        & elixir.bat --erl '+Bi +sbwtdio none' $start @args
    }
    $status = $LASTEXITCODE
} finally {
    [Console]::TreatControlCAsInput = $savedCtrlC
    # Bracketed paste off, in case the VM did not get to do it.
    [Console]::Out.Write([string][char]27 + '[?2004l')
}
exit $status
