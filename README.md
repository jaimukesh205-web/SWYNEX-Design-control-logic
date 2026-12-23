# SWYNEX — Design Control Logic (Warehouse Simulation)

**Internship Track:** Robotics & Automation Internship (Simulated Project)  
**Task:** Task 2 — Design control logic  

## 1. Overview & Workflow (Original-to-Output)

This repository implements a deterministic warehouse station **state-machine controller** and **safe-stop validator** in Windows PowerShell (`5.1+`), building on the Task 1 baseline (`SWYNEX-Define-process-constraints`). Original supplied inputs are preserved untouched in `data/raw/`, synthetic fault-injection inputs are isolated in `data/synthetic/`, and all reproducible deliverables are generated in `output/`.

```text
data/raw/practice-data.csv   ──┐
data/raw/data-dictionary.csv ├──► src/simulate_state_machine.ps1 ──► output/state-machine-spec.csv
data/raw/mock-input.json     │                                    ──► output/state-transition-log.csv
data/synthetic/*.csv         ┴──► src/run_validation.ps1          ──► output/station-state-summary.csv
                                                                  ──► output/validation-results.csv
                                                                  ──► output/validation-log.txt
```

## 2. Baseline from Task 1

Each of the 5 simulated stations (`Station 1`–`Station 5`) inherits the Task 1 operational constraints:
- **Server Capacity:** `1` job at a time (non-preemptive)
- **Queue Discipline:** Priority (`high > medium > low`), then FIFO (`arrival_min`, `job_id`)
- **Max Queue Length:** `2` jobs
- **Max Wait Time:** `10` min
- **Max Process Time:** `15` min
- **Shift Window:** `75` min (`1–60` min arrivals + `15` min drain buffer)

## 3. State Machine & Safe Stop Design

### State Diagram

```mermaid
stateDiagram-v2
    [*] --> INIT
    INIT --> IDLE : SCHEMA_VALID
    INIT --> SAFE_STOP : INPUT_VALIDATION_ERROR
    IDLE --> PROCESSING : JOB_ARRIVAL [guards pass]
    IDLE --> SAFE_STOP : CONSTRAINT_VIOLATION
    PROCESSING --> QUEUED : JOB_ARRIVAL [queue <= 2]
    PROCESSING --> SAFE_STOP : QUEUE_OVERFLOW [queue > 2]
    PROCESSING --> COMPLETED : JOB_COMPLETE
    COMPLETED --> PROCESSING : DISPATCH_NEXT [queue > 0 & guards pass]
    COMPLETED --> SAFE_STOP : CONSTRAINT_VIOLATION
    COMPLETED --> IDLE : QUEUE_EMPTY
    IDLE --> SHUTDOWN : SHIFT_END
    SAFE_STOP --> INIT : OPERATOR_RESET
    SHUTDOWN --> [*]
```

### Safe Stop Conditions

The controller latches into `SAFE_STOP` immediately (halting dispatch) on any of the following conditions:
1. **`INPUT_VALIDATION_ERROR`:** Missing, empty, or malformed `job_id`, `station`, `arrival_min`, `process_min`, or `priority` (no silent imputation).
2. **`MAX_PROCESS_EXCEEDED`:** `process_min > 15` min.
3. **`QUEUE_OVERFLOW`:** `queue_depth > 2` jobs waiting at a station.
4. **`MAX_WAIT_EXCEEDED`:** `wait_min > 10` min before dispatch.
5. **`SHIFT_WINDOW_EXCEEDED`:** `finish_min > 75` min.

Full transition rules are exported in [`output/state-machine-spec.csv`](output/state-machine-spec.csv).

## 4. Input Fields & Synthetic Data

From [`data/raw/data-dictionary.csv`](data/raw/data-dictionary.csv):
- `job_id` (text): Synthetic identifier (e.g., `JOB-0001`)
- `station` (text): Simulated station (`Station 1`–`Station 5`)
- `arrival_min` (integer, minutes): Job arrival time
- `process_min` (integer, minutes): Job processing duration
- `priority` (enum): `high`, `medium`, or `low`

Synthetic test inputs in `data/synthetic/`:
- `test-missing-empty.csv`: Missing `arrival_min` (`JOB-SYN-001`) and empty `priority` (`JOB-SYN-002`)
- `test-constraint-violation.csv`: `process_min = 18 > 15` (`JOB-SYN-101`) and queue overflow at `Station 2` (`JOB-SYN-105`, depth `3 > 2`)
- `test-shift-overrun.csv`: `arrival_min = 70`, `process_min = 8` (`finish_min = 78 > 75`, `JOB-SYN-201`)

## 5. Reproducibility (How to Run)

Requirements: Windows PowerShell 5.1+ (no external dependencies).

```powershell
# 1. Run state-machine simulation on practice-data.csv
powershell -ExecutionPolicy Bypass -File .\src\simulate_state_machine.ps1

# 2. Run all validation cases (T01-T04)
powershell -ExecutionPolicy Bypass -File .\src\run_validation.ps1
```

## 6. Observed Results & Validation Evidence

### Primary Simulation (`data/raw/practice-data.csv`, 24 jobs, 82 state transitions)

| Station | Simulated Role | Initial State | Final State | Jobs Processed | Transitions | Max Queue | Max Wait (min) | Safe Stop |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Station 1 | Receiving & Inspection | `INIT` | `SHUTDOWN` | 5 | 17 | 1 | 3 | NO |
| Station 2 | Sorting & Putaway | `INIT` | `SHUTDOWN` | 5 | 17 | 2 | 9 | NO |
| Station 3 | Order Picking | `INIT` | `SHUTDOWN` | 5 | 17 | 1 | 3 | NO |
| Station 4 | Packing & Labeling | `INIT` | `SHUTDOWN` | 5 | 17 | 1 | 6 | NO |
| Station 5 | Staging & Dispatch | `INIT` | `SHUTDOWN` | 4 | 14 | 1 | 6 | NO |

### Validation Cases ([`output/validation-results.csv`](output/validation-results.csv))

| Test ID | Test Case | Expected | Observed | Result |
| :--- | :--- | :--- | :--- | :---: |
| `T01` | Normal input | All 24 jobs complete; all 5 stations reach `SHUTDOWN` with 0 safe stops | `Status=PASS; ErrorType=NONE; Transitions=82` | **PASS** |
| `T02` | Missing or empty input | Reject missing `arrival_min` without silent imputation; `INIT -> SAFE_STOP` | `Status=SAFE_STOP; ErrorType=INPUT_VALIDATION_ERROR; Row 1 (JOB-SYN-001)` | **PASS** |
| `T03` | Constraint violation | Detect `process_min > 15` and `queue_depth > 2`; latch `SAFE_STOP` | `Status=SAFE_STOP; ErrorType=CONSTRAINT_VIOLATION` (`MAX_PROCESS_EXCEEDED`, `QUEUE_OVERFLOW`) | **PASS** |
| `T04` | Shift-window overrun | Detect `finish_min (78) > 75`; latch `SAFE_STOP` | `Status=SAFE_STOP; ErrorType=CONSTRAINT_VIOLATION` (`SHIFT_WINDOW_EXCEEDED`) | **PASS** |

## 7. Assumptions & Limitations

- **Independent Stations:** Each station runs its own state machine independently rather than routing jobs sequentially across stations.
- **Deterministic Timing:** `arrival_min` and `process_min` are deterministic integers; travel/setup times and hardware sensor jitter are not modeled.
- **Manual Reset:** `SAFE_STOP` is latched per station/controller and requires an explicit `OPERATOR_RESET` to return to `INIT`.
- **Synthetic Practice Data:** All inputs are fictional practice data for simulation only.
