#!/bin/bash
# aichat.select.local.model.helper.choose.drafter.sh
# Choose... beside the DFlash drafter Picker: OMC shows its file panel (CHOOSE_FILE_DIALOG in
# Command.json) because this script names $OMC_DLG_CHOOSE_FILE_PATH. The file is linked to the
# selected model when it fits (aichat.select.local.model.helper.library.sh).
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.select.local.model.helper.library.sh"

echo "[$(/usr/bin/basename "$0")]"

dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
model_path="$OMC_ACTIONUI_TABLE_10_COLUMN_5_VALUE"
chosen="$OMC_DLG_CHOOSE_FILE_PATH"
[ -n "$model_path" ] || exit 0
[ -n "$chosen" ] || exit 0

helper_apply "$OMC_ACTIONUI_WINDOW_UUID" "$model_path" drafter "$chosen"
exit 0
