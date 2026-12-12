#!/bin/sh
# aichat.mcp.servers.reset.sh
# Restores the dialog to bundled defaults: all servers on, network allowed, project
# blank, the temp dir as read-write, and Homebrew / nvm / third-party tool dirs as
# read-only
# (whichever exist). The system executable dirs, macOS system libraries, and the app
# bundle are not listed (granted by the sandbox baseline / not read once sandboxed).
# See mcp_prefs_write_defaults in the library.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.mcp.servers.library.sh"
aichat_window_only

echo "[$(/usr/bin/basename "$0")]"

window_uuid="$OMC_ACTIONUI_WINDOW_UUID"

TIME_TOGGLE_ID=210
SEARCH_TOGGLE_ID=220
LOCAL_TOGGLE_ID=230
NETWORK_TOGGLE_ID=240
PDF_TOGGLE_ID=260
PDF_WRITABLE_TOGGLE_ID=261
PROJECT_FIELD_ID=310
RW_REMOVE_BTN_ID=322
RO_REMOVE_BTN_ID=332
BOX_LOCAL_TOGGLE_ID=522
BOX_CONFINE_TOGGLE_ID=523
BOX_PDF_TOGGLE_ID=524
BOX_PDF_WRITABLE_TOGGLE_ID=525
BOX_TIME_TOGGLE_ID=526
BOX_INTERNET_TOGGLE_ID=527
BOX_READ_ONLY_TOGGLE_ID=528

mcp_prefs_write_defaults

"$dialog" "$window_uuid" $TIME_TOGGLE_ID    true
"$dialog" "$window_uuid" $SEARCH_TOGGLE_ID  true
"$dialog" "$window_uuid" $LOCAL_TOGGLE_ID   true
"$dialog" "$window_uuid" $NETWORK_TOGGLE_ID true
"$dialog" "$window_uuid" $PDF_TOGGLE_ID     true
"$dialog" "$window_uuid" $PDF_WRITABLE_TOGGLE_ID true
"$dialog" "$window_uuid" $PROJECT_FIELD_ID  ""
"$dialog" "$window_uuid" 314 false    # Auto Mode for new windows: off

# Defaults allow network, so the search toggle is interactive again; and
# the PDF server is on, so its nested editing toggle is interactive too.
"$dialog" "$window_uuid" $SEARCH_TOGGLE_ID omc_enable
"$dialog" "$window_uuid" $PDF_WRITABLE_TOGGLE_ID omc_enable

# The AgentVM box pane's settings went with /servers too; show their defaults, so Start does
# not store the old values back. Where the tools run is left as chosen: Start stores the picker.
"$dialog" "$window_uuid" $BOX_LOCAL_TOGGLE_ID true
"$dialog" "$window_uuid" $BOX_CONFINE_TOGGLE_ID false
"$dialog" "$window_uuid" $BOX_PDF_TOGGLE_ID true
"$dialog" "$window_uuid" $BOX_PDF_WRITABLE_TOGGLE_ID true
"$dialog" "$window_uuid" $BOX_TIME_TOGGLE_ID true
"$dialog" "$window_uuid" $BOX_INTERNET_TOGGLE_ID false
"$dialog" "$window_uuid" $BOX_READ_ONLY_TOGGLE_ID false

# Snapshot the project first, at the default of the place Where tools run names (this Mac where the
# row is not offered); the box pane's Read-only project is off again above. Reset to Defaults is
# hidden for an agent in a box, so that place is not one here.
snapshot_place=mac
if [ "$(pb_get "aichatv2_toolsrunin_${window_uuid}")" = "yes" ]; then
    snapshot_place="$(mcp_snapshot_place "${OMC_ACTIONUI_VIEW_292_VALUE:-mac}")"
fi
mcp_snapshot_apply "$window_uuid" "$snapshot_place" false show

# The ticked sandbox packs went with /servers, so their folders leave the tables too.
mcp_refresh_granted "$window_uuid"

"$dialog" "$window_uuid" $RW_REMOVE_BTN_ID omc_disable
"$dialog" "$window_uuid" $RO_REMOVE_BTN_ID omc_disable
