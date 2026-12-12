#!/bin/bash
# aichat.select.external.agent.ok.sh
# Stores the chosen agent, switches Cadabra onto it, and opens the chat.
#
# The COMMAND FIELD is what gets stored, not the selected row: the row only ever seeded the
# field, and everything after that - including the whole "Custom command" case - is the user
# editing it. Reading the row here instead would silently discard their edit.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.mcp.servers.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.select.external.agent.library.sh"

# Cleaned, not raw. Two reasons, and the first is a real hole: a field holding nothing but
# spaces passes a plain -z test, so "   " would be stored as the command, split by shlex into
# no argv at all, and fail at launch instead of here. The second is that a saved agent's record
# is cleaned on the way in, so storing the raw value here would leave the record and the live
# command disagreeing over whitespace the user cannot see. acp_clean_one_line trims the ends
# and neutralizes tabs; it deliberately leaves interior runs alone, because spacing inside a
# quoted argument is part of the argument.
command_line=$(acp_clean_one_line "${OMC_ACTIONUI_VIEW_20_VALUE:-}")
# The agent the pane is showing. Pressing this button also takes focus off the Name field, which
# commits a pending rename in a SEPARATE handler that may still be running - so the selection is
# not a fixed thing during this script, and the pane owner is. An empty owner means no agent is
# on screen, or one is being painted; either way what gets stored is what is in the command
# field, under the bare "custom" id, which is exactly what that id means.
selected_id="$(agent_pane_owner)"
selected_id="${selected_id:-custom}"
# The agent the Runs in row was painted for, kept for the case where the id below is demoted to
# "custom" while that row holds no value (boxes cannot be used here): see the store further down.
painted_id="$selected_id"
# The Tools picker's tag: "true" (all servers), "readonly" (only servers with no gated
# tools), "false" (none). Validated rather than trusted - this value decides whether the MCP
# servers are handed to a third-party agent at all, so an unrecognized one falls back to the
# most restrictive setting instead of being passed through to a comparison it might match.
use_tools="${OMC_ACTIONUI_VIEW_30_VALUE:-false}"
case "$use_tools" in
    true|readonly|false) ;;
    *) echo "unrecognized tools setting '$use_tools', treating as off" >&2; use_tools="false" ;;
esac

if [ -z "$command_line" ]; then
    "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Enter a command before continuing."
    exit 0
fi

# An edit that no longer matches the row it came from is a custom command, whatever row is
# highlighted. Getting this wrong would make the label lie: the model bar would say "opencode"
# over a session running something else entirely.
#
# A SAVED custom agent is exempt, because it OWNS its command: the record is the definition
# and the field is how you edit it, so an edit belongs in the record. Degrading "custom:3" to
# a bare "custom" here would throw away the name the user gave it and leave the agent named by
# a bare basename - the row would still be in the list, and committing it would silently
# stop being the thing that was committed.
# Cleaned on both sides of the comparison, so a difference that is only whitespace does not
# read as "the user edited this" and demote a perfectly good catalog row to an unnamed command.
#
# The row is only a valid reference for this test while it is the SAME agent the pane is
# showing. When the highlight and the pane disagree - which a repaint racing a rename can leave
# behind for a click or two - the command that seeded the field is not the one carried by the
# highlighted row, and comparing against it would answer a question nobody asked. Treat that as
# edited: an unnamed command is a truthful label for "we cannot show this came from a catalog
# row", where naming the highlighted agent would be a confident lie in the model bar.
row_id="${OMC_ACTIONUI_TABLE_10_COLUMN_4_VALUE:-}"
row_command=$(acp_clean_one_line "${OMC_ACTIONUI_TABLE_10_COLUMN_3_VALUE:-}")
case "$selected_id" in
    custom|custom:*) ;;
    *)
        if [ "$row_id" != "$selected_id" ] || [ "$command_line" != "$row_command" ]; then
            selected_id="custom"
        fi
        ;;
esac

# A saved agent's record is written FIRST, and its failure is not ignored. acp_custom_set
# returns non-zero for an id with no record behind it, which happens when the agent was deleted
# out from under this window - a second dialog, or the settings file edited by hand. Storing the
# id anyway would leave /agents/external/id naming a record that does not exist, and the window
# would open naming a bare basename for no reason the user could see. Falling back to the
# bare "custom" id says the true thing instead: a command with no record behind it.
# The NAME is committed here as well as the command - see agent_save_pane_edits, which every
# button that acts on the editor shares. Clicking a button need not blur the field it was typed
# into, so a name typed and then committed with this button would otherwise be dropped.
agent_save_pane_edits "$selected_id" "${OMC_ACTIONUI_VIEW_53_VALUE:-}" "$command_line"
case $? in
    1)  echo "no record for $selected_id - storing it as an unnamed command" >&2
        selected_id="custom"
        ;;
    2)  "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Could not save this agent. Check that ~/Library/Application Support/Cadabra is writable."
        exit 0
        ;;
esac

# Where it runs, and in a box how much it asks. Checked before anything is stored, so a refused
# choice changes nothing. An empty picker means boxes cannot be used here (agent_paint_run_in):
# the stored choice is then left alone, and an agent set to a box fails at chat start with the
# reason instead of quietly running on this Mac.
run_in="${OMC_ACTIONUI_VIEW_32_VALUE:-}"
level="${OMC_ACTIONUI_VIEW_34_VALUE:-}"
mac_level="${OMC_ACTIONUI_VIEW_33_VALUE:-}"
case "$run_in" in
    ''|mac|box:?*|new:?*) ;;
    *)  "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Choose where this agent runs: its stored setting could not be read."
        exit 0 ;;
esac
in_box=no
case "$run_in" in
    box:*|new:*) in_box=yes ;;
esac
# Cadabra's MCP servers are macOS programs, so an agent in a Linux box gets none, whatever the
# picker's snapshot says: the picker is off and disabled for such a place (agent_tools_follow_place),
# but a Continue pressed right after Runs in changed can carry the value from before.
if [ "$in_box" = "yes" ] && [ "$use_tools" != "false" ]; then
    agent_load_places cached
    if agent_place_is_linux "$run_in"; then
        echo "$run_in is a Linux box: Cadabra's tools are not handed to the agent"
        use_tools="false"
    fi
fi
# No level selected: its stored value could not be read (agent_prepare_run_in). Refused for a box,
# where it decides how freely the agent works; on this Mac it is not used, and the default is kept.
if [ -z "$level" ] && [ "$in_box" = "no" ]; then
    level="free"
fi
case "$level" in
    free|ask|plan) ;;
    *)  "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Choose an Agent Autonomy level for this agent in the AgentVM box."
        exit 0 ;;
esac
if [ "$in_box" = "yes" ]; then
    # A level the agent cannot be held to (Codex's plan level, or asking for an agent the catalog
    # has no recipe for) is refused here, where the user can pick another, not at chat start.
    level_problem="$("$acp_python" "$acp_catalog_py" box-unavailable "$selected_id" "$level" 2>/dev/null)"
    if [ -n "$level_problem" ]; then
        "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "$level_problem"
        exit 0
    fi
    # A command that starts a program in the home folder on this Mac (~/.opencode/bin/opencode,
    # say) would run in the box, where that path does not exist unless it lies inside the shared
    # project. Asked, not refused, for that case; acp_catalog.py box-mac-path says when it applies.
    # Continue Anyway is the other button, so neither Return nor Escape takes it, and an alert
    # that failed (-1) keeps the window for editing too.
    # A program written with "~" is refused outright: nothing expands it, not the transport, not
    # agent-vm in the box and not the launch on this Mac, so it cannot start anywhere.
    mac_path="$("$acp_python" "$acp_catalog_py" box-mac-path "$selected_id" "$HOME" "$command_line" 2>/dev/null)"
    case "$mac_path" in
        "~"*)
            "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Cadabra does not expand ~ in a command, so $mac_path cannot start. Write the program's name as it is installed in the AgentVM box's image."
            exit 0 ;;
    esac
    if [ -n "$mac_path" ]; then
        "$alert" --level caution --title "Run $mac_path in the AgentVM box?" --ok "Edit Command" --other "Continue Anyway" \
            "This command starts $mac_path, which is in your home folder on this Mac. An AgentVM box has its own files, so the agent will not find that program there unless it is inside the project folder the box shares.

Name the program as it is installed in the box's image (usually just its name), or continue if it is in the project."
        mac_path_answer=$?
        if [ "$mac_path_answer" -ne 2 ]; then
            "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Change the command to the program's name in the AgentVM box, or choose This Mac under Runs in."
            exit 0
        fi
    fi
fi

# On this Mac, how much it asks. An empty picker (never painted) leaves the stored level alone.
# "damaged" is a stored value that could not be read; a level the catalog cannot apply to the
# agent committed (a saved command of the user's own, or one demoted to "custom" above) would
# start it with its own settings instead. Both are refused here. Working without asking is confirmed once, when it is newly chosen: on this Mac
# the agent runs as the user, unconfined. Go Back is the default button, and an alert that
# failed (-1) keeps the window too.
if [ "$in_box" = "no" ]; then
    case "$mac_level" in
        ''|default) ;;
        ask|plan|free)
            mac_level_ok=no
            while IFS= read -r available; do
                if [ "$available" = "$mac_level" ]; then
                    mac_level_ok=yes
                fi
            done <<LEVELS
$(agent_mac_levels "$selected_id")
LEVELS
            if [ "$mac_level_ok" = "no" ]; then
                case "$mac_level" in
                    ask) mac_level_words="ask before changes" ;;
                    plan) mac_level_words="only plan" ;;
                    *) mac_level_words="work without asking" ;;
                esac
                "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Cadabra does not know how to make this agent $mac_level_words on this Mac. Choose another level, or run it in an AgentVM box."
                exit 0
            fi ;;
        *)  "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Choose an Agent Autonomy level for this agent on this Mac: its stored setting could not be read."
            exit 0 ;;
    esac
    stored_mac_level="$(acp_agent_mac_level "$selected_id")"
    if [ "$mac_level" = "free" ] && [ "$stored_mac_level" != "free" ]; then
        "$alert" --level caution --title "Let this agent work without asking on this Mac?" --ok "Go Back" --other "Work Without Asking" \
            "On this Mac the agent runs as you, with no sandbox. It will change or delete files, run programs and use the internet without stopping to ask, wherever your account can reach.

An AgentVM box (Runs in) lets an agent work unattended on the project folder only."
        free_answer=$?
        if [ "$free_answer" -ne 2 ]; then
            "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Choose another level, or run the agent in an AgentVM box."
            exit 0
        fi
    fi
fi

# Where it runs is stored BEFORE the agent is switched to, so a write that fails leaves the
# previous agent configured rather than this one in a place the user did not choose. An agent
# committed under another id than it was shown as (demoted to "custom" above) with no value in
# the row keeps the place it was shown with: "custom"'s own may be this Mac.
run_in_status=0
if [ -n "$run_in" ]; then
    acp_agent_set_run_in "$selected_id" "$run_in"
    run_in_status=$?
    if [ "$run_in_status" -eq 0 ]; then
        acp_agent_set_level "$selected_id" "$level"
        run_in_status=$?
    fi
elif [ "$selected_id" != "$painted_id" ]; then
    agent_carry_run_in "$painted_id" "$selected_id"
    run_in_status=$?
fi
if [ "$run_in_status" -eq 2 ] && [ -z "$run_in" ]; then
    "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Where this agent runs could not be read from the settings, so it cannot be saved as an edited command."
    exit 0
fi
if [ "$run_in_status" -ne 0 ]; then
    "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Could not save where this agent runs. Check that ~/Library/Application Support/Cadabra is writable."
    exit 0
fi
if [ "$in_box" = "no" ] && [ -n "$mac_level" ]; then
    acp_agent_set_mac_level "$selected_id" "$mac_level"
    mac_level_status=$?
    if [ "$mac_level_status" -ne 0 ]; then
        "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Could not save the Agent Autonomy level for this agent on this Mac. Check that ~/Library/Application Support/Cadabra is writable."
        exit 0
    fi
fi

acp_agent_store "$selected_id" "$command_line"

# Read back before committing to it. Every plister write in this path can fail SILENTLY - it
# exits 0 having written nothing when the settings file cannot be written - and the rest of this
# script closes the window and launches a chat. Without this check that chat would start on the
# PREVIOUS agent while the dialog reported success, which is the one outcome worse than an error.
if [ "$(acp_agent_stored_command)" != "$command_line" ]; then
    "$dialog_tool" "$window_uuid" $RESULT_TEXT_ID "Could not save this agent. Check that ~/Library/Application Support/Cadabra is writable."
    exit 0
fi
echo "external agent selected: $command_line (id=$selected_id, tools=$use_tools, runs in ${run_in:-its stored place}, level $level, on this Mac ${mac_level:-as stored})"

# Same handoff the model picker uses. The launch queue carries the tools decision, which the
# transport needs at build time and cannot re-decide afterwards: it selects whether the MCP
# servers are handed to the agent in session/new. The model path slot is empty on purpose -
# an external agent brings its own model, and chat.init.sh ignores the picker's engine when
# the external agent is enabled.
launch_queue_arm "" "$use_tools"

agent_forget_places
"$dialog_tool" "$window_uuid" omc_window omc_terminate_ok

# Both tool settings go through the MCP servers step: "readonly" still needs the servers
# configured and probed, because the probe is what produces the gatedTools lists that decide
# which of them qualify as read-only.
# A boxed agent goes through the MCP servers step too, with tools off as well: that window is
# where the project folder is chosen, and the project is the one folder shared with the box.
if [ "$in_box" = "yes" ]; then
    "$next_command" "$OMC_CURRENT_COMMAND_GUID" "aichat.mcp.servers"
    exit 0
fi
case "$use_tools" in
    true|readonly) "$next_command" "$OMC_CURRENT_COMMAND_GUID" "aichat.mcp.servers" ;;
    *)             "$next_command" "$OMC_CURRENT_COMMAND_GUID" "aichat.chat" ;;
esac
