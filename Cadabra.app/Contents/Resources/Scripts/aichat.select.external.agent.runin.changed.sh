#!/bin/bash
# aichat.select.external.agent.runin.changed.sh
# The Runs in picker changed: the Agent Autonomy picker, Keys... and Use Tools follow it
# (agent_apply_run_in). Back on this Mac, the line under the picker comes back for the level the
# picker still shows. Nothing is stored here. Continue stores the choice, for the agent it
# commits, after checking it.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.mcp.servers.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.select.external.agent.library.sh"

# The places as the window read them when it opened: which of them are Linux decides Use Tools.
agent_load_places cached
run_in="${OMC_ACTIONUI_VIEW_32_VALUE:-mac}"
owner="$(agent_pane_owner)"
agent_apply_run_in "$run_in" "$(agent_has_keys "$owner")"
if [ "$run_in" = "mac" ]; then
    agent_apply_mac_level "${OMC_ACTIONUI_VIEW_33_VALUE:-default}" "$owner"
fi
