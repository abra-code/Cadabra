#!/bin/sh
# aichat.library.sh
# Shared base library: OMC tool aliases, pasteboard + formatting helpers, and the
# global vars every handler needs. Kept small and sourced (directly or transitively)
# by every script. Feature-specific helpers live in dedicated libraries that source
# this one:
#   aichat.mcp.servers.library.sh  — MCP server preferences (mcp_prefs_*)
#   aichat.server.library.sh       — server/proxy launch, teardown, orphan reaping
#   aichat.model.library.sh        — model RAM checks & existing-session activation
#   aichat.model.glossary.library.sh — decodes model-name acronyms for the info panes
#   aichat.mcp.inspect.library.sh  — MCP Servers inspector window
[ -n "${__AICHAT_BASE_LIB:-}" ] && return 0
__AICHAT_BASE_LIB=1

alert="$OMC_OMC_SUPPORT_PATH/alert"
dialog="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
plister="$OMC_OMC_SUPPORT_PATH/plister"
filt="$OMC_OMC_SUPPORT_PATH/filt"
pasteboard="$OMC_OMC_SUPPORT_PATH/pasteboard"
next_command="$OMC_OMC_SUPPORT_PATH/omc_next_command"

# The one tool here that is NOT an OMC tool, and therefore the one the test harness cannot
# reach by rebuilding $OMC_OMC_SUPPORT_PATH. It is named through a variable so a test can put a
# recorder in its place; nothing else may hardcode /usr/bin/curl on the download path, or that
# path stops being testable. Everything the model downloader does - the size probe, the file
# list, and the transfers themselves - goes through this.
hf_curl="${CADABRA_CURL:-/usr/bin/curl}"

# ──────────────────────────────────────────────────────────────
# Pasteboard helpers
# ──────────────────────────────────────────────────────────────

pb_set() { "$pasteboard" "$1" set "$2"; }
pb_get() { "$pasteboard" "$1" get; }

# ──────────────────────────────────────────────────────────────
# Model-switch handoff (single-window in-place model change)
# ──────────────────────────────────────────────────────────────
# The toolbar "Model" button (aichat.model.switch), running in the chat window's context,
# arms this with the chat window UUID before opening the model selector; the selector's OK
# handler consumes it to change THAT window's model in place, with no new window: a restart of
# the pinned-port server when both models are GGUF (llama-server serves whichever model is loaded,
# so the agent never notices), and otherwise a new agent built from the new argv and primed from
# the transcript on screen. Epoch-stamped + TTL-bounded so a
# Model-button-then-Cancel can't make a later first-launch model pick look like a switch.
MODEL_SWITCH_KEY="aichatv2_model_switch"
MODEL_SWITCH_TTL=120

# model_switch_arm <chat_window_uuid> — arm the next selector OK to switch this window.
model_switch_arm() { pb_set "$MODEL_SWITCH_KEY" "$1|$(/bin/date +%s)"; }

# model_switch_disarm_for <chat_window_uuid> — drop the handoff iff it targets this window.
# Called from the chat window's close handler: a switch armed by a window that no longer
# exists must not make the selector treat the next pick as an in-place switch (it would
# either target a dead window or pop the cross-engine dialog with no conversation open).
model_switch_disarm_for() {
    local val
    val=$(pb_get "$MODEL_SWITCH_KEY")
    case "$val" in "$1|"*) pb_set "$MODEL_SWITCH_KEY" "" ;; esac
}

# model_switch_valid <armed-value> — echo the chat window UUID if the arm is well-formed and
# within MODEL_SWITCH_TTL seconds, else nothing. Window UUIDs never contain "|".
model_switch_valid() {
    local val="$1" win epoch now age
    [ -n "$val" ] || return 0
    win=${val%|*}
    epoch=${val##*|}
    case "$epoch" in ""|*[!0-9]*) return 0 ;; esac
    now=$(/bin/date +%s)
    age=$((now - epoch))
    if [ "$age" -ge 0 ] && [ "$age" -le "$MODEL_SWITCH_TTL" ]; then
        echo "$win"
    fi
}

# Where a selector keeps the arm it owns. One spelling, because six call sites spelled it by
# hand and a seventh would have been a silent no-op.
MODEL_SWITCH_ARM_PREFIX="aichatv2_switcharm_"

# model_switch_capture <selector_window_uuid> — the selector takes ownership of the arm at its
# own init, moving it out of the global key into one scoped to this selector window.
#
# THE GLOBAL KEY HOLDS ONE ARM, AND THERE CAN BE MORE THAN ONE SELECTOR. Opening a window
# before choosing its model is the ordinary way to work now, so two empty windows each sending
# their model bar to a selector is an ordinary thing to do - and while the arm was global the
# second one overwrote the first, so the model landed in the window the user was not looking
# at, and the first selector's later pick found nothing armed and opened a third window. The
# selector's Cancel had the mirror of it: it cleared the global key, disarming somebody else.
#
# Same move the MCP servers dialog makes with a queued launch, for the same reason: state that
# belongs to a dialog should live exactly as long as that dialog.
#
# THE SECOND GUARD IS THE CORRECTNESS ONE. The selector's init is a plain command in the SAME
# window, so Reload and Delete re-run it - and an unconditional capture then copied the (by now
# empty) doorstep over the arm this selector was already holding, losing the pick silently.
# That path is not hypothetical: the on-device model's own alert tells the user to press Reload
# and pick again.
#   - already holding one     -> it is ours; a doorstep arm belongs to a selector still opening
#   - nothing on the doorstep -> nothing to take. This one only saves two pasteboard forks per
#     menu-opened init; with it removed the function would write two empty values over two
#     already-empty keys. Kept for the cost, not claimed as a guard.
#
# WHAT THIS DOES NOT CLOSE: two model bars pressed before either selector's init runs. The
# doorstep holds one arm and model_switch_arm overwrites it, so the first window's arm is lost
# and the first selector captures the second window's. Scoping narrows that window from the
# whole life of both dialogs to the gap between arming and an init that does a full model-cache
# discovery - a real reduction, and not a fix. Closing it properly means making the doorstep a
# queue that inits drain in order.
model_switch_capture() {
    local pending
    pending=$(pb_get "$MODEL_SWITCH_KEY")
    [ -n "$pending" ] || return 0
    [ -z "$(pb_get "${MODEL_SWITCH_ARM_PREFIX}${1}")" ] || return 0
    pb_set "${MODEL_SWITCH_ARM_PREFIX}${1}" "$pending"
    pb_set "$MODEL_SWITCH_KEY" ""
}

# model_switch_consume_for <selector_window_uuid> — read+CLEAR this selector's own arm; echo
# the chat window UUID it names, or nothing when it is absent, malformed or stale.
model_switch_consume_for() {
    local val
    val=$(pb_get "${MODEL_SWITCH_ARM_PREFIX}${1}")
    pb_set "${MODEL_SWITCH_ARM_PREFIX}${1}" ""
    model_switch_valid "$val"
}

# model_switch_rearm_for <selector_window_uuid> <chat_window_uuid> — put an arm back, stamped
# now. For a pick this selector declined to carry out (the RAM warning), where the user is
# expected to choose again in the same selector.
model_switch_rearm_for() {
    pb_set "${MODEL_SWITCH_ARM_PREFIX}${1}" "$2|$(/bin/date +%s)"
}

# model_switch_release_for <selector_window_uuid> — drop this selector's arm and nobody else's.
model_switch_release_for() { pb_set "${MODEL_SWITCH_ARM_PREFIX}${1}" ""; }

# ──────────────────────────────────────────────────────────────
# First-model handoff (an empty chat window is handed its engine)
# ──────────────────────────────────────────────────────────────
# Which window a queued launch belongs to, when it belongs to one that is ALREADY OPEN. Empty
# is the normal case and means "open a new window for it", which is what every launch meant
# before File > New Chat Window existed.
#
# Deliberately a sibling of the launch queue rather than a field in it: the queue's format is
# read by four handlers and the MCP dialog moves it around, and widening it to carry a window
# would make every one of those a place where a window uuid could be dropped or mistaken for a
# tools flag. Two keys that travel together are easier to keep honest than one that means two
# things - and the one place they must travel together (the MCP servers dialog, which can hold
# a launch for minutes) moves both into its own window scope for exactly the same reason.
#
# No TTL of its own. Staleness is the QUEUE's question and it answers it with an epoch; this
# only says where. What it does need is disarming when its window closes, which is the chat
# window's cancel handler, below.
LOAD_TARGET_KEY="aichatv2_load_target"

# load_target_arm <chat_window_uuid> — the next queued launch lands in THIS window.
load_target_arm() { pb_set "$LOAD_TARGET_KEY" "$1"; }

# load_target_consume — read+CLEAR; echoes the window uuid, or nothing.
load_target_consume() {
    local val
    val=$(pb_get "$LOAD_TARGET_KEY")
    pb_set "$LOAD_TARGET_KEY" ""
    printf '%s' "$val"
}

# chat_window_open_mark <win> / chat_window_open_clear <win> / chat_window_is_open <win>
#
# Whether a chat window is still on screen, which nothing else here can answer: a window uuid
# is just a string, and omc_dialog_control writing to a window that is gone succeeds quietly.
#
# It exists for ONE hole, and disarming does not close that hole. A first-model launch with
# tools on is parked inside the MCP servers dialog for as long as the user needs there, in that
# dialog's OWN window scope - so a chat window closing meanwhile clears the global key and
# finds nothing to disarm. The launch then arrives for a window that no longer exists, and the
# damage is not a no-op write: chat_engine_load would start a real llama-server for it and
# leave the process orphaned. So the delivery end asks, rather than the closing end telling.
#
# Marked positively, by the window itself. A "this one is dead" marker would read as alive for
# any window whose init never ran at all.
#
# A BARE MARK, and the staleness argument is a bound rather than a mechanism. The pasteboard
# outlives the app and only the close handler clears this, so a crash leaves a "1" behind
# forever. That cannot mislead anyone: window uuids are freshly minted per window and never
# reused, so a stale mark names a uuid nothing will ever ask about again. For it to do harm the
# GLOBAL load target would have to name that same dead uuid at the same time - and the one path
# that can park a launch past a window's death, the MCP servers dialog, dies with the app that
# crashed. Verifying the mark instead would mean recording the app's pid (OMC_APP_PROCESS_ID,
# with its start time as the server registry does), which the bound above makes unnecessary.
chat_window_open_mark()  { pb_set "aichatv2_open_${1}" "1"; }
chat_window_open_clear() { pb_set "aichatv2_open_${1}" ""; }
chat_window_is_open()    { [ "$(pb_get "aichatv2_open_${1}")" = "1" ]; }

# load_target_disarm_for <chat_window_uuid> — drop the handoff iff it names this window.
# Called when a chat window closes: a launch aimed at a window that no longer exists would
# otherwise be delivered to nothing, and - worse - would divert the NEXT ordinary model pick
# away from opening its own window.
load_target_disarm_for() {
    case "$(pb_get "$LOAD_TARGET_KEY")" in "$1") pb_set "$LOAD_TARGET_KEY" "" ;; esac
}

# ──────────────────────────────────────────────────────────────
# Launch handoff (model selector / Open... -> chat window)
# ──────────────────────────────────────────────────────────────
# ONE pasteboard entry carries a queued model launch: "model_path|use_tools|epoch". A single
# key keeps the model and its tools decision atomic (they can never desync the way two
# separate keys could), and the epoch makes staleness detectable - the pasteboard persists
# across app relaunches, so every reader validates before trusting. use_tools is "true" or
# "false". Model paths may contain "|"; parsing peels fields from the RIGHT so only the last
# two "|" are structural.
#
# This supersedes the bare AICHATV2_MODEL_PATH handoff: the ACP transport needs the tools
# decision at the same instant it needs the model (it builds the agent argv from both), and
# the old scheme carried only the path. AICHATV2_MODEL_PATH is still honored as a fallback
# by the chat init (Finder drops onto the app arrive that way, with no tools decision).
#
# The MCP servers dialog, when the selector routes a tools-on launch through it, moves the
# queue into its own window-scoped key (aichatv2_launch_<window>) at init: the pending launch
# then lives exactly as long as that dialog, a concurrently queued launch from another entry
# point can't clobber it, and a quit/crash with the dialog open leaves no armed global queue.
LAUNCH_QUEUE_KEY="aichatv2_launch_queue"
LAUNCH_QUEUE_TTL=120

# launch_queue_arm <model_path> <use_tools> — queue a launch (re-arming refreshes the epoch).
launch_queue_arm() { pb_set "$LAUNCH_QUEUE_KEY" "$1|$2|$(/bin/date +%s)"; }

# launch_queue_clear — drop any queued launch.
launch_queue_clear() { pb_set "$LAUNCH_QUEUE_KEY" ""; }

# launch_queue_consume — read+CLEAR the queue; echo "model_path|use_tools" only if armed
# within LAUNCH_QUEUE_TTL seconds (every hop that arms it chains to its reader immediately),
# else "". Stale or malformed queues are dropped. Split the result with
# launch_queue_model / launch_queue_tools.
launch_queue_consume() {
    local val rest epoch now age
    val=$(pb_get "$LAUNCH_QUEUE_KEY")
    [ -n "$val" ] || return 0
    launch_queue_clear
    rest=${val%|*}
    epoch=${val##*|}
    case "$epoch" in ""|*[!0-9]*) return 0 ;; esac
    now=$(/bin/date +%s)
    age=$((now - epoch))
    if [ "$age" -ge 0 ] && [ "$age" -le "$LAUNCH_QUEUE_TTL" ]; then
        echo "$rest"
    fi
}

# launch_queue_model / launch_queue_tools <"model_path|use_tools"> — split a consumed queue.
launch_queue_model() { printf '%s' "${1%|*}"; }
launch_queue_tools() { printf '%s' "${1##*|}"; }

# ──────────────────────────────────────────────────────────────
# First-run Hugging Face handoff (start window -> browser -> picker)
# ──────────────────────────────────────────────────────────────
# The start window's Download Models button, pressed on a Mac with no model installed (see
# aichat.start.choose.sh), opens a Hugging Face browser that explains itself: downloading a
# model is the one thing that user has to do first. This marks that browser so its close
# handler can hand over to the picker - the model just downloaded is then one click from a
# chat, rather than behind a menu the user has no reason to go looking in.
#
# ARMED GLOBALLY, THEN CAPTURED PER WINDOW: the same two-step model_switch_capture uses, for
# the same reason. The arming side is the start window's handler, which has no uuid of the
# browser to scope the key to because that window does not exist yet. The browser's init runs
# milliseconds later, inside that window, and moves the mark into the window's own scope -
# after which a second browser opened from the menu cannot consume a mark that is not about it.
#
# No TTL, unlike the switch arm. Nothing user-driven sits between the arm and the capture -
# it is one command hop - and a global mark left behind by a window whose init never ran is
# claimed by the next browser to open, which opens the picker once, extra, and clears it.
HF_FIRST_RUN_KEY="aichatv2_hf_first_run"
HF_FIRST_RUN_PREFIX="aichatv2_hf_first_run_"

# hf_first_run_arm / hf_first_run_clear - the next Hugging Face browser to open is, or is not,
# the first-run one.
#
# THE MAIN COMMAND CLEARS IT ON EVERY LAUNCH, and the start window's Download Models button is
# the only one that arms it (aichat.start.choose.sh, on a Mac with no model). That is what
# bounds the one hole a persistent pasteboard leaves: an arm stranded by a crash between the
# button and the browser's init would otherwise still be sitting there months later, and the
# next browser opened from the menu - on a Mac now full of models - would capture it and
# announce that nothing is installed. Clearing on every launch means a stale arm cannot outlive
# the launch after the one that stranded it.
hf_first_run_arm()   { pb_set "$HF_FIRST_RUN_KEY" "1"; }
hf_first_run_clear() { pb_set "$HF_FIRST_RUN_KEY" ""; }

# hf_first_run_capture <hf_window_uuid> - take ownership of a global arm, moving it into this
# window's scope. Returns 0 only when there WAS one, so the browser's init can use the same
# call to decide whether to say why the window opened.
hf_first_run_capture() {
    [ "$(pb_get "$HF_FIRST_RUN_KEY")" = "1" ] || return 1
    pb_set "$HF_FIRST_RUN_KEY" ""
    pb_set "${HF_FIRST_RUN_PREFIX}${1}" "1"
    return 0
}

# hf_first_run_armed_for <hf_window_uuid> - 0 if this window is the first-run browser. A PEEK,
# and the reason there is one: the download handler asks so that what it says AFTER a download
# can name what closing the window will actually do, and asking must not be what spends the mark.
hf_first_run_armed_for() { [ "$(pb_get "${HF_FIRST_RUN_PREFIX}${1}")" = "1" ]; }

# hf_first_run_consume_for <hf_window_uuid> - read+CLEAR this window's mark; 0 if this was the
# first-run browser. Cleared on read, so a close handler that runs twice chains once.
hf_first_run_consume_for() {
    hf_first_run_armed_for "$1" || return 1
    pb_set "${HF_FIRST_RUN_PREFIX}${1}" ""
    return 0
}

# chat_inject_empty <win> — clear the embedded Chat (id 1) to an empty conversation.
# The Chat element's reconcileRestoredContent DEDUPES a re-injected transcript that equals
# the last one, and live-typed turns never update its "last loaded" transcript - so a plain
# {"items":[]} injected twice with typing in between is dropped and the second clear no-ops.
# We disambiguate with a per-window monotonic counter in the transcript "title" (app-owned,
# never rendered by the element, never persisted), so consecutive clears always differ.
# (macOS `date` has no %N, so a timestamp nonce could collide within one second - hence a
# counter.) Under ACP an empty inject clears the DISPLAY AND the agent's context: the element
# seeds the wire from the loaded transcript, so New Chat really does start the model fresh.
# (The old openai-sse transport cleared only the display - that caveat died with the flip.)
chat_inject_empty() {
    local win="$1" seq
    seq=$(pb_get "aichatv2_clearseq_${win}")
    case "$seq" in ""|*[!0-9]*) seq=0 ;; esac
    seq=$((seq + 1))
    pb_set "aichatv2_clearseq_${win}" "$seq"
    "$dialog" "$win" 1 omc_set_state content "{\"version\":1,\"items\":[],\"title\":\"__cleared-${seq}__\"}"
}

# ──────────────────────────────────────────────────────────────
# "Loading model" overlay (native, over the chat)
# ──────────────────────────────────────────────────────────────
# chat_loading_overlay_show <win> <model-label> / chat_loading_overlay_hide <win>
# Insert / remove an indeterminate ProgressView spinner into the chat window's ZStack overlay
# slot (id 550, sits ON TOP of the Chat) while llama-server loads a model. A title-only
# ProgressView renders as a spinner + label. This lives in the applet because the Chat element
# CANNOT know about model loading - its transport is not built until the config is injected
# AFTER the /health probe, i.e. after the load already succeeded. (The element does know when it
# is awaiting a REPLY; that is a separate, component-level concern.)
#
# THE ONLY PLACE A LOAD CAN SAY ANYTHING, and that is why the note below exists. The window title
# used to carry this - and every other transient status - but it sits in the narrow strip above
# the sidebar, where a model name or a conversation title is truncated to nothing useful. The
# title is now the app's name and stays that way (declared as WINDOW_TITLE in Command.json and
# written by nobody); the overlay is where a load has room to describe itself.
CHAT_OVERLAY_SLOT_ID=550
CHAT_OVERLAY_ELEM_ID=551
chat_loading_overlay_show() {
    "$dialog" "$1" "$CHAT_OVERLAY_SLOT_ID" omc_insert_element \
        "{\"type\":\"ProgressView\",\"id\":${CHAT_OVERLAY_ELEM_ID},\"properties\":{\"title\":\"Loading $2…\"}}"
}
# chat_loading_overlay_note <win> <text> - relabel the spinner already on screen.
# A no-op when no overlay is showing: the element id does not exist, and the write is dropped.
chat_loading_overlay_note() {
    "$dialog" "$1" "$CHAT_OVERLAY_ELEM_ID" omc_set_property "title" "$2"
}
chat_loading_overlay_hide() {
    "$dialog" "$1" "$CHAT_OVERLAY_ELEM_ID" omc_remove_element
}

# ──────────────────────────────────────────────────────────────
# Formatting helpers
# ──────────────────────────────────────────────────────────────

# format_bytes <bytes>  ->  human-readable string (KB / MB / GB)
format_bytes() {
    local bytes="$1"
    if [ "$bytes" -ge 1073741824 ] 2>/dev/null; then
        printf "%.1f GB" "$(echo "scale=4; $bytes/1073741824" | /usr/bin/bc -l 2>/dev/null)"
    elif [ "$bytes" -ge 1048576 ] 2>/dev/null; then
        printf "%.0f MB" "$(echo "scale=0; $bytes/1048576" | /usr/bin/bc -l 2>/dev/null)"
    else
        printf "%d KB" "$(echo "scale=0; $bytes/1024" | /usr/bin/bc -l 2>/dev/null)"
    fi
}

# --------------------------------------------------------------
# Split GGUF models
# --------------------------------------------------------------
# A model too large for one file is published in parts, named the way llama.cpp's gguf-split
# names them: "<stem>-00001-of-00003.gguf", "<stem>-00002-of-00003.gguf", and so on.
# llama-server is given the FIRST part and opens the others itself, from the same folder and
# under exactly those names. So in Cadabra a split model IS its first part: that is the path
# the picker lists, the loader passes and the history records, and the other parts go with it.
# They are counted in its size, downloaded with it and deleted with it.
#
# A part other than the first is never a model of its own, and neither is a first part whose
# other parts are not all on disk: llama-server cannot load it. That is the same rule the
# downloader keeps for a single file, that a model still arriving must not look like a model.
# inference_sandbox.py matches the same five-digit names when it lets llama-server read them.

GGUF_SPLIT_SUFFIX_GLOB='-[0-9][0-9][0-9][0-9][0-9]-of-[0-9][0-9][0-9][0-9][0-9].gguf'

# gguf_strip_zeros <digits> -> the number without its leading zeros ("00002" -> "2").
# Not $((...)): the shell reads a leading 0 as octal, and "00008" is not a valid octal number.
gguf_strip_zeros() {
    local _digits="$1"
    while :; do
        case "$_digits" in
            0?*) _digits="${_digits#0}" ;;
            *) break ;;
        esac
    done
    printf '%s\n' "$_digits"
}

# gguf_split_count <path> -> the number of parts when <path> is named as one part of a split
# model. Prints nothing and returns 1 for any other name.
gguf_split_count() {
    case "${1##*/}" in
        *$GGUF_SPLIT_SUFFIX_GLOB) ;;
        *) return 1 ;;
    esac
    local _count="${1%.gguf}"
    _count="$(gguf_strip_zeros "${_count##*-of-}")"
    [ "$_count" != 0 ] || return 1
    printf '%s\n' "$_count"
}

# gguf_split_index <path> -> which part <path> is (1 for the first). Prints nothing and returns
# 1 when <path> is not named as a part.
gguf_split_index() {
    gguf_split_count "$1" > /dev/null || return 1
    local _index="${1%-of-[0-9][0-9][0-9][0-9][0-9].gguf}"
    gguf_strip_zeros "${_index##*-}"
}

# gguf_is_extra_part <path> -> 0 when <path> is a part of a split model other than the first.
gguf_is_extra_part() {
    local _index
    _index="$(gguf_split_index "$1")"
    [ -n "$_index" ] && [ "$_index" != 1 ]
}

# gguf_part_paths <path> -> every file of the model <path> belongs to, first part first, one
# per line; <path> alone for a model in one file. The names are generated rather than searched
# for, because they are exactly the names llama-server will open.
gguf_part_paths() {
    local _count
    _count="$(gguf_split_count "$1")"
    if [ -z "$_count" ]; then
        printf '%s\n' "$1"
        return 0
    fi
    local _stem="${1%$GGUF_SPLIT_SUFFIX_GLOB}"
    local _total="${1%.gguf}"
    _total="${_total##*-of-}"
    local _i
    _i=1
    while [ "$_i" -le "$_count" ]; do
        printf '%s-%05d-of-%s.gguf\n' "$_stem" "$_i" "$_total"
        _i=$((_i + 1))
    done
}

# gguf_first_part <path> -> the file to load for the model <path> belongs to.
gguf_first_part() {
    gguf_part_paths "$1" | /usr/bin/head -n 1
}

# gguf_parts_missing <path> -> the files of <path>'s model that are not on disk, one per line.
# Nothing when the model is whole.
gguf_parts_missing() {
    local _part
    gguf_part_paths "$1" | while IFS= read -r _part; do
        [ -f "$_part" ] || printf '%s\n' "$_part"
    done
}

# gguf_is_whole_model <path> -> 0 when <path> is a GGUF llama-server can load as given: a file
# on disk that is either a model in one file, or the first part of a split model whose other
# parts are all beside it.
gguf_is_whole_model() {
    [ -f "$1" ] || return 1
    # The common case first, and without a subshell: model_engine asks this of every .gguf.
    case "${1##*/}" in
        *$GGUF_SPLIT_SUFFIX_GLOB) ;;
        *) return 0 ;;
    esac
    gguf_is_extra_part "$1" && return 1
    local _missing
    _missing="$(gguf_parts_missing "$1")"
    [ -z "$_missing" ]
}

# gguf_model_bytes <path> -> the size of the whole model in bytes: all parts of a split one.
# -L because a file pulled by huggingface_hub is a link into the repository's blobs folder. A
# part that is not on disk counts as 0, so the sum is what is there.
gguf_model_bytes() {
    local _total=0
    local _part _size
    while IFS= read -r _part; do
        [ -n "$_part" ] || continue
        _size=$(/usr/bin/stat -f%z -L "$_part" 2>/dev/null)
        case "$_size" in ''|*[!0-9]*) _size=0 ;; esac
        _total=$((_total + _size))
    done <<EOF
$(gguf_part_paths "$1")
EOF
    printf '%s\n' "$_total"
}

# The GGUF header reader, a native tool built from Tools/gguf-info (its main.swift says what each
# fact means and why). Native because Cadabra reads every listed model's header: the Python
# reader it replaced took about 200 ms a model, this one about 7.
GGUF_INFO_TOOL="$OMC_APP_BUNDLE_PATH/Contents/Support/gguf-info"

# gguf_info_facts <path> -> what gguf-info reads from the model's header, all parts of a split
# one: key=value lines (tools, lazy_bytes, mtp, arch, context_length and the rest). Nothing when
# the reader cannot run, which every helper below takes as the safe answer.
#
# One read serves every helper: gguf_info_load keeps the facts of one model in GGUF_INFO_PATH and
# GGUF_INFO_FACTS, and helpers asked about that path use them. Call it in the handler's own shell,
# before the helpers: they often run in $(...), whose assignments are lost, but which inherits
# these. A handler is a short-lived process about one model at a time, so nothing goes stale.
GGUF_INFO_PATH=""
GGUF_INFO_FACTS=""
gguf_info_facts() {
    if [ -n "$GGUF_INFO_PATH" ] && [ "$GGUF_INFO_PATH" = "$1" ]; then
        printf '%s\n' "$GGUF_INFO_FACTS"
        return 0
    fi
    [ -x "$GGUF_INFO_TOOL" ] || return 0
    # Every part is read: the lookup table and the MTP tensors can be in any of them. Paths go
    # one per line into the positional parameters, which keeps their spaces.
    local _parts="$(gguf_part_paths "$1")"
    local _part
    set --
    while IFS= read -r _part; do
        [ -n "$_part" ] && set -- "$@" "$_part"
    done <<EOF
$_parts
EOF
    [ $# -gt 0 ] || return 0
    # --links: the helper files linked to the model are read as more of its parts.
    "$GGUF_INFO_TOOL" facts --links "$GGUF_HELPER_LINKS" "$@" 2>/dev/null
}

# gguf_file_facts <file> -> gguf-info's facts of this one file, whatever model it belongs to:
# for a part whose model is not all on disk, where gguf_info_facts would read nothing.
gguf_file_facts() {
    [ -x "$GGUF_INFO_TOOL" ] || return 0
    "$GGUF_INFO_TOOL" facts "$1" 2>/dev/null
}

# gguf_info_load <path> -> nothing; keeps the facts of <path> for the helpers (see above).
gguf_info_load() {
    GGUF_INFO_FACTS="$(gguf_info_facts "$1")"
    GGUF_INFO_PATH="$1"
}

# gguf_info_fact <path> <key> -> one fact's value, or nothing.
gguf_info_fact() {
    gguf_info_facts "$1" | /usr/bin/sed -n "s/^$2=//p"
}

# gguf_memory_bytes <path> -> the bytes of the model that llama.cpp loads, for every decision
# about memory: its files (gguf_model_bytes) less the lookup table some architectures carry
# that llama.cpp reads on demand from disk instead (lazy_bytes in gguf-info says which, and
# why). For Qwen4-35B-A3B UD-IQ2_XS that is 12.0 of 22.8 GiB, which decides whether it fits a
# 32 GB Mac. The file size is still what the picker shows and what a download or delete counts.
gguf_memory_bytes() {
    local _total="$(gguf_model_bytes "$1")"
    # The helper files linked to the model load with it, and lazy_bytes counts a linked table.
    local _helpers="$(gguf_info_fact "$1" helper_bytes)"
    case "$_helpers" in ''|*[!0-9]*) _helpers=0 ;; esac
    # helper_bytes counts a linked drafter too, which a launch leaves out when the model has its
    # own MTP head or speculative decoding is off (gguf_drafter_file): then it takes no memory.
    local _linked_drafter="$(gguf_info_fact "$1" drafter_file)"
    if [ -n "$_linked_drafter" ]; then
        local _loaded_drafter="$(gguf_drafter_file "$1")"
        if [ -z "$_loaded_drafter" ]; then
            local _drafter_bytes
            _drafter_bytes="$(/usr/bin/stat -f%z -L "$_linked_drafter" 2>/dev/null)"
            case "$_drafter_bytes" in ''|*[!0-9]*) _drafter_bytes=0 ;; esac
            _helpers=$((_helpers - _drafter_bytes))
            [ "$_helpers" -lt 0 ] && _helpers=0
        fi
    fi
    _total=$((_total + _helpers))
    local _lazy="$(gguf_info_fact "$1" lazy_bytes)"
    case "$_lazy" in ''|*[!0-9]*) _lazy=0 ;; esac
    if [ "$_lazy" -gt "$_total" ]; then
        _lazy=0
    fi
    printf '%s\n' "$(( _total - _lazy ))"
}

# gguf_mtp_args <path> -> the llama-server options that turn on speculative decoding with the
# model's own multi-token prediction (MTP) head, or nothing when it has none (mtp in
# gguf-info says how that is told, and why asking for MTP on a model without it is fatal).
# Draft depth 2, not llama.cpp's default 3: Unsloth's Qwen4-35B-A3B figures put acceptance at
# about 68% for 2 drafted tokens and about 50% for 3, where rejected drafts cost more than they
# save.
gguf_mtp_args() {
    local _has="$(gguf_info_fact "$1" mtp)"
    if [ "$_has" = "1" ]; then
        printf '%s\n' "--spec-type draft-mtp --spec-draft-n-max 2"
    fi
}

# ── Helper files ──────────────────────────────────────────────────────────────
# Some models are published without part of what they load, and that part comes as a GGUF file
# of its own: the per-layer lookup table, or an MTP head (role and needs_table in gguf-info).
# A third kind, the DFlash drafter, is a small model of its own made to speed up one particular
# model: it drafts several tokens ahead and the model checks them in one pass. Such a helper is
# never a chat model. The picker lists it after every model, with a puzzle
# piece, so its size is visible and it can be deleted, and nothing loads it as a model.

# gguf_helper_role <path> -> "table", "mtp" or "drafter" when <path> is a helper file on its own,
# nothing otherwise. A part of a split model that is all on disk belongs to that model and is not one:
# every second part of Unsloth's Qwen4 quants holds only the table, and is listed with its model.
gguf_helper_role() {
    case "$1" in *.gguf) ;; *) return 0 ;; esac
    [ -f "$1" ] || return 0
    local _role=""
    if gguf_is_whole_model "$1"; then
        _role="$(gguf_info_fact "$1" role)"
    else
        local _first="$(gguf_first_part "$1")"
        gguf_is_whole_model "$_first" && return 0
        _role="$(gguf_file_facts "$1" | /usr/bin/sed -n 's/^role=//p')"
    fi
    case "$_role" in
        table|mtp|drafter) printf '%s\n' "$_role" ;;
    esac
}

# Which helper file each model loads beside its own, as the user linked them (helper_links.py
# says what the store holds). gguf_info_facts reads a linked file as one more part of the model,
# so a model linked to its table no longer needs one, and the launch passes it with --shard.
GGUF_HELPER_LINKS="$HOME/Library/Application Support/Cadabra/helper-links.json"

# helper_links <command> <args...> -> runs helper_links.py on the store. Nothing, and status 1,
# when it cannot run.
helper_links() {
    local _py="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
    local _tool="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/helper_links.py"
    if [ ! -x "$_py" ] || [ ! -f "$_tool" ]; then
        return 1
    fi
    "$_py" -I -B "$_tool" --store "$GGUF_HELPER_LINKS" "$@"
}

# gguf_helper_files <model> -> the usable helper files linked to <model> that llama-server loads
# as parts of it (--shard), one path per line: not the drafter, a model of its own
# (gguf_drafter_file). Without the MTP head for the relaunch without speculative decoding
# (LAUNCH_SKIP_MTP, aichat.server.library.sh), which is then the launch the model had before the
# head was linked.
gguf_helper_files() {
    if [ "$LAUNCH_SKIP_MTP" = "true" ]; then
        helper_links get "$1" 2>/dev/null | /usr/bin/awk -F'\t' '$1 != "mtp" && $1 != "drafter"' | /usr/bin/cut -f2-
        return 0
    fi
    helper_links get "$1" 2>/dev/null | /usr/bin/awk -F'\t' '$1 != "drafter"' | /usr/bin/cut -f2-
}

# gguf_drafter_file <model> -> the DFlash drafter a launch of <model> loads: the one linked to it
# (drafter_file in gguf-info: linked, at its path, the size it was linked at), or nothing.
# Nothing for the relaunch without speculative decoding (LAUNCH_SKIP_MTP), and nothing for a
# model with its own MTP head (gguf_mtp_args): llama-server runs one kind of speculative
# decoding at a time, and the head, trained with the model, guesses far better. On Qwen4-35B-A3B
# (M1 Pro, llama.cpp b13368) MTP made chats 1.05-1.47x faster where Unsloth's DFlash drafter
# for it made them 0.61-1.05x: a mixture-of-experts model pays for each drafted token it checks.
# The drafter stays linked; Model Info says it is not used.
gguf_drafter_file() {
    [ "$LAUNCH_SKIP_MTP" = "true" ] && return 0
    local _mtp="$(gguf_mtp_args "$1")"
    [ -n "$_mtp" ] && return 0
    gguf_info_fact "$1" drafter_file
}

# How many tokens the drafter drafts at a time. 7 measured best for Muse Glimmer 1.5 30B with its
# DFlash-2 drafter on an M1 Pro with llama.cpp b13368: 2.3x on an edit, 1.7x on a summary, 2.5x
# on code, against 3 and 15, both slower (InterpreterApp/Private/spike/dflash-bench).
GGUF_DRAFTER_DRAFT_MAX=7

# gguf_drafter_args <drafter> -> the llama-server options that load <drafter> for speculative
# decoding, one per line (a path may hold spaces), or nothing for no drafter. draft-dflash runs
# any drafter of the dflash architecture: llama.cpp picks DFlash, DFlash-2 or DSpark from the
# file's own header.
gguf_drafter_args() {
    [ -n "$1" ] || return 0
    printf '%s\n' --spec-type draft-dflash --spec-draft-model "$1" --spec-draft-n-max "$GGUF_DRAFTER_DRAFT_MAX"
}

# The memory rule of the launch (compute_server_memory_args, aichat.server.library.sh), in MiB of
# a Mac with <ram mib>: the most the GPU may take (cap), and what is always left free (reserve).
memory_cap_mib() { printf '%s\n' $(( $1 * 74 / 100 )); }
memory_reserve_mib() {
    local _reserve=$(( $1 / 8 ))
    [ "$_reserve" -lt 2048 ] && _reserve=2048
    [ "$_reserve" -gt 6144 ] && _reserve=6144
    printf '%s\n' "$_reserve"
}

# gguf_drafter_need_mib <model bytes> <drafter bytes> -> about how much memory the model takes on
# the GPU with its DFlash drafter: both files, the drafter's 1 GiB for its context and buffers
# (compute_server_memory_args), and 1 GiB for the model's own context at the shortest the launch
# lets --fit shrink it to (--fit-ctx 8192).
gguf_drafter_need_mib() {
    printf '%s\n' $(( $1 / 1048576 + $2 / 1048576 + 1024 + 1024 ))
}

# gguf_drafter_budget_mib -> what this Mac lets a model use on the GPU with nothing else loaded.
gguf_drafter_budget_mib() {
    local _bytes="$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null)"
    case "$_bytes" in ''|*[!0-9]*) printf '0\n'; return 0 ;; esac
    local _ram=$(( _bytes / 1048576 ))
    printf '%s\n' $(( $(memory_cap_mib "$_ram") - $(memory_reserve_mib "$_ram") ))
}

# gguf_helper_candidates <model> <role> -> the GGUF files under the model folders that can serve
# <model> as its <role> (gguf-info fits: the shapes llama.cpp requires), one path per line.
# The model's own parts are not candidates. Reads every other file's header once.
gguf_helper_candidates() {
    [ -x "$GGUF_INFO_TOOL" ] || return 0
    local _model="$1"
    local _role="$2"
    local _parts="$(gguf_part_paths "$_model")"
    local _files
    _files="$(model_scan_roots | while IFS= read -r _root; do
        [ -d "$_root" ] && /usr/bin/find -L "$_root" -name '*.gguf' -type f 2>/dev/null
    done | /usr/bin/sort -u)"
    local _file _part
    set --
    while IFS= read -r _part; do
        [ -n "$_part" ] && set -- "$@" "$_part"
    done <<EOF
$_parts
EOF
    set -- "$@" --
    while IFS= read -r _file; do
        [ -n "$_file" ] || continue
        # llama-server splits a --shard value at its commas (helper_apply refuses such a file).
        # A drafter goes in with --spec-draft-model, one path, so it may have one.
        case "$_role:$_file" in drafter:*) ;; *,*) continue ;; esac
        case "
$_parts
" in *"
$_file
"*) continue ;; esac
        set -- "$@" "$_file"
    done <<EOF
$_files
EOF
    "$GGUF_INFO_TOOL" fits "$_role" "$@" 2>/dev/null
}

# gguf_helper_fits <model> <role> <file> -> <file> when it can serve <model> as its <role>,
# nothing otherwise.
gguf_helper_fits() {
    [ -x "$GGUF_INFO_TOOL" ] || return 0
    local _parts="$(gguf_part_paths "$1")"
    local _role="$2"
    local _file="$3"
    local _part
    set --
    while IFS= read -r _part; do
        [ -n "$_part" ] && set -- "$@" "$_part"
    done <<EOF
$_parts
EOF
    "$GGUF_INFO_TOOL" fits "$_role" "$@" -- "$_file" 2>/dev/null
}

# gguf_role_label <role> -> how the list and Model Info name a helper's role.
gguf_role_label() {
    case "$1" in
        table)   printf '%s\n' "Embedding table" ;;
        mtp)     printf '%s\n' "MTP head" ;;
        drafter) printf '%s\n' "DFlash drafter" ;;
    esac
}

# gguf_needs_table <path> -> 0 when the model needs a per-layer lookup table it does not hold.
gguf_needs_table() {
    [ "$(gguf_info_fact "$1" needs_table)" = "1" ]
}

# gguf_load_problem <path> -> why llama-server cannot load <path> as a chat model, as text for
# an alert: it is a helper file, or a model published without its lookup table. Nothing
# otherwise. Asked before a launch, so the user reads this rather than llama-server's
# "tensor 'per_layer_token_embd.weight' not found".
gguf_load_problem() {
    local _name="$(/usr/bin/basename "$1" .gguf)"
    local _role="$(gguf_helper_role "$1")"
    case "$_role" in
        table)
            printf '"%s" is not a model. It holds the per-layer embedding table that some models load beside their own file, so it cannot be chatted with on its own.\n' "$_name"
            return 0 ;;
        mtp)
            printf '"%s" is not a model. It holds a multi-token prediction (MTP) head that a model can load beside its own file to generate faster, so it cannot be chatted with on its own.\n' "$_name"
            return 0 ;;
        drafter)
            printf '"%s" is a DFlash drafter, not a chat model. A drafter is a small companion model made for one particular model: it guesses several words ahead, and that model checks the guesses in one step, so it answers faster. It cannot be chatted with on its own.\n\nTo use it, select the model it was made for and link the drafter under Model Info in Local Models. A model with its own multi-token prediction (MTP) head uses that instead.\n' "$_name"
            return 0 ;;
    esac
    if gguf_needs_table "$1"; then
        printf '"%s" was published without its per-layer embedding table, and cannot load without one.\n\nThe table comes as a separate GGUF file, often the last part of the base model'"'"'s split download. Choose it under Model Info in Local Models.\n' "$_name"
    fi
}

# gguf_split_problem <path> -> why a part of a split model cannot be loaded as given, as text
# for an alert: it is not the first part, or parts are missing. Nothing when neither is true.
gguf_split_problem() {
    local _count
    _count="$(gguf_split_count "$1")"
    [ -n "$_count" ] || return 0
    local _index="$(gguf_split_index "$1")"
    local _first="$(gguf_first_part "$1")"
    if [ "$_index" != 1 ]; then
        printf 'This file is part %s of a model split into %s files. Open the first part, "%s", which loads the others from the same folder.\n' \
            "$_index" "$_count" "${_first##*/}"
        return 0
    fi
    local _missing
    _missing="$(gguf_parts_missing "$1")"
    [ -n "$_missing" ] || return 0
    printf 'This model is split into %s files, which must all be in the same folder. Missing:\n%s\n' \
        "$_count" "$(printf '%s\n' "$_missing" | /usr/bin/sed 's#.*/#  #')"
}

# ──────────────────────────────────────────────────────────────
# Globals
# ──────────────────────────────────────────────────────────────

APPLET_NAME="Cadabra"

# when no model is bundled with the app:
AICHAT_MODEL_PATH=""

# when a model is bundled with the app:
# AICHAT_MODEL_PATH="$OMC_APP_BUNDLE_PATH/Contents/Resources/LFM2-1.2B-F16.gguf"

# "$HOME", not "/Users/$USER". The same path for a normal account, and the two
# differ in every way that matters: $USER is an identity, so a path spelled from
# it is not the account's home but a guess about where the account's home is -
# wrong for a relocated or network home, and unreachable by the one mechanism
# that isolates state under test, which redirects $HOME. This was the last path
# in the app spelled the other way, and it is why the terminate handler's
# registry teardown could not be covered by a test at all: it would have pruned
# the running app's real registry.
prefs="$HOME/Library/Preferences/com.abracode.Cadabra-servers.plist"
# Multi-model: each gguf chat window runs its OWN llama-server on its OWN port, so several
# models can be loaded at once (RAM permitting - see warn_ram_pressure_for_new_model). A free
# port is claimed from this range at window init (find_free_port_in) and stashed per-window
# (aichatv2_port_<win>); a window keeps that port for as long as it has a server, so an
# in-place gguf->gguf switch relaunches on the SAME port and needs no re-inject. A switch
# to a model that runs no server stops that server and gives the port back.
# Range chosen clear of v1's 8088-8097 (llama) and 8101-8140 (mcp) so v1 and the
# merged app coexist. (Was a single pinned 8099 in S1 - one active model at a time.)
LLAMA_PORT_RANGE_START="8150"
LLAMA_PORT_RANGE_END="8189"
mcp_app_support="$HOME/Library/Application Support/Cadabra"
# Cadabra's own short-lived files (a handler's error text, a window's cached rows, a sheet's
# JSON) go into a folder of Cadabra's, never into $TMPDIR. The Local server's sandbox may write
# to $TMPDIR (Agentic Session Tools grants it by default), so a file there under a name Cadabra
# later writes or reads is the sandboxed tools' to plant: through a symbolic link Cadabra's
# write lands on any file of the user's, and a file they changed is read back as Cadabra's own.
# None of the sandbox's default paths reaches this folder. app.did.launch.sh removes what a
# crash left in it.
cadabra_run_dir="$mcp_app_support/Run"

# aichat_window_only  ->  ends the handler, status 0, unless a window ran it. OMC runs any command
# of Command.json by its id for a link (cadabra://exe?commandID=<id>), which any web page or
# document can hold, with no window and so with none of the window's values: a handler that
# stores a control's value, or acts on the window that closed, would then store its fallback
# values or act on no window at all. Called first by such handlers. A handler another one chains
# to (omc_next_command), or the application itself runs, has no window either and must not call it.
aichat_window_only() {
    if [ -z "${OMC_ACTIONUI_WINDOW_UUID:-}" ]; then
        echo "[$(/usr/bin/basename "$0")] not run by a window; nothing done"
        exit 0
    fi
}

# cadabra_run_file <name>  ->  the path of such a file, its folder made first.
cadabra_run_file() {
    [ -d "$cadabra_run_dir" ] || /bin/mkdir -p "$cadabra_run_dir" 2>/dev/null
    printf '%s/%s\n' "$cadabra_run_dir" "$1"
}

# Chat history store root (per-session dirs; see aichat.history.library.sh + history_store.py).
history_root="$mcp_app_support/History"

# The one settings file. Application data the user configured - which MCP servers are on and
# what they may reach, and which external ACP agent to run - NOT a macOS preference, so it
# lives here rather than in ~/Library/Preferences, and in ONE file rather than a plist per
# feature. Emphatically not com.abracode.Cadabra.plist: cfprefsd caches and rewrites that
# domain wholesale on its own schedule, so a script writing it behind cfprefsd's back either
# loses its write or clobbers the system's.
#
# THREE SUBTREES, THREE OWNERS, ONE FILE. /servers + /allow-network belong to the MCP library,
# /agents to the ACP agents library, and /recent-models to the model library. None may assume
# it owns the file: see mcp_prefs_write_defaults, which used to begin with `rm -f` and would
# now take the other owners' settings with it.
cadabra_settings="$mcp_app_support/settings.plist"

# cadabra_settings_init - create the directory and an empty root dict, once.
#
# `plister insert` cannot create the file it inserts into; only `set dict <file> /` can.
# Without this every write no-ops AND RETURNS SUCCESS, which is how a fresh profile's settings
# used to vanish silently. Callers that only READ must not call it - a read path that creates
# files is how merely looking at the configuration ends up writing it.
cadabra_settings_init() {
    [ -f "$cadabra_settings" ] && return 0
    /bin/mkdir -p "$mcp_app_support" 2>/dev/null || return 1
    "$plister" set dict "$cadabra_settings" / >/dev/null 2>&1
}

# The model engine's sandbox, on unless the setting /inference/sandbox says false ("Run Engine in
# Sandbox" in Select Local Model). What it confines is in aichat.server.library.sh.
#
# inference_sandbox_enabled  ->  "true" | "false"
inference_sandbox_enabled() {
    local _value="$("$plister" get value "$cadabra_settings" "/inference/sandbox" 2>/dev/null)"
    case "$_value" in
        false) echo "false" ;;
        *)     echo "true" ;;
    esac
}

# inference_sandbox_set <true|false>
inference_sandbox_set() {
    cadabra_settings_init
    "$plister" get type "$cadabra_settings" "/inference" >/dev/null 2>&1
    local _has_dict=$?
    if [ "$_has_dict" -ne 0 ]; then
        "$plister" insert "inference" dict "$cadabra_settings" / >/dev/null 2>&1
    fi
    "$plister" get type "$cadabra_settings" "/inference/sandbox" >/dev/null 2>&1
    local _has_value=$?
    if [ "$_has_value" -eq 0 ]; then
        "$plister" set bool "$1" "$cadabra_settings" "/inference/sandbox" >/dev/null 2>&1
    else
        "$plister" insert "sandbox" bool "$1" "$cadabra_settings" "/inference" >/dev/null 2>&1
    fi
}

# NO APP-WIDE SUMMARIZER SETTING LIVES HERE ANY MORE, and its absence is deliberate rather than an
# oversight. `cad_digest_backend` read a /digest-backend string out of the settings file and every
# chat window passed it to its agent as --digest-backend, which made "which model summarizes a
# condensed restore" a launch-scoped, app-wide answer. The control that set it is per conversation,
# so the two could not agree: choosing a summarizer for the conversation in front of you reached
# the NEXT window, and this one went on summarizing with whatever it had started with.
#
# The summarizer now rides on each restore's condense object (aichat.history.library.sh, and
# session/prime's `backend` in mlx-agent's docs/session-prime.md), so the conversation carries its
# own answer and nothing app-wide is needed. A /digest-backend left in an existing settings file by
# an older build is inert; nothing reads it.

# process_start_stamp <pid> - the instant that pid started, whitespace-normalized, or nothing
# if there is no such process.
#
# A PID IS NOT AN IDENTITY once it has been written down. Anything that records a pid and reads
# it back later - a lock file, a registry entry that outlives a crash - is holding a number the
# kernel is free to hand to an unrelated process in the meantime, and `kill -0` then reports
# that stranger as the original. Pairing the number with its start time closes it: two processes
# can share a pid, but not also the instant they began. Normalized because `ps` pads the field,
# so the same instant has two spellings and a naive string compare disagrees with itself. Pinned
# to the C locale and UTC because `ps` prints the instant in the caller's locale and time zone:
# a stamp recorded before the Mac changed time zone, or by a process with another LANG, would
# otherwise never match the same process again.
process_start_stamp() { # <pid>
    [ -n "$1" ] || return 0
    LC_ALL=C TZ=UTC0 /bin/ps -p "$1" -o lstart= 2>/dev/null | /usr/bin/tr -s ' ' | /usr/bin/sed 's/^ *//; s/ *$//'
}

# THE WINDOW TITLE IS THE APP'S NAME, AND NOTHING ELSE WRITES IT. There used to be a
# chat_window_set_status here, and six handlers reached for it to report what a window was doing:
# the model being loaded, the conversation that had just been opened, "still loading model…",
# "failed to load model". None of it fit. A NavigationSplitView puts its title over the SIDEBAR,
# in a strip a few hundred points wide, so every one of those strings arrived truncated - a
# 31B model's name and a real conversation title both die in the same ellipsis.
#
# So the title is declared once, as WINDOW_TITLE in Command.json, and left alone. What the old
# statuses said now lives where there is room for it: the model bar names the engine
# (chat_model_bar_set), the facts line describes the conversation (chat_info_refresh), the
# loading overlay describes a load in progress (above), a failure raises the alert it always
# raised, and aichat.chat.error.sh's toast is the pattern for anything transient.

# help_show_page <window_uuid> <page file in Resources/Help>  ->  loads the page into the Help
# window's WebView (id 2 of aichat.model.help.json, which every help window uses). The address is
# a percent-encoded file URL, so a space in the application's path does no harm.
help_show_page() {
    local _html="$OMC_APP_BUNDLE_PATH/Contents/Resources/Help/$2"
    local _python3="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
    local _url
    _url=$("$_python3" -c 'import sys, pathlib; print(pathlib.Path(sys.argv[1]).as_uri())' "$_html" 2>/dev/null)
    if [ -z "$_url" ]; then
        _url="file://$_html"
    fi
    "$dialog" "$1" 2 "$_url"
}
