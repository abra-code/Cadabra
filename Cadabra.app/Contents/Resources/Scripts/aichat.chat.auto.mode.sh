#!/bin/sh
# aichat.chat.auto.mode.sh
# The Auto Mode toggle in a chat window's model bar: the window's tools run without asking, but
# for the tools that could send data out over the network once the conversation holds content
# from the web, on this Mac only; in a box none asks (aichat.allow.folder.library.sh, AUTO MODE
# IN A CHAT WINDOW). Changes this window
# only: the config is generated again with the new setting and the window's mlx-agent reads it
# between turns, keeping the conversation.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.allow.folder.library.sh"
aichat_window_only

echo "[$(/usr/bin/basename "$0")]"

win="$OMC_ACTIONUI_WINDOW_UUID"
wanted="${OMC_ACTIONUI_VIEW_568_VALUE:-}"
case "$wanted" in
    true|false) ;;
    *)
        echo "auto mode: the toggle gave no value"
        exit 0 ;;
esac

auto_mode_applies "$win"
applies=$?
if [ "$applies" -ne 0 ]; then
    echo "auto mode: window $win has no local model tools to apply it to"
    exit 0
fi

# One change at a time for the window. Two clicks in quick succession would otherwise generate
# the config into the same file at the same time, and the one that finished last would be the
# config the agent runs with, whatever the toggle shows. A click while a change is applied is
# dropped; every run ends by showing the window's setting, so the toggle settles on what the
# config says. A lock left by a handler that was ended is taken over after a minute.
lock="$(aichat_session_config_dir "$win")/auto-mode.lock"
/bin/mkdir "$lock" 2>/dev/null
locked=$?
if [ "$locked" -ne 0 ]; then
    made="$(/usr/bin/stat -f %m "$lock" 2>/dev/null)"
    now="$(/bin/date +%s)"
    case "$now" in
        ''|*[!0-9]*) now=0 ;;
    esac
    case "$made" in
        ''|*[!0-9]*) made="$now" ;;
    esac
    if [ $((now - made)) -lt 60 ]; then
        echo "auto mode: a change for window $win is still being applied; this click is dropped"
        "$dialog" "$win" "$auto_mode_toggle_id" "$(mcp_window_auto_mode "$win")"
        exit 0
    fi
fi

before="$(mcp_window_auto_mode "$win")"
if [ "$before" = "$wanted" ]; then
    /bin/rmdir "$lock" 2>/dev/null
    exit 0
fi
pb_set "aichatv2_auto_$win" "$wanted"
allow_folder_apply "$win"
status=$?
case "$status" in
    0)
        echo "auto mode: window $win is now $wanted" ;;
    2)
        # The window's model is not running: its tools are prepared with the new setting when
        # it next starts, which is what the toggle shows.
        echo "auto mode: window $win is now $wanted, from the next start of its model ($allow_folder_error)" ;;
    *)
        pb_set "aichatv2_auto_$win" "$before"
        echo "auto mode: not applied (status $status): $allow_folder_error" ;;
esac
/bin/rmdir "$lock" 2>/dev/null
"$dialog" "$win" "$auto_mode_toggle_id" "$(mcp_window_auto_mode "$win")"
case "$status" in
    0|2) ;;
    *) "$alert" --level caution --title "Auto Mode was not changed" --ok "OK" "$allow_folder_error" ;;
esac
exit 0
