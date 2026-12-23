param(
    [string]$ProjectRoot = (Split-Path -Parent $PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "simulate_state_machine.ps1")

$outputDir = Join-Path $ProjectRoot "output"
if (-not (Test-Path -LiteralPath $outputDir)) {
    New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
}

$logLines = New-Object System.Collections.Generic.List[string]
$results = New-Object System.Collections.Generic.List[object]

$logLines.Add("SWYNEX Task 2 — State Machine & Safe Stop Validation Log")
$logLines.Add("Run Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$logLines.Add("================================================================")

# T01: Normal input (practice-data.csv)
$t01Input = Join-Path $ProjectRoot "data\raw\practice-data.csv"
$r01 = Invoke-StateMachineSimulation -CsvPath $t01Input
$t01Pass = ($r01.Status -eq "PASS" -and $r01.ErrorType -eq "NONE" -and @($r01.StationSummaries | Where-Object { $_.final_state -ne "SHUTDOWN" }).Count -eq 0)
$t01Observed = "Status=$($r01.Status); ErrorType=$($r01.ErrorType); Transitions=$($r01.Transitions.Count); $($r01.Message)"
$results.Add([PSCustomObject]@{
    test_id   = "T01"
    test_case = "Normal input (data/raw/practice-data.csv)"
    expected  = "All 24 jobs complete without constraint violations; all 5 stations reach SHUTDOWN with 0 SAFE_STOP events."
    observed  = $t01Observed
    pass_fail = if ($t01Pass) { "PASS" } else { "FAIL" }
    evidence  = "output/state-transition-log.csv; output/station-state-summary.csv; output/validation-log.txt"
})
$logLines.Add("[T01] $(if ($t01Pass) { 'PASS' } else { 'FAIL' }) | $t01Observed")

# T02: Missing or empty input (test-missing-empty.csv)
$t02Input = Join-Path $ProjectRoot "data\synthetic\test-missing-empty.csv"
$r02 = Invoke-StateMachineSimulation -CsvPath $t02Input
$t02Pass = ($r02.Status -eq "SAFE_STOP" -and $r02.ErrorType -eq "INPUT_VALIDATION_ERROR")
$t02Observed = "Status=$($r02.Status); ErrorType=$($r02.ErrorType); $($r02.Message)"
$results.Add([PSCustomObject]@{
    test_id   = "T02"
    test_case = "Missing or empty input (data/synthetic/test-missing-empty.csv)"
    expected  = "Reject missing arrival_min without silent imputation; transition INIT -> SAFE_STOP with INPUT_VALIDATION_ERROR."
    observed  = $t02Observed
    pass_fail = if ($t02Pass) { "PASS" } else { "FAIL" }
    evidence  = "data/synthetic/test-missing-empty.csv; output/validation-log.txt"
})
$logLines.Add("[T02] $(if ($t02Pass) { 'PASS' } else { 'FAIL' }) | $t02Observed")

# T03: Constraint violation (test-constraint-violation.csv)
$t03Input = Join-Path $ProjectRoot "data\synthetic\test-constraint-violation.csv"
$r03 = Invoke-StateMachineSimulation -CsvPath $t03Input
$t03Pass = ($r03.Status -eq "SAFE_STOP" -and $r03.ErrorType -eq "CONSTRAINT_VIOLATION" -and $r03.Violations.Count -ge 2)
$t03Observed = "Status=$($r03.Status); ErrorType=$($r03.ErrorType); $($r03.Message)"
$results.Add([PSCustomObject]@{
    test_id   = "T03"
    test_case = "Constraint violation (data/synthetic/test-constraint-violation.csv)"
    expected  = "Detect process_min > 15 (MAX_PROCESS_EXCEEDED) and queue_depth > 2 (QUEUE_OVERFLOW); latch SAFE_STOP."
    observed  = $t03Observed
    pass_fail = if ($t03Pass) { "PASS" } else { "FAIL" }
    evidence  = "data/synthetic/test-constraint-violation.csv; output/validation-log.txt"
})
$logLines.Add("[T03] $(if ($t03Pass) { 'PASS' } else { 'FAIL' }) | $t03Observed")

# T04: Shift-window overrun safe stop (test-shift-overrun.csv)
$t04Input = Join-Path $ProjectRoot "data\synthetic\test-shift-overrun.csv"
$r04 = Invoke-StateMachineSimulation -CsvPath $t04Input
$t04Pass = ($r04.Status -eq "SAFE_STOP" -and $r04.ErrorType -eq "CONSTRAINT_VIOLATION" -and ($r04.Message -match "SHIFT_WINDOW_EXCEEDED"))
$t04Observed = "Status=$($r04.Status); ErrorType=$($r04.ErrorType); $($r04.Message)"
$results.Add([PSCustomObject]@{
    test_id   = "T04"
    test_case = "Shift-window overrun safe stop (data/synthetic/test-shift-overrun.csv)"
    expected  = "Detect finish_min (78) > shift_window_min (75); latch SAFE_STOP (SHIFT_WINDOW_EXCEEDED) before dispatch."
    observed  = $t04Observed
    pass_fail = if ($t04Pass) { "PASS" } else { "FAIL" }
    evidence  = "data/synthetic/test-shift-overrun.csv; output/validation-log.txt"
})
$logLines.Add("[T04] $(if ($t04Pass) { 'PASS' } else { 'FAIL' }) | $t04Observed")

$results | Export-Csv -LiteralPath (Join-Path $outputDir "validation-results.csv") -NoTypeInformation -Encoding UTF8
$logLines | Set-Content -LiteralPath (Join-Path $outputDir "validation-log.txt") -Encoding UTF8

$results | Format-Table -AutoSize
