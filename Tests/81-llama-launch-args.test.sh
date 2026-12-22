#!/bin/sh
# Tests/81-llama-launch-args.test.sh - the llama-server options Cadabra builds, and what a failed
# launch tells the user.
#
# llama.cpp build 12977 replaced --no-mmap with --load-mode and refuses the old spelling with
# "error: invalid argument", so a launch that passes it ends before it loads anything. That is
# how Cadabra broke when its bundled llama.cpp was updated: every model large enough for the
# memory policy to ask for a copy-load failed to start, in the chat window and in the
# benchmark alike, and the alert said only that the model might not be supported.
#
# The first section asks the bundled llama-server itself, so an update to it that renames the
# option again fails here rather than on a user's machine.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

LLAMA_SERVER="$OMC_APP_BUNDLE_PATH/Contents/Support/Llama.cpp/llama-server"
srv() { cad_call_lib aichat.server.library.sh "$@"; }

section "the copy-load option is one the bundled llama-server accepts"
# Read after the library is sourced, hence eval and the single quotes.
copy_load="$(srv eval 'printf "%s" "$llama_copy_load_args"')"
check "the library names one" "1" "$([ -n "$copy_load" ] && echo 1 || echo 0)"
if [ -x "$LLAMA_SERVER" ]; then
    # --version parses every option first, and exits 1 on one it does not know. Unquoted on
    # purpose: the option is two words.
    # shellcheck disable=SC2086
    "$LLAMA_SERVER" $copy_load --version > /dev/null 2>&1
    check "llama-server accepts \"$copy_load\"" "0" "$?"
    # The old spelling is the one that broke every copy-load: proof the check above can fail.
    "$LLAMA_SERVER" --no-mmap --version > /dev/null 2>&1
    check "and refuses the old --no-mmap" "1" "$?"
    # A helper file linked to a model (a lookup table, an MTP head) goes in with --shard.
    "$LLAMA_SERVER" --shard /nonexistent/helper.gguf --version > /dev/null 2>&1
    check "llama-server accepts --shard, which loads a linked helper file" "0" "$?"
    # A DFlash drafter linked to a model goes in with these (gguf_drafter_args).
    # shellcheck disable=SC2046
    "$LLAMA_SERVER" $(cad_call_lib aichat.library.sh gguf_drafter_args /nonexistent/drafter.gguf) --version > /dev/null 2>&1
    check "llama-server accepts the DFlash drafter options" "0" "$?"
    "$LLAMA_SERVER" --spec-type draft-nonsense --version > /dev/null 2>&1
    check "  and refuses a speculative type it does not know, so that check can fail" "1" "$?"
else
    # Support/ is not in the repository; a checkout that has not run update-cadabra.sh has no
    # engine to ask. Said rather than skipped in silence.
    check "the bundled llama-server is present (run update-cadabra.sh)" "present" "absent"
fi

section "a copy-load is recognized, for its longer health wait"
check "--load-mode none"              "0" "$(srv llama_args_copy_load '--fit-target 4096 --load-mode none --fit-ctx 8192'; echo $?)"
check "at the end of the arguments"   "0" "$(srv llama_args_copy_load '--fit-target 4096 --load-mode none'; echo $?)"
check "a mapped load is not"          "1" "$(srv llama_args_copy_load '--fit-target 4096 --fit-ctx 8192'; echo $?)"
check "nor another load mode"         "1" "$(srv llama_args_copy_load '--load-mode mmap'; echo $?)"
check "nor a word that merely contains it" "1" "$(srv llama_args_copy_load '--load-mode nonex'; echo $?)"

section "a failed launch quotes what llama-server said"
LOGS="$OMCTEST_WORK/logs"
/bin/mkdir -p "$LOGS"
printf '%s\n' 'error: invalid argument: --no-mmap' > "$LOGS/option.log"
printf '%s\n' \
    '0.00.041.642 I srv    load_model: loading model x' \
    '0.00.300.100 E llama_model_load: error loading model: unknown model architecture: qwen9' \
    '0.00.300.200 E srv    load_model: failed to load model, x.gguf' > "$LOGS/arch.log"
printf '%s\n' 'line one' 'line two' 'line three' 'line four' > "$LOGS/plain.log"
check "an option it does not know" "error: invalid argument: --no-mmap" \
    "$(srv llama_log_errors "$LOGS/option.log")"
check "a model it cannot load, without the timestamps" \
    "llama_model_load: error loading model: unknown model architecture: qwen9
srv    load_model: failed to load model, x.gguf" \
    "$(srv llama_log_errors "$LOGS/arch.log")"
check "with no error line, the last three lines" "line two
line three
line four" "$(srv llama_log_errors "$LOGS/plain.log")"
check "no log, nothing" "" "$(srv llama_log_errors "$LOGS/absent.log")"

alerts_reset
srv report_server_launch_failure "$LOGS/arch.log" > /dev/null
check "the alert carries it" "1" "$(alerts_mention 'unknown model architecture: qwen9')"
alerts_reset
srv report_server_launch_failure > /dev/null
check "and without a log it is the plain alert" "1" "$(alerts_mention 'failed to launch')"

section "a launch with MTP that fails offers to load the model without it"
printf '%s\n' '0.00.300.100 E llama_model_load: error loading model: MTP block missing nextn.eh_proj' > "$LOGS/mtp.log"
MTP_ARGS='--spec-type draft-mtp --spec-draft-n-max 2'
alerts_reset; alert_answers_reset; alert_answer 0
check "Load Without MTP asks for the launch again" "0" \
    "$(srv launch_ended_retry_without_mtp false 4242 8150 w "$LOGS/mtp.log" "$MTP_ARGS" > /dev/null; echo $?)"
check "the offer quotes llama-server" "1" "$(alerts_mention 'MTP block missing nextn.eh_proj')"
check "and asks about MTP" "1" "$(alerts_mention 'Load it without MTP')"
alerts_reset; alert_answers_reset; alert_answer 1
check "Cancel ends the launch" "11" \
    "$(srv launch_ended_retry_without_mtp false 4242 8150 w "$LOGS/mtp.log" "$MTP_ARGS" > /dev/null; echo $?)"
check "with that one alert only" "1" "$(alerts_count)"
alerts_reset; alert_answers_reset
check "a launch without MTP is not offered one" "11" \
    "$(srv launch_ended_retry_without_mtp false 4242 8150 w "$LOGS/arch.log" "" > /dev/null; echo $?)"
check "it gets the plain alert" "1" "$(alerts_mention 'unknown model architecture: qwen9')"
check "which does not mention MTP" "0" "$(alerts_mention 'without MTP')"
# A refusal by the engine's sandbox is the cause to report, not MTP.
printf '%s\n' 'Sandbox: llama-server(4242) deny(1) file-read-data /x' > "$LOGS/denials.log"
alerts_reset; alert_answers_reset
check "nor one the sandbox stopped" "11" \
    "$(srv eval "llama_denials_file='$LOGS/denials.log'; launch_ended_retry_without_mtp true 4242 8150 w '$LOGS/mtp.log' '$MTP_ARGS'" > /dev/null; echo $?)"
check "it gets the sandbox alert" "1" "$(alerts_mention 'blocked by its sandbox')"
check "which does not mention MTP" "0" "$(alerts_mention 'without MTP')"
printf '%s\n' '0.00.422.262 E llama_init_from_model: failed to initialize the context: dflash requires ctx_other to be set' > "$LOGS/drafter.log"
DRAFTER_ARGS='--spec-type draft-dflash --spec-draft-model /m/dflash-x.gguf --spec-draft-n-max 7'
alerts_reset; alert_answers_reset; alert_answer 0
check "a launch with a DFlash drafter that fails offers to load without it" "0" \
    "$(srv launch_ended_retry_without_mtp false 4242 8150 w "$LOGS/drafter.log" "$DRAFTER_ARGS" drafter > /dev/null; echo $?)"
check "  quoting llama-server" "1" "$(alerts_mention 'dflash requires ctx_other')"
check "  naming the drafter" "1" "$(alerts_mention 'Load it without the drafter')"
check "  and not MTP" "0" "$(alerts_mention 'without MTP')"
check "the relaunch skips MTP, for that launch only" "true|" \
    "$(srv eval 'launch_model_on_port() { printf "%s" "$LAUNCH_SKIP_MTP"; }; launch_model_on_port_without_mtp m w 8150; printf "|%s" "$LAUNCH_SKIP_MTP"')"

omctest_end
