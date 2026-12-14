#!/bin/bash
# aichat.select.local.model.identical.stop.sh
# The Stop button beside Find Identical Files' progress bar. Asks the run to stop and ends its
# hashing helper now, so a check of a 20 GB file does not run on for seconds after the click.
# What was checked before the stop stays in the checksum record, so the next run continues from
# there (aichat.select.local.model.identical.sh).
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.library.sh"

echo "[$(/usr/bin/basename "$0")]"

window_uuid="$OMC_ACTIONUI_WINDOW_UUID"
pb_set "$(identical_stop_key "$window_uuid")" "1"

# Only the helper this window started, checked by its command line: a pid can be reused once its
# process is gone.
pid="$(pb_get "$(identical_pid_key "$window_uuid")")"
case "$pid" in ''|*[!0-9]*) exit 0 ;; esac
command_line="$(/bin/ps -o command= -p "$pid" 2>/dev/null)"
case "$command_line" in
    *file_identity.py*sha256*) kill "$pid" 2>/dev/null ;;
esac
exit 0
