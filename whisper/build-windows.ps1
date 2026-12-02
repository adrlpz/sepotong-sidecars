# Build whisper.cpp for the Sepotong sidecar on Windows x64 (MSVC).
#
#   pwsh tools/whisper/build-windows.ps1 -Out dist/whisper-win64
#
# One build with GGML_BACKEND_DL: CPU variants and Vulkan are separate DLLs. Packaged as
# <Out>/whisper-cpu (no ggml-vulkan.dll, ships in the installer) and <Out>/whisper-vulkan
# (GPU pack). whisper-cli.exe gets a UTF-8 active-code-page manifest, and the MSVC runtime
# DLLs are copied next to it (app-local), so no VC++ Redistributable install is needed.
param([Parameter(Mandatory = $true)][string]$Out)
$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$versions = @{}
Get-Content (Join-Path $here '..\versions.env') | ForEach-Object {
  if ($_ -match '^\s*([A-Z0-9_]+)=(.*)$') { $versions[$Matches[1]] = $Matches[2].Trim() }
}
$tag = $versions['WHISPER_CPP_TAG']

$work = Join-Path (Get-Location) '_whisperbuild'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$src = Join-Path $work 'whisper.cpp'
if (Test-Path $src) { Remove-Item -Recurse -Force $src }
git clone -q --depth 1 --branch $tag https://github.com/ggml-org/whisper.cpp $src
if ($LASTEXITCODE) { throw 'git clone failed' }

$build = Join-Path $work 'build'
# GGML_OPENMP=OFF: MSVC's OpenMP would need vcomp140.dll on users' PCs; ggml's own
# thread pool is used instead.
cmake -S $src -B $build -A x64 `
  -DBUILD_SHARED_LIBS=ON -DGGML_NATIVE=OFF -DGGML_BACKEND_DL=ON -DGGML_CPU_ALL_VARIANTS=ON `
  -DGGML_OPENMP=OFF -DGGML_VULKAN=ON `
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DWHISPER_SDL2=OFF
if ($LASTEXITCODE) { throw 'cmake configure failed' }
cmake --build $build --config Release -j
if ($LASTEXITCODE) { throw 'cmake build failed' }
$bin = Join-Path $build 'bin\Release'

# The two tools the engine runs: whisper-cli and the Silero VAD segmenter.
$tools = @('whisper-cli.exe', 'whisper-vad-speech-segments.exe')

# UTF-8 manifest into both tools (replaces the default asInvoker-only manifest).
$mt = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin\*\x64\mt.exe' |
  Sort-Object FullName -Descending | Select-Object -First 1
if (-not $mt) { throw 'mt.exe not found' }
foreach ($t in $tools) {
  & $mt.FullName -nologo -manifest (Join-Path $here 'utf8.manifest') "-outputresource:$(Join-Path $bin $t);#1"
  if ($LASTEXITCODE) { throw "mt.exe failed for $t" }
}

# MSVC runtime DLLs (redistributable, app-local).
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -property installationPath
$crt = Get-ChildItem (Join-Path $vs 'VC\Redist\MSVC\*\x64\Microsoft.VC14*.CRT') -Directory |
  Sort-Object FullName -Descending | Select-Object -First 1
if (-not $crt) { throw 'MSVC CRT redist folder not found' }

$cpu = Join-Path $Out 'whisper-cpu'
$vk = Join-Path $Out 'whisper-vulkan'
foreach ($d in @($cpu, $vk)) {
  if (Test-Path $d) { Remove-Item -Recurse -Force $d }
  New-Item -ItemType Directory -Force -Path $d | Out-Null
}
$files = $tools + @('whisper.dll') + (Get-ChildItem $bin -Filter 'ggml*.dll' | ForEach-Object Name)
foreach ($f in $files) {
  $p = Join-Path $bin $f
  if (-not (Test-Path $p)) { throw "missing $f" }
  Copy-Item $p $vk
  if ($f -ne 'ggml-vulkan.dll') { Copy-Item $p $cpu }
}
foreach ($dll in @('vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll')) {
  $p = Join-Path $crt.FullName $dll
  if (Test-Path $p) { Copy-Item $p $cpu; Copy-Item $p $vk }
}
if (-not (Test-Path (Join-Path $vk 'ggml-vulkan.dll'))) { throw 'ggml-vulkan.dll was not built' }

# Every imported DLL must be bundled or a Windows system DLL. The CI runner has the VC++
# Redistributable installed, so `--help` alone would not catch a missing runtime DLL.
# vulkan-1.dll is the Vulkan loader that GPU drivers install.
$dumpbin = Get-ChildItem (Join-Path $vs 'VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe') |
  Sort-Object FullName -Descending | Select-Object -First 1
if (-not $dumpbin) { throw 'dumpbin.exe not found' }
foreach ($pkg in @($cpu, $vk)) {
  foreach ($file in Get-ChildItem $pkg -File | Where-Object { $_.Extension -in '.exe', '.dll' }) {
    $deps = & $dumpbin.FullName /nologo /dependents $file.FullName |
      Where-Object { $_ -match '^\s+\S+\.dll\s*$' } | ForEach-Object { $_.Trim() }
    foreach ($d in $deps) {
      if (Test-Path (Join-Path $pkg $d)) { continue }
      if ($d -match '^(vcruntime|msvcp|vcomp|concrt)') { throw "$($file.Name) needs $d, which is not bundled" }
      if ($d -match '^api-ms-win-' -or $d -eq 'vulkan-1.dll') { continue }
      if (-not (Test-Path (Join-Path $env:WINDIR "System32\$d"))) { throw "$($file.Name) needs $d (not bundled, not a system DLL)" }
    }
  }
}

Copy-Item (Join-Path $src 'LICENSE') (Join-Path $Out 'whisper.cpp-LICENSE.txt')
$commit = git -C $src rev-parse HEAD
"whisper.cpp $tag (git $commit), Windows x64 MSVC, GGML_BACKEND_DL + CPU variants + Vulkan, no OpenMP, UTF-8 manifest, app-local MSVC runtime, built $((Get-Date).ToUniversalTime().ToString('o'))" |
  Set-Content -Encoding utf8 (Join-Path $Out 'BUILD.txt')

foreach ($pkg in @($cpu, $vk)) {
  foreach ($t in $tools) {
    & (Join-Path $pkg $t) --help | Out-Null
    if ($LASTEXITCODE) { throw "$t in $pkg does not start" }
  }
}
Get-ChildItem -Recurse $Out | Select-Object FullName, Length | Format-Table -AutoSize
