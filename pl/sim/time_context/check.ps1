# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
#
# Build one bench in the configuration CMakeLists.txt describes and require
# it to pass. Windows with Visual Studio and the OSS CAD Suite only, found
# through retrosim-build's toolchain pin. Optional, like the coverage suite.
#
#   powershell -File pl/sim/time_context/check.ps1 [-Bench ku5p_uart_bridge_tb] [-Out DIR]
param(
  [string]$Bench = 'ku5p_uart_bridge_tb',
  # Keep it short: the generated paths must stay inside MAX_PATH.
  [string]$Out = (Join-Path $env:TEMP 'ku5p-tc')
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$ws = Split-Path $repo -Parent
. (Join-Path $ws 'retrosim-build/toolchain.ps1')
$vroot = $env:OSS_CAD_SUITE.Replace('\', '/') + '/share/verilator'
$env:VERILATOR_ROOT = $vroot
. (Join-Path $ws 'retrosim-build/tools/vs_env.ps1')

$srcs = Get-Content (Join-Path $repo "pl/sim/benches/$Bench.f") |
  ForEach-Object { ($_ -replace '#.*', '').Trim() } |
  Where-Object { $_ } |
  ForEach-Object { (Resolve-Path (Join-Path $repo $_)).Path.Replace('\', '/') }
$vlt = (Join-Path $repo 'pl/sim/coverage.vlt').Replace('\', '/')
$build = Join-Path $Out 'build'
if (Test-Path $build) { Remove-Item -Recurse -Force $build }

& $RetrosimCMake -G Ninja -S $PSScriptRoot -B $build -DCMAKE_BUILD_TYPE=Release `
  "-DCMAKE_MAKE_PROGRAM=$RetrosimNinja" "-DCMAKE_PREFIX_PATH=$vroot" `
  "-DTOP=$Bench" ("-DSRCS=" + ($srcs -join ';')) "-DVLT=$vlt" | Out-Null
if ($LASTEXITCODE) { throw "time_context: configure failed ($LASTEXITCODE)" }
& $RetrosimCMake --build $build | Out-File -Encoding utf8 (Join-Path $Out 'build.log')
if ($LASTEXITCODE) { throw "time_context: build failed; see $Out\build.log" }

$log = Join-Path $Out 'run.log'
Push-Location $repo
try {
  & (Join-Path $build "vl-$Bench.exe") "+verilator+coverage+file+$Out/cov.dat" 2>&1 |
    Out-File -Encoding utf8 $log
} finally { Pop-Location }
$verdict = Select-String -Path $log -Pattern "^$Bench`: " | Select-Object -First 1
if ($verdict -and $verdict.Line -match "^$Bench`: PASS") {
  "time_context: $($verdict.Line)"
  exit 0
}
Select-String -Path $log -Pattern 'ERROR' | Select-Object -First 5 | ForEach-Object { $_.Line }
"time_context: $Bench did not pass; full log in $log"
exit 1
