#!/usr/bin/env bash
# ==============================================================================
# Automated Vivado XSIM Simulation and Waveform Generation Script (Bash/Linux)
# ==============================================================================
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJ_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJ_DIR"

mkdir -p sim

echo "================================================================================"
echo "  Vivado XSIM Automated Cache Simulation Flow"
echo "================================================================================"

echo "[STEP 1/4] Compiling Verilog Sources (xvlog)..."
xvlog rtl/cache_controller.v rtl/main_memory.v rtl/top_mem_sys.v tb/tb_mem_sys.v

echo "[STEP 2/4] Elaborating Design Snapshot (xelab)..."
xelab -debug typical tb_mem_sys -s sim_snap

echo "[STEP 3/4] Running Simulation with Waveform Dumping (xsim)..."
xsim sim_snap -tclbatch scripts/sim_waves.tcl -wdb sim/cache_waves.wdb

echo "[STEP 4/4] Plotting Performance Metrics (plot_results.py)..."
python3 scripts/plot_results.py

echo "================================================================================"
echo "  SIMULATION & WAVEFORM DUMP COMPLETE"
echo "  - Waveform Database : sim/cache_waves.wdb"
echo "  - Metrics CSV       : sim/cache_metrics.csv"
echo "  - Performance Plot  : sim/amat_comparison.png"
echo "================================================================================"
