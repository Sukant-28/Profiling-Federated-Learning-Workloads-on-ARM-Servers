#!/bin/bash

# Combined Profiling Script for KNearest
# Runs all 6 profiling passes sequentially with confirmation between each.
# Output CSVs are kept separate per profiling type.

APP_NAME="KNearest"
APP_DIR="../KNearest"
APP_PATH="${APP_DIR}/knn_client"
PORT=12000
NUM_EXTRA_CLIENTS=9          # launched in addition to the profiled/first instance
TIMEOUT_MS=450000             # 450 seconds
TIMEOUT_FP_MS=600000          # 600 seconds for FP profiling
TIMEOUT_SEC=450
START_DELAY=150
START_DELAY_MS=150000
BPFTRACE_TIMEOUT_SEC=330

AMD1=/opt/AMDuProf_5.2-606/bin/AMDuProfPcm

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
kill_port() {
    lsof -i:${PORT} -t | xargs -r kill -9 2>/dev/null
}

confirm() {
    local label=$1
    echo ""
    echo "========================================="
    echo "  Next: $label"
    echo "  Make sure the server script is ready!"
    echo "========================================="
    read -p "Press Enter when ready to start (or Ctrl-C to abort)..."
}

ask_continue() {
    local label=$1
    echo ""
    echo ">>> Completed: $label"
    read -p "Continue to next profiling pass? [Y/n] " ans
    case "$ans" in
        [nN]*) echo "Aborted by user."; exit 0 ;;
    esac
}

launch_extra_clients() {
    for i in $(seq 1 $NUM_EXTRA_CLIENTS); do
        $APP_PATH &
    done
    echo "Launched $NUM_EXTRA_CLIENTS additional client instances."
}

# ---------------------------------------------------------------------------
# Sanity checks
# ---------------------------------------------------------------------------
if [[ ! -f "$APP_PATH" ]]; then
    echo "ERROR: Application not found at $APP_PATH"
    exit 1
fi

mkdir -p "$APP_DIR"

echo "============================================================"
echo "  Combined Profiling Script for $APP_NAME"
echo "  Binary : $APP_PATH"
echo "  Output : $APP_DIR/AMDC_AMDS_*"
echo "============================================================"
echo ""
echo "Prerequisites:"
echo "  sudo modprobe msr"
echo "  sudo modprobe amd_uncore"
echo "  Appropriate permissions for perf, bpftrace, sudo"
echo ""

# ===================================================================
# 1. AMDuProf — Micro-architectural (IPC, FP, L1/L2/L3)
# ===================================================================
PASS="Perf microarchitecture (IPC, Cache)"
OUTPUT="${APP_DIR}/PI_micro_performance_knearest.csv"

confirm "$PASS"
kill_port

echo "Starting $PASS profiling..."
perf stat \
-D $START_DELAY_MS \
--timeout $TIMEOUT_MS \
-e cycles,instructions,\
cache-references,cache-misses,\
L1-dcache-loads,L1-dcache-load-misses,\
LLC-loads,LLC-load-misses \
-o "$OUTPUT" -x , "$APP_PATH" &

sleep 1
launch_extra_clients

echo "Profiling will run for ${TIMEOUT_SEC}s..."
wait
echo "Output: $OUTPUT"

ask_continue "$PASS"

# ===================================================================
# 2. Perf — Branch Instructions & Misses  +  System-wide Energy
# ===================================================================
PASS="Perf branch prediction"
OUTPUT="${APP_DIR}/PI_branch_performance_knearest.csv"

confirm "$PASS"
kill_port

echo "Starting $PASS profiling..."
perf stat -D $START_DELAY_MS --timeout $TIMEOUT_MS \
    -e branch-instructions,branch-misses \
    -o "$OUTPUT" -x , "$APP_PATH" &

sleep 1
launch_extra_clients


echo "Profiling will run for ${TIMEOUT_SEC}s..."
wait
echo "Output: $OUTPUT"
echo "Energy: $ENERGY_OUTPUT"

ask_continue "$PASS"

# ===================================================================
# 3. BPFtrace — Network TX/RX (first client only)
# ===================================================================
PASS="bpftrace network"
OUTPUT="${APP_DIR}/AMDC_AMDS_network_performance_knearest.csv"

confirm "$PASS"
kill_port

echo "Launching first client instance..."
$APP_PATH &
FIRST_PID=$!
echo "First client PID: $FIRST_PID (this will be traced)"

sleep 2

echo "Waiting ${START_DELAY}s (start delay) before starting bpftrace network monitoring..."
sleep $START_DELAY

echo "Starting bpftrace network monitoring for first client only..."
sudo timeout $BPFTRACE_TIMEOUT_SEC bpftrace -e "
tracepoint:syscalls:sys_exit_sendto   /pid==$FIRST_PID/ { @tx = sum(args->ret); }
tracepoint:syscalls:sys_exit_sendmsg  /pid==$FIRST_PID/ { @tx = sum(args->ret); }
tracepoint:syscalls:sys_exit_recvfrom /pid==$FIRST_PID/ { @rx = sum(args->ret); }
tracepoint:syscalls:sys_exit_recvmsg  /pid==$FIRST_PID/ { @rx = sum(args->ret); }
END { printf(\"TX bytes: \"); print(@tx); printf(\"RX bytes: \"); print(@rx); }
" > "$OUTPUT" 2>&1 &
BPFTRACE_PID=$!

sleep 1
launch_extra_clients
echo "Only tracking first client (PID: $FIRST_PID)"
echo "Profiling will run for ~${BPFTRACE_TIMEOUT_SEC}s..."

wait $BPFTRACE_PID
echo "Output: $OUTPUT"
killall -9 "$(basename "$APP_PATH")" 2>/dev/null

ask_continue "$PASS"

# ===================================================================
# 4. Perf — Floating Point Operations
# ===================================================================
PASS="Perf Floating Point (VFP)"
OUTPUT="${APP_DIR}/PI_fp_performance_knearest.csv"

confirm "$PASS"
kill_port

echo "Starting $PASS profiling..."
perf stat -D $START_DELAY_MS --timeout $TIMEOUT_FP_MS \
    -e vfp_spec \
    -o "$OUTPUT" -x , "$APP_PATH" &

sleep 1
launch_extra_clients

echo "Profiling will run for $((TIMEOUT_FP_MS / 1000))s..."
wait
echo "Output: $OUTPUT"

ask_continue "$PASS"

# ===================================================================
# 5. Perf — Instructions, Branches, Load/Store Dispatch
# ===================================================================
PASS="Perf instructions and memory access"
OUTPUT="${APP_DIR}/PI_instruction_performance_knearest.csv"

confirm "$PASS"
kill_port

echo "Starting $PASS profiling..."
perf stat -D $START_DELAY_MS --timeout $TIMEOUT_MS \
    -e instructions,branches,bus-cycles,L1-dcache-loads,L1-dcache-load-misses \
    -o "$OUTPUT" -x , "$APP_PATH" &

sleep 1
launch_extra_clients

echo "Profiling will run for ${TIMEOUT_SEC}s..."
wait
echo "Output: $OUTPUT"

ask_continue "$PASS"

# ===================================================================
# 6. Perf — Memory Bandwidth (UMC CAS commands)
# ===================================================================
PASS="Perf memory bandwidth"
OUTPUT="${APP_DIR}/PI_bandwidth_performance_knearest.csv"

confirm "$PASS"
kill_port

echo "Starting $PASS profiling..."
perf stat -D $START_DELAY_MS --timeout $TIMEOUT_MS \
    -e cache-references,cache-misses,bus-cycles \
    -o "$OUTPUT" -x , "$APP_PATH" &

sleep 1
launch_extra_clients

echo "Profiling will run for ${TIMEOUT_SEC}s..."
wait
echo "Output: $OUTPUT"

# ===================================================================
# Done
# ===================================================================
echo ""
echo "============================================================"
echo "  All 6 profiling passes completed for $APP_NAME!"
echo ""
echo "  Output files:"
echo "    ${APP_DIR}/AMDC_AMDS_micro_performance_knearest.csv"
echo "    ${APP_DIR}/AMDC_AMDS_pb_performance_knearest.csv"
echo "    ${APP_DIR}/AMDC_AMDS_pb_energy_knearest.csv"
echo "    ${APP_DIR}/AMDC_AMDS_network_performance_knearest.csv"
echo "    ${APP_DIR}/AMDC_AMDS_fp_performance_knearest.csv"
echo "    ${APP_DIR}/AMDC_AMDS_ipro_performance_knearest.csv"
echo "    ${APP_DIR}/AMDC_AMDS_bandwidth_performance_knearest.csv"
echo "============================================================"
