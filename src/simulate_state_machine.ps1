param(
    [string]$InputPath = (Join-Path (Split-Path -Parent $PSScriptRoot) "data\raw\practice-data.csv"),
    [string]$OutputDir = (Join-Path (Split-Path -Parent $PSScriptRoot) "output"),
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Get-PriorityRank {
    param([string]$Priority)
    switch ($Priority.ToLowerInvariant()) {
        "high"   { return 1 }
        "medium" { return 2 }
        "low"    { return 3 }
        default  { return 99 }
    }
}

function Get-StationRole {
    param([string]$Station)
    switch ($Station) {
        "Station 1" { return "Receiving & Inspection" }
        "Station 2" { return "Sorting & Putaway" }
        "Station 3" { return "Order Picking" }
        "Station 4" { return "Packing & Labeling" }
        "Station 5" { return "Staging & Dispatch" }
        default     { return "Simulated Auxiliary Station" }
    }
}

function Get-StateMachineSpec {
    return @(
        [PSCustomObject]@{ transition_id = "TR-01"; from_state = "INIT";       event = "SCHEMA_VALID";          guard_condition = "All required fields present and typed; constraints loaded"; to_state = "IDLE";       action = "Initialize station controller";                   is_safe_stop = "NO" },
        [PSCustomObject]@{ transition_id = "TR-02"; from_state = "INIT";       event = "INPUT_VALIDATION_ERROR";guard_condition = "Missing, empty, or malformed input field";                to_state = "SAFE_STOP";  action = "Halt dispatch; log schema fault (no imputation)"; is_safe_stop = "YES" },
        [PSCustomObject]@{ transition_id = "TR-03"; from_state = "IDLE";       event = "JOB_ARRIVAL";           guard_condition = "process_min <= 15 AND arrival_min + process_min <= 75";   to_state = "PROCESSING"; action = "Start job immediately (wait_min = 0)";            is_safe_stop = "NO" },
        [PSCustomObject]@{ transition_id = "TR-04"; from_state = "IDLE";       event = "CONSTRAINT_VIOLATION";  guard_condition = "process_min > 15 OR arrival_min + process_min > 75";      to_state = "SAFE_STOP";  action = "Latch safe stop; reject job dispatch";            is_safe_stop = "YES" },
        [PSCustomObject]@{ transition_id = "TR-05"; from_state = "PROCESSING"; event = "JOB_ARRIVAL";           guard_condition = "queue_depth + 1 <= max_queue_length (2)";                 to_state = "QUEUED";     action = "Buffer job in priority queue (high>med>low, FIFO)";is_safe_stop = "NO" },
        [PSCustomObject]@{ transition_id = "TR-06"; from_state = "PROCESSING"; event = "QUEUE_OVERFLOW";        guard_condition = "queue_depth + 1 > max_queue_length (2)";                  to_state = "SAFE_STOP";  action = "Latch safe stop; halt station intake";            is_safe_stop = "YES" },
        [PSCustomObject]@{ transition_id = "TR-07"; from_state = "PROCESSING"; event = "JOB_COMPLETE";          guard_condition = "finish_min <= shift_window_min (75)";                     to_state = "COMPLETED";  action = "Release server and record completion";            is_safe_stop = "NO" },
        [PSCustomObject]@{ transition_id = "TR-08"; from_state = "COMPLETED";  event = "DISPATCH_NEXT";         guard_condition = "queue_depth > 0 AND wait_min <= 10 AND process_min <= 15 AND finish_min <= 75"; to_state = "PROCESSING"; action = "Dequeue highest-priority job and start"; is_safe_stop = "NO" },
        [PSCustomObject]@{ transition_id = "TR-09"; from_state = "COMPLETED";  event = "CONSTRAINT_VIOLATION";  guard_condition = "wait_min > 10 OR process_min > 15 OR finish_min > 75";    to_state = "SAFE_STOP";  action = "Latch safe stop; halt queued dispatch";           is_safe_stop = "YES" },
        [PSCustomObject]@{ transition_id = "TR-10"; from_state = "COMPLETED";  event = "QUEUE_EMPTY";           guard_condition = "queue_depth == 0";                                        to_state = "IDLE";       action = "Return station to ready idle state";              is_safe_stop = "NO" },
        [PSCustomObject]@{ transition_id = "TR-11"; from_state = "IDLE";       event = "SHIFT_END";             guard_condition = "All jobs drained AND no active SAFE_STOP";                to_state = "SHUTDOWN";   action = "Clean end-of-shift shutdown";                     is_safe_stop = "NO" },
        [PSCustomObject]@{ transition_id = "TR-12"; from_state = "SAFE_STOP";  event = "OPERATOR_RESET";        guard_condition = "Fault cleared and verified by operator";                  to_state = "INIT";       action = "Clear latch and re-initialize controller";        is_safe_stop = "NO" }
    )
}

function Invoke-StateMachineSimulation {
    param(
        [Parameter(Mandatory = $true)][string]$CsvPath,
        [int]$MaxQueueLength = 2,
        [int]$MaxWaitMin = 10,
        [int]$MaxProcessMin = 15,
        [int]$ShiftWindowMin = 75
    )

    $spec = Get-StateMachineSpec
    $transitions = New-Object System.Collections.Generic.List[object]
    $stationSummaries = New-Object System.Collections.Generic.List[object]
    $stepCounter = 0

    if (-not (Test-Path -LiteralPath $CsvPath)) {
        $stepCounter++
        $transitions.Add([PSCustomObject]@{
            step_id = $stepCounter; time_min = 0; station = "CONTROLLER"; job_id = "NONE";
            from_state = "INIT"; event = "INPUT_VALIDATION_ERROR"; to_state = "SAFE_STOP";
            queue_depth = 0; wait_min = 0; safe_stop_reason = "Input file not found: $CsvPath"
        })
        return [PSCustomObject]@{
            Status = "SAFE_STOP"; ErrorType = "INPUT_VALIDATION_ERROR";
            Message = "Input file not found: $CsvPath";
            Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
            Violations = @("Input file not found: $CsvPath")
        }
    }

    $rawRows = @(Import-Csv -LiteralPath $CsvPath)
    if ($rawRows.Count -eq 0) {
        $stepCounter++
        $transitions.Add([PSCustomObject]@{
            step_id = $stepCounter; time_min = 0; station = "CONTROLLER"; job_id = "NONE";
            from_state = "INIT"; event = "INPUT_VALIDATION_ERROR"; to_state = "SAFE_STOP";
            queue_depth = 0; wait_min = 0; safe_stop_reason = "Input CSV contains 0 data rows."
        })
        return [PSCustomObject]@{
            Status = "SAFE_STOP"; ErrorType = "INPUT_VALIDATION_ERROR";
            Message = "Input CSV contains 0 data rows.";
            Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
            Violations = @("Input CSV contains 0 data rows.")
        }
    }

    $requiredCols = @("job_id", "station", "arrival_min", "process_min", "priority")
    $actualCols = $rawRows[0].PSObject.Properties.Name
    foreach ($col in $requiredCols) {
        if ($actualCols -notcontains $col) {
            $stepCounter++
            $msg = "Missing required column '$col'."
            $transitions.Add([PSCustomObject]@{
                step_id = $stepCounter; time_min = 0; station = "CONTROLLER"; job_id = "NONE";
                from_state = "INIT"; event = "INPUT_VALIDATION_ERROR"; to_state = "SAFE_STOP";
                queue_depth = 0; wait_min = 0; safe_stop_reason = $msg
            })
            return [PSCustomObject]@{
                Status = "SAFE_STOP"; ErrorType = "INPUT_VALIDATION_ERROR"; Message = $msg;
                Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
                Violations = @($msg)
            }
        }
    }

    $jobs = New-Object System.Collections.Generic.List[object]
    $rowNum = 0
    foreach ($r in $rawRows) {
        $rowNum++
        foreach ($col in $requiredCols) {
            $val = $r.$col
            if ([string]::IsNullOrWhiteSpace($val)) {
                $stepCounter++
                $jid = if ([string]::IsNullOrWhiteSpace($r.job_id)) { "ROW-$rowNum" } else { $r.job_id.Trim() }
                $msg = "Row $rowNum ($jid): Missing or empty value for '$col'."
                $transitions.Add([PSCustomObject]@{
                    step_id = $stepCounter; time_min = 0; station = "CONTROLLER"; job_id = $jid;
                    from_state = "INIT"; event = "INPUT_VALIDATION_ERROR"; to_state = "SAFE_STOP";
                    queue_depth = 0; wait_min = 0; safe_stop_reason = $msg
                })
                return [PSCustomObject]@{
                    Status = "SAFE_STOP"; ErrorType = "INPUT_VALIDATION_ERROR"; Message = $msg;
                    Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
                    Violations = @($msg)
                }
            }
        }

        [int]$arr = 0
        [int]$proc = 0
        if (-not [int]::TryParse($r.arrival_min.Trim(), [ref]$arr) -or $arr -lt 0) {
            $stepCounter++
            $msg = "Row $rowNum ($($r.job_id)): Invalid arrival_min '$($r.arrival_min)'."
            $transitions.Add([PSCustomObject]@{
                step_id = $stepCounter; time_min = 0; station = "CONTROLLER"; job_id = $r.job_id.Trim();
                from_state = "INIT"; event = "INPUT_VALIDATION_ERROR"; to_state = "SAFE_STOP";
                queue_depth = 0; wait_min = 0; safe_stop_reason = $msg
            })
            return [PSCustomObject]@{
                Status = "SAFE_STOP"; ErrorType = "INPUT_VALIDATION_ERROR"; Message = $msg;
                Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
                Violations = @($msg)
            }
        }
        if (-not [int]::TryParse($r.process_min.Trim(), [ref]$proc) -or $proc -le 0) {
            $stepCounter++
            $msg = "Row $rowNum ($($r.job_id)): Invalid process_min '$($r.process_min)'."
            $transitions.Add([PSCustomObject]@{
                step_id = $stepCounter; time_min = 0; station = "CONTROLLER"; job_id = $r.job_id.Trim();
                from_state = "INIT"; event = "INPUT_VALIDATION_ERROR"; to_state = "SAFE_STOP";
                queue_depth = 0; wait_min = 0; safe_stop_reason = $msg
            })
            return [PSCustomObject]@{
                Status = "SAFE_STOP"; ErrorType = "INPUT_VALIDATION_ERROR"; Message = $msg;
                Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
                Violations = @($msg)
            }
        }

        $prio = $r.priority.Trim().ToLowerInvariant()
        $rank = Get-PriorityRank -Priority $prio
        if ($rank -eq 99) {
            $stepCounter++
            $msg = "Row $rowNum ($($r.job_id)): Invalid priority '$($r.priority)'."
            $transitions.Add([PSCustomObject]@{
                step_id = $stepCounter; time_min = 0; station = "CONTROLLER"; job_id = $r.job_id.Trim();
                from_state = "INIT"; event = "INPUT_VALIDATION_ERROR"; to_state = "SAFE_STOP";
                queue_depth = 0; wait_min = 0; safe_stop_reason = $msg
            })
            return [PSCustomObject]@{
                Status = "SAFE_STOP"; ErrorType = "INPUT_VALIDATION_ERROR"; Message = $msg;
                Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
                Violations = @($msg)
            }
        }

        $jobs.Add([PSCustomObject]@{
            job_id      = $r.job_id.Trim()
            station     = $r.station.Trim()
            arrival_min = $arr
            process_min = $proc
            priority    = $prio
            prio_rank   = $rank
        })
    }

    $allViolations = New-Object System.Collections.Generic.List[string]
    $stationGroups = $jobs | Group-Object -Property station | Sort-Object Name

    foreach ($grp in $stationGroups) {
        $stName = $grp.Name
        $stRole = Get-StationRole -Station $stName
        $stJobs = @($grp.Group | Sort-Object arrival_min, prio_rank, job_id)
        $stTransitionsStart = $transitions.Count

        $state = "INIT"
        $stepCounter++
        $transitions.Add([PSCustomObject]@{
            step_id = $stepCounter; time_min = 0; station = $stName; job_id = "NONE";
            from_state = "INIT"; event = "SCHEMA_VALID"; to_state = "IDLE";
            queue_depth = 0; wait_min = 0; safe_stop_reason = "NONE"
        })
        $state = "IDLE"

        $queue = New-Object System.Collections.Generic.List[object]
        $activeJob = $null
        $activeFinish = -1
        $nextIdx = 0
        $maxQueueObserved = 0
        $maxWaitObserved = 0
        $jobsProcessed = 0
        $safeStopReason = "NONE"

        while ($state -ne "SAFE_STOP" -and ($nextIdx -lt $stJobs.Count -or $null -ne $activeJob -or $queue.Count -gt 0)) {
            $nextArrival = if ($nextIdx -lt $stJobs.Count) { $stJobs[$nextIdx].arrival_min } else { [int]::MaxValue }
            $nextFinish = if ($null -ne $activeJob) { $activeFinish } else { [int]::MaxValue }

            if ($nextFinish -le $nextArrival) {
                # Process job completion first at $nextFinish
                $now = $nextFinish
                $doneJob = $activeJob
                $activeJob = $null
                $activeFinish = -1
                $jobsProcessed++

                $stepCounter++
                $transitions.Add([PSCustomObject]@{
                    step_id = $stepCounter; time_min = $now; station = $stName; job_id = $doneJob.job_id;
                    from_state = "PROCESSING"; event = "JOB_COMPLETE"; to_state = "COMPLETED";
                    queue_depth = $queue.Count; wait_min = 0; safe_stop_reason = "NONE"
                })
                $state = "COMPLETED"

                if ($queue.Count -gt 0) {
                    $sortedQ = @($queue | Sort-Object prio_rank, arrival_min, job_id)
                    $nextJob = $sortedQ[0]
                    [void]$queue.Remove($nextJob)

                    $wait = $now - $nextJob.arrival_min
                    if ($wait -gt $maxWaitObserved) { $maxWaitObserved = $wait }
                    $finish = $now + $nextJob.process_min

                    $faults = New-Object System.Collections.Generic.List[string]
                    if ($wait -gt $MaxWaitMin) { $faults.Add("MAX_WAIT_EXCEEDED ($wait > $MaxWaitMin)") }
                    if ($nextJob.process_min -gt $MaxProcessMin) { $faults.Add("MAX_PROCESS_EXCEEDED ($($nextJob.process_min) > $MaxProcessMin)") }
                    if ($finish -gt $ShiftWindowMin) { $faults.Add("SHIFT_WINDOW_EXCEEDED ($finish > $ShiftWindowMin)") }

                    if ($faults.Count -gt 0) {
                        $safeStopReason = ($faults -join "; ")
                        $allViolations.Add("$stName [$($nextJob.job_id)]: $safeStopReason")
                        $stepCounter++
                        $transitions.Add([PSCustomObject]@{
                            step_id = $stepCounter; time_min = $now; station = $stName; job_id = $nextJob.job_id;
                            from_state = "COMPLETED"; event = "CONSTRAINT_VIOLATION"; to_state = "SAFE_STOP";
                            queue_depth = $queue.Count; wait_min = $wait; safe_stop_reason = $safeStopReason
                        })
                        $state = "SAFE_STOP"
                        break
                    }

                    $activeJob = $nextJob
                    $activeFinish = $finish
                    $stepCounter++
                    $transitions.Add([PSCustomObject]@{
                        step_id = $stepCounter; time_min = $now; station = $stName; job_id = $nextJob.job_id;
                        from_state = "COMPLETED"; event = "DISPATCH_NEXT"; to_state = "PROCESSING";
                        queue_depth = $queue.Count; wait_min = $wait; safe_stop_reason = "NONE"
                    })
                    $state = "PROCESSING"
                } else {
                    $stepCounter++
                    $transitions.Add([PSCustomObject]@{
                        step_id = $stepCounter; time_min = $now; station = $stName; job_id = "NONE";
                        from_state = "COMPLETED"; event = "QUEUE_EMPTY"; to_state = "IDLE";
                        queue_depth = 0; wait_min = 0; safe_stop_reason = "NONE"
                    })
                    $state = "IDLE"
                }
            } else {
                # Process job arrival at $nextArrival
                $arrJob = $stJobs[$nextIdx]
                $nextIdx++
                $now = $arrJob.arrival_min

                if ($state -eq "IDLE") {
                    $finish = $now + $arrJob.process_min
                    $faults = New-Object System.Collections.Generic.List[string]
                    if ($arrJob.process_min -gt $MaxProcessMin) { $faults.Add("MAX_PROCESS_EXCEEDED ($($arrJob.process_min) > $MaxProcessMin)") }
                    if ($finish -gt $ShiftWindowMin) { $faults.Add("SHIFT_WINDOW_EXCEEDED ($finish > $ShiftWindowMin)") }

                    if ($faults.Count -gt 0) {
                        $safeStopReason = ($faults -join "; ")
                        $allViolations.Add("$stName [$($arrJob.job_id)]: $safeStopReason")
                        $stepCounter++
                        $transitions.Add([PSCustomObject]@{
                            step_id = $stepCounter; time_min = $now; station = $stName; job_id = $arrJob.job_id;
                            from_state = "IDLE"; event = "CONSTRAINT_VIOLATION"; to_state = "SAFE_STOP";
                            queue_depth = 0; wait_min = 0; safe_stop_reason = $safeStopReason
                        })
                        $state = "SAFE_STOP"
                        break
                    }

                    $activeJob = $arrJob
                    $activeFinish = $finish
                    $stepCounter++
                    $transitions.Add([PSCustomObject]@{
                        step_id = $stepCounter; time_min = $now; station = $stName; job_id = $arrJob.job_id;
                        from_state = "IDLE"; event = "JOB_ARRIVAL"; to_state = "PROCESSING";
                        queue_depth = 0; wait_min = 0; safe_stop_reason = "NONE"
                    })
                    $state = "PROCESSING"
                } else {
                    # Station is PROCESSING -> try to queue
                    if (($queue.Count + 1) -gt $MaxQueueLength) {
                        $safeStopReason = "QUEUE_OVERFLOW (queue_depth $($queue.Count + 1) > $MaxQueueLength)"
                        $allViolations.Add("$stName [$($arrJob.job_id)]: $safeStopReason")
                        $stepCounter++
                        $transitions.Add([PSCustomObject]@{
                            step_id = $stepCounter; time_min = $now; station = $stName; job_id = $arrJob.job_id;
                            from_state = "PROCESSING"; event = "QUEUE_OVERFLOW"; to_state = "SAFE_STOP";
                            queue_depth = $queue.Count + 1; wait_min = 0; safe_stop_reason = $safeStopReason
                        })
                        $state = "SAFE_STOP"
                        break
                    }

                    $queue.Add($arrJob)
                    if ($queue.Count -gt $maxQueueObserved) { $maxQueueObserved = $queue.Count }
                    $stepCounter++
                    $transitions.Add([PSCustomObject]@{
                        step_id = $stepCounter; time_min = $now; station = $stName; job_id = $arrJob.job_id;
                        from_state = "PROCESSING"; event = "JOB_ARRIVAL"; to_state = "QUEUED";
                        queue_depth = $queue.Count; wait_min = 0; safe_stop_reason = "NONE"
                    })
                    # Station remains PROCESSING active job while new job is queued
                    $state = "PROCESSING"
                }
            }
        }

        if ($state -eq "IDLE") {
            $stepCounter++
            $transitions.Add([PSCustomObject]@{
                step_id = $stepCounter; time_min = $ShiftWindowMin; station = $stName; job_id = "NONE";
                from_state = "IDLE"; event = "SHIFT_END"; to_state = "SHUTDOWN";
                queue_depth = 0; wait_min = 0; safe_stop_reason = "NONE"
            })
            $state = "SHUTDOWN"
        }

        $stationSummaries.Add([PSCustomObject]@{
            station               = $stName
            simulated_role        = $stRole
            initial_state         = "INIT"
            final_state           = $state
            jobs_processed        = $jobsProcessed
            transitions_count     = ($transitions.Count - $stTransitionsStart)
            max_queue_observed    = $maxQueueObserved
            max_wait_min_observed = $maxWaitObserved
            safe_stop_triggered   = if ($state -eq "SAFE_STOP") { "YES" } else { "NO" }
            safe_stop_reason      = $safeStopReason
        })
    }

    $overallStatus = if ($allViolations.Count -gt 0) { "SAFE_STOP" } else { "PASS" }
    $errType = if ($allViolations.Count -gt 0) { "CONSTRAINT_VIOLATION" } else { "NONE" }
    $msg = if ($allViolations.Count -gt 0) {
        "Triggered SAFE_STOP on $($allViolations.Count) station(s): " + ($allViolations -join " | ")
    } else {
        "All $($jobs.Count) jobs across $($stationGroups.Count) stations completed and reached SHUTDOWN with 0 safe stops."
    }

    return [PSCustomObject]@{
        Status = $overallStatus; ErrorType = $errType; Message = $msg;
        Spec = $spec; Transitions = $transitions; StationSummaries = $stationSummaries;
        Violations = $allViolations
    }
}

# Only execute standalone export when invoked directly (not dot-sourced)
if ($MyInvocation.InvocationName -ne '.') {
    if (-not (Test-Path -LiteralPath $OutputDir)) {
        New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
    }
    $res = Invoke-StateMachineSimulation -CsvPath $InputPath
    $res.Spec | Export-Csv -LiteralPath (Join-Path $OutputDir "state-machine-spec.csv") -NoTypeInformation -Encoding UTF8
    $res.Transitions | Export-Csv -LiteralPath (Join-Path $OutputDir "state-transition-log.csv") -NoTypeInformation -Encoding UTF8
    $res.StationSummaries | Export-Csv -LiteralPath (Join-Path $OutputDir "station-state-summary.csv") -NoTypeInformation -Encoding UTF8

    if (-not $Quiet) {
        Write-Output "Status=$($res.Status) | ErrorType=$($res.ErrorType) | Transitions=$($res.Transitions.Count)"
        Write-Output $res.Message
    }
}
