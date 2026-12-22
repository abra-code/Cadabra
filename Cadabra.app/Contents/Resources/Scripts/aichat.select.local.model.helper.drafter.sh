#!/bin/bash
# aichat.select.local.model.helper.drafter.sh
# The DFlash drafter Picker under Model Info: links the file chosen to the selected model, or
# unlinks it for None (aichat.select.local.model.helper.library.sh).
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.select.local.model.helper.library.sh"

echo "[$(/usr/bin/basename "$0")]"

dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
model_path="$OMC_ACTIONUI_TABLE_10_COLUMN_5_VALUE"
chosen="$OMC_ACTIONUI_VIEW_69_VALUE"
[ -n "$model_path" ] || exit 0
# No value is no choice: None has a tag of its own, so an empty one never unlinks.
[ -n "$chosen" ] || exit 0
# Only for the model the row was painted for (helper_painted_key).
painted="$(pb_get "$(helper_painted_key "$OMC_ACTIONUI_WINDOW_UUID" drafter)")"
if [ "$painted" != "$model_path" ]; then
    echo "the drafter row was not painted for $model_path; ignored"
    exit 0
fi

# The Picker is set to the current link whenever Model Info is painted; that is no change.
current="$(helper_link_of "$model_path" drafter)"
current="${current#*	}"
[ -n "$current" ] || current="$HELPER_NONE_TAG"
[ "$chosen" = "$current" ] && exit 0

helper_apply "$OMC_ACTIONUI_WINDOW_UUID" "$model_path" drafter "$chosen"
exit 0
