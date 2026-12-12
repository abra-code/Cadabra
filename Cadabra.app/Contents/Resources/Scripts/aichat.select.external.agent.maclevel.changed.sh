#!/bin/bash
# aichat.select.external.agent.maclevel.changed.sh
# The level on this Mac changed: the line under it follows (agent_apply_mac_level). Nothing is
# stored here. Continue stores the level, for the agent it commits, after checking it.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.mcp.servers.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.select.external.agent.library.sh"

agent_apply_mac_level "${OMC_ACTIONUI_VIEW_33_VALUE:-default}" "$(agent_pane_owner)"
