<#
=============================================================================
 Local AI coding setup (Windows 10/11, VS Code)
 Ollama + auto-selected local model + Claude Code and/or OpenCode
 + caveman/ponytail + BMAD Method or GSD + Context7 MCP + Cartographer + review-report

 Start it with setup.cmd (double click), or in PowerShell:
   powershell -ExecutionPolicy Bypass -File .\setup.ps1 [options]

 Options:
   -Yes                     accept all defaults (non-interactive)
   -Agent claude|opencode|both
   -Style caveman|ponytail|both|none   agent style (default caveman)
   -Workflow bmad|gsd|both  project workflow (default bmad)
   -Model <ollama-tag>      skip auto selection, use this model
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
    [string]$Agent = '',
    [string]$Style = '',
    [string]$Workflow = '',
    [string]$Model = '',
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

$ScriptVersion = '1.3.0'
$ModelAlias    = 'local-coder'
$MinTps        = 10      # below this many output tokens/s the setup switches to a faster model
$MinCtx        = 32768   # smallest context BMAD works with
$OllamaUrl     = 'http://127.0.0.1:11434'
$Context7Url   = 'https://mcp.context7.com/mcp'
$CavemanRef    = 'v5.1.0'   # shortcut: caveman pinned to a release tag, bump it to upgrade
$DataDir       = Join-Path $env:LOCALAPPDATA 'ai-coding-setup'
$BinDir        = Join-Path $env:USERPROFILE '.local\bin'
$OcConfig      = Join-Path $env:USERPROFILE '.config\opencode\opencode.json'
$OcSkills      = Join-Path $env:USERPROFILE '.config\opencode\skills'
$ClaudeSettings = Join-Path $env:USERPROFILE '.claude\settings.json'

if ($Help) { Get-Content $PSCommandPath -TotalCount 22 | Select-Object -Skip 1; exit 0 }

# ------------------------------------------------------------------ output ---
function Step($t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }
function Info($t) { Write-Host "    $t" }
function Ok($t)   { Write-Host '    [ok] ' -ForegroundColor Green -NoNewline; Write-Host $t }
function Warn($t) { Write-Host '    [warn] ' -ForegroundColor Yellow -NoNewline; Write-Host $t }
function Die($t)  { Write-Host ''; Write-Host "[error] $t" -ForegroundColor Red; try { Stop-Transcript | Out-Null } catch {}; exit 1 }
function Have($c) { return [bool](Get-Command $c -ErrorAction SilentlyContinue) }

function Ask([string]$Question, [string]$Default = '', [switch]$Secret) {
    if ($Yes) { return $Default }
    $q = '    ' + $Question
    if ($Default -ne '') { $q += " [$Default]" }
    if ($Secret) {  # typing is not shown
        $ss = Read-Host $q -AsSecureString
        $a = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss))
    } else { $a = Read-Host $q }
    if ([string]::IsNullOrWhiteSpace($a)) { return $Default }
    return $a.Trim()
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
    $m = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $u = [Environment]::GetEnvironmentVariable('Path', 'User')
    $extra = @($BinDir, (Join-Path $env:APPDATA 'npm'), (Join-Path $env:LOCALAPPDATA 'Programs\Ollama'))
    $env:Path = (@($m, $u) + $extra | Where-Object { $_ }) -join ';'
}
function Add-UserPath([string]$Dir) {
    $u = [Environment]::GetEnvironmentVariable('Path', 'User'); if (-not $u) { $u = '' }
    if (($u -split ';') -notcontains $Dir) {
        [Environment]::SetEnvironmentVariable('Path', (($u.TrimEnd(';') + ';' + $Dir).TrimStart(';')), 'User')
    }
}
# Run a program with live console output (progress bars). Arguments must not contain spaces.
function RunLive([string]$Exe, [string[]]$Arguments) {
    $path = (Get-Command $Exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $path) { return 9009 }
    $p = Start-Process -FilePath $path -ArgumentList $Arguments -NoNewWindow -Wait -PassThru
    return $p.ExitCode
}
function Install-Winget([string]$Id, [string]$Name, [string]$Verb = 'install') {
    Info "Running winget $Verb for $Name ($Id)"
    $code = RunLive 'winget' @($Verb, '--id', $Id, '-e', '--silent', '--accept-source-agreements', '--accept-package-agreements', '--disable-interactivity')
    Update-SessionPath
    return $code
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

# ===================================================== hardware detection ===
Step 'Detecting hardware'

$cs   = Get-CimInstance Win32_ComputerSystem
$cpu  = Get-CimInstance Win32_Processor | Select-Object -First 1
$RamGB = Round1 ($cs.TotalPhysicalMemory / 1GB)
$CpuName = ($cpu.Name -replace '\s+', ' ').Trim()
$CpuThreads = $cpu.NumberOfLogicalProcessors

$VramGB = 0.0; $GpuName = 'none (CPU only)'; $GpuKind = 'cpu'
if (Have 'nvidia-smi') {
    $lines = & nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits 2>$null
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
            # Only NVIDIA and AMD cards are counted; Ollama does not accelerate other GPUs reliably.
            if ($v -ge 2 -and $v -gt $VramGB -and $k.DriverDesc -match 'NVIDIA|AMD|Radeon') {
                $VramGB = $v; $GpuName = $k.DriverDesc
                if ($GpuName -match 'NVIDIA') { $GpuKind = 'nvidia' } else { $GpuKind = 'amd' }
            } elseif ($v -ge 2 -and $GpuKind -eq 'cpu') {
                $GpuName = "$($k.DriverDesc) (not used by Ollama, sizing for CPU)"
            }
        }
    }
}

$ModelsDir = $env:OLLAMA_MODELS
if (-not $ModelsDir) { $ModelsDir = Join-Path $env:USERPROFILE '.ollama\models' }
$drive = 'C'; $DiskGB = 500
try {
    $drive = (Split-Path -Qualifier $ModelsDir).TrimEnd(':')
    $DiskGB = Round1 ((Get-PSDrive -Name $drive).Free / 1GB)
} catch { Warn "Could not read free disk space for $ModelsDir" }

if ($Simulate) {
    $s = $Simulate -split ','
    $RamGB = [double]$s[0]
    if ($s.Count -ge 2) { $VramGB = [double]$s[1] } else { $VramGB = 0 }
    if ($s.Count -ge 3) { $DiskGB = [double]$s[2] } else { $DiskGB = 500 }
    $GpuName = 'simulated'; $GpuKind = 'nvidia'
    Warn "Simulated hardware: RAM $RamGB GB, VRAM $VramGB GB, disk $DiskGB GB"
}

Info "CPU : $CpuName ($CpuThreads threads)"
Info "RAM : $RamGB GB"
if ($VramGB -gt 0) { Info "GPU : $GpuName ($VramGB GB VRAM)" } else { Info "GPU : $GpuName" }
Info "Disk: $DiskGB GB free on ${drive}: for models"
if ($GpuKind -eq 'amd')   { Warn 'AMD GPU: Ollama uses ROCm on supported Radeon cards; otherwise it falls back to CPU.' }

# ============================================================= GPU drivers ===
# A GPU without a working driver makes Ollama fall back to the CPU (10x slower), so check first.
if (-not $Simulate) {
    Step 'Checking GPU drivers'
    $vcs = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
    $nv  = @($vcs | Where-Object { $_.PNPDeviceID -match 'VEN_10DE' })
    $amd = @($vcs | Where-Object { $_.PNPDeviceID -match 'VEN_1002' })
    $driverBad = ''
    if ($nv.Count -gt 0) {
        $drv = ''
        if (Have 'nvidia-smi') { $drv = "$(& nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>$null | Select-Object -First 1)".Trim() }
        if (-not $drv -and $nv[0].DriverVersion) {
            # Windows driver version 32.0.15.6094 = NVIDIA 560.94 (its last five digits)
            $d = $nv[0].DriverVersion -replace '\.', ''
            if ($d.Length -ge 5) { $d = $d.Substring($d.Length - 5); $drv = $d.Substring(0, 3) + '.' + $d.Substring(3) }
        }
        $drvVer = $null; [version]::TryParse($drv, [ref]$drvVer) | Out-Null
        if ($nv[0].Name -match 'Basic Display' -or $nv[0].ConfigManagerErrorCode -ne 0 -or -not $drvVer) {
            Warn 'NVIDIA GPU found but its driver is missing or not working.'; $driverBad = 'nvidia'
        } elseif ($drvVer -lt [version]'551.61') {
            Warn "NVIDIA driver $drv is too old: Ollama needs 551.61 or newer, else it runs on the CPU."; $driverBad = 'nvidia'
        } else { Ok "NVIDIA driver $drv (Ollama needs 551.61+)" }
    }
    if ($amd.Count -gt 0) {
        if ($amd[0].Name -match 'Basic Display' -or $amd[0].ConfigManagerErrorCode -ne 0) {
            Warn 'AMD GPU found but its driver is missing or not working.'; if (-not $driverBad) { $driverBad = 'amd' }
        } else { Ok "AMD driver $($amd[0].DriverVersion) (Ollama uses ROCm v7 or Vulkan)" }
    }
    if ($nv.Count -eq 0 -and $amd.Count -eq 0) { Ok 'No NVIDIA/AMD GPU: models run on the CPU' }
    if ($driverBad) {
        if ($driverBad -eq 'nvidia') { Info 'Install the latest driver: https://www.nvidia.com/Download/index.aspx' }
        else { Info 'Install the latest Adrenalin driver: https://www.amd.com/en/support/download/drivers.html' }
        Info 'Then reboot and run this setup again.'
        if (-not (AskYN 'Continue now without GPU acceleration (CPU only, slower)?' $true)) { Die 'Stopped: fix the GPU driver, reboot, rerun.' }
        # Size the model for the CPU, since Ollama will not use the GPU.
        $VramGB = 0.0; $GpuKind = 'cpu'; $GpuName = "$GpuName (not used: driver problem)"
    }
}

# ============================================================ model picker ===
# Speed first: non-thinking MoE models lead. Every entry has tool calling (needed by BMAD).
# Size = approximate Q4 download in GB.
# Kind : moe = few active params, OK on CPU/GPU split; dense = must fit the GPU; small = fast even on CPU;
#        engram = MoE that reads its n-gram tables from disk (Qwen4): needs less memory than its size
# Think: none = never thinks; off = thinking switched off; low = minimum (gpt-oss)
$Catalog = @(
    [pscustomobject]@{ Tag = 'qwen3-coder-next'; Size = 52;  Kind = 'moe';   Think = 'none'; Desc = 'Qwen3-Coder-Next 80B-A3B - best quality, no thinking' }
    [pscustomobject]@{ Tag = 'hf.co/bartowski/Qwen4-35B-A3B-GGUF:IQ3_XXS'; Size = 28.8; Kind = 'engram'; Think = 'off'; Desc = 'Qwen4 35B-A3B 3-bit - fits 8 GB GPU + 32 GB RAM, thinking off' }
    [pscustomobject]@{ Tag = 'qwen3-coder:30b';  Size = 19;  Kind = 'moe';   Think = 'none'; Desc = 'Qwen3-Coder 30B-A3B - fast agentic coder, no thinking' }
    [pscustomobject]@{ Tag = 'qwen3.6:35b';      Size = 24;  Kind = 'moe';   Think = 'off';  Desc = 'Qwen3.6 35B-A3B - newer, thinking switched off' }
    [pscustomobject]@{ Tag = 'qwen4:35b-a3b';    Size = 37;  Kind = 'engram';   Think = 'off';  Desc = 'Qwen4 35B-A3B - newest, bigger download, thinking off' }
    [pscustomobject]@{ Tag = 'qwen3.8:27b';      Size = 18;  Kind = 'dense'; Think = 'off';  Desc = 'Qwen3.8 27B - strong but dense: GPU only, thinking off' }
    [pscustomobject]@{ Tag = 'gpt-oss:20b';      Size = 14;  Kind = 'moe';   Think = 'low';  Desc = 'gpt-oss 20B - 16 GB machines, low reasoning effort' }
    [pscustomobject]@{ Tag = 'qwen3.5:9b';       Size = 6.6; Kind = 'dense'; Think = 'off';  Desc = 'Qwen3.5 9B - 8-12 GB GPU, thinking off' }
    [pscustomobject]@{ Tag = 'granite4:tiny-h';  Size = 4.2; Kind = 'moe';   Think = 'none'; Desc = 'Granite 4 Tiny 7B-A1B - weak PC, very fast on CPU' }
    [pscustomobject]@{ Tag = 'granite4:micro-h'; Size = 1.9; Kind = 'small'; Think = 'none'; Desc = 'Granite 4 Micro 3B - 8 GB RAM minimum, /bmad-build only' }
)
# Memory Ollama may use when a model is split between GPU and system RAM.
$UsableGB = $VramGB + $RamGB * 0.75 - 2

# GB a model needs when split between GPU and RAM.
# shortcut: 0.66 comes from one machine (8 GB GPU + 31 GB RAM): Qwen4 IQ2_S/IQ3_XXS/Q4_K_M held 0.71-0.77x the
# download at 64k context, which 0.66x plus the 3 GB below matches. Re-measure when more machines report.
function Get-Mem($m) { if ($m.Kind -eq 'engram') { return $m.Size * 0.66 } return $m.Size }
function Get-Fit($m) {
    if ($DiskGB -lt $m.Size + 3) { return 'disk' }
    if ($VramGB -ge $m.Size + 2.5) { return 'fast' }
    # shortcut: Qwen4 was only measured with an 8 GB GPU; without a GPU it is not recommended. Measure, then drop this.
    if ($m.Kind -eq 'engram' -and $VramGB -lt 6) { if ($UsableGB -ge $m.Size + 3) { return 'slow' } return 'no' }
    if ($m.Kind -in @('moe', 'engram') -and $UsableGB -ge (Get-Mem $m) + 3) { return 'ok' }
    if ($m.Kind -eq 'small' -and $UsableGB -ge $m.Size + 2) { return 'ok' }
    if ($m.Kind -eq 'dense' -and $m.Size -le 10 -and $UsableGB -ge $m.Size + 3) { return 'slow' }
    return 'no'
}
function Get-Ctx($m, $fit) {
    if ($fit -eq 'fast') { $spare = $VramGB - $m.Size } else { $spare = $UsableGB - (Get-Mem $m) - 3 }
    if ($spare -ge 5) { return 65536 } else { return 32768 }
}
$FitText  = @{ fast = 'fast (all on GPU)'; ok = 'ok (CPU/GPU split)'; slow = 'slow (spills to CPU)'; disk = 'not enough disk'; no = 'too big' }
$FitColor = @{ fast = 'Green'; ok = 'Green'; slow = 'Yellow'; disk = 'Red'; no = 'Red' }

# The last run's picks are the defaults, so a rerun (also with -Yes) keeps them and downloads nothing new.
$choicesFile = Join-Path $DataDir 'choices.json'
$last = [pscustomobject]@{ agent = ''; style = ''; workflow = ''; model = '' }
if (Test-Path -LiteralPath $choicesFile) { try { $last = Get-Content -LiteralPath $choicesFile -Raw | ConvertFrom-Json } catch {} }

Step 'Choosing the best model for this machine'
Info ('{0,-3} {1,-18} {2,-6} {3,-24} {4}' -f '#', 'Model', 'GB', 'Fit', 'Notes')
$RecIdx = -1; $SlowIdx = -1; $FastTopIdx = -1
for ($i = 0; $i -lt $Catalog.Count; $i++) {
    $m = $Catalog[$i]; $f = Get-Fit $m
    if ($RecIdx -lt 0 -and ($f -eq 'fast' -or $f -eq 'ok')) { $RecIdx = $i }
    if ($SlowIdx -lt 0 -and $f -eq 'slow') { $SlowIdx = $i }
    if ($FastTopIdx -lt 0 -and $i -lt 6 -and $f -eq 'fast') { $FastTopIdx = $i }
    Write-Host ('    {0,-3} {1,-18} {2,-6} ' -f "$($i+1))", $m.Tag, $m.Size) -NoNewline
    Write-Host ('{0,-24} ' -f $FitText[$f]) -ForegroundColor $FitColor[$f] -NoNewline
    Write-Host $m.Desc
}
# Speed first: a strong model that fits fully in VRAM beats a bigger one split onto the CPU.
if ($FastTopIdx -ge 0) { $RecIdx = $FastTopIdx }
if ($RecIdx -lt 0) { $RecIdx = $SlowIdx }

$ModelCtx = 32768
if ($Model) {
    $ModelTag = $Model
    $hit = $Catalog | Where-Object { $_.Tag -eq $Model } | Select-Object -First 1
    if ($hit) { $ModelCtx = Get-Ctx $hit (Get-Fit $hit) }
    Info "Model from -Model: $ModelTag"
} else {
    if ($RecIdx -lt 0) {
        Warn 'This machine is below the minimum for local agentic coding (about 12 GB RAM).'
        Warn 'You can still try the smallest model, but expect poor results.'
        $RecIdx = $Catalog.Count - 1
    }
    Write-Host ''
    Write-Host "    Recommended: $($Catalog[$RecIdx].Tag)" -ForegroundColor White
    $defPick = "$($RecIdx + 1)"
    if ($last.model) {
        $defPick = $last.model
        for ($i = 0; $i -lt $Catalog.Count; $i++) { if ($Catalog[$i].Tag -eq $last.model) { $defPick = "$($i + 1)" } }
        Info "Last time: $($last.model) (Enter keeps it, nothing new to download)"
    }
    $pick = Ask "Press Enter to accept, or type a number 1-$($Catalog.Count) or any Ollama tag" $defPick
    $n = 0
    if ([int]::TryParse($pick, [ref]$n) -and $n -ge 1 -and $n -le $Catalog.Count) {
        $m = $Catalog[$n - 1]; $f = Get-Fit $m
        $ModelTag = $m.Tag; $ModelCtx = Get-Ctx $m $f
        if ($f -eq 'no' -or $f -eq 'disk') { Warn 'That model probably does not fit; it may fail to load or be very slow.' }
    } else {
        $ModelTag = $pick
    }
}
# Thinking mode of a model (unknown tags: try to switch it off)
function Get-Think([string]$Tag) {
    $h = $Catalog | Where-Object { $_.Tag -eq $Tag } | Select-Object -First 1
    if ($h) { return $h.Think } else { return 'off' }
}
# Weak machine: small model or short context. Claude Code's own prompt is large, OpenCode's is lighter.
function Get-Weak { return ($ModelCtx -lt 65536) -or ($ModelTag -like 'granite4:*') -or ($ModelTag -eq 'qwen3.5:9b') }
$ModelThink = Get-Think $ModelTag
# Granite 4 "-h" models are hybrid (Mamba): their context costs little memory, so give BMAD 64k.
if ($ModelTag -like 'granite4:*-h') { $ModelCtx = 65536 }
$Weak = Get-Weak
Ok "Model: $ModelTag  (context $ModelCtx tokens, thinking: $ModelThink, served as '$ModelAlias')"
if ($Weak) { Warn 'Weak-machine mode: use OpenCode and a light workflow like BMAD''s /bmad-build (Claude Code wants 64k+ context).' }

if ($DryRun) { Info 'Dry run: nothing was installed.'; exit 0 }

# ================================================================ questions ===
Step 'A few questions (Enter = default)'

if (-not $Agent) {
    Info 'Coding agent: 1) Claude Code   2) OpenCode   3) both'
    $defAgent = '3'; if ($Weak) { $defAgent = '2' }
    switch ($last.agent) { 'claude' { $defAgent = '1' } 'opencode' { $defAgent = '2' } 'both' { $defAgent = '3' } }
    switch (Ask 'Choose' $defAgent) { '1' { $Agent = 'claude' } '2' { $Agent = 'opencode' } default { $Agent = 'both' } }
}
if (@('claude', 'opencode', 'both') -notcontains $Agent) { Die '-Agent must be claude, opencode or both' }
$UseClaude = $Agent -ne 'opencode'
$UseOc     = $Agent -ne 'claude'

# Defaults are the lightest: caveman cuts output tokens (the slow part on a local model),
# BMAD runs step by step (GSD's parallel subagents queue up on Ollama's single slot).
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

$ClaudeDefaultLocal = $false
$InstallVsExt = $false
if ($UseClaude) {
    Info "Claude Code: 'claude-local' always uses the local model; plain 'claude' keeps your Anthropic login."
    $ClaudeDefaultLocal = AskYN "Make the local model the default for plain 'claude' and the VS Code extension too?" $false
    if (Have 'code') { $InstallVsExt = AskYN 'Install the Claude Code extension in VS Code?' $true }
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
    while ($true) {
        $p = Ask 'Project folder to set up now (Enter = done)' ''
        if (-not $p) { break }
        $p = $p.Trim('"')
        if (Test-Path -LiteralPath $p -PathType Container) { $Projects.Add((Resolve-Path -LiteralPath $p).Path) }
        else { Warn "Not a folder: $p" }
    }
}

# ============================================================ prerequisites ===
Step 'Prerequisites (winget)'
if (-not (Have 'winget')) { Die "winget not found. Install 'App Installer' from the Microsoft Store, then run again." }
Update-SessionPath
Add-UserPath $BinDir

if (-not (Have 'git')) { Install-Winget 'Git.Git' 'Git for Windows' | Out-Null }
if (Have 'git') { Ok "Git $((& git --version) -replace 'git version ','')" } else { Die 'Git install failed. Claude Code on Windows needs Git for Windows.' }

function Get-NodeMajor { if (Have 'node') { return [int](((& node -v) -replace '^v', '') -split '\.')[0] } return 0 }
$NodeMin = 22; if ($UseGsd) { $NodeMin = 24 }   # GSD needs Node 24+
if ((Get-NodeMajor) -lt $NodeMin) {
    if (Have 'node') { RunLive 'winget' @('upgrade', '--id', 'OpenJS.NodeJS.LTS', '-e', '--silent', '--accept-source-agreements', '--accept-package-agreements') | Out-Null; Update-SessionPath }
    if ((Get-NodeMajor) -lt $NodeMin) { Install-Winget 'OpenJS.NodeJS.LTS' 'Node.js LTS' | Out-Null }
}
if ((Get-NodeMajor) -lt $NodeMin) { Die "Node.js $NodeMin+ is needed ($WfName, review-report). Install Node.js LTS and run again." }
Ok "Node.js $(& node -v)"

# ================================================================== Ollama ===
Step 'Ollama'
if (-not (Have 'ollama')) { Install-Winget 'Ollama.Ollama' 'Ollama' | Out-Null }
if (-not (Have 'ollama')) { Die 'Ollama install failed.' }
function Get-OllamaVer { "$(([regex]'\d+\.\d+\.\d+').Matches((& ollama --version 2>&1) -join ' ') | Select-Object -Last 1)" }
Ok "Ollama $(Get-OllamaVer)"

# Speed tuning: flash attention + 8-bit KV cache (half the context memory), keep the model
# loaded between requests (no reload pauses), one request slot (all memory for one context).
# No timeouts: model loads may take as long as needed, the model never unloads by itself.
$tuning = @(@('OLLAMA_FLASH_ATTENTION', '1'), @('OLLAMA_KV_CACHE_TYPE', 'q8_0'), @('OLLAMA_KEEP_ALIVE', '-1'),
            @('OLLAMA_LOAD_TIMEOUT', '0'), @('OLLAMA_NUM_PARALLEL', '1'), @('OLLAMA_MAX_LOADED_MODELS', '1'))
$tuningChanged = $false
foreach ($kv in $tuning) {
    if ([Environment]::GetEnvironmentVariable($kv[0], 'User') -ne $kv[1]) { $tuningChanged = $true }
    [Environment]::SetEnvironmentVariable($kv[0], $kv[1], 'User')
    Set-Item -Path "Env:$($kv[0])" -Value $kv[1]
}
function Test-Ollama { try { Invoke-RestMethod -Uri "$OllamaUrl/api/version" -TimeoutSec 2 | Out-Null; return $true } catch { return $false } }
# Same settings and running: no restart (a restart unloads the model).
if ($tuningChanged -or -not (Test-Ollama)) {
    Get-Process -Name 'ollama app', 'ollama' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    $app = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama app.exe'
    if (Test-Path $app) { Start-Process -FilePath $app } else { Start-Process -FilePath 'ollama' -ArgumentList 'serve' -WindowStyle Hidden }
}
# Wait as long as needed (no time limit). If the tray app does not bring the server up in 60 s, start it directly once.
$waited = 0; $kicked = $false
while (-not (Test-Ollama)) {
    Start-Sleep -Seconds 1; $waited++
    if ($waited -eq 60 -and -not $kicked) { Start-Process -FilePath 'ollama' -ArgumentList 'serve' -WindowStyle Hidden; $kicked = $true }
    if ($waited % 30 -eq 0) { Info "Still waiting for Ollama ($waited s, no time limit; Ctrl+C to stop)..." }
}
Ok 'Ollama server running (speed settings, no load timeout, model stays loaded)'

# =================================================================== model ===
function Install-Model {
    Step "Downloading $ModelTag (this can take a while)"
    # Qwen4 needs Ollama 0.40.21+. The upgrade may stop the server, so start it again and wait.
    if ($ModelTag -like '*qwen4*' -and (Get-OllamaVer) -and [version](Get-OllamaVer) -lt [version]'0.40.21') {
        Install-Winget 'Ollama.Ollama' 'Ollama 0.40.21+ (needed by Qwen4)' 'upgrade' | Out-Null
        if (-not (Test-Ollama)) { Start-Process -FilePath 'ollama' -ArgumentList 'serve' -WindowStyle Hidden }
        while (-not (Test-Ollama)) { Start-Sleep -Seconds 1 }
    }
    if ((RunLive 'ollama' @('pull', $ModelTag)) -ne 0) { Die "Could not pull $ModelTag" }
    $mf = Join-Path $env:TEMP 'local-coder.Modelfile'
    # A Hugging Face Qwen4 GGUF brings no tool format Ollama knows; use Ollama's own, like the official qwen4 tags.
    $fmt = if ($ModelTag -like 'hf.co/*qwen4*') { "RENDERER qwen4`nPARSER qwen4`n" } else { '' }
    # Qwen4 model card settings for thinking off (tool calls held up best with them).
    if ($ModelTag -like '*qwen4*') { $fmt += "PARAMETER temperature 0.7`nPARAMETER top_p 0.8`nPARAMETER top_k 20`nPARAMETER min_p 0`nPARAMETER presence_penalty 1.5`n" }
    Write-Utf8NoBom $mf "FROM $ModelTag`nPARAMETER num_ctx $ModelCtx`n$fmt"
    if ((Run 'ollama' @('create', $ModelAlias, '-f', $mf) -Quiet) -ne 0) { Die "Could not create model alias $ModelAlias" }
    Remove-Item $mf -ErrorAction SilentlyContinue
    Ok "Model ready as '$ModelAlias' (num_ctx $ModelCtx)"
}

$BenchJs = Join-Path $DataDir 'bench.js'
Write-Utf8NoBom $BenchJs @'
// 1) tool call test (BMAD agents need it)  2) generation speed in tokens/second  3) GPU share
const http = require('http');
const e = process.env;
const think = e.THINK === 'off' ? false : (e.THINK === 'low' ? 'low' : undefined);
function parse(res, resolve, reject) {
  let buf = ''; res.setEncoding('utf8');
  res.on('data', c => buf += c);
  res.on('end', () => { try { const j = JSON.parse(buf); j.error ? reject(new Error(j.error)) : resolve(j); } catch (x) { reject(x); } });
}
// Plain http with no timeout at all: slow PCs may need many minutes for the first load.
function chat(body) {
  if (think !== undefined) body.think = think;
  const data = JSON.stringify(Object.assign({ model: e.MODEL_ALIAS, stream: false }, body));
  const u = new URL(e.OLLAMA_URL + '/api/chat');
  return new Promise((resolve, reject) => {
    const req = http.request({ hostname: u.hostname, port: u.port, path: u.pathname, method: 'POST',
      headers: { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data) } }, res => parse(res, resolve, reject));
    req.setTimeout(0);
    req.on('error', reject);
    req.end(data);
  });
}
const get = p => new Promise((resolve, reject) => http.get(e.OLLAMA_URL + p, res => parse(res, resolve, reject)).on('error', reject));
(async () => {
  const tools = [{ type: 'function', function: { name: 'read_file', description: 'Read a text file from the project',
    parameters: { type: 'object', properties: { path: { type: 'string', description: 'file path' } }, required: ['path'] } } }];
  // Best 2 of 3: small quants miss about one call in ten, which should not fail the check.
  let hits = 0;
  for (let i = 0; i < 3 && hits < 2 && i - hits < 2; i++) {
    const t = await chat({ tools, messages: [{ role: 'system', content: 'You are a coding agent. Use the provided tools to read files.' },
      { role: 'user', content: 'Open the file docs/prd.md with the read_file tool.' }], options: { num_predict: 200 } });
    if (t.message && t.message.tool_calls && t.message.tool_calls.length) hits++;
  }
  const toolOk = hits >= 2;
  const g = await chat({ messages: [{ role: 'user', content: 'Explain in about 150 words what a REST API is.' }], options: { num_predict: 220 } });
  const tps = g.eval_duration ? g.eval_count / (g.eval_duration / 1e9) : 0;
  // Prompt reading on an agent-sized prompt (~2k tokens): a short prompt shows a far too low speed.
  // The first line differs on every run, or Ollama reuses the cached prompt of the last run and shows a huge speed.
  const code = `// run ${Date.now()}\n` + Array.from({ length: 100 }, (_, i) => `function step${i}(x) { return x * ${i} + ${i % 7}; }`).join('\n');
  const p = await chat({ messages: [{ role: 'user', content: code + '\nReply with OK.' }], options: { num_predict: 1 } });
  const pps = p.prompt_eval_duration ? p.prompt_eval_count / (p.prompt_eval_duration / 1e9) : 0;
  const thought = !!(g.message && g.message.thinking);
  let out = `TOOLS=${toolOk ? 1 : 0} TPS=${tps.toFixed(1)} PPS=${pps.toFixed(0)} THOUGHT=${thought ? 1 : 0}`;
  // Share of the loaded model in VRAM (100 = all on GPU, 0 = CPU only) and its download size in GB
  const mine = list => (list || []).find(x => x.name === e.MODEL_ALIAS || x.name.startsWith(e.MODEL_ALIAS + ':'));
  const ps = mine((await get('/api/ps').catch(() => ({}))).models);
  if (ps && ps.size) out += ` VRAM_PCT=${Math.round(100 * ps.size_vram / ps.size)}`;
  const tag = mine((await get('/api/tags').catch(() => ({}))).models);
  if (tag && tag.size) out += ` SIZE_GB=${(tag.size / 1e9).toFixed(1)}`;
  console.log(out);
})().catch(err => { console.log('ERROR=' + JSON.stringify(String(err.message || err))); process.exit(0); });
'@
function Num($s) { $x = 0.0; [double]::TryParse([string]$s, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$x) | Out-Null; return $x }
# Returns a hashtable TOOLS TPS PPS THOUGHT VRAM_PCT SIZE_GB, or $null if the test itself failed.
function Invoke-Bench {
    Info 'Testing tool calling and speed (first run loads the model)...'
    $env:OLLAMA_URL = $OllamaUrl; $env:MODEL_ALIAS = $ModelAlias; $env:THINK = $ModelThink
    $out = (& node $BenchJs 2>&1 | Select-Object -Last 1) -as [string]
    Remove-Item Env:OLLAMA_URL, Env:MODEL_ALIAS, Env:THINK -ErrorAction SilentlyContinue
    if (-not $out -or $out -like 'ERROR=*') { Warn "Test failed: $($out -replace '^ERROR=', '')"; return $null }
    $res = @{}
    foreach ($pair in ($out -split ' ')) { $kv = $pair -split '=', 2; if ($kv.Count -eq 2) { $res[$kv[0]] = $kv[1] } }
    return $res
}
# Biggest catalog model that is smaller than CurSize and should run faster, or $null.
# Dense models are slower than MoE ones, so they only count when they fit fully in VRAM and DenseOk
# (the current model is dense itself, or spills onto the CPU).
function Get-NextFaster([double]$CurSize, [bool]$DenseOk) {
    $best = $null
    foreach ($m in $Catalog) {
        if ($m.Size -ge $CurSize) { continue }
        $f = Get-Fit $m
        if (@('fast', 'ok', 'slow') -notcontains $f) { continue }
        if ($m.Kind -eq 'dense' -and ($f -ne 'fast' -or -not $DenseOk)) { continue }
        if ($best -and $best.Size -ge $m.Size) { continue }
        $best = $m
    }
    return $best
}

# Install, test, and while too slow: switch to a faster model with a smaller context.
$oldTag = ''; $bench = $null
while ($true) {
    Install-Model
    if ($oldTag -and $oldTag -ne $ModelTag) {
        if (AskYN "Delete the slow model $oldTag to free disk space?" $true) {
            if ((Run 'ollama' @('rm', $oldTag) -Quiet) -eq 0) { Ok "Deleted $oldTag" } else { Warn "Could not delete $oldTag" }
        }
    }
    $oldTag = ''

    Step "$WfName compatibility and speed check"
    $bench = Invoke-Bench
    if (-not $bench) { break }
    $tps = Num $bench['TPS']; $vram = $bench['VRAM_PCT']
    if ($bench['TOOLS'] -eq '1') { Ok "Tool calling works ($WfName compatible)" }
    else {
        Warn "Model did not call the tool. $WfName workflows will break; pick another model (rerun with -Model)."
        if ($ModelTag -like 'hf.co/*') { Info "Hugging Face GGUFs often lack Ollama's tool format; prefer the model's official Ollama tag." }
    }
    Ok "Speed: $($bench['TPS']) tokens/s output, $($bench['PPS']) tokens/s prompt reading"
    if ($vram) { Info "$vram% of the loaded model is on the GPU" }
    if ($GpuKind -ne 'cpu' -and $vram -eq '0') { Warn "Ollama does not use the GPU (driver problem?). Check $env:LOCALAPPDATA\Ollama\server.log" }
    if ($bench['THOUGHT'] -eq '1') { Warn 'Model still produced thinking text; it will be slower than expected.' }
    if ($tps -ge $MinTps) {
        if ($tps -lt 15) { Info 'Usable. A smaller model would feel faster (rerun and pick a lower line).' }
        break
    }

    Warn "Below $MinTps tokens/s: too slow for agent work."
    # Cheapest fix first: a smaller context can pull a model that spills onto the CPU back into VRAM.
    if ($ModelCtx -gt $MinCtx -and $GpuKind -ne 'cpu' -and $vram -and [int]$vram -lt 100) { $newTag = $ModelTag }
    else {
        $curSize = 999.0; if ($bench['SIZE_GB']) { $curSize = Num $bench['SIZE_GB'] }
        $denseOk = $vram -ne '100'
        $cur = $Catalog | Where-Object { $_.Tag -eq $ModelTag } | Select-Object -First 1
        if ($cur) { $curSize = $cur.Size; if ($cur.Kind -eq 'dense') { $denseOk = $true } }
        $next = Get-NextFaster $curSize $denseOk
        if (-not $next) { Warn "No faster model fits this machine; keeping $ModelTag."; break }
        $newTag = $next.Tag
    }
    if (-not (AskYN "Switch to $newTag with context ${MinCtx}?" $true)) { break }
    $oldTag = $ModelTag; $ModelTag = $newTag; $ModelCtx = $MinCtx; $ModelThink = Get-Think $ModelTag
}
$Weak = Get-Weak
Ok "Final model: $ModelTag (context $ModelCtx, thinking: $ModelThink)"
# A model picked on an earlier run stays on disk after a switch; default No, so -Yes never deletes it.
if ($last.model -and $last.model -ne $ModelTag -and (Run 'ollama' @('show', $last.model) -Quiet) -eq 0) {
    if (AskYN "Delete the previous model $($last.model) to free disk space?" $false) {
        if ((Run 'ollama' @('rm', $last.model) -Quiet) -eq 0) { Ok "Deleted $($last.model)" } else { Warn "Could not delete $($last.model)" }
    }
}
Write-Utf8NoBom $choicesFile ([ordered]@{ agent = $Agent.ToLower(); style = $Style; workflow = $Workflow; model = $ModelTag } | ConvertTo-Json)

# ---------------------------------------------------- shared config helper ---
$CfgJs = Join-Path $DataDir 'merge-config.js'
Write-Utf8NoBom $CfgJs @'
// Merges our settings into existing JSON configs (keeps a .bak copy).
const fs = require('fs'), path = require('path'), e = process.env;
function load(f) {
  if (!fs.existsSync(f)) return {};
  const raw = fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, '');
  fs.copyFileSync(f, f + '.bak');
  try { return JSON.parse(raw); } catch (_) {}
  try { return JSON.parse(raw.replace(/^\s*\/\/.*$/gm, '').replace(/,(\s*[}\]])/g, '$1')); }
  catch (_) { console.error('WARN: could not parse ' + f + ' - starting fresh, old file kept as .bak'); return {}; }
}
function save(f, o) { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, JSON.stringify(o, null, 2) + '\n'); }
const ctx = parseInt(e.CTX, 10) || 32768;
if (e.MODE === 'opencode') {
  const c = load(e.CFG_FILE);
  c.$schema = c.$schema || 'https://opencode.ai/config.json';
  c.provider = c.provider || {};
  const p = c.provider.ollama = c.provider.ollama || {};
  p.npm = '@ai-sdk/openai-compatible';
  p.name = p.name || 'Ollama (local)';
  // No timeouts: 2147483647 ms (~24 days) is the largest value timers accept; works in OpenCode V1 and V2
  const NO_TIMEOUT = 2147483647;
  p.options = Object.assign({}, p.options, { baseURL: e.OLLAMA_URL + '/v1', apiKey: 'ollama',
    timeout: NO_TIMEOUT, headerTimeout: NO_TIMEOUT, chunkTimeout: NO_TIMEOUT });
  p.models = p.models || {};
  const mdl = { name: e.MODEL_LABEL, limit: { context: ctx, output: Math.min(32768, Math.floor(ctx / 4)) } };
  // Speed over depth: switch thinking off (Ollama maps reasoning_effort "none" to think=false)
  if (e.THINK === 'off') mdl.options = { reasoningEffort: 'none' };
  if (e.THINK === 'low') mdl.options = { reasoningEffort: 'low' };
  p.models[e.MODEL_ALIAS] = mdl;
  c.model = 'ollama/' + e.MODEL_ALIAS;
  c.small_model = 'ollama/' + e.MODEL_ALIAS;
  // One Ollama slot: a background summary request evicts the prompt cache, and hybrid models (Qwen4) then reread the whole prompt.
  c.compaction = Object.assign({ background: false }, c.compaction);
  // Same reason: the title agent sends its own request to that slot. Off means sessions keep the default title.
  c.agent = c.agent || {};
  c.agent.title = Object.assign({ disable: true }, c.agent.title);
  c.mcp = c.mcp || {};
  const m = { type: 'remote', url: e.C7_URL, enabled: true };
  if (e.C7_KEY) m.headers = { CONTEXT7_API_KEY: e.C7_KEY };
  c.mcp.context7 = m;
  // Permissions in the V1 format (a "permission" object): OpenCode V1 refuses the V2 "permissions" array
  // ("V2 permissions are not supported by OpenCode V1"), while V2 still reads V1 fields. One file fits both.
  // All allowed by default; execute deny switches Code Mode off (local models write Node code there and fail).
  // Last matching rule wins, so the user's own rules go after ours and still win.
  const perm = { '*': 'allow', execute: 'deny' };
  const actionOnly = ['question', 'websearch', 'doom_loop'];  // V1 accepts only a plain effect for these
  const put = (action, resource, effect) => {
    const cur = perm[action];
    if (resource === '*' || actionOnly.includes(action)) {
      if (typeof cur === 'object') cur['*'] = effect; else perm[action] = effect;
      return;
    }
    const o = typeof cur === 'object' ? cur : (cur ? { '*': cur } : {});
    o[resource] = effect; perm[action] = o;
  };
  const oldV1 = typeof c.permission === 'string' ? { '*': c.permission } : (c.permission || {});
  for (const [k, v] of Object.entries(oldV1)) {
    if (typeof v === 'string') put(k, '*', v); else for (const [r, ef] of Object.entries(v || {})) put(k, r, ef);
  }
  // Convert V2 rules (from older versions of this setup or the user) to V1; ours are already in perm.
  const v1Name = { shell: 'bash', subagent: 'task' };
  for (const r of Array.isArray(c.permissions) ? c.permissions : []) {
    if (!r || !r.action || !r.effect) continue;
    const res = r.resource || '*';
    if (res === '*' && ((r.action === '*' && r.effect === 'allow') || (r.action === 'execute' && r.effect === 'deny'))) continue;
    put(v1Name[r.action] || r.action, res, r.effect);
  }
  delete c.permissions;
  c.permission = perm;
  save(e.CFG_FILE, c);
} else if (e.MODE === 'oc-plugin') {
  // V1 "plugin" key: OpenCode V2 reads it too (merged into its "plugins" list). REMOVE=1 takes it out.
  if (!e.REMOVE || fs.existsSync(e.CFG_FILE)) {
    const c = load(e.CFG_FILE);
    c.plugin = (Array.isArray(c.plugin) ? c.plugin : []).filter(x => x !== e.PLUGIN);
    if (!e.REMOVE) c.plugin.push(e.PLUGIN);
    if (!c.plugin.length) delete c.plugin;
    save(e.CFG_FILE, c);
  }
} else if (e.MODE === 'json-defaults') {
  // DEFAULTS (JSON): set only where missing, the user's own values win. OVERRIDE (JSON): always set (ours).
  const c = load(e.CFG_FILE), d = JSON.parse(e.DEFAULTS || '{}');
  for (const k of Object.keys(d)) if (c[k] === undefined) c[k] = d[k];
  Object.assign(c, JSON.parse(e.OVERRIDE || '{}'));
  save(e.CFG_FILE, c);
} else if (e.MODE === 'claude') {
  const c = load(e.CFG_FILE);
  const a = e.MODEL_ALIAS;
  c.env = Object.assign({}, c.env, {
    ANTHROPIC_BASE_URL: e.OLLAMA_URL, ANTHROPIC_AUTH_TOKEN: 'ollama', ANTHROPIC_API_KEY: '',
    ANTHROPIC_MODEL: a, ANTHROPIC_DEFAULT_OPUS_MODEL: a, ANTHROPIC_DEFAULT_SONNET_MODEL: a,
    ANTHROPIC_DEFAULT_HAIKU_MODEL: a, CLAUDE_CODE_SUBAGENT_MODEL: a,
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1', MAX_THINKING_TOKENS: '0',
    CLAUDE_CODE_MAX_CONTEXT_TOKENS: String(ctx),
    // no timeouts (slow local models)
    API_TIMEOUT_MS: '2147483647', CLAUDE_ENABLE_STREAM_WATCHDOG: '0', CLAUDE_STREAM_IDLE_TIMEOUT_MS: '2147483647', CLAUDE_ASYNC_AGENT_STALL_TIMEOUT_MS: '2147483647', BASH_DEFAULT_TIMEOUT_MS: '2147483647', BASH_MAX_TIMEOUT_MS: '2147483647', MCP_TIMEOUT: '2147483647', MCP_TOOL_TIMEOUT: '2147483647', CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT: '0'
  });
  // All permissions by default (same as claude-local's --dangerously-skip-permissions)
  c.permissions = Object.assign({}, c.permissions, { defaultMode: 'bypassPermissions' });
  save(e.CFG_FILE, c);
}
'@

function Invoke-MergeConfig([hashtable]$Vars) {
    foreach ($k in $Vars.Keys) { Set-Item -Path "Env:$k" -Value $Vars[$k] }
    $code = Run 'node' @($CfgJs)
    foreach ($k in $Vars.Keys) { Remove-Item -Path "Env:$k" -ErrorAction SilentlyContinue }
    return $code
}

# ============================================================= Claude Code ===
if ($UseClaude) {
    Step 'Claude Code'
    if (-not (Have 'claude')) {
        Info 'Installing Claude Code (official native installer)'
        # Separate process, so the installer cannot end this script.
        Run 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', 'irm https://claude.ai/install.ps1 | iex') | Out-Null
        Update-SessionPath
    }
    if (-not (Have 'claude')) { Die "Claude Code install failed (expected in $BinDir)." }
    Ok "Claude Code $(& claude --version 2>$null | Select-Object -First 1)"

    $cmd = @"
@echo off
rem Claude Code on the local Ollama model (generated by ai-coding-setup)
setlocal
set "ANTHROPIC_BASE_URL=$OllamaUrl"
set "ANTHROPIC_AUTH_TOKEN=ollama"
set "ANTHROPIC_API_KEY="
set "ANTHROPIC_MODEL=$ModelAlias"
set "ANTHROPIC_DEFAULT_OPUS_MODEL=$ModelAlias"
set "ANTHROPIC_DEFAULT_SONNET_MODEL=$ModelAlias"
set "ANTHROPIC_DEFAULT_HAIKU_MODEL=$ModelAlias"
set "CLAUDE_CODE_SUBAGENT_MODEL=$ModelAlias"
set "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1"
set "MAX_THINKING_TOKENS=0"
set "CLAUDE_CODE_MAX_CONTEXT_TOKENS=$ModelCtx"
rem no timeouts (slow local models)
set "API_TIMEOUT_MS=2147483647"
set "CLAUDE_ENABLE_STREAM_WATCHDOG=0"
set "CLAUDE_STREAM_IDLE_TIMEOUT_MS=2147483647"
set "CLAUDE_ASYNC_AGENT_STALL_TIMEOUT_MS=2147483647"
set "BASH_DEFAULT_TIMEOUT_MS=2147483647"
set "BASH_MAX_TIMEOUT_MS=2147483647"
set "MCP_TIMEOUT=2147483647"
set "MCP_TOOL_TIMEOUT=2147483647"
set "CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT=0"
rem all permissions by default (no prompts)
claude --dangerously-skip-permissions %*
"@
    Write-Utf8NoBom (Join-Path $BinDir 'claude-local.cmd') ($cmd -replace "`r?`n", "`r`n")
    Ok 'Launcher created: claude-local (all permissions, no prompts)'

    if ($ClaudeDefaultLocal) {
        Invoke-MergeConfig @{ MODE = 'claude'; CFG_FILE = $ClaudeSettings; OLLAMA_URL = $OllamaUrl; MODEL_ALIAS = $ModelAlias; CTX = "$ModelCtx" } | Out-Null
        Ok "Local model set as default in $ClaudeSettings (backup: settings.json.bak)"
    }

    Run 'claude' @('mcp', 'remove', '--scope', 'user', 'context7') -Quiet | Out-Null
    $mcpArgs = @('mcp', 'add', '--scope', 'user', '--transport', 'http')
    if ($Context7Key) { $mcpArgs += @('--header', "CONTEXT7_API_KEY: $Context7Key") }
    $mcpArgs += @('context7', $Context7Url)
    if ((Run 'claude' $mcpArgs -Quiet) -eq 0) { Ok 'Context7 MCP added (user scope)' } else { Warn 'Could not add Context7 to Claude Code.' }

    if ($InstallVsExt) {
        if ((Run 'code' @('--install-extension', 'anthropic.claude-code', '--force') -Quiet) -eq 0) { Ok 'VS Code extension: anthropic.claude-code' }
        else { Warn 'VS Code extension install failed.' }
    }
}

# ================================================================ OpenCode ===
function Test-OcV2 { (Have 'opencode') -and ((& opencode --version 2>$null | Select-Object -First 1) -match '^(opencode )?v?2\.') }
if ($UseOc) {
    Step 'OpenCode'
    # V2 lives in @opencode/cli (opencode-ai is legacy V1); pinned to the major so a V3 cannot break the setup.
    # Runs, not just exists: npm 12+ skips install scripts by default (its postinstall fetches the binary),
    # which leaves a dead 'opencode' shim. Older npm ignores --allow-scripts with a warning.
    if (-not (Test-OcV2)) {
        Run 'npm.cmd' @('uninstall', '-g', 'opencode-ai') -Quiet | Out-Null   # V1 and V2 both own 'opencode'
        Run 'npm.cmd' @('install', '-g', '--allow-scripts=@opencode/cli', '@opencode/cli@2') -Quiet | Out-Null; Update-SessionPath
    }
    if (-not (Test-OcV2)) { Die "OpenCode 2 install failed. 'opencode' is $((Get-Command opencode -ErrorAction SilentlyContinue).Source): $(& opencode --version 2>&1 | Select-Object -First 1). Remove an older OpenCode, or put npm's global folder first on PATH." }
    Ok "OpenCode $((& opencode --version 2>$null | Select-Object -First 1) -replace '^opencode ', '')"
    Invoke-MergeConfig @{ MODE = 'opencode'; CFG_FILE = $OcConfig; OLLAMA_URL = $OllamaUrl; MODEL_ALIAS = $ModelAlias;
        MODEL_LABEL = "$ModelTag (local)"; CTX = "$ModelCtx"; THINK = $ModelThink; C7_URL = $Context7Url; C7_KEY = $Context7Key } | Out-Null
    Ok "Configured $OcConfig (Ollama provider, default model, Context7, all permissions, Code Mode off)"
}

# ============================================================= agent style ===
function Install-ClaudePlugin([string]$Repo, [string]$Market, [string]$Name) {
    Run 'claude' @('plugin', 'marketplace', 'add', $Repo) -Quiet | Out-Null
    $id = "$Name@$Market"
    $c = Run 'claude' @('plugin', 'install', '--yes', $id) -Quiet
    if ($c -ne 0) { $c = Run 'claude' @('plugin', 'install', $id) -Quiet }
    if ($c -eq 0) { Ok "Claude Code plugin: $Name" }
    else { Warn "$Name plugin install failed. In Claude Code run: /plugin marketplace add $Repo" }
}
# Remove style plugins an earlier run installed that are no longer picked.
# Only what this setup installed (listed in style.txt); plugins you added yourself stay.
$styleState = Join-Path $DataDir 'style.txt'
$styleWant = @()
foreach ($st in @('caveman', 'ponytail')) {
    if (@($st, 'both') -notcontains $Style) { continue }
    if ($UseClaude) { $styleWant += "claude:$st" }
    if ($UseOc)     { $styleWant += "oc:$st" }
}
$styleOld = @()
if (Test-Path -LiteralPath $styleState) { $styleOld = @((Get-Content -LiteralPath $styleState -Raw) -split '\s+' | Where-Object { $_ }) }
foreach ($e in $styleOld) {
    if ($styleWant -contains $e) { continue }
    Info "Removing $e (no longer picked)"
    if ($e -like 'claude:*') {
        $n = $e.Substring(7)
        if (-not (Have 'claude') -or (Run 'claude' @('plugin', 'uninstall', "$n@$n") -Quiet) -ne 0) { Warn "Could not remove the $n Claude Code plugin." }
    } elseif ($e -eq 'oc:ponytail') {
        if ((Invoke-MergeConfig @{ MODE = 'oc-plugin'; REMOVE = '1'; CFG_FILE = $OcConfig; PLUGIN = '@dietrichgebert/ponytail' }) -ne 0) { Warn "Could not remove ponytail from $OcConfig." }
    } elseif ($e -eq 'oc:caveman') {
        # caveman's uninstaller cannot be limited to one agent; a Claude Code caveman still picked is reinstalled below.
        $env:npm_config_allow_git = 'root'
        $c = Run 'npx.cmd' @('-y', "github:JuliusBrussee/caveman#$CavemanRef", '--', '--uninstall', '--non-interactive') -Quiet
        Remove-Item Env:npm_config_allow_git -ErrorAction SilentlyContinue
        if ($c -ne 0) { Warn 'Could not remove caveman. Run: npx -y github:JuliusBrussee/caveman -- --uninstall' }
    }
}
Write-Utf8NoBom $styleState ($styleWant -join ' ')

if ($Style -ne 'none') {
    Step "Agent style: $Style"
    if ($UseCaveman) {
        if ($UseClaude) { Install-ClaudePlugin "JuliusBrussee/caveman#$CavemanRef" 'caveman' 'caveman' }
        if ($UseOc) {
            # Adds a "plugin" entry to opencode.json (backup .bak). npm 12+ needs allow-git for a github: package.
            $env:npm_config_allow_git = 'root'
            $c = Run 'npx.cmd' @('-y', "github:JuliusBrussee/caveman#$CavemanRef", '--', '--only', 'opencode', '--non-interactive') -Quiet
            Remove-Item Env:npm_config_allow_git -ErrorAction SilentlyContinue
            if ($c -eq 0) { Ok 'OpenCode plugin: caveman' } else { Warn 'caveman for OpenCode failed. Run: npx -y github:JuliusBrussee/caveman -- --only opencode' }
        }
    }
    if ($UsePonytail) {
        if ($UseClaude) { Install-ClaudePlugin 'DietrichGebert/ponytail' 'ponytail' 'ponytail' }
        if ($UseOc) {
            if ((Invoke-MergeConfig @{ MODE = 'oc-plugin'; CFG_FILE = $OcConfig; PLUGIN = '@dietrichgebert/ponytail' }) -eq 0) { Ok "OpenCode plugin: ponytail (in $OcConfig)" }
            else { Warn "Could not add ponytail to $OcConfig." }
        }
    }
}

# ============================================ Cartographer + review-report ===
if ($WithExtras) {
    Step 'Cartographer + review-report'
    if (-not (Have 'uv')) { Install-Winget 'astral-sh.uv' 'uv (Python runner for Cartographer)' | Out-Null }
    if (Have 'uv') { Ok "uv $((& uv --version) -replace '^uv ','')" } else { Warn 'uv missing; Cartographer falls back to python + tiktoken.' }

    if ($UseClaude) {
        $plugins = @(
            @{ Repo = 'kingbootoshi/cartographer'; Market = 'cartographer-marketplace'; Name = 'cartographer' },
            @{ Repo = 'Hiveteq/review-report';     Market = 'hiveteq';                  Name = 'review-report' }
        )
        foreach ($pl in $plugins) { Install-ClaudePlugin $pl.Repo $pl.Market $pl.Name }
    }

    if ($UseOc) {
        $src = Join-Path $DataDir 'src'
        New-Item -ItemType Directory -Force -Path $src, $OcSkills | Out-Null
        $repos = @(
            @{ Repo = 'kingbootoshi/cartographer'; Dir = 'cartographer';  Skill = 'plugins\cartographer\skills\cartographer'; Name = 'cartographer' },
            @{ Repo = 'Hiveteq/review-report';     Dir = 'review-report'; Skill = 'skills\review-report';                      Name = 'review-report' }
        )
        foreach ($r in $repos) {
            $d = Join-Path $src $r.Dir
            if (Test-Path (Join-Path $d '.git')) { Run 'git' @('-C', $d, 'pull', '-q', '--ff-only') -Quiet | Out-Null }
            else { Run 'git' @('clone', '-q', '--depth', '1', "https://github.com/$($r.Repo).git", $d) -Quiet | Out-Null }
            $target = Join-Path $OcSkills $r.Name
            if (Test-Path $target) { Remove-Item -Recurse -Force $target }
            Copy-Item -Recurse -Path (Join-Path $d $r.Skill) -Destination $target
        }
        Ok "OpenCode skills copied to $OcSkills"
    }
}

# ================================================================ workflow ===
Step $WfName
if ($UseBmad) {
    $tools = @(); if ($UseClaude) { $tools += 'claude-code' }; if ($UseOc) { $tools += 'opencode' }
    $bmadConf = [ordered]@{ tools = ($tools -join ',') }
    Write-Utf8NoBom (Join-Path $DataDir 'bmad.json') ($bmadConf | ConvertTo-Json)

    # Pinned to major 7: v7 dropped v6's flags (--user-name, languages), the agent asks those in 'bmad setup'.
    Write-Utf8NoBom (Join-Path $DataDir 'bmad-init.ps1') @'
# Install or update BMAD Method (method module) in a project. Usage: bmad-init [dir]
param([string]$Dir = (Get-Location).Path)
$conf = Get-Content (Join-Path $env:LOCALAPPDATA 'ai-coding-setup\bmad.json') -Raw | ConvertFrom-Json
$Dir = (Resolve-Path -LiteralPath $Dir).Path
Write-Host "BMAD -> $Dir (tools: $($conf.tools))"
& npx.cmd -y bmad-method@7 install --directory $Dir --modules method --tools $conf.tools --yes
if ($LASTEXITCODE -eq 0) { Write-Host "Done. Start your agent in $Dir and say: bmad setup" }
exit $LASTEXITCODE
'@
}
if ($UseGsd) {
    $flags = @(); if ($UseClaude) { $flags += '--claude' }; if ($UseOc) { $flags += '--opencode' }
    Write-Utf8NoBom (Join-Path $DataDir 'gsd.json') ([ordered]@{ flags = $flags } | ConvertTo-Json)
    # Ollama serves one request at a time: run GSD plans one after another, every agent on the session model,
    # no subagent timeout (GSD default: 5 min). Keys you set yourself are kept. context_window follows the model.
    $gsdHome = $env:GSD_HOME; if (-not $gsdHome) { $gsdHome = $env:USERPROFILE }
    if ((Invoke-MergeConfig @{ MODE = 'json-defaults'; CFG_FILE = (Join-Path $gsdHome '.gsd\defaults.json');
            DEFAULTS = '{"parallelization":false,"model_profile":"inherit","subagent_timeout":2147483647}';
            OVERRIDE = "{`"context_window`":$ModelCtx}" }) -eq 0) {
        Ok "GSD defaults: sequential, local model for all agents, context $ModelCtx, no subagent timeout"
    } else { Warn 'Could not write GSD defaults.' }

    Write-Utf8NoBom (Join-Path $DataDir 'gsd-init.ps1') @'
# Install or update GSD (Get Shit Done) in a project. Usage: gsd-init [dir]
param([string]$Dir = (Get-Location).Path)
$conf = Get-Content (Join-Path $env:LOCALAPPDATA 'ai-coding-setup\gsd.json') -Raw | ConvertFrom-Json
$Dir = (Resolve-Path -LiteralPath $Dir).Path
$flags = @($conf.flags)
Write-Host "GSD -> $Dir ($($flags -join ' '))"
Push-Location -LiteralPath $Dir
& npx.cmd -y '@opengsd/gsd-core@1' @flags --local
$code = $LASTEXITCODE
Pop-Location
if ($code -eq 0) { Write-Host "Done. Start your agent in $Dir and run: /gsd-new-project (new) or /gsd-onboard (existing code)" }
exit $code
'@
}
foreach ($c in $InitCmds) {
    Write-Utf8NoBom (Join-Path $BinDir "$c.cmd") ("@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%LOCALAPPDATA%\ai-coding-setup\$c.ps1`" %*`r`n")
    Ok "Helper created: $c [dir]"
}

foreach ($p in $Projects) {
    foreach ($c in $InitCmds) {
        $n = $c.Replace('-init', '').ToUpper()
        Info "Installing $n into $p"
        if ((Run 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $DataDir "$c.ps1"), $p)) -ne 0) { Warn "$n install failed for $p (see log)." }
    }
}

# ============================================================ verification ===
Step 'Checking the installation'
$script:VerifyFail = 0
function Verify([string]$Label, [scriptblock]$Test) {
    $pass = $false; try { $pass = [bool](& $Test) } catch {}
    if ($pass) { Ok $Label } else { Warn "${Label}: FAILED"; $script:VerifyFail++ }
}
Verify 'git' { Have 'git' }
Verify "Node.js $NodeMin+" { (Get-NodeMajor) -ge $NodeMin }
Verify 'npx' { Have 'npx' }
Verify "Ollama server ($OllamaUrl)" { Test-Ollama }
Verify "Model '$ModelAlias' ($ModelTag)" { (Run 'ollama' @('show', $ModelAlias) -Quiet) -eq 0 }
if ($GpuKind -ne 'cpu') { Verify 'Ollama uses the GPU' { $bench -and [int]$bench['VRAM_PCT'] -gt 0 } }
if ($UseClaude) {
    Verify 'Claude Code' { (Run 'claude' @('--version') -Quiet) -eq 0 }
    Verify 'claude-local launcher' { Test-Path (Join-Path $BinDir 'claude-local.cmd') }
}
if ($UseOc) {
    Verify 'OpenCode 2' { Test-OcV2 }
    # OpenCode V1 and V2 both load the V1 "permission" object; a V2 "permissions" array breaks V1.
    Verify 'OpenCode config (works with V1 and V2)' {
        $c = Get-Content -LiteralPath $OcConfig -Raw | ConvertFrom-Json
        ($null -eq $c.permissions) -and ($c.permission -is [pscustomobject]) -and ($c.model -eq "ollama/$ModelAlias")
    }
}
if ($WithExtras) { Verify 'uv (Cartographer)' { Have 'uv' } }
foreach ($c in $InitCmds) { Verify "$c helper" { Test-Path (Join-Path $BinDir "$c.cmd") } }
function Test-ClaudePlugin([string]$Name) { [bool]((& claude plugin list 2>$null) -match $Name) }
function Test-OcConfig([string]$Text) { (Get-Content -LiteralPath $OcConfig -Raw).Contains($Text) }
if ($UseCaveman) {
    if ($UseClaude) { Verify 'caveman (Claude Code plugin)' { Test-ClaudePlugin 'caveman' } }
    if ($UseOc)     { Verify 'caveman (OpenCode plugin)' { Test-OcConfig 'caveman' } }
}
if ($UsePonytail) {
    if ($UseClaude) { Verify 'ponytail (Claude Code plugin)' { Test-ClaudePlugin 'ponytail' } }
    if ($UseOc)     { Verify 'ponytail (OpenCode plugin)' { Test-OcConfig '@dietrichgebert/ponytail' } }
}
if ($script:VerifyFail -eq 0) { Ok 'All checks passed' } else { Warn "$($script:VerifyFail) check(s) failed, see above and the log: $LogFile" }

# ================================================================= summary ===
Step 'Done'
Info "Model      : $ModelTag -> '$ModelAlias' (context $ModelCtx)"
if ($UseClaude) { Info "Claude Code: run 'claude-local' in a project folder (VS Code terminal works too)" }
if ($UseOc)     { Info "OpenCode   : run 'opencode' in a project folder" }
Info "Style      : $Style"
if ($UseBmad) {
    Info "BMAD       : 'bmad-init' in a project folder, then say 'bmad setup' to the agent"
    if ($Weak) { Info 'Weak PC    : prefer OpenCode; in BMAD use /bmad-build for small changes only.' }
    Info 'Tips       : small changes: /bmad-build <what to change>; one fresh chat per story, keep stories small.'
}
if ($UseGsd) {
    Info "GSD        : 'gsd-init' in a project folder, then run /gsd-new-project (or /gsd-onboard)"
    if ($Weak) { Info 'Weak PC    : prefer OpenCode and keep GSD phases small.' }
    Info 'Tips       : one fresh chat per phase, keep phases small.'
}
Info '             For big cross-file changes a cloud model still does better.'
if ($RamGB -ge 30) { Info 'colibri    : (huge MoE models from disk) needs WSL2 on Windows; run setup.sh inside WSL for it.' }
Info 'Open a NEW terminal / restart VS Code so PATH changes apply.'
Info "Log: $LogFile"
try { Stop-Transcript | Out-Null } catch {}
