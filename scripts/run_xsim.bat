@echo off
setlocal enabledelayedexpansion

REM ============================================================================
REM Portable Automated Vivado XSIM Simulation and Waveform Generation Script
REM ============================================================================

echo ================================================================================
echo   Vivado XSIM Automated Cache Simulation Flow
echo ================================================================================

cd /d "%~dp0\.."
echo [INFO] Working directory: %CD%

if not exist sim mkdir sim

REM Check if xvlog is in system PATH
where xvlog >nul 2>nul
if %ERRORLEVEL% EQU 0 goto :FOUND_XSIM

REM Fallback check for AMDDesignTools
for /d %%D in ("C:\AMDDesignTools\*") do (
    if exist "%%D\Vivado\bin\xvlog.bat" (
        set "PATH=%%D\Vivado\bin;!PATH!"
        goto :FOUND_XSIM
    )
)

REM Fallback check for Xilinx standard install root
for /d %%D in ("C:\Xilinx\Vivado\*") do (
    if exist "%%D\bin\xvlog.bat" (
        set "PATH=%%D\bin;!PATH!"
        goto :FOUND_XSIM
    )
)

:FOUND_XSIM

echo.
echo [STEP 1/4] Compiling Verilog Sources (xvlog)...
call xvlog rtl/cache_controller.v rtl/main_memory.v rtl/top_mem_sys.v tb/tb_mem_sys.v
if %ERRORLEVEL% NEQ 0 (
    echo [ERROR] Compilation failed during xvlog!
    exit /b %ERRORLEVEL%
)

echo.
echo [STEP 2/4] Elaborating Design Snapshot (xelab)...
call xelab -debug typical tb_mem_sys -s sim_snap
if %ERRORLEVEL% NEQ 0 (
    echo [ERROR] Elaboration failed during xelab!
    exit /b %ERRORLEVEL%
)

echo.
echo [STEP 3/4] Running Simulation with Waveform Dumping (xsim)...
call xsim sim_snap -tclbatch scripts/sim_waves.tcl -wdb sim/cache_waves.wdb
if %ERRORLEVEL% NEQ 0 (
    echo [ERROR] Simulation execution failed during xsim!
    exit /b %ERRORLEVEL%
)

echo.
echo [STEP 4/4] Plotting Performance Metrics (plot_results.py)...
python scripts/plot_results.py
if %ERRORLEVEL% NEQ 0 (
    echo [WARNING] Python plotting returned error code %ERRORLEVEL%.
)

echo.
echo ================================================================================
echo   SIMULATION AND WAVEFORM DUMP COMPLETE
echo   - Waveform Database : sim\cache_waves.wdb
echo   - Metrics CSV       : sim\cache_metrics.csv
echo   - Performance Plot  : sim\amat_comparison.png
echo ================================================================================
exit /b 0
