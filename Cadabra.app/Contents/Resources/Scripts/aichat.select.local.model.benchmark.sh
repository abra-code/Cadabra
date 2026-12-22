#!/bin/sh
# aichat.select.local.model.benchmark.sh
# Runs a prefill/generate benchmark for the selected model and shows the result in the
# picker's Benchmark pane. GGUF benches against the bundled llama-server launched with the
# SAME GPU memory policy as a real chat window (compute_server_memory_args), so the numbers
# reflect what the app will actually deliver; MLX benches via mlx-agent bench. Results are
# persisted with machine info by aichat.bench.py and reloaded on selection.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.server.library.sh"

echo "[$(/usr/bin/basename "$0")]"

BENCH_TEXT_ID=50
BENCH_BTN_ID=51
BENCH_RUNNING_TTL=7200
dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
window_uuid="$OMC_ACTIONUI_WINDOW_UUID"

# Column 5 (hidden) holds the full model path - the picker draws four (format icon, Model,
# tools icon, Size) and carries this one past them. See aichat.select.local.model.init.sh.
selected_path="$OMC_ACTIONUI_TABLE_10_COLUMN_5_VALUE"
[ -n "$selected_path" ] || { echo "no selection"; exit 0; }
# The on-device model answers before the -e test below, which would otherwise call it "no longer
# on disk" - it was never on our disk. The button is disabled for this row, so this is reachable
# only by the re-enable at the end of a run that started on another model.
if [ "$(model_engine "$selected_path")" = "foundation" ]; then
    "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID \
        "Benchmarking measures a model this Mac loads. The on-device model belongs to the system, so there is nothing here to measure."
    exit 0
fi
if [ ! -e "$selected_path" ]; then
    "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID "The selected model is no longer on disk."
    exit 0
fi

# One benchmark at a time per window. The stamp is epoch-suffixed and TTL-bounded so a
# killed handler (SIGKILL skips the trap) can't wedge the window's benchmarking forever.
running_key="aichatv2_bench_running_${window_uuid}"
prev=$(pb_get "$running_key")
if [ -n "$prev" ]; then
    prev_epoch="${prev##*|}"
    case "$prev_epoch" in *[!0-9]*|"") prev_epoch=0 ;; esac
    if [ $(( $(/bin/date +%s) - prev_epoch )) -le "$BENCH_RUNNING_TTL" ]; then
        echo "benchmark already running for this window"
        exit 0
    fi
    echo "ignoring stale running stamp"
fi
pb_set "$running_key" "${selected_path}|$(/bin/date +%s)"
# launch_lock_release is ownership-guarded (no-op unless this process holds the lock), so
# it is safe in the trap: a TERM while we hold the lock releases it instead of leaving a
# stale dir for the 60 s steal to clean up.
trap 'pb_set "$running_key" ""; launch_lock_release' EXIT

engine=$(model_engine "$selected_path")
# One header read for the MTP and memory answers below (gguf_info_load).
[ "$engine" = "gguf" ] && gguf_info_load "$selected_path"
# A helper file, or a model without its lookup table: the button is disabled for both, so this
# is the defense. By name, not engine: a helper part whose model's first part is gone has no
# engine, and would otherwise reach the MLX branch below.
case "$selected_path" in
    *.gguf) model_alert_gguf_problem "$selected_path" && exit 0 ;;
esac
label=$(model_display_label "$selected_path")
db="$HOME/Library/Application Support/Cadabra/benchmarks.json"
py="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
helper="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.bench.py"

"$dialog_tool" "$window_uuid" $BENCH_BTN_ID omc_disable

# A model with its own MTP head (gguf_mtp_args) is measured twice: with MTP, the speed a chat
# gets, then without, so the pane can compare the two. The flags only change at launch, so each
# pass starts its own server. Each record says which (--mtp), and the pane shows the latest of
# each. Read before the lock, as a chat launch does: it is a file read, not a scan.
mtp_args=""
if [ "$engine" = "gguf" ]; then
    mtp_args="$(gguf_mtp_args "$selected_path")"
fi

err_file=$(/usr/bin/mktemp)
out_file=$(/usr/bin/mktemp)

# ── One pass, launched under the same lock real chat launches hold ────────────
# bench_pass <mtp_mode> <mtp_args>: mtp_mode is none, on or off. Sets pass_rc, pass_out and
# pass_err (the last two lines of the helper's errors, on one line).
# The sibling scan must not race a concurrent chat-window launch (both would see a world
# without the other's server and overcommit the GPU). The helper prints "launching:" to
# stderr immediately before spawning its engine process, so hold the lock from the policy
# scan until shortly after that line appears, then let the helper run to completion. The
# lock is taken again for each pass: the first pass's server is gone by then, and a chat
# window may have launched one meanwhile.
bench_pass() {
    pass_mode="$1"
    pass_mtp_args="$2"
    : >"$out_file"
    : >"$err_file"
    launch_lock_acquire

    if [ "$engine" = "gguf" ]; then
        # The benchmark passes no linked helper, so no DFlash drafter: no memory is left free for
        # one (LAUNCH_SKIP_MTP keeps gguf_drafter_file empty, in this subshell only).
        mem_args=$(LAUNCH_SKIP_MTP=true; compute_server_memory_args "$selected_path")
        echo "benchmarking gguf with policy: $mem_args, MTP: $pass_mode $pass_mtp_args"
        note=""
        # CPU-fallback numbers must not masquerade as this Mac's GPU speed for the model.
        case "$mem_args" in *"--fit off"*) note="GPU busy - measured on CPU fallback" ;; esac
        "$py" "$helper" run --engine gguf --model "$selected_path" \
            --llama-server "$OMC_APP_BUNDLE_PATH/Contents/Support/Llama.cpp/llama-server" \
            --server-args "$mem_args $pass_mtp_args" --mtp "$pass_mode" --db "$db" --label "$label" \
            --note "$note" >"$out_file" 2>"$err_file" &
    else
        "$py" "$helper" run --engine mlx --model "$selected_path" \
            --mlx-agent "$OMC_APP_BUNDLE_PATH/Contents/Support/MLX/mlx-agent" \
            --db "$db" --label "$label" >"$out_file" 2>"$err_file" &
    fi
    helper_pid=$!

    # Release the lock once the engine process exists (helper logs "launching:" just before
    # spawning it) or the helper died early; cap the hold at 30 s so a wedged helper can
    # never block real launches.
    held=0
    while [ "$held" -lt 30 ]; do
        /usr/bin/grep -q "^launching:" "$err_file" 2>/dev/null && { sleep 1; break; }
        kill -0 "$helper_pid" 2>/dev/null || break
        sleep 1; held=$((held + 1))
    done
    launch_lock_release

    wait "$helper_pid"
    pass_rc=$?
    pass_out=$(/bin/cat "$out_file")
    /bin/cat "$err_file" >&2
    pass_err=$(/usr/bin/tail -2 "$err_file" 2>/dev/null | /usr/bin/tr '\n' ' ')
}

wait_note="This can take several minutes for large models; the app stays usable meanwhile."
if [ -n "$mtp_args" ]; then
    "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID "Benchmarking ${label} with MTP (1 of 2)... ${wait_note}"
    bench_pass on "$mtp_args"
    on_rc=$pass_rc; on_out=$pass_out; on_err=$pass_err
    # The user may have selected another model during the first pass; its pane is not ours.
    current=$(pb_get "aichatv2_selected_model_${window_uuid}")
    if [ "$current" = "$selected_path" ]; then
        "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID "Benchmarking ${label} without MTP (2 of 2)... ${wait_note}"
    fi
    bench_pass off ""
    off_rc=$pass_rc; off_out=$pass_out; off_err=$pass_err
    # The second pass prints the pane with both records; if it failed, the first pass's does.
    # A failed pass is named above the results, so an older record shown below it is not
    # mistaken for this run's.
    on_failed=""
    off_failed=""
    { [ "$on_rc" = 0 ] && [ -n "$on_out" ]; } || on_failed="With MTP the benchmark failed. ${on_err}"
    { [ "$off_rc" = 0 ] && [ -n "$off_out" ]; } || off_failed="Without MTP the benchmark failed. ${off_err}"
    rc=0
    if [ -z "$off_failed" ]; then
        out=$off_out
    elif [ -z "$on_failed" ]; then
        out=$on_out
    else
        rc=1
        out=""
    fi
    nl='
'
    err_text=""
    for failed_line in "$off_failed" "$on_failed"; do
        [ -n "$failed_line" ] || continue
        if [ "$rc" = 0 ]; then
            # Markdown needs two trailing spaces for a line break.
            out="${failed_line}  ${nl}${nl}${out}"
        else
            err_text="${failed_line}${err_text:+$nl$err_text}"
        fi
    done
else
    "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID "Benchmarking ${label}... ${wait_note}"
    bench_pass none ""
    rc=$pass_rc
    out=$pass_out
    err_text="Benchmark failed. ${pass_err}"
fi

# Repaint and re-enable against the CURRENT selection: the run took minutes and the user
# may have moved on (selection.changed leaves the button alone while we're running).
current=$(pb_get "aichatv2_selected_model_${window_uuid}")
# Non-empty is not enough: the on-device row stamps a non-empty SENTINEL, so a run that finishes
# while it is selected would re-enable a button that row deliberately disables.
bench_reenable=0
if [ -n "$current" ] && [ "$(model_engine "$current")" != "foundation" ]; then
    bench_reenable=1
    # Nor for a helper file or a model without its lookup table, whose rows disable it too.
    case "$current" in
        *.gguf) [ -n "$(gguf_load_problem "$current")" ] && bench_reenable=0 ;;
    esac
fi
if [ "$bench_reenable" = 1 ]; then
    "$dialog_tool" "$window_uuid" $BENCH_BTN_ID omc_enable
fi
if [ "$current" = "$selected_path" ]; then
    if [ "$rc" = 0 ] && [ -n "$out" ]; then
        bench_pane_show "$dialog_tool" "$window_uuid" "$out"
    else
        "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID "$err_text"
    fi
else
    echo "selection moved on; result stored, pane left alone"
fi
/bin/rm -f "$err_file" "$out_file"
