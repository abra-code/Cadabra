#!/bin/sh
# aichat.hf.browse.quant.selection.changed.sh
# Fires when a row in table 213 is selected. Behaviour depends on the selected model's format
# (stashed by model.selection.changed):
#   GGUF - table 213 is a list of quant FILES; selecting one enables Download and explains the
#          quant (Q4_K_M, IQ4_XS, ...) below the table. When the repository has a DFlash drafter
#          (aichat.hf.browse.library.sh), the checkbox below offers it with the quant: checked
#          when the two fit the GPU together, with the numbers after it either way.
#   MLX  - table 213 is a display-only file manifest (the whole repo downloads together), so
#          this is a no-op: Download was already enabled per-repo on model selection and must
#          stay enabled regardless of which file row the user clicks.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.hf.browse.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.glossary.library.sh"

echo "[$(/usr/bin/basename "$0")]"

DOWNLOAD_BTN_ID=222
QUANT_INFO_ID=214
dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
window_uuid="$OMC_ACTIONUI_WINDOW_UUID"

fmt="$(pb_get "hf_model_format_${window_uuid}")"

# MLX (or unknown): the repo downloads whole; leave Download as model.selection.changed set it.
if [ "$fmt" != "gguf" ]; then
    echo "Non-GGUF format ('$fmt') — file-row selection is a no-op"
    exit 0
fi

selected_file="$OMC_ACTIONUI_TABLE_213_COLUMN_3_VALUE"
echo "Selected quant file: $selected_file"

# The drafter checkbox, for the quant selected.
tab="$(printf '\t')"
drafter="$(pb_get "$(hf_drafter_key)")"
drafter_bytes="${drafter%%$tab*}"
drafter_path="${drafter#*$tab}"
case "$drafter_bytes" in ''|*[!0-9]*) drafter_bytes=0 ;; esac
if [ -z "$drafter" ]; then
    :   # none in this repository: model.selection.changed said so
elif [ -z "$selected_file" ]; then
    hf_drafter_off "This repository has a DFlash drafter. Select a quantization to see whether to download it too."
elif hf_is_drafter_name "$selected_file"; then
    hf_drafter_off "This is the repository's DFlash drafter itself. To get it linked to a model, select the model's quantization and keep this box checked."
else
    repo_id="$OMC_ACTIONUI_TABLE_202_COLUMN_3_VALUE"
    hf_cache="$HOME/.cache/huggingface/hub/models--${repo_id%%/*}--${repo_id##*/}/snapshots/main"
    model_bytes="$(pb_get "$(hf_row_bytes_key)" | /usr/bin/awk -F'\t' -v f="$selected_file" '$2 == f { print $1; exit }')"
    case "$model_bytes" in ''|*[!0-9]*) model_bytes=0 ;; esac
    need_mib="$(gguf_drafter_need_mib "$model_bytes" "$drafter_bytes")"
    budget_mib="$(gguf_drafter_budget_mib)"
    need_text="$(format_bytes $(( need_mib * 1048576 )))"
    budget_text="$(format_bytes $(( budget_mib * 1048576 )))"
    have_bytes=""
    [ -f "$hf_cache/$drafter_path" ] && have_bytes="$(/usr/bin/stat -f%z -L "$hf_cache/$drafter_path" 2>/dev/null)"
    if [ "$have_bytes" = "$drafter_bytes" ] && [ "$drafter_bytes" -gt 0 ]; then
        get_text="It is already on this Mac, so nothing more is downloaded; it is linked to the model."
    else
        get_text="It adds $(format_bytes "$drafter_bytes") to the download and is linked to the model."
    fi
    "$dialog_tool" "$window_uuid" $HF_DRAFTER_TOGGLE_ID omc_enable
    if [ "$model_bytes" -gt 0 ] && [ "$budget_mib" -gt 0 ] && [ "$need_mib" -le "$budget_mib" ]; then
        "$dialog_tool" "$window_uuid" $HF_DRAFTER_TOGGLE_ID true
        "$dialog_tool" "$window_uuid" $HF_DRAFTER_NOTE_ID "With its drafter this model needs about ${need_text} of the ${budget_text} this Mac lets a model use on the GPU, and writes about twice as fast. ${get_text}"
    elif [ "$model_bytes" -gt 0 ] && [ "$budget_mib" -gt 0 ]; then
        "$dialog_tool" "$window_uuid" $HF_DRAFTER_TOGGLE_ID false
        "$dialog_tool" "$window_uuid" $HF_DRAFTER_NOTE_ID "Left unchecked: with its drafter this model needs about ${need_text}, more than the ${budget_text} this Mac lets a model use on the GPU, so part of it would run on the slower CPU. A smaller quantization fits with it."
    else
        "$dialog_tool" "$window_uuid" $HF_DRAFTER_TOGGLE_ID false
        "$dialog_tool" "$window_uuid" $HF_DRAFTER_NOTE_ID "Left unchecked: the repository does not say how large this model is, so whether it fits with its drafter is not known. ${get_text}"
    fi
fi

if [ -n "$selected_file" ] && hf_is_drafter_name "$selected_file" && [ -n "$drafter" ]; then
    # Not a model: downloading it alone is still allowed, to link it under Model Info.
    "$dialog_tool" "$window_uuid" $DOWNLOAD_BTN_ID omc_enable
    "$dialog_tool" "$window_uuid" $QUANT_INFO_ID "A DFlash drafter is not a chat model: it is a small companion model that makes one particular model write about twice as fast on the GPU. Downloaded alone, it can be linked to its model under Model Info in Local Models."
elif [ -n "$selected_file" ]; then
    "$dialog_tool" "$window_uuid" $DOWNLOAD_BTN_ID omc_enable
    quant_info="$(decode_quant_acronyms "$selected_file")"
    if [ -n "$quant_info" ]; then
        "$dialog_tool" "$window_uuid" $QUANT_INFO_ID markdown "$quant_info"
    else
        "$dialog_tool" "$window_uuid" $QUANT_INFO_ID ""
    fi
else
    "$dialog_tool" "$window_uuid" $DOWNLOAD_BTN_ID omc_disable
    "$dialog_tool" "$window_uuid" $QUANT_INFO_ID ""
fi
