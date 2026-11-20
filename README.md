# Parameterized 2-Way Set-Associative Cache Controller in Verilog

[![Vivado](https://img.shields.io/badge/AMD%20Vivado-2025.2%2B-blue.svg)](https://www.xilinx.com/products/design-tools/vivado.html)
[![Language](https://img.shields.io/badge/Language-Verilog%20HDL-green.svg)]()
[![Simulation](https://img.shields.io/badge/Simulation-Self--Checking%20XSIM-success.svg)]()
[![Target FPGA](https://img.shields.io/badge/Target%20FPGA-Artix--7%20XC7A35T-orange.svg)]()
[![License](https://img.shields.io/badge/License-MIT-lightgrey.svg)]()

A high-performance, fully parameterized **2-Way Set-Associative Cache Controller** written in synthesizable Verilog HDL with a **Write-Back / Write-Allocate** policy, **1-bit True LRU** replacement, and a 128-bit multi-cycle behavioral DRAM model.

The repository includes a self-checking testbench with golden-memory verification, automated cycle-accurate transaction performance logging, automated Vivado batch scripts (Windows `.bat` and Linux `.sh`), and post-route implementation reports on an AMD Artix-7 FPGA.

---

## Architecture Overview

```
                      +---------------------------------------+
                      |               CPU Core                |
                      +---------------------------------------+
                            | req_valid, req_addr, req_wdata
                            v req_we, stall, resp_valid, resp_rdata
                      +---------------------------------------+
                      |        Cache Controller (RTL)         |
                      |  - 2-Way Set-Associative              |
                      |  - 16 Sets (32 lines total, 512 B)    |
                      |  - 16-Byte Line (4 x 32-bit words)    |
                      |  - Write-Back + Write-Allocate        |
                      |  - 1-bit True LRU Replacement         |
                      |  - Tag, Valid, Dirty, LRU arrays      |
                      +---------------------------------------+
                            | mem_req_valid, mem_req_rw, mem_req_addr
                            v mem_req_wdata (128-bit), mem_resp_rdata (128-bit)
                      +---------------------------------------+
                      |         Main Memory Model             |
                      |  - Configurable Latency (20 cycles)   |
                      |  - 128-bit Burst Line Transfers       |
                      +---------------------------------------+
```

### Key Architectural Parameters

| Parameter | Default Value | Description |
| :--- | :--- | :--- |
| `ADDR_WIDTH` | 32 | Memory address bus width |
| `DATA_WIDTH` | 32 | CPU word data bus width |
| `LINE_WORDS` | 4 | Words per cache line (16 Bytes / line) |
| `NUM_SETS` | 16 | Number of sets (4-bit index `[7:4]`) |
| `WAYS` | 2 | 2-way set-associativity |
| `MEM_LATENCY` | 20 cycles | Multi-cycle DRAM access penalty |
| `MEM_DATA_WIDTH` | 128 bits | Full cache-line parallel memory bus (`LINE_WORDS * DATA_WIDTH`) |

### Finite State Machine (FSM)
- **`IDLE` (0)**: Awaits incoming `req_valid`. On request, latches address/data and transitions to `COMPARE_TAG`.
- **`COMPARE_TAG` (1)**: Evaluates tag matching across Way 0 and Way 1:
  - **Hit**: Updates LRU, writes data immediately if `req_we=1` (marking dirty) or reads word, pulses `hit_pulse`, and asserts `resp_valid` (1–2 cycles turnaround).
  - **Clean Miss**: Pulses `miss_pulse`, bypasses writeback, and transitions to `ALLOCATE`.
  - **Dirty Miss**: Pulses `miss_pulse`, latches victim line, and transitions to `WRITEBACK`.
- **`WRITEBACK` (2)**: Dispatches 128-bit line write to main memory, waits for `mem_resp_valid`, pulses `wb_pulse`, and transitions to `ALLOCATE`.
- **`ALLOCATE` (3)**: Issues 128-bit line read to main memory, loads line into victim way, updates tag/valid/dirty/LRU, and completes CPU request (read or write).

---

## Verified Simulation Results

The self-checking testbench (`tb/tb_mem_sys.v`) runs four distinct workloads against a behavioral golden memory model and asserts cycle-accurate bounds (`hit <= 2 cyc`, `clean miss <= 25 cyc`, `dirty miss <= 48 cyc`):

| Workload | Accesses | Hits | Misses | Writebacks | Hit Rate (%) | Measured AMAT | Theoretical AMAT | Status |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Sequential Sweep** | 128 | 112 | 16 | 0 | **87.50%** | **4.75 cyc** | 4.75 cyc | **PASS (0 errors)** |
| **Strided Sweep (16B / 256B)** | 64 | 32 | 32 | 16 | **50.00%** | **18.50 cyc** | 18.50 cyc | **PASS (0 errors)** |
| **Conflict / Thrashing (3-Way)** | 33 | 0 | 33 | 32 | **0.00%** | **45.33 cyc** | 45.33 cyc | **PASS (0 errors)** |
| **Random Access (4 KB space)** | 500 | 53 | 447 | 160 | **10.60%** | **28.71 cyc** | 28.71 cyc | **PASS (0 errors)** |

> **Golden Model Verification**: All 725 transactions passed with **0 data mismatches** and **0 timing assertion violations**.

### AMAT & Hit Rate Benchmark Comparison
![AMAT Comparison](sim/amat_comparison.png)

### Cycle-Accurate Waveform Inspection
High-resolution waveform timing diagram generated directly from the simulation VCD dump, showing:
1. **Cache Hit**: 1–2 clock cycles turnaround with instantaneous `resp_valid`.
2. **Dirty Eviction Miss**: ~45 clock cycles turnaround featuring 20-cycle DRAM writeback (`wb_pulse`) followed by 20-cycle DRAM line allocate (`resp_valid`).

![Waveform Snapshot](sim/waveform_snapshot.png)

---

## FPGA Implementation & Timing Results

Synthesized, placed, and routed out-of-context (OOC) on an **AMD Artix-7 XC7A35T-CPG236-1** FPGA using AMD Vivado 2025.2:

| Metric | Target / Available | Implemented / Measured | Utilization % |
| :--- | :--- | :--- | :--- |
| **Target Clock Frequency** | 100.00 MHz (10.000 ns) | **103.18 MHz** ($T_{\min} = 9.692\text{ ns}$) | **Timing Met** |
| **Worst Negative Slack (WNS)** | $\ge 0.000\text{ ns}$ | **+0.308 ns** | Slack Slack Clean |
| **Total Negative Slack (TNS)** | $0.000\text{ ns}$ | **0.000 ns** | 0 Failing Endpoints |
| **Worst Hold Slack (WHS)** | $\ge 0.000\text{ ns}$ | **+0.190 ns** | Slack Slack Clean |
| **Slice LUTs** | 20,800 | **2,171** | 10.44% |
| **Slice Registers (FFs)** | 41,600 | **5,217** | 12.54% |
| **F7 Muxes** | 16,300 | **618** | 3.79% |
| **F8 Muxes** | 8,150 | **308** | 3.78% |
| **Block RAM (BRAM)** | 50 | **0** (Distributed Logic) | 0.00% |
| **Total On-Chip Power** | — | **0.089 W (89 mW)** | Static: 68 mW, Dynamic: 20 mW |
| **DRC Violations** | 0 | **0 Errors, 0 Warnings** | Clean |

*Detailed reports are saved in [`reports/`](reports/).*

---

## Directory Structure

```
cache-controller-vivado/
├── .gitignore                     # Ignores generated Vivado bloat, checkpoints, and waveform dumps
├── README.md                      # Architecture, benchmark results, and quickstart documentation
├── rtl/
│   ├── cache_controller.v         # Synthesizable 2-way set-associative cache controller
│   ├── main_memory.v              # Behavioral DRAM model with configurable 20-cycle latency
│   └── top_mem_sys.v              # Top-level wrapper interconnecting CPU, cache, and DRAM
├── tb/
│   └── tb_mem_sys.v               # Self-checking testbench with 4 test workloads & golden model
├── scripts/
│   ├── run_vivado.bat             # Portable Windows launcher for Vivado batch flow
│   ├── run_vivado.sh              # Portable Linux launcher for Vivado batch flow
│   ├── run_vivado.tcl             # Automated Tcl flow (simulation + synthesis + routing + reports)
│   ├── run_xsim.bat               # Lightweight Windows simulation and waveform script
│   ├── run_xsim.sh                # Lightweight Linux simulation and waveform script
│   ├── sim_waves.tcl              # Waveform database dump script
│   └── plot_results.py            # Matplotlib visualizer for AMAT comparison & VCD waveform diagram
├── reports/                       # Pre-exported implementation reports
│   ├── drc.rpt                    # Design rule check report
│   ├── power.rpt                  # Power analysis report (89 mW)
│   ├── timing_summary.rpt         # Timing summary report (+0.308 ns WNS @ 100 MHz)
│   ├── utilization_route.rpt      # Post-route resource utilization report
│   └── utilization_synth.rpt      # Post-synthesis resource utilization report
└── sim/
    ├── cache_metrics.csv          # Workload performance metrics CSV
    ├── tx_trace.csv               # Transaction-level cycle trace CSV
    ├── amat_comparison.png        # AMAT and Hit Rate benchmark plot
    └── waveform_snapshot.png      # Digital timing diagram
```

---

## Quickstart: Clone and Run

### Prerequisites
- **AMD Vivado 2020.1 or newer** (tested on Vivado 2025.2). Ensure `vivado` is in your `PATH`, or installed in standard locations (`C:\AMDDesignTools\`, `C:\Xilinx\`, `/tools/Xilinx/`, or `/opt/Xilinx/`).
- **Python 3.8+** with `matplotlib` and `numpy` (optional, for regenerating plots).

### 1. One-Command Simulation, Synthesis & Routing
Run the complete automated flow (behavioral simulation, out-of-context synthesis, placement, routing, and reports generation):

**On Windows:**
```cmd
.\scripts\run_vivado.bat
```

**On Linux:**
```bash
chmod +x scripts/*.sh
./scripts/run_vivado.sh
```

### 2. Standalone Simulation & Waveforms
To compile, run the self-checking testbench, and dump waveforms without running FPGA synthesis:

**On Windows:**
```cmd
.\scripts\run_xsim.bat
```

**On Linux:**
```bash
./scripts/run_xsim.sh
```

### 3. Open in Vivado GUI
To recreate the `.xpr` project cleanly without running the full flow and open it in the Vivado GUI:

**Windows:**
```cmd
.\scripts\run_vivado.bat -tclargs -proj_only
start vivado_proj\cache_controller_vivado.xpr
```

**Linux:**
```bash
./scripts/run_vivado.sh -tclargs -proj_only
vivado vivado_proj/cache_controller_vivado.xpr &
```

---

## License
This project is open-source and available under the [MIT License](LICENSE).
