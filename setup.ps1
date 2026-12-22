<#
=============================================================================
 Local AI coding setup (Windows 10/11)
 OpenCode + llama-swap + llama.cpp (Strata where it fits) + local models
 + caveman/ponytail + BMAD Method or GSD + Context7 MCP + Cartographer + review-report

 Start it with setup.cmd (double click), or in PowerShell:
   powershell -ExecutionPolicy Bypass -File .\setup.ps1 [options]

 Options:
   -Yes                     accept all defaults (non-interactive)
   -Style caveman|ponytail|both|none   agent style (default caveman)
   -Workflow bmad|gsd|both  project workflow (default bmad)
   -Model <id>[,<id>...]    models from models.tsv (default: the recommended strong + fast pair)
   -Mode gpu|cpu|hybrid     offer only models of this kind
   -Project <dir>[,<dir>]   install the workflow into these projects
   -Context7Key <key>       Context7 API key (optional, higher rate limits)
   -NoExtras                skip Cartographer and review-report
   -DryRun                  detect hardware, print recommendation, exit
   -Simulate "RAM,VRAM[,DISK]"  fake hardware in GB (for testing the picker)
=============================================================================
#>
[CmdletBinding()]
param(
    [switch]$Yes,
    [string]$Style = '',
    [string]$Workflow = '',
    [string[]]$Model = @(),
    [string]$Mode = '',
    [string[]]$Project = @(),
    [string]$Context7Key = '',
    [switch]$NoExtras,
    [switch]$DryRun,
    [string]$Simulate = '',
    [switch]$Help
)
$ErrorActionPreference = 'Continue'   # native tools write to stderr; we check exit codes ourselves
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ScriptVersion = '2.0.0'
$Context7Url   = 'https://mcp.context7.com/mcp'
$CavemanRef    = 'v5.1.0'   # shortcut: caveman pinned to a release tag, bump it to upgrade
$StrataRef     = 'v0.2.36'  # shortcut: Strata pinned to a release tag, bump it to upgrade
$SwapUrl       = 'http://127.0.0.1:8090'
$RawUrl        = 'https://raw.githubusercontent.com/KPharcos/ai-coding-setup/main'
$DataDir       = Join-Path $env:LOCALAPPDATA 'ai-coding-setup'
$BinDir        = Join-Path $env:USERPROFILE '.local\bin'
$LcDir         = Join-Path $DataDir 'llama.cpp'
$LsConfig      = Join-Path $env:USERPROFILE '.config\llama-swap\config.yaml'
$OcConfig      = Join-Path $env:USERPROFILE '.config\opencode\opencode.json'
$OcSkills      = Join-Path $env:USERPROFILE '.config\opencode\skills'
$OcWrapper     = Join-Path $BinDir 'opencode.cmd'
$WrapMark      = '# ai-coding-setup wrapper'
if ($Help) { Get-Content $PSCommandPath -TotalCount 21 | Select-Object -Skip 1; exit 0 }
$Mode = $Mode.ToLower()
if ($Mode -and @('gpu', 'cpu', 'hybrid') -notcontains $Mode) { Write-Host '-Mode must be gpu, cpu or hybrid'; exit 2 }

# ------------------------------------------------------------------ output ---
function Step($t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }
function Info($t) { Write-Host "    $t" }
function Ok($t)   { Write-Host '    [ok] ' -ForegroundColor Green -NoNewline; Write-Host $t }
function Warn($t) { Write-Host '    [warn] ' -ForegroundColor Yellow -NoNewline; Write-Host $t }
function Die($t)  { Write-Host ''; Write-Host "[error] $t" -ForegroundColor Red; try { Stop-Transcript | Out-Null } catch {}; exit 1 }
function Have($c) { return [bool](Get-Command $c -ErrorAction SilentlyContinue) }
function Ask([string]$Question, [string]$Default = '', [switch]$Secret) {
    if ($Yes) { return $Default }
    $q = '    ' + $Question; if ($Default -ne '') { $q += " [$Default]" }
    if ($Secret) { $a = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR((Read-Host $q -AsSecureString))) }  # typing is not shown
    else { $a = Read-Host $q }
    if ([string]::IsNullOrWhiteSpace($a)) { return $Default } else { return $a.Trim() }
}
function AskYN([string]$Question, [bool]$Default) {
    $hint = 'y/N'; if ($Default) { $hint = 'Y/n' }
    $a = Ask "$Question ($hint)" ''
    if ($a -eq '') { return $Default }
    return ($a -match '^[yYiI]')
}
# Run a native program; returns its exit code. -Quiet hides output.
function Run([string]$Exe, [string[]]$Arguments, [switch]$Quiet) {
    if ($Quiet) { & $Exe @Arguments *> $null } else { & $Exe @Arguments | Out-Host }
    return $LASTEXITCODE
}
function Update-SessionPath {
    $env:Path = (@($BinDir, [Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User'), (Join-Path $env:APPDATA 'npm')) | Where-Object { $_ }) -join ';'
}
# First in the user PATH, so 'opencode' is the wrapper and not npm's OpenCode.
function Add-UserPath([string]$Dir) {
    $u = [Environment]::GetEnvironmentVariable('Path', 'User'); if (-not $u) { $u = '' }
    $rest = @($u -split ';' | Where-Object { $_ -and $_ -ne $Dir })
    if (($u -split ';')[0] -ne $Dir) { [Environment]::SetEnvironmentVariable('Path', ((@($Dir) + $rest) -join ';'), 'User') }
}
# Run a program with live console output (progress bars). Arguments must not contain spaces.
function RunLive([string]$Exe, [string[]]$Arguments) {
    $path = (Get-Command $Exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source; if (-not $path) { return 9009 }
    return (Start-Process -FilePath $path -ArgumentList $Arguments -NoNewWindow -Wait -PassThru).ExitCode
}
function Install-Winget([string]$Id, [string]$Name, [string]$Verb = 'install') {
    Info "Running winget $Verb for $Name ($Id)"
    $code = RunLive 'winget' @($Verb, '--id', $Id, '-e', '--silent', '--accept-source-agreements', '--accept-package-agreements', '--disable-interactivity')
    Update-SessionPath; return $code
}
function Write-Utf8NoBom([string]$Path, [string]$Text) {
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $false))
}
function Round1($x) { return [math]::Round([double]$x, 1) }

# ------------------------------------------------------------------ start ---
New-Item -ItemType Directory -Force -Path $DataDir, $BinDir | Out-Null
$LogFile = Join-Path $DataDir ("setup-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
if (-not $DryRun) { try { Start-Transcript -Path $LogFile -Append | Out-Null } catch {} }
Write-Host "Local AI coding setup for Windows, v$ScriptVersion" -ForegroundColor White
if (-not $DryRun) { Info "Log: $LogFile" }
if ($env:OS -ne 'Windows_NT') { Die 'This script is for Windows. On Linux use setup.sh.' }
# The model catalog, the config merger and the wrapper sit next to this script (else fetched from GitHub).
$SrcDir = $PSScriptRoot
if (-not $SrcDir -or -not (Test-Path (Join-Path $SrcDir 'models.tsv'))) {
    $SrcDir = $DataDir
    foreach ($f in @('models.tsv', 'merge-config.js', 'opencode-wrapper.ps1')) {
        try { Invoke-WebRequest "$RawUrl/$f" -UseBasicParsing -OutFile (Join-Path $SrcDir $f) } catch { Die "Could not download $f" }
    }
}
$CfgJs = Join-Path $SrcDir 'merge-config.js'

# ===================================================== hardware detection ===
Step 'Detecting hardware'
$cs   = Get-CimInstance Win32_ComputerSystem
$cpu  = Get-CimInstance Win32_Processor | Select-Object -First 1
$RamGB = Round1 ($cs.TotalPhysicalMemory / 1GB)
$CpuName = ($cpu.Name -replace '\s+', ' ').Trim()
$CpuThreads = $cpu.NumberOfLogicalProcessors
$VramGB = 0.0; $GpuName = 'none (CPU only)'; $GpuKind = 'cpu'; $SmiFailed = $false
if (Have 'nvidia-smi') {
    $lines = & nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits 2>$null
    if ($LASTEXITCODE -ne 0) { $SmiFailed = $true; Warn 'nvidia-smi does not work (driver missing or updated without reboot): treating this machine as CPU only.' }
    foreach ($l in @($lines)) {
        $parts = "$l" -split ','
        if ($parts.Count -ge 2) {
            $v = Round1 ([double]$parts[1].Trim() / 1024)
            if ($v -gt $VramGB) { $VramGB = $v; $GpuName = $parts[0].Trim(); $GpuKind = 'nvidia' }
        }
    }
}
if ($VramGB -eq 0) {
    # Driver registry keys hold the real 64-bit VRAM size (Win32_VideoController caps at 4 GB).
    $keys = Get-ItemProperty 'HKLM:\SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0*' -ErrorAction SilentlyContinue
    foreach ($k in @($keys)) {
        $q = $k.'HardwareInformation.qwMemorySize'
        if ($q) {
            $v = Round1 ([double]$q / 1GB)
            # NVIDIA (CUDA) and AMD (Vulkan) cards only; llama.cpp's CPU build is used otherwise.
            # An NVIDIA card whose nvidia-smi fails has no working driver: CPU only, like setup.sh.
            if ($v -ge 2 -and $v -gt $VramGB -and $k.DriverDesc -match 'NVIDIA|AMD|Radeon' -and -not ($SmiFailed -and $k.DriverDesc -match 'NVIDIA')) {
                $VramGB = $v; $GpuName = $k.DriverDesc
                if ($GpuName -match 'NVIDIA') { $GpuKind = 'nvidia' } else { $GpuKind = 'amd' }
            }
        }
    }
}
# Models go to %USERPROFILE%\.cache\huggingface (llama.cpp) and Strata's data folder in the profile.
$drive = 'C'; $DiskGB = 500
try { $drive = (Split-Path -Qualifier $env:USERPROFILE).TrimEnd(':'); $DiskGB = Round1 ((Get-PSDrive -Name $drive).Free / 1GB) } catch { Warn "Could not read free disk space on ${drive}:" }
if ($Simulate) {
    $s = $Simulate -split ','
    $RamGB = [double]$s[0]; $VramGB = 0; $DiskGB = 500
    if ($s.Count -ge 2) { $VramGB = [double]$s[1] }; if ($s.Count -ge 3) { $DiskGB = [double]$s[2] }
    if ($VramGB -gt 0) { $GpuName = 'simulated'; $GpuKind = 'nvidia' } else { $GpuName = 'none (simulated)'; $GpuKind = 'cpu' }
    Warn "Simulated hardware: RAM $RamGB GB, VRAM $VramGB GB, disk $DiskGB GB"
}
Info "CPU : $CpuName ($CpuThreads threads), RAM $RamGB GB"
if ($VramGB -gt 0) { Info "GPU : $GpuName ($VramGB GB VRAM)" } else { Info "GPU : $GpuName" }
Info "Disk: $DiskGB GB free on ${drive}: for models"

# ============================================================ model catalog ===
# models.tsv: one row per (model, hardware band); the order is the priority.
$Rows = @(Import-Csv -LiteralPath (Join-Path $SrcDir 'models.tsv') -Delimiter "`t")
function Find-Row([string]$Id) { $Rows | Where-Object { $_.id -eq $Id } | Select-Object -First 1 }
# gpu and hybrid rows need a usable GPU; -Mode offers one kind only. A model an earlier run downloaded needs no free disk.
function Test-ModeOk($m) { if ($Mode) { return $m -eq $Mode } return ($m -eq 'cpu' -or $GpuKind -ne 'cpu') }
function Get-Fit($r) { if ($VramGB -lt [double]$r.min_vram -or $RamGB -lt [double]$r.min_ram) { 'no' } elseif ($lastIds -contains $r.id -or $DiskGB -ge [double]$r.size_gb + 3) { 'ok' } else { 'disk' } }
function Get-RunsOn($r) { if ($r.engine -eq 'strata') { 'GPU+RAM' } elseif ($r.args -like '*-ngl 999*') { 'GPU' } elseif ($r.args -like '*-ngl 0*') { 'CPU' } else { 'GPU+RAM' } }
function Test-Strata($r) {
    if (-not $script:Strata) { Warn "Strata is missing: $($r.id) cannot run."; return $false }
    $fm = $r.hf -split ':'; $out = & $script:Strata launch --family $fm[0] --model $fm[1] --plan --no-tui --yes 2>&1
    if ($LASTEXITCODE -eq 0 -and "$out" -notmatch '(gfx|sm_)[0-9a-f]+: no engine build') { return $true }
    Warn "Strata refuses $($r.id):"; $out | Select-Object -Last 5 | ForEach-Object { Info "  $_" }; return $false
}
# A Strata pick that Strata's own --plan check refuses (or has no engine for: only a warning there, exit 0) is replaced by the next fitting strong row (and never becomes the default).
function Resolve-Strata([string[]]$Picks) {
    $new = @()
    foreach ($id in $Picks) {
        $r = Find-Row $id
        if ($r.engine -ne 'strata' -or (Test-Strata $r)) { $new += $id; continue }
        $script:Refused += $id; $after = $false
        foreach ($c in $Rows) {
            if ($c.id -eq $id) { $after = $true; continue }
            if (-not $after -or $c.role -ne 'strong' -or -not (Test-ModeOk $c.mode) -or (Get-Fit $c) -ne 'ok' -or $Picks -contains $c.id -or $new -contains $c.id) { continue }
            if ($c.engine -eq 'strata' -and -not (Test-Strata $c)) { $script:Refused += $c.id; continue }
            $new += $c.id; Ok "Using $($c.id) instead of $id"; break
        }
    }
    return ,$new
}
# The last run's picks are the defaults, so a rerun (also with -Yes) keeps them and downloads nothing new.
$choicesFile = Join-Path $DataDir 'choices.json'; $last = [pscustomobject]@{ style = ''; workflow = ''; models = ''; pending = '' }
if (Test-Path -LiteralPath $choicesFile) { try { $last = Get-Content -LiteralPath $choicesFile -Raw | ConvertFrom-Json } catch {} }
$lastIds = @("$($last.models)" -split '\s+' | Where-Object { $_ }); $Refused = @(); $failed = @(); $lastPending = @("$($last.pending)" -split '\s+' | Where-Object { $_ })  # pending: Strata launch failed
Step 'Models for this machine'
if ($Mode) { Info "Only $Mode models (-Mode $Mode)" }
Info ('{0,-4} {1,-24} {2,-9} {3,-8} {4,6} {5,5}  {6}' -f '#', 'Model', 'Engine', 'Runs on', 'GB', 'Ctx', 'Fit')
$Ids = New-Object System.Collections.Generic.List[string]
$OkIds = @(); $RecStrong = ''; $RecFast = ''; $FastOk = @(); $Small = $null
foreach ($r in $Rows) {
    if (-not (Test-ModeOk $r.mode)) { continue }
    if (-not $Small -or [double]$r.size_gb -le [double]$Small.size_gb) { $Small = $r }
    $f = Get-Fit $r
    if ($f -eq 'no') { continue }
    if ($f -eq 'ok') {
        $OkIds += $r.id
        if (-not $RecStrong -and $r.role -eq 'strong') { $RecStrong = $r.id }
        if ($r.role -eq 'fast') { $FastOk += $r.id }
    }
    if ($Ids.Contains($r.id)) { continue }
    $Ids.Add($r.id)
    Write-Host ('    {0,-4} {1,-24} {2,-9} {3,-8} {4,6} {5,4}k  ' -f "$($Ids.Count))", $r.id, $r.engine, (Get-RunsOn $r), $r.size_gb, ([int]$r.ctx / 1024)) -NoNewline
    if ($f -eq 'ok') { Write-Host 'ok' -ForegroundColor Green } else { Write-Host "disk (needs $([double]$r.size_gb + 3) GB free)" -ForegroundColor Yellow }
}
# The fast pick is chosen after the strong one, so the pair is never the same model twice.
$RecFast = @($FastOk | Where-Object { $_ -ne $RecStrong })[0]
if (-not $RecStrong) {
    if ($Ids.Count -eq 0 -and $Small) { Write-Host ('    {0,-4} {1,-24} ' -f '-', $Small.id) -NoNewline; Write-Host 'does not fit' -ForegroundColor Red }
    $need = ''; if ($Small) { $need = " $($Small.id) needs RAM $($Small.min_ram) GB, VRAM $($Small.min_vram) GB, disk $([double]$Small.size_gb + 3) GB." }
    Die "No model fits this machine (RAM $RamGB GB, VRAM $VramGB GB, disk $DiskGB GB).$need"
}
Write-Host ''
Write-Host "    Recommended: $RecStrong$(if ($RecFast) { " + $RecFast" })" -ForegroundColor White
if ($RamGB -lt 7 -and $VramGB -lt 5.5) { Warn 'Under 8 GB of memory only tiny models run: agent work is limited (small, single-file tasks).' }
$Weak = [int](Find-Row $RecStrong).ctx -lt 65536
$DefPicks = @($RecStrong); if ($RecFast) { $DefPicks += $RecFast }  # earlier models win below; with -Mode only those listed for it
$keep = @(@($lastIds) + @($lastPending) | Where-Object { (Find-Row $_) -and (-not $Mode -or $Ids.Contains($_)) })
if ($keep.Count) { $DefPicks = $keep; Info "Last time: $($keep -join ' ') (Enter keeps them$(if ($lastPending.Count) { "; still to download: $($lastPending -join ' ')" } else { ', nothing new to download' }))" }
$Picks = @()
foreach ($id in @($Model | ForEach-Object { $_ -split ',' } | Where-Object { $_ })) {
    if (-not (Find-Row $id)) {
        Write-Host "[error] Unknown model id: $id`nValid ids:"; $Rows | ForEach-Object { $_.id } | Select-Object -Unique | Sort-Object | ForEach-Object { "  $_" }
        exit 2
    }
    if ($Picks -notcontains $id) { $Picks += $id }
    if ($OkIds -notcontains $id) { Warn "$id probably does not fit this machine; it may fail to load or be very slow." }
}
if ($Picks.Count) { Ok "Models: $($Picks -join ' ')" } else { Ok "Models: $($DefPicks -join ' ')" }
if ($DryRun) { Info 'Dry run: nothing was installed.'; exit 0 }

# ================================================================ questions ===
Step 'A few questions (Enter = default)'
# Defaults are the lightest: caveman cuts output tokens (the slow part on a local model),
# BMAD runs step by step (GSD's parallel subagents queue up on the single local model).
if (-not $Style) {
    Info 'Agent style: 1) caveman (short replies, fewer tokens)   2) ponytail (smallest code change)   3) both   4) none'
    $defStyle = '1'
    switch ($last.style) { 'ponytail' { $defStyle = '2' } 'both' { $defStyle = '3' } 'none' { $defStyle = '4' } }
    switch (Ask 'Choose' $defStyle) { '2' { $Style = 'ponytail' } '3' { $Style = 'both' } '4' { $Style = 'none' } default { $Style = 'caveman' } }
}
if (@('caveman', 'ponytail', 'both', 'none') -notcontains $Style) { Die '-Style must be caveman, ponytail, both or none' }
$Style = $Style.ToLower()
$UseCaveman  = @('caveman', 'both') -contains $Style
$UsePonytail = @('ponytail', 'both') -contains $Style
if (-not $Workflow) {
    Info 'Workflow: 1) BMAD Method (step by step, light)   2) GSD - Get Shit Done (parallel subagents, heavier)   3) both'
    $defWf = '1'; if ($last.workflow -eq 'gsd') { $defWf = '2' }; if ($last.workflow -eq 'both') { $defWf = '3' }
    switch (Ask 'Choose' $defWf) { '2' { $Workflow = 'gsd' } '3' { $Workflow = 'both' } default { $Workflow = 'bmad' } }
}
if (@('bmad', 'gsd', 'both') -notcontains $Workflow) { Die '-Workflow must be bmad, gsd or both' }
$Workflow = $Workflow.ToLower()
$UseBmad = @('bmad', 'both') -contains $Workflow
$UseGsd  = @('gsd', 'both') -contains $Workflow
$WfName  = @{ bmad = 'BMAD'; gsd = 'GSD'; both = 'BMAD + GSD' }[$Workflow]
$InitCmds = @(); if ($UseBmad) { $InitCmds += 'bmad-init' }; if ($UseGsd) { $InitCmds += 'gsd-init' }
if ($UseGsd -and $Weak) { Warn "GSD runs parallel subagents with big contexts; on this machine BMAD's /bmad-build is faster." }
if (-not $Picks.Count) {
    Info "Models: one or more numbers from the list (or ids), e.g. '1 3'. Several can be installed; OpenCode switches between them."
    foreach ($t in ((Ask 'Models' ($DefPicks -join ' ')) -split '[\s,]+' | Where-Object { $_ })) {
        $n = 0
        if ([int]::TryParse($t, [ref]$n) -and $n -ge 1 -and $n -le $Ids.Count) { $t = $Ids[$n - 1] }
        if (Find-Row $t) { if ($Picks -notcontains $t) { $Picks += $t } } else { Warn "Unknown model: $t (skipped)" }
    }
    if (-not $Picks.Count) { $Picks = $DefPicks }
}
if (-not $PSBoundParameters.ContainsKey('Context7Key')) {
    Info 'Context7 works without a key (lower rate limit). Free key: https://context7.com/dashboard'
    $Context7Key = Ask 'Context7 API key (Enter = none, typing is hidden)' '' -Secret
}
$WithExtras = -not $NoExtras
if ($WithExtras) { $WithExtras = AskYN 'Install Cartographer (codebase map) and review-report (HTML diff walkthrough)?' $true }
$Projects = New-Object System.Collections.Generic.List[string]
foreach ($p in $Project) { if ($p) { $Projects.Add($p) } }
if ($Projects.Count -eq 0 -and -not $Yes) {
    Info "$WfName is installed per project. You can also do it later with: $(($InitCmds | ForEach-Object { "$_ <dir>" }) -join ', ')"
    while ($p = (Ask 'Project folder to set up now (Enter = done)' '').Trim('"')) {
        if (Test-Path -LiteralPath $p -PathType Container) { $Projects.Add((Resolve-Path -LiteralPath $p).Path) } else { Warn "Not a folder: $p" }
    }
}

# ============================================================ prerequisites ===
Step 'Prerequisites (winget)'
if (-not (Have 'winget')) { Die "winget not found. Install 'App Installer' from the Microsoft Store, then run again." }
Add-UserPath $BinDir
Update-SessionPath
if (-not (Have 'git')) { Install-Winget 'Git.Git' 'Git for Windows' | Out-Null }
if (Have 'git') { Ok "Git $((& git --version) -replace 'git version ','')" } else { Die 'Git install failed (needed for the Cartographer and review-report skills).' }
function Get-NodeMajor { if (Have 'node') { return [int](((& node -v) -replace '^v', '') -split '\.')[0] } return 0 }
$NodeMin = 22; if ($UseGsd) { $NodeMin = 24 }   # GSD needs Node 24+
if ((Get-NodeMajor) -lt $NodeMin) {
    if (Have 'node') { RunLive 'winget' @('upgrade', '--id', 'OpenJS.NodeJS.LTS', '-e', '--silent', '--accept-source-agreements', '--accept-package-agreements') | Out-Null; Update-SessionPath }
    if ((Get-NodeMajor) -lt $NodeMin) { Install-Winget 'OpenJS.NodeJS.LTS' 'Node.js LTS' | Out-Null }
}
if ((Get-NodeMajor) -lt $NodeMin) { Die "Node.js $NodeMin+ is needed ($WfName, review-report). Install Node.js LTS and run again." }
Ok "Node.js $(& node -v)"
function Invoke-MergeConfig([hashtable]$Vars) {
    foreach ($k in $Vars.Keys) { Set-Item -Path "Env:$k" -Value $Vars[$k] }
    $code = Run 'node' @($CfgJs)
    foreach ($k in $Vars.Keys) { Remove-Item -Path "Env:$k" -ErrorAction SilentlyContinue }; return $code
}

# ================================================================ OpenCode ===
Step 'OpenCode'
# The real OpenCode: anything but our wrapper in .local\bin (full paths, so a trailing \ or other spelling still matches).
function Get-OcReal { Get-Command opencode -All -CommandType Application -ErrorAction SilentlyContinue | Where-Object { [IO.Path]::GetFullPath((Split-Path $_.Source)).TrimEnd('\', '/') -ne [IO.Path]::GetFullPath($BinDir).TrimEnd('\', '/') } | Select-Object -First 1 -ExpandProperty Source }
function Get-OcDir([string]$PathList) { $PathList -split ';' | Where-Object { $d = $_; $d -and @('ps1', 'cmd', 'exe', 'bat', 'com' | Where-Object { Test-Path -LiteralPath "$d/opencode.$_" -PathType Leaf -ErrorAction SilentlyContinue }).Count } | Select-Object -First 1 }  # first folder with an 'opencode' command in a PATH string
function Test-OcV2 { $o = Get-OcReal; $o -and ((& $o --version 2>$null | Select-Object -First 1) -match '^(opencode )?v?2\.') }
# V2 lives in @opencode/cli (opencode-ai is legacy V1); pinned to the major so a V3 cannot break the setup.
# Runs, not just exists: npm 12+ skips install scripts by default (its postinstall fetches the binary),
# which leaves a dead 'opencode' shim. Older npm ignores --allow-scripts with a warning.
if (-not (Test-OcV2)) {
    Run 'npm.cmd' @('uninstall', '-g', 'opencode-ai') -Quiet | Out-Null   # V1 and V2 both own 'opencode'
    Run 'npm.cmd' @('install', '-g', '--allow-scripts=@opencode/cli', '@opencode/cli@2') -Quiet | Out-Null; Update-SessionPath
}
if (-not (Test-OcV2)) { Die "OpenCode 2 install failed. 'opencode' is $(Get-OcReal): $(& (Get-OcReal) --version 2>&1 | Select-Object -First 1). Remove an older OpenCode, or put npm's global folder first on PATH." }
$OcReal = Get-OcReal
Ok "OpenCode $((& $OcReal --version 2>$null | Select-Object -First 1) -replace '^opencode ', '') ($OcReal)"

# ===================================================== llama.cpp + llama-swap ===
# Download URLs of the matching assets in the newest release that has one.
function Get-GhAssets([string]$Repo, [string]$Pattern) {
    $rels = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases?per_page=10"   # a variable: PS 5.1 does not unroll the array
    foreach ($rel in $rels) {
        $a = @($rel.assets | Where-Object { $_.name -match $Pattern }); if ($a.Count) { return @($a | ForEach-Object { $_.browser_download_url }) }
    }
    return @()
}
function Expand-Url([string]$Url, [string]$Dest) {
    $zip = Join-Path $env:TEMP ([IO.Path]::GetFileName($Url)); Info "Downloading $([IO.Path]::GetFileName($Url))"
    Invoke-WebRequest $Url -UseBasicParsing -OutFile $zip; Expand-Archive -LiteralPath $zip -DestinationPath $Dest -Force -ErrorAction Stop; Remove-Item $zip -ErrorAction SilentlyContinue
}
Step 'llama.cpp'
$LlamaServer = Join-Path $LcDir 'llama-server.exe'; $LcMark = Join-Path $LcDir 'variant.txt'
# CUDA 13 builds need driver 580+; older drivers get the CUDA 12 build. The cudart zip brings the CUDA runtime.
switch ($GpuKind) {
    'nvidia' { $drv = "$(& nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>$null | Select-Object -First 1)"
        $cuda = '12'; if ([int](($drv -split '\.')[0] -replace '\D', '0') -ge 580) { $cuda = '13' }; $want = "win-cuda-$cuda\.\d+-x64" }
    'amd' { $want = 'win-vulkan-x64' }
    default { $want = 'win-cpu-x64' }
}
# The marker is written after every archive is in: a changed GPU/driver or a missing binary installs again.
if (-not (Test-Path $LlamaServer) -or "$(Get-Content -LiteralPath $LcMark -ErrorAction SilentlyContinue)" -ne $want) {
    try { $urls = Get-GhAssets 'ggml-org/llama.cpp' "^(cudart-)?llama-(b\d+-)?bin-$want\.zip$" } catch { Die "Could not reach the GitHub API for llama.cpp: $_" }
    if (-not $urls.Count) { Die "No llama.cpp release matches $want." }
    Remove-Item -LiteralPath "$LcDir.new" -Recurse -Force -ErrorAction SilentlyContinue   # unpacked beside the old build: a failed download keeps it
    try { foreach ($u in $urls) { Expand-Url $u "$LcDir.new" } } catch { Die "llama.cpp download failed: $_" }
    try { if (Test-Path $LcDir) { Remove-Item -LiteralPath $LcDir -Recurse -Force -ErrorAction Stop }; Move-Item -LiteralPath "$LcDir.new" $LcDir -ErrorAction Stop; Set-Content -LiteralPath $LcMark -Value $want } catch { Die "Could not replace $LcDir (close OpenCode and run again): $_" }
}
Ok "llama.cpp in $LcDir"
Step 'llama-swap'
$LlamaSwap = Join-Path $BinDir 'llama-swap.exe'
if (-not (Test-Path $LlamaSwap)) {
    try {
        $u = @(Get-GhAssets 'mostlygeek/llama-swap' '^llama-swap_[\d.]+_windows_amd64\.zip$')[0]
        $tmp = Join-Path $env:TEMP 'llama-swap'; Expand-Url $u $tmp
        Copy-Item (Join-Path $tmp 'llama-swap.exe') $LlamaSwap -Force; Remove-Item -Recurse -Force $tmp
    } catch { Die "llama-swap download failed: $_" }
}
Ok "llama-swap $(& $LlamaSwap -version 2>&1 | Select-Object -First 1)"

# ================================================================== Strata ===
$Strata = ''
if (@($Picks | Where-Object { (Find-Row $_).engine -eq 'strata' }).Count) {
    Step 'Strata'
    if (-not (Have 'strata')) {
        Info 'Installing Strata (official installer, no administrator rights)'; $env:STRATA_FEED = "https://github.com/Niko1221/Strata/releases/download/$StrataRef"   # its download folder: else latest
        Run 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', "irm $env:STRATA_FEED/install.ps1 | iex") | Out-Null; Remove-Item Env:STRATA_FEED -ErrorAction SilentlyContinue; Update-SessionPath
    }
    $Strata = (Get-Command strata -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if ($Strata) { Ok "Strata $(& $Strata --version 2>&1 | Select-Object -First 1)" } else { Warn 'Strata is missing; its models are replaced below.' }
    $Picks = Resolve-Strata $Picks
    if (-not @($Picks | Where-Object { (Find-Row $_).engine -eq 'strata' }).Count) { $Strata = '' }
}
if (-not $Picks.Count) { Die 'No model left to install.' }; $Refused += @($lastPending | Where-Object { -not $Model -and $keep -contains $_ -and $Picks -notcontains $_ })  # offered, not picked: no longer pending (-Model asks nothing)
# OpenCode's default: among this run's picks and the installed models (not a pending one left out), the first in the catalog's strong rows.
$Strong = ($Rows | Where-Object { $_.role -eq 'strong' -and (@($Picks) + @($keep | Where-Object { $lastPending -notcontains $_ })) -contains $_.id -and $Refused -notcontains $_.id } | Select-Object -First 1).id
if (-not $Strong) { $Strong = $Picks[0] }
$StrongCtx = [int](Find-Row $Strong).ctx
$needGB = 0; foreach ($id in $Picks) { if ($lastIds -notcontains $id) { $needGB += [double](Find-Row $id).size_gb } }
if ($needGB -gt $DiskGB) { Warn "The new models need $needGB GB together, only $DiskGB GB is free: a download may fail." }

# ================================================================== models ===
# Downloaded now, so the first OpenCode request only loads the model.
Step 'Downloading models (this can take a while)'
foreach ($id in $Picks) {
    $r = Find-Row $id; $fm = $r.hf -split ':'
    Info "$id ($($r.size_gb) GB, $($r.engine))"
    if ($r.engine -eq 'strata') {
        # Strata fetches its engine and model on the first launch: start it once now, then stop it (not on a rerun: that would restart a running engine). A failed launch stays a default pick (pending) and is retried.
        if ($lastIds -contains $id) {} elseif ((Run $Strata @('launch', '--family', $fm[0], '--model', $fm[1], '--yes', '--no-tui')) -eq 0) { Run $Strata @('launch', '--stop') -Quiet | Out-Null }
        else { Warn "Strata could not start $id; the first OpenCode request will try again."; $failed += $id; continue }
    } elseif ((Run (Join-Path $LcDir 'llama.exe') @('download', '-hf', $r.hf, '--no-mmproj')) -ne 0) { Die "Could not download $id ($($r.hf))." }
    Ok "$id ready"
}
$allModels = @(@($lastIds) + @($Picks | Where-Object { $failed -notcontains $_ }) | Select-Object -Unique); $pending = @(@($lastPending) + @($failed) | Where-Object { (Find-Row $_) -and $allModels -notcontains $_ -and $Refused -notcontains $_ } | Select-Object -Unique)
Write-Utf8NoBom $choicesFile ([ordered]@{ style = $Style; workflow = $Workflow; models = ($allModels -join ' '); pending = ($pending -join ' ') } | ConvertTo-Json)

# ==================================================== llama-swap + OpenCode ===
Step 'llama-swap and OpenCode config'
$swap = @(); $oc = @()
foreach ($id in $Picks) {
    $r = Find-Row $id; $fm = $r.hf -split ':'; $name = "$id ($($r.engine), $(Get-RunsOn $r))"
    if ($r.engine -eq 'strata') {
        # strata launch daemonizes the engine: a foreground placeholder keeps llama-swap's process, cmdStop stops the engine.
        $s = $Strata.Replace("'", "''")
        $e = [ordered]@{ id = $id; name = $name; proxy = 'http://127.0.0.1:8080'
            cmd = "powershell -NoProfile -Command `"& '$s' launch --family $($fm[0]) --model $($fm[1]) --yes --no-tui; if (`$LASTEXITCODE) { exit `$LASTEXITCODE }; while (`$true) { Start-Sleep 3600 }`""
            cmdStop = "powershell -NoProfile -Command `"& '$s' launch --stop; Stop-Process -Id `${PID} -Force`"" }
    } else {
        $a = ''; if ($r.args -ne '-') { $a = " $($r.args)" }
        # --no-mmproj: text only, like the download (a vision projector would take VRAM)
        $e = [ordered]@{ id = $id; name = $name; cmd = "`"$LlamaServer`" -hf $($r.hf) --no-mmproj --alias $id$a -c $($r.ctx) --host 127.0.0.1 --port `${PORT}" }
    }
    $swap += $e; $oc += [ordered]@{ id = $id; name = $name; ctx = [int]$r.ctx }
}
$json = { param($o) ConvertTo-Json -InputObject @($o) -Compress -Depth 4 }
if ((Invoke-MergeConfig @{ MODE = 'llama-swap'; CFG_FILE = $LsConfig; MODELS = (& $json $swap) }) -eq 0) { Ok "Configured $LsConfig (your own model entries are kept, backup .bak)" }
else { Die "Could not write $LsConfig" }
if ((Invoke-MergeConfig @{ MODE = 'opencode'; CFG_FILE = $OcConfig; MODELS = (& $json $oc); MODEL = $Strong; BASE_URL = "$SwapUrl/v1"
    C7_URL = $Context7Url; C7_KEY = $Context7Key }) -ne 0) { Die "Could not write $OcConfig" }
Ok "Configured $OcConfig (provider 'local', default local/$Strong, Context7, all permissions, Code Mode off)"
# The wrapper is the 'opencode' command: it starts llama-swap and stops it with the last session.
# Never over a file without our marker line (your own wrapper or script).
$WrapNotice = ''
if ((Test-Path $OcWrapper) -and -not (Get-Content -LiteralPath $OcWrapper -Raw).Contains($WrapMark)) {
    $WrapNotice = "Kept ${OcWrapper}: this setup did not write it (your own script, or an OpenCode that npm installed there). To use the setup's wrapper (starts and stops the local models), move it away and rerun the setup. Or start llama-swap yourself: $LlamaSwap -config `"$LsConfig`" -listen 127.0.0.1:8090"
    Warn $WrapNotice
} else {
    $t = (Get-Content -LiteralPath (Join-Path $SrcDir 'opencode-wrapper.ps1') -Raw).Replace('@OPENCODE@', $OcReal.Replace("'", "''"))
    $t = $t.Replace('@LLAMA_SWAP@', $LlamaSwap.Replace("'", "''")).Replace('@CONFIG@', $LsConfig.Replace("'", "''"))
    [IO.File]::WriteAllText((Join-Path $DataDir 'opencode-wrapper.ps1'), $t, (New-Object Text.UTF8Encoding $true))  # BOM: PS 5.1 reads a .ps1 without one as ANSI (non-ASCII paths)
    Write-Utf8NoBom $OcWrapper ("@echo off`r`nrem $WrapMark`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%LOCALAPPDATA%\ai-coding-setup\opencode-wrapper.ps1`" %*`r`n")
    Ok "Wrapper created: $OcWrapper (starts llama-swap on $SwapUrl, stops it with the last session)"
}

# ============================================================= agent style ===
# Remove style plugins an earlier run installed that are no longer picked.
# Only what this setup installed (listed in style.txt); plugins you added yourself stay.
# Claude Code entries from older versions are left alone: this setup no longer touches Claude Code.
$styleState = Join-Path $DataDir 'style.txt'; $styleWant = @()
foreach ($st in @('caveman', 'ponytail')) { if (@($st, 'both') -contains $Style) { $styleWant += "oc:$st" } }
$styleOld = @()
if (Test-Path -LiteralPath $styleState) { $styleOld = @((Get-Content -LiteralPath $styleState -Raw) -split '\s+' | Where-Object { $_ }) }
foreach ($e in $styleOld) {
    if ($styleWant -contains $e) { continue }
    if ($e -eq 'oc:ponytail') {
        Info "Removing $e (no longer picked)"
        if ((Invoke-MergeConfig @{ MODE = 'oc-plugin'; REMOVE = '1'; CFG_FILE = $OcConfig; PLUGIN = '@dietrichgebert/ponytail' }) -ne 0) { Warn "Could not remove ponytail from $OcConfig." }
    } elseif ($e -eq 'oc:caveman') {
        Info "Removing $e (no longer picked)"
        # caveman's uninstaller cannot be limited to one agent: each agent home it reads (v5.1.0) is an empty dir but ours (restored after).
        $empty = Join-Path $DataDir 'no-claude'; New-Item -ItemType Directory -Force -Path $empty | Out-Null; $saved = @{}; $set = @{ npm_config_allow_git = 'root'; OPENCODE_CONFIG_DIR = $(if ($env:OPENCODE_CONFIG_DIR) { $env:OPENCODE_CONFIG_DIR } elseif ($env:XDG_CONFIG_HOME) { Join-Path $env:XDG_CONFIG_HOME 'opencode' } else { Split-Path $OcConfig }) }  # where caveman installed it
        foreach ($n in 'USERPROFILE', 'HOME', 'CLAUDE_CONFIG_DIR', 'XDG_CONFIG_HOME', 'APPDATA', 'LOCALAPPDATA', 'CODEX_HOME', 'COPILOT_HOME', 'GEMINI_CLI_HOME', 'HERMES_HOME', 'OPENCLAW_WORKSPACE', 'CAVEMAN_HOME', 'GROK_HOME', 'CONTINUE_GLOBAL_DIR', 'AIDER_DESK_HOME_DIR', 'IFLOW_HOME', 'CRUSH_SKILLS_DIR') { $set[$n] = $empty }
        foreach ($n in @($set.Keys)) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); Set-Item "Env:$n" $set[$n] }
        $c = Run 'npx.cmd' @('-y', "github:JuliusBrussee/caveman#$CavemanRef", '--', '--uninstall', '--non-interactive') -Quiet
        foreach ($n in @($saved.Keys)) { if ($saved[$n]) { Set-Item "Env:$n" $saved[$n] } else { Remove-Item "Env:$n" -ErrorAction SilentlyContinue } }
        if ($c -ne 0) { Warn "Could not remove caveman from OpenCode. 'npx -y github:JuliusBrussee/caveman -- --uninstall' removes it from every agent." }
    }
}
Write-Utf8NoBom $styleState ($styleWant -join ' ')
if ($Style -ne 'none') {
    Step "Agent style: $Style"
    if ($UseCaveman) {
        # Adds a "plugin" entry to opencode.json (backup .bak). npm 12+ needs allow-git for a github: package.
        $env:npm_config_allow_git = 'root'
        $c = Run 'npx.cmd' @('-y', "github:JuliusBrussee/caveman#$CavemanRef", '--', '--only', 'opencode', '--non-interactive') -Quiet
        Remove-Item Env:npm_config_allow_git -ErrorAction SilentlyContinue
        if ($c -eq 0) { Ok 'OpenCode plugin: caveman' } else { Warn 'caveman for OpenCode failed. Run: npx -y github:JuliusBrussee/caveman -- --only opencode' }
    }
    if ($UsePonytail) {
        if ((Invoke-MergeConfig @{ MODE = 'oc-plugin'; CFG_FILE = $OcConfig; PLUGIN = '@dietrichgebert/ponytail' }) -eq 0) { Ok "OpenCode plugin: ponytail (in $OcConfig)" }
        else { Warn "Could not add ponytail to $OcConfig." }
    }
}

# ============================================ Cartographer + review-report ===
if ($WithExtras) {
    Step 'Cartographer + review-report'
    if (-not (Have 'uv')) { Install-Winget 'astral-sh.uv' 'uv (Python runner for Cartographer)' | Out-Null }
    if (Have 'uv') { Ok "uv $((& uv --version) -replace '^uv ','')" } else { Warn 'uv missing; Cartographer falls back to python + tiktoken.' }
    $src = Join-Path $DataDir 'src'
    New-Item -ItemType Directory -Force -Path $src, $OcSkills | Out-Null
    foreach ($r in @(@('kingbootoshi/cartographer', 'cartographer', 'plugins\cartographer\skills\cartographer'), @('Hiveteq/review-report', 'review-report', 'skills\review-report'))) {
        $d = Join-Path $src $r[1]; $target = Join-Path $OcSkills $r[1]
        if (Test-Path (Join-Path $d '.git')) { Run 'git' @('-C', $d, 'pull', '-q', '--ff-only') -Quiet | Out-Null }
        else { Run 'git' @('clone', '-q', '--depth', '1', "https://github.com/$($r[0]).git", $d) -Quiet | Out-Null }
        if (Test-Path $target) { Remove-Item -Recurse -Force $target }
        Copy-Item -Recurse -Path (Join-Path $d $r[2]) -Destination $target
    }
    Ok "OpenCode skills copied to $OcSkills"
}

# ================================================================ workflow ===
Step $WfName
if ($UseBmad) {
    # Pinned to major 7: v7 dropped v6's flags (--user-name, languages), the agent asks those in 'bmad setup'.
    Write-Utf8NoBom (Join-Path $DataDir 'bmad-init.ps1') @'
# Install or update BMAD Method (method module) for OpenCode in a project. Usage: bmad-init [dir]
param([string]$Dir = (Get-Location).Path)
$Dir = (Resolve-Path -LiteralPath $Dir).Path
Write-Host "BMAD -> $Dir (tools: opencode)"
& npx.cmd -y bmad-method@7 install --directory $Dir --modules method --tools opencode --yes
if ($LASTEXITCODE -eq 0) { Write-Host "Done. Start opencode in $Dir and say: bmad setup" }
exit $LASTEXITCODE
'@
}
if ($UseGsd) {
    # One local model answers one request at a time: run GSD plans one after another, every agent on the session
    # model, no subagent timeout (GSD default: 5 min). These win over your own values. context_window follows the model.
    $gsdHome = $env:GSD_HOME; if (-not $gsdHome) { $gsdHome = $env:USERPROFILE }
    if ((Invoke-MergeConfig @{ MODE = 'json-set'; CFG_FILE = (Join-Path $gsdHome '.gsd\defaults.json');
            VALUES = "{`"parallelization`":false,`"model_profile`":`"inherit`",`"subagent_timeout`":2147483647,`"context_window`":$StrongCtx}" }) -eq 0) {
        Ok "GSD defaults: sequential, local model for all agents, context $StrongCtx, no subagent timeout"
    } else { Warn 'Could not write GSD defaults.' }
    Write-Utf8NoBom (Join-Path $DataDir 'gsd-init.ps1') @'
# Install or update GSD (Get Shit Done) for OpenCode in a project. Usage: gsd-init [dir]
param([string]$Dir = (Get-Location).Path)
$Dir = (Resolve-Path -LiteralPath $Dir).Path
Write-Host "GSD -> $Dir (--opencode)"
Push-Location -LiteralPath $Dir
& npx.cmd -y '@opengsd/gsd-core@1' --opencode --local
$code = $LASTEXITCODE
Pop-Location
if ($code -eq 0) { Write-Host "Done. Start opencode in $Dir and run: /gsd-new-project (new) or /gsd-onboard (existing code)" }
exit $code
'@
}
foreach ($c in $InitCmds) {
    Write-Utf8NoBom (Join-Path $BinDir "$c.cmd") ("@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%LOCALAPPDATA%\ai-coding-setup\$c.ps1`" %*`r`n")
    Ok "Helper created: $c [dir]"
}
foreach ($p in $Projects) {
    foreach ($c in $InitCmds) {
        Info "Installing $($c.Replace('-init', '')) into $p"
        if ((Run 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $DataDir "$c.ps1"), $p)) -ne 0) { Warn "$c failed for $p (see log)." }
    }
}

# ============================================================ verification ===
Step 'Checking the installation'
$script:VerifyFail = 0
function Verify([string]$Label, [scriptblock]$Test) {
    $pass = $false; try { $pass = [bool](& $Test) } catch {}; if ($pass) { Ok $Label } else { Warn "${Label}: FAILED"; $script:VerifyFail++ }
}
function Test-OcConfig([string]$Text) { (Get-Content -LiteralPath $OcConfig -Raw).Contains($Text) }
Verify "Node.js $NodeMin+" { (Get-NodeMajor) -ge $NodeMin }
Verify 'OpenCode 2' { Test-OcV2 }
Verify 'llama-server' { (Run $LlamaServer @('--version') -Quiet) -eq 0 }
Verify 'llama-swap' { (Run $LlamaSwap @('-version') -Quiet) -eq 0 }
if ($Strata) { Verify 'Strata' { (Run $Strata @('--version') -Quiet) -eq 0 } }
Verify 'opencode wrapper (or its notice)' { $WrapNotice -or (Get-Content -LiteralPath $OcWrapper -Raw).Contains($WrapMark) }
# OpenCode V1 and V2 both load the V1 "permission" object; a V2 "permissions" array breaks V1.
Verify "OpenCode config ($OcConfig)" {
    $c = Get-Content -LiteralPath $OcConfig -Raw | ConvertFrom-Json
    ($null -eq $c.permissions) -and ($c.permission -is [pscustomobject]) -and ($c.model -eq "local/$Strong")
}
foreach ($id in $Picks) { Verify "llama-swap entry $id" { (Get-Content -LiteralPath $LsConfig -Raw) -match "(?m)^\s*[`"']?$([regex]::Escape($id))[`"']?:" } }
if ($WithExtras) { Verify 'uv (Cartographer)' { Have 'uv' } }
foreach ($c in $InitCmds) { Verify "$c helper" { Test-Path (Join-Path $BinDir "$c.cmd") } }
if ($UseCaveman)  { Verify 'caveman (OpenCode plugin)' { Test-OcConfig 'caveman' } }
if ($UsePonytail) { Verify 'ponytail (OpenCode plugin)' { Test-OcConfig '@dietrichgebert/ponytail' } }
if ($script:VerifyFail -eq 0) { Ok 'All checks passed' } else { Warn "$($script:VerifyFail) check(s) failed, see above and the log: $LogFile" }

# ================================================================= summary ===
Step 'Done'
Info "Models     : $($Picks -join ' ') (default: local/$Strong; switch in OpenCode with /models)"
Info "OpenCode   : run 'opencode' in a project folder; the model starts on the first request"
Info '             and stops after 30 idle minutes or when the last opencode exits.'
if ($WrapNotice) { Info "Wrapper    : $WrapNotice" }; Info "Style      : $Style"
$ocDir = Get-OcDir ([Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User'))  # a new terminal's order: system PATH first
if ($ocDir -and -not $WrapNotice -and $ocDir.TrimEnd('\', '/') -ne $BinDir) { Warn "A new terminal finds the 'opencode' in $ocDir before the wrapper, so the local models would not start. Move $ocDir from the system PATH to the end of your user PATH (needs administrator rights), or start $OcWrapper instead." }
if ($UseBmad) { Info "BMAD       : 'bmad-init' in a project folder, then say 'bmad setup' to the agent"; Info 'Tips       : small changes: /bmad-build <what to change>; one fresh chat per story, keep stories small.' }
if ($UseGsd) { Info "GSD        : 'gsd-init' in a project folder, then run /gsd-new-project (or /gsd-onboard)"; Info 'Tips       : one fresh chat per phase, keep phases small.' }
Info '             For big cross-file changes a cloud model still does better.'
Info 'Open a NEW terminal so PATH changes apply.'; Info "Log: $LogFile"
try { Stop-Transcript | Out-Null } catch {}
