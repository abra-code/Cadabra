# Tests/cadabra.itest.sh - Cadabra through the real engine (appletbuilder itest, OMC 5.5).
#
# The omctest suites (*.test.sh) run Cadabra's handlers one at a time with stand-in tools; this
# file launches the applet itself, with nothing installed: its HOME is the test's own, so it has
# no models, no saved agents and no chat history. It checks what the engine does with that: the
# launch (app.did.launch and the main command's start window), the start window's buttons opening
# the Local Models and ACP Agents windows through omc_next_command, their INIT handlers filling
# the tables, the file browser's open panel answered by the test, closing windows as their close
# buttons do, and the quit (app.will.terminate) leaving nothing of the applet running.
#
# Nothing here loads a model, downloads, starts an agent or a Linux box, or reaches the network:
# the Download Models and New Chat buttons are not pressed, nor is any button in the two windows
# but the file browser's. The one process a window starts is mlx-agent's availability check of
# Apple's on-device model (foundation_probe), which loads nothing.

SCRIPTS="$ITEST_APP/Contents/Resources/Scripts"
eval "$(/usr/bin/sed -n 's/^\(START_[A-Z_]*_ID\)=\([0-9][0-9]*\)$/\1=\2/p' "$SCRIPTS/aichat.start.choose.sh")"
check "the start window's button ids imported from aichat.start.choose.sh" "11 12 13 14" \
    "$START_LOCAL_MODEL_ID $START_ACP_AGENT_ID $START_NEW_CHAT_ID $START_DOWNLOAD_ID"
MODEL_TABLE_ID=10        # aichat.select.local.model.init.sh: TABLE_ID
MODEL_BROWSE_ID=4        # Base.lproj/aichat.select.local.model.json: Browse for File
eval "$(/usr/bin/sed -n 's/^TABLE_ID=\([0-9][0-9]*\)$/AGENT_TABLE_ID=\1/p' \
    "$SCRIPTS/aichat.select.external.agent.library.sh")"
check "the agent table's id imported from aichat.select.external.agent.library.sh" "10" "$AGENT_TABLE_ID"

# A view's property as the bridge gives it (JSON).
property() { # <window> <view-id> <name>
    itest_call actionui.getProperty "{\"window\": \"$1\", \"viewID\": $2, \"name\": \"$3\"}"
}
rows() { # <window> <view-id> -> the table's rows (JSON)
    itest_call actionui.getRows "{\"window\": \"$1\", \"viewID\": $2}"
}
open_window() { # <window> -> "yes" when it is among the applet's windows
    if [ -z "$1" ]; then
        printf 'no window given\n'
        return 0
    fi
    case "$(itest_windows)" in
        *"$1"*) printf 'yes\n' ;;
        *) printf 'no\n' ;;
    esac
}
is_set() { # <value> -> "yes" when it is not empty
    if [ -n "$1" ]; then printf 'yes\n'; else printf 'no\n'; fi
}
# Opens a start window with aichat.start, as the main command does; prints its uuid.
start_window() {
    local _before="$(itest_windows)"
    itest_run aichat.start > /dev/null
    itest_wait_idle
    itest_new_window "$_before"
}
# Presses a start window's button and prints the window that opened.
choose() { # <start window> <button id>
    local _before="$(itest_windows)"
    itest_click "$1" "$2" > /dev/null
    itest_wait_idle 60
    itest_new_window "$_before"
}

section "At launch the main command opens the start window"
itest_wait_idle 60
launched="$(itest_windows)"
check "one window" "1" "$(printf '%s\n' "$launched" | /usr/bin/awk 'NF { n++ } END { print n + 0 }')"
check "with the four choices, Select Local Model first" '"Select Local Model"' \
    "$(property "$launched" "$START_LOCAL_MODEL_ID" title)"
check "and Download Models last" '"Download Models"' "$(property "$launched" "$START_DOWNLOAD_ID" title)"
# app.did.launch offers the AIChat 1.x history import only when 1.x left its data; a fresh HOME
# has none, so it records that and never asks.
check_contains "app.did.launch found no 1.x history to import" "nothing to import" \
    "$(/bin/cat "$ITEST_HOME/Library/Application Support/Cadabra/.webui_history_imported" 2>/dev/null)"
check "and asked nothing" "0" "$(alerts_count)"

section "Select Local Model: the start window gives way to the Local Models list"
models="$(choose "$launched" "$START_LOCAL_MODEL_ID")"
check "the Local Models window opened" "yes" "$(is_set "$models")"
check "the start window closed" "no" "$(open_window "$launched")"
# With no model downloaded, the only row there can be is Apple's on-device model, listed unless
# this Mac can never run it (foundation_offerable).
listed="$(rows "$models" "$MODEL_TABLE_ID")"
case "$listed" in
    "[]"|'[["apple.logo", '*'"system", "foundation:apple-on-device"]]') only_foundation="yes" ;;
    *) only_foundation="no: $listed" ;;
esac
check "it lists no downloaded model, at most Apple's on-device one" "yes" "$only_foundation"

section "The file browser's open panel, canceled"
itest_panels_clear
itest_answer_cancel
before="$(itest_windows)"
itest_click "$models" "$MODEL_BROWSE_ID" > /dev/null
itest_wait_idle 60
check "the Local Models window closed for the panel" "no" "$(open_window "$models")"
check "an open panel" "open" "$(itest_panel last kind)"
check "asking for a model file" "Select a GGUF file" "$(itest_panel last message)"
check "answered with Cancel" "true" "$(itest_panel last canceled)"
check "so no chat window opened" "" "$(itest_new_window "$before")"

section "Select ACP Agent: the catalog's agents, none of them installed here"
start="$(start_window)"
check "aichat.start opened another start window" "yes" "$(is_set "$start")"
agents="$(choose "$start" "$START_ACP_AGENT_ID")"
check "the ACP Agents window opened" "yes" "$(is_set "$agents")"
check "the start window closed" "no" "$(open_window "$start")"
listed="$(rows "$agents" "$AGENT_TABLE_ID")"
missing=""
for label in "Claude Code (ACP adapter)" "Codex (ACP adapter)" "Gemini" "OpenCode" "Qwen Code"; do
    case "$listed" in
        *"\"$label\""*) ;;
        *) missing="$missing [$label]" ;;
    esac
done
check "the table lists the catalog's agents, found or not" "" "$missing"
# Where an agent can run: the INIT handler asks agent-vm, which this HOME does not have
# (~/.local/bin/agent-vm), so the window offers to set it up instead of listing boxes. The answer
# is kept per window in Cadabra's Run folder until the window closes.
places="$ITEST_HOME/Library/Application Support/Cadabra/Run/runin-places.$agents"
check "the window's places say agent-vm needs setting up" "setup" "$(/bin/cat "$places" 2>/dev/null)"

section "Closing the ACP Agents window runs its cancel handler"
itest_close "$agents" > /dev/null
itest_wait_idle
check "the window is gone" "no" "$(open_window "$agents")"
check "its cancel handler forgot the window's places" "no" "$([ -e "$places" ] && printf yes || printf no)"
check "no window is left open" "" "$(itest_windows)"

section "Quitting leaves nothing of the applet running"
itest_quit
procs="$(/bin/ps -axo command)"
check "no process runs from the applet" "0" \
    "$(printf '%s\n' "$procs" | /usr/bin/grep -c -F -- "$ITEST_APP/Contents")"
