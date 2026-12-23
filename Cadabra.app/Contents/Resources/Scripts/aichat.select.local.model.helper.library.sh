#!/bin/bash
# aichat.select.local.model.helper.library.sh
# Linking a model to its helper files, in Select Local Model's Model Info.
#
# A model published without its per-layer lookup table, or made for an MTP head it does not
# hold, loads the missing part from a GGUF file of its own (a "helper", see gguf_helper_role).
# Under Model Info, a row per role offers the files on this Mac that fit the model
# (gguf_helper_candidates: the shapes llama.cpp requires) and None, and Choose... for a file
# elsewhere. Choosing one links it at once (helper_links.py stores it); the launch then passes it
# to llama-server with --shard, and gguf-info reads it as one more part of the model, so the
# warning icon goes and Continue comes back.
#
# A DFlash drafter is offered the same way, but only when one on this Mac fits the model or one
# is linked: nothing in a model's own header says that a drafter exists for it, so there is
# nothing to report missing. The launch passes a linked drafter with --spec-draft-model, except
# for a model with its own MTP head, which uses that instead (gguf_drafter_file).
#
# A link is the user's choice, never made automatically: a full fine-tune may need its own
# table rather than its base model's, and only its model card says so. A drafter costs memory,
# about 2 GB for a 30B model's, which the user may rather keep.
#
# Sourced by selection.changed (to paint the rows) and the four handlers of the rows.
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.library.sh"

# The rows are inserted into slot 60 only when shown: a hidden element keeps its space.
HELPER_SLOT_ID=60
HELPER_TABLE_ROW_ID=61
HELPER_TABLE_PICKER_ID=62
HELPER_MTP_ROW_ID=63
HELPER_MTP_PICKER_ID=64
HELPER_TABLE_CHOOSE_ID=66
HELPER_MTP_CHOOSE_ID=67
HELPER_DRAFTER_ROW_ID=68
HELPER_DRAFTER_PICKER_ID=69
HELPER_DRAFTER_CHOOSE_ID=70
HELPER_NONE_TAG="__none__"

# helper_painted_key <window> <role> -> the pasteboard key holding the model whose row for <role>
# was last painted. A Picker's action is acted on only for that model, so a change that arrives
# after another row was selected cannot link a file to the wrong model.
helper_painted_key() {
    printf 'aichatv2_helper_painted_%s_%s\n' "$2" "$1"
}

# helper_remove_rows <window> -> removes the rows helper_paint_role inserted. A row was inserted
# exactly when its painted key names a model.
helper_remove_rows() {
    local _role
    for _role in table mtp drafter; do
        local _key="$(helper_painted_key "$1" "$_role")"
        [ -n "$(pb_get "$_key")" ] || continue
        case "$_role" in
            table) "$dialog_tool" "$1" "$HELPER_TABLE_ROW_ID" omc_remove_element ;;
            mtp)   "$dialog_tool" "$1" "$HELPER_MTP_ROW_ID" omc_remove_element ;;
            *)     "$dialog_tool" "$1" "$HELPER_DRAFTER_ROW_ID" omc_remove_element ;;
        esac
        pb_set "$_key" ""
    done
}

# helper_reselect_key <window> -> the pasteboard key that tells init which row to select again
# after the list is rebuilt.
helper_reselect_key() {
    printf 'aichatv2_reselect_model_%s\n' "$1"
}

# helper_json_string <text> -> <text> as a JSON string, quotes included.
helper_json_string() {
    printf '"%s"' "$(printf '%s' "$1" | /usr/bin/sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g')"
}

# helper_file_label <path> -> how the rows and Model Info name a helper file: the model it came
# with and which part, and its size. "Qwen4-35B-A3B-UD-IQ4_XS part 2 (11.5 GB)".
helper_file_label() {
    local _name="$(gguf_model_name "$1")"
    local _index="$(gguf_split_index "$1")"
    [ -n "$_index" ] && _name="${_name} part ${_index}"
    local _bytes
    _bytes="$(/usr/bin/stat -f%z -L "$1" 2>/dev/null)"
    case "$_bytes" in
        ''|*[!0-9]*) printf '%s\n' "$_name" ;;
        *) printf '%s (%s)\n' "$_name" "$(format_bytes "$_bytes")" ;;
    esac
}

# helper_link_of <model> <role> -> "<state> TAB <path>" of the model's link for <role>, or
# nothing. state is ok, missing or changed (helper_links.py).
helper_link_of() {
    helper_links list "$1" 2>/dev/null | /usr/bin/awk -F'\t' -v r="$2" '$1 == r { print $2 "\t" $3; exit }'
}

# helper_paint_role <window> <model> <role> <needed> -> inserts the role's row when the model
# needs the part or has a link, with its Picker filled, and sets HELPER_INFO_ROW (the Model Info line) and HELPER_INFO_NOTE (prose for below,
# or nothing). <needed> is 1 when the model lacks the part (needs_table, mtp_missing), or "offer"
# for a part it can do without (the drafter): the row is then shown only when a file fits.
# "unused" is the drafter of a model with its own MTP head, which a launch uses instead
# (gguf_drafter_file): nothing is offered, and a linked drafter is shown as not used.
HELPER_INFO_ROW=""
HELPER_INFO_NOTE=""
helper_paint_role() {
    local _uuid="$1"
    local _model="$2"
    local _role="$3"
    local _needed="$4"
    local _row_id _picker_id _choose_id
    case "$_role" in
        table)   _row_id=$HELPER_TABLE_ROW_ID;   _picker_id=$HELPER_TABLE_PICKER_ID;   _choose_id=$HELPER_TABLE_CHOOSE_ID ;;
        drafter) _row_id=$HELPER_DRAFTER_ROW_ID; _picker_id=$HELPER_DRAFTER_PICKER_ID; _choose_id=$HELPER_DRAFTER_CHOOSE_ID ;;
        *)       _row_id=$HELPER_MTP_ROW_ID;     _picker_id=$HELPER_MTP_PICKER_ID;     _choose_id=$HELPER_MTP_CHOOSE_ID ;;
    esac
    local _label="$(gguf_role_label "$_role")"
    HELPER_INFO_ROW=""
    HELPER_INFO_NOTE=""
    local _link="$(helper_link_of "$_model" "$_role")"
    local _state="${_link%%	*}"
    local _linked="${_link#*	}"
    [ -z "$_link" ] && [ "$_needed" != "1" ] && [ "$_needed" != "offer" ] && return 0

    local _candidates="$(gguf_helper_candidates "$_model" "$_role")"
    [ -z "$_link" ] && [ "$_needed" = "offer" ] && [ -z "$_candidates" ] && return 0
    local _options="["
    local _sep=""
    local _candidate
    local _listed=0
    while IFS= read -r _candidate; do
        [ -n "$_candidate" ] || continue
        [ "$_candidate" = "$_linked" ] && _listed=1
        _options="${_options}${_sep}{\"title\":$(helper_json_string "$(helper_file_label "$_candidate")"),\"tag\":$(helper_json_string "$_candidate")}"
        _sep=","
    done <<EOF
$_candidates
EOF
    if [ -n "$_link" ] && [ "$_listed" = 0 ]; then
        # Linked to a file that no longer fits or is gone: still shown, so the row says what is
        # linked rather than claiming None.
        local _title="${_linked##*/}"
        [ "$_state" = "ok" ] || _title="${_title} - ${_state}"
        _options="${_options}${_sep}{\"title\":$(helper_json_string "$_title"),\"tag\":$(helper_json_string "$_linked")}"
        _sep=","
    fi
    _options="${_options}${_sep}{\"divider\":true},{\"title\":\"None\",\"tag\":\"$HELPER_NONE_TAG\"}]"
    # "Embedding table GGUF:", so the row says a file of which kind it asks for.
    "$dialog_tool" "$_uuid" "$HELPER_SLOT_ID" omc_insert_element "{\"type\":\"HStack\",\"id\":$_row_id,\"properties\":{\"spacing\":8},\"children\":[{\"type\":\"Text\",\"properties\":{\"text\":\"${_label} GGUF:\"}},{\"type\":\"Picker\",\"id\":$_picker_id,\"properties\":{\"options\":$_options,\"pickerStyle\":\"menu\",\"frame\":{\"maxWidth\":\"infinity\"},\"actionID\":\"aichat.select.local.model.helper.$_role\"}},{\"type\":\"Button\",\"id\":$_choose_id,\"properties\":{\"title\":\"Choose\u2026\",\"help\":\"Choose the ${_label} GGUF file in Finder\",\"actionID\":\"aichat.select.local.model.helper.choose.$_role\"}}]}"
    if [ -n "$_link" ]; then
        "$dialog_tool" "$_uuid" "$_picker_id" "$_linked"
    else
        "$dialog_tool" "$_uuid" "$_picker_id" "$HELPER_NONE_TAG"
    fi
    pb_set "$(helper_painted_key "$_uuid" "$_role")" "$_model"

    case "$_state" in
        ok)
            HELPER_INFO_ROW="**${_label}:** $(helper_file_label "$_linked")"
            if [ "$_role" = "drafter" ] && [ "$_needed" = "unused" ]; then
                HELPER_INFO_ROW="${HELPER_INFO_ROW}, not used"
                HELPER_INFO_NOTE="This model has its own multi-token prediction (MTP) head, so chats use that instead of the linked DFlash drafter: only one can run at a time, and the head, trained with the model, guesses better and is faster. To free the drafter's space, set its row below to None and delete it."
            elif [ "$_role" = "drafter" ]; then
                HELPER_INFO_ROW="${HELPER_INFO_ROW}, chats use it to generate faster"
            fi
            return 0 ;;
        missing)
            HELPER_INFO_ROW="**${_label}:** the linked file is missing"
            HELPER_INFO_NOTE="The ${_label} linked to this model is no longer at ${_linked}. Choose it again below." ;;
        changed)
            HELPER_INFO_ROW="**${_label}:** the linked file has changed"
            HELPER_INFO_NOTE="The ${_label} linked to this model is not the file that was linked: its size is different. Choose it again below if it is still the right one." ;;
        *)
            case "$_role" in
                table)   HELPER_INFO_ROW="**${_label}:** missing" ;;
                drafter) HELPER_INFO_ROW="**${_label}:** one on this Mac fits this model, not linked" ;;
                *)       HELPER_INFO_ROW="**MTP:**      not in this file" ;;
            esac ;;
    esac
    # A link that is missing or changed: for a model with its own MTP head, choosing the drafter
    # again would not make chats use it.
    if [ -n "$_link" ] && [ "$_needed" = "unused" ]; then
        HELPER_INFO_ROW="${HELPER_INFO_ROW}, not used"
        HELPER_INFO_NOTE="This model has its own multi-token prediction (MTP) head, which chats use instead of a DFlash drafter, so the drafter linked to it is not used. Set its row below to None to remove the link."
    fi
    [ -n "$_link" ] && return 0
    if [ "$_role" = "drafter" ]; then
        HELPER_INFO_NOTE="A DFlash drafter on this Mac was made for this model. A drafter is a small companion model: it guesses the next several words in one quick step, and this model then checks all the guesses at once and keeps the ones it would have written itself. Answers stay the same, only faster, often about twice as fast. It takes extra memory, about the size of its file. To use it, choose it below; the model also loads without it."
    elif [ "$_role" = "table" ]; then
        HELPER_INFO_NOTE="This model loads only with its embedding table, which was published as a separate GGUF file."
        if [ -n "$_candidates" ]; then
            HELPER_INFO_NOTE="${HELPER_INFO_NOTE} Choose it below: the files listed fit this model. A base model's table suits a fine-tune that did not retrain its embeddings, such as a LoRA distill; the model card says."
        else
            HELPER_INFO_NOTE="${HELPER_INFO_NOTE} No file on this Mac fits it. The base model's table is often the last part of its split download: download that part, or choose the file if it is elsewhere."
        fi
    else
        HELPER_INFO_NOTE="This model can generate faster with a multi-token prediction (MTP) head, published as a separate GGUF file. Choose it below to use it; the model loads without it."
    fi
}

# helper_apply <window> <model> <role> <file or none tag> -> links or unlinks, after checking the
# file fits, then rebuilds the list with the model selected again. 0 when something changed.
helper_apply() {
    local _uuid="$1"
    local _model="$2"
    local _role="$3"
    local _file="$4"
    local _label
    _label="$(gguf_role_label "$_role")"
    if [ "$_file" = "$HELPER_NONE_TAG" ] || [ -z "$_file" ]; then
        helper_links unset "$_model" "$_role"
        echo "unlinked the $_role of $_model"
        helper_refresh "$_uuid" "$_model"
        return 0
    fi
    # llama-server splits a --shard value at its commas (a list of files), so such a path
    # would reach it as two files that do not exist. A drafter goes in with --spec-draft-model,
    # one path.
    case "$_role:$_file" in
        drafter:*) ;;
        *,*)
            "$alert" --level caution --title "$APPLET_NAME" --ok "OK" \
                "\"${_file##*/}\" cannot be linked: llama-server takes the helper files as a list separated by commas, so it cannot load a file whose path has a comma. Rename the file or its folder, then choose it again."
            helper_refresh "$_uuid" "$_model"
            return 1 ;;
    esac
    local _fits
    _fits="$(gguf_helper_fits "$_model" "$_role" "$_file")"
    if [ -z "$_fits" ] && [ "$_role" = "drafter" ]; then
        "$alert" --level caution --title "$APPLET_NAME" --ok "OK" \
            "\"${_file##*/}\" cannot serve \"$(model_display_label "$_model")\" as its ${_label}: it is not a DFlash drafter, or it was made for another model. A drafter must share this model's vocabulary and size, and read layers this model has."
        helper_refresh "$_uuid" "$_model"
        return 1
    fi
    if [ -z "$_fits" ]; then
        "$alert" --level caution --title "$APPLET_NAME" --ok "OK" \
            "\"${_file##*/}\" cannot serve \"$(model_display_label "$_model")\" as its ${_label}: llama.cpp would refuse it, because its tensors do not have the shape this model needs."
        helper_refresh "$_uuid" "$_model"
        return 1
    fi
    helper_links set "$_model" "$_role" "$_file"
    local _status=$?
    if [ "$_status" -ne 0 ]; then
        "$alert" --level stop --title "$APPLET_NAME" --ok "OK" \
            "The link could not be saved in ${GGUF_HELPER_LINKS}."
        return 1
    fi
    echo "linked $_file as the $_role of $_model"
    helper_refresh "$_uuid" "$_model"
    return 0
}

# helper_refresh <window> <model> -> rebuilds the list (the row's icon may change) and has init
# select <model> again and repaint Model Info.
helper_refresh() {
    pb_set "$(helper_reselect_key "$1")" "$2"
    "$next_command" "$OMC_CURRENT_COMMAND_GUID" "aichat.select.local.model.init"
}
