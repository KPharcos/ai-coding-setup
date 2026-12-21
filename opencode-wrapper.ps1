# ai-coding-setup wrapper
# Runs OpenCode (@OPENCODE@) with llama-swap (on-demand local models) while any opencode session is open.
# A model starts on its first request; when the last session exits, the running model and llama-swap stop.
# setup.ps1 copies this file to %LOCALAPPDATA%\ai-coding-setup; %USERPROFILE%\.local\bin\opencode.cmd runs it.
$url = 'http://127.0.0.1:8090'
function Test-Swap { try { Invoke-WebRequest "$url/health" -UseBasicParsing -TimeoutSec 2 | Out-Null; $true } catch { $false } }
# One gate for every wrapper, held while starting and while stopping (not while OpenCode runs): a session started during
# another's unload waits, then finds llama-swap gone and starts a fresh one, instead of using one about to be stopped.
$gate = New-Object Threading.Mutex($false, 'ai-coding-setup-llama-swap')
function Enter-Gate { try { [void]$gate.WaitOne() } catch [Threading.AbandonedMutexException] {} }   # a killed wrapper's gate passes to the waiter
Enter-Gate
if (-not (Test-Swap)) {
    Start-Process -FilePath '@LLAMA_SWAP@' -ArgumentList @('-config', '"@CONFIG@"', '-listen', '127.0.0.1:8090') -WindowStyle Hidden
    for ($i = 0; $i -lt 50 -and -not (Test-Swap); $i++) { Start-Sleep -Milliseconds 100 }
}
$gate.ReleaseMutex()
& '@OPENCODE@' @args
$code = $LASTEXITCODE
Enter-Gate
# Last session out (no other wrapper running): stop the model (runs Strata's cmdStop) and llama-swap.
$others = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*opencode-wrapper.ps1*' })
if ($others.Count -eq 0) {
    try { Invoke-WebRequest "$url/api/models/unload" -Method Post -UseBasicParsing -TimeoutSec 90 | Out-Null } catch {}
    Stop-Process -Name llama-swap -Force -ErrorAction SilentlyContinue
    Wait-Process -Name llama-swap -Timeout 5 -ErrorAction SilentlyContinue   # gone before a new session checks /health
}
$gate.ReleaseMutex()
exit $code
