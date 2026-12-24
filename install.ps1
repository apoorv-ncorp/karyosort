<#
KaryoSort installer for Windows (PowerShell 5.1 or 7).

    irm https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.ps1 | iex

With options:
    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.ps1))) -NativeOnly

Installs into %LOCALAPPDATA%\karyosort and adds its bin folder to your user PATH:
    karyosort         the full tool (Python + Numba), in a private virtual environment
    karyosort-rs      the native binary (Rust; no Python needed), from the GitHub release
    karyosort-verify  the independent output checker

Options:
    -Version TAG      release to install, e.g. v1.1.0 (default: the latest release)
    -InstallDir DIR   install location (default: %LOCALAPPDATA%\karyosort)
    -PythonOnly       install only karyosort (Python)
    -NativeOnly       install only karyosort-rs (no Python needed)
    -Source DIR       install from a local checkout instead of GitHub (karyosort-rs is built with cargo)
    -NoModifyPath     do not change the user PATH
    -Uninstall        remove KaryoSort
Environment: KARYOSORT_REPO (owner/name on GitHub), KARYOSORT_VERSION, KARYOSORT_DOWNLOAD_BASE.
#>
param(
    [string]$Version = $(if ($env:KARYOSORT_VERSION) { $env:KARYOSORT_VERSION } else { 'latest' }),
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'karyosort'),
    [switch]$PythonOnly,
    [switch]$NativeOnly,
    [string]$Source = '',
    [switch]$NoModifyPath,
    [switch]$Uninstall
)

function Install-KaryoSort {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is very slow with the progress bar
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $Repo = if ($env:KARYOSORT_REPO) { $env:KARYOSORT_REPO } else { 'apoorv-ncorp/karyosort' }
    $Base = if ($env:KARYOSORT_DOWNLOAD_BASE) { $env:KARYOSORT_DOWNLOAD_BASE.TrimEnd('/') } else { "https://github.com/$Repo/releases/download" }
    $BinDir = Join-Path $InstallDir 'bin'
    $Venv = Join-Path $InstallDir 'venv'

    function Say([string]$m) { Write-Host "karyosort-install: $m" }

    function Remove-FromUserPath([string]$dir) {
        $p = [Environment]::GetEnvironmentVariable('Path', 'User')
        if ($p) {
            $kept = ($p -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ne $dir.TrimEnd('\')) }) -join ';'
            if ($kept -ne $p) { [Environment]::SetEnvironmentVariable('Path', $kept, 'User'); return $true }
        }
        return $false
    }

    # ------------------------------------------------------------ uninstall
    if ($Uninstall) {
        if (Test-Path $InstallDir) { Remove-Item -Recurse -Force $InstallDir; Say "removed $InstallDir" }
        if (Remove-FromUserPath $BinDir) { Say "removed $BinDir from the user PATH" }
        return
    }

    $Tmp = Join-Path ([IO.Path]::GetTempPath()) ("karyosort-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $Tmp | Out-Null
    try {
        function Get-Url([string]$url, [string]$out) {
            try { Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $out; return $true } catch { return $false }
        }
        function Test-Sum([string]$file, [string]$name, [string]$sums) {
            $line = Get-Content $sums | Where-Object { ($_ -split '\s+')[1] -in @($name, "*$name") } | Select-Object -First 1
            if (-not $line) { throw "no checksum for $name in SHA256SUMS" }
            $want = ($line -split '\s+')[0].ToLower()
            if ((Get-FileHash -Algorithm SHA256 $file).Hash.ToLower() -ne $want) { throw "checksum mismatch for $name" }
        }

        $Target = 'x86_64-pc-windows-msvc'   # also runs on Windows on Arm (x64 emulation)
        $Tag = ''
        $Sums = Join-Path $Tmp 'SHA256SUMS'
        if ($Source) {
            if (-not (Test-Path (Join-Path $Source 'pyproject.toml'))) { throw "-Source must be a KaryoSort checkout: $Source" }
            $Source = (Resolve-Path $Source).Path
            Say "installing KaryoSort from $Source into $InstallDir"
        } else {
            if ($Version -eq 'latest') {
                if ($env:KARYOSORT_DOWNLOAD_BASE) { throw 'set -Version when KARYOSORT_DOWNLOAD_BASE is used' }
                try { $Tag = (Invoke-RestMethod -UseBasicParsing "https://api.github.com/repos/$Repo/releases/latest").tag_name } catch { }
                if (-not $Tag) { throw "no release found at https://github.com/$Repo/releases (set KARYOSORT_REPO, or use -Source)" }
            } else { $Tag = $Version }
            Say "installing KaryoSort $Tag for $Target into $InstallDir"
            if (-not (Get-Url "$Base/$Tag/SHA256SUMS" $Sums)) { throw "cannot download $Base/$Tag/SHA256SUMS" }
        }
        New-Item -ItemType Directory -Force $BinDir | Out-Null

        # -------------------------------------------------------- native binary
        $NativeOk = $false
        if (-not $PythonOnly) {
            $exe = Join-Path $BinDir 'karyosort-rs.exe'
            if ($Source) {
                if (Get-Command cargo -ErrorAction SilentlyContinue) {
                    Say 'building karyosort-rs with cargo'
                    $env:CARGO_TARGET_DIR = Join-Path $Tmp 'target'
                    # libdeflate needs C11 atomics, which recent MSVC enables only with /std:c11
                    if (-not $env:CFLAGS_x86_64_pc_windows_msvc) { $env:CFLAGS_x86_64_pc_windows_msvc = '/std:c11' }
                    if (-not $env:CFLAGS_aarch64_pc_windows_msvc) { $env:CFLAGS_aarch64_pc_windows_msvc = '/std:c11' }
                    & cargo build --release --quiet --manifest-path (Join-Path $Source 'native\rust\Cargo.toml')
                    Remove-Item Env:\CARGO_TARGET_DIR
                    if ($LASTEXITCODE -eq 0) { Copy-Item -Force (Join-Path $Tmp 'target\release\karyosort-rs.exe') $exe; $NativeOk = $true }
                    else { Say 'cargo build failed: skipping karyosort-rs' }
                } else { Say 'cargo not found: skipping karyosort-rs (install Rust from https://rustup.rs to build it)' }
            } else {
                $a = "karyosort-rs-$Target.zip"
                $zip = Join-Path $Tmp $a
                if (Get-Url "$Base/$Tag/$a" $zip) {
                    Test-Sum $zip $a $Sums
                    Expand-Archive -Force $zip -DestinationPath $Tmp
                    Copy-Item -Force (Join-Path $Tmp "karyosort-rs-$Target\karyosort-rs.exe") $exe
                    $NativeOk = $true
                } else { Say "no prebuilt karyosort-rs for $Target in ${Tag}: skipping it" }
            }
            if ($NativeOk) { Say "installed $(& $exe --version)" }
        }

        # -------------------------------------------------------- Python tool
        $PyOk = $false
        if (-not $NativeOnly) {
            if ($Source) { $Pkg = $Source }
            else {
                $w = "karyosort-$($Tag.TrimStart('v'))-py3-none-any.whl"
                $Pkg = Join-Path $Tmp $w
                if (Get-Url "$Base/$Tag/$w" $Pkg) { Test-Sum $Pkg $w $Sums }
                else { $Pkg = "https://github.com/$Repo/archive/refs/tags/$Tag.zip" }
            }
            if (Test-Path $Venv) { Remove-Item -Recurse -Force $Venv }
            $VPy = Join-Path $Venv 'Scripts\python.exe'

            # a Python >= 3.10: the py launcher, then python on PATH (the Microsoft Store stub fails the probe)
            $Py = $null
            $probe = 'import sys, venv; sys.exit(sys.version_info < (3, 10))'
            foreach ($cand in @(@('py', '-3'), @('python'), @('python3'))) {
                $cmd = Get-Command $cand[0] -ErrorAction SilentlyContinue
                if (-not $cmd) { continue }
                $args1 = @($cand | Select-Object -Skip 1)
                try { & $cmd.Source @args1 -c $probe 2>$null } catch { continue }
                if ($LASTEXITCODE -eq 0) { $Py = @($cmd.Source) + $args1; break }
            }
            if (Get-Command uv -ErrorAction SilentlyContinue) {
                Say 'creating the Python environment with uv'
                & uv venv -q $Venv --python '>=3.10'
                if ($LASTEXITCODE -eq 0) { & uv pip install -q --python $VPy $Pkg; $PyOk = ($LASTEXITCODE -eq 0) }
            } elseif ($Py) {
                $pyexe = $Py[0]; $pyargs = @($Py | Select-Object -Skip 1)
                Say "creating the Python environment with $(& $pyexe @pyargs -V)"
                & $pyexe @pyargs -m venv $Venv
                if ($LASTEXITCODE -eq 0) {
                    & $VPy -m pip install -q --disable-pip-version-check $Pkg
                    $PyOk = ($LASTEXITCODE -eq 0)
                }
            } else {
                Say 'Python >= 3.10 or uv not found: skipping karyosort (Python).'
                Say '  install Python from https://www.python.org/downloads/ (or: winget install Python.Python.3.13), then run this installer again'
            }
            if ($PyOk) {
                foreach ($c in @('karyosort', 'karyosort-verify')) {
                    Set-Content -Encoding ascii (Join-Path $BinDir "$c.cmd") "@`"%~dp0..\venv\Scripts\$c.exe`" %*"
                }
                # compile and cache the Numba kernels once, so the first real run is fast
                $tb = Join-Path $Tmp 't.bed'; $ts = Join-Path $Tmp 'sel.tsv'; $to = Join-Path $Tmp 'o.bed'
                [IO.File]::WriteAllText($tb, "chr1`t5`t9`nchr2`t1`t3`nchr1`t1`t2`n")
                [IO.File]::WriteAllText($ts, "chr1`nchr2`n")
                Say 'compiling the Numba kernels (about 10-30 s, once)'
                $ks = Join-Path $Venv 'Scripts\karyosort.exe'
                & $ks -c $ts --output $to $tb | Out-Null
                & $ks -c $ts --output $to --mode external --mem 16M $tb | Out-Null
                Say "installed $(& $ks --version)"
            } else {
                if ($Py -or (Get-Command uv -ErrorAction SilentlyContinue)) { Say 'installing the Python package failed (see the messages above)' }
                if (Test-Path $Venv) { Remove-Item -Recurse -Force $Venv }
            }
        }
        if (-not ($PyOk -or $NativeOk)) { throw 'nothing was installed' }

        # -------------------------------------------------------- PATH
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $onPath = ($userPath -split ';') | Where-Object { $_.TrimEnd('\') -eq $BinDir.TrimEnd('\') }
        if (-not $onPath) {
            if ($NoModifyPath) {
                Say "done. Add $BinDir to your PATH to use the commands."
                return
            }
            [Environment]::SetEnvironmentVariable('Path', (@($BinDir, $userPath) | Where-Object { $_ }) -join ';', 'User')
            Say "added $BinDir to your user PATH (new terminals pick it up)"
        }
        if (-not (($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -eq $BinDir.TrimEnd('\') })) { $env:Path = "$BinDir;$env:Path" }
        Say 'done. Try: karyosort --help'
    } finally {
        Remove-Item -Recurse -Force $Tmp -ErrorAction SilentlyContinue
    }
}

Install-KaryoSort
