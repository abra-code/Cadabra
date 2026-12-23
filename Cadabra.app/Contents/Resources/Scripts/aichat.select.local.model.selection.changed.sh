#!/bin/sh
# aichat.select.local.model.selection.changed.sh
# Updates the info pane and enables/disables Load Model when table selection changes.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.glossary.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.select.local.model.helper.library.sh"

TABLE_ID=10
INFO_TEXT_ID=12
LOAD_BUTTON_ID=3
REVEAL_BUTTON_ID=20
DELETE_BUTTON_ID=24
USE_TOOLS_TOGGLE_ID=30
BENCH_TEXT_ID=50
BENCH_BTN_ID=51

dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
window_uuid="$OMC_ACTIONUI_WINDOW_UUID"

# switch_window_tools <default> - the tools decision the box should show for this pick.
#
# The chat window's own, when this selector is holding an arm from that window's model bar and
# that window recorded one; otherwise the default the caller passes. Nothing else remembers the
# decision - after a launch it lives only in the agent's argv - which is why the window stamps it.
#
# model_switch_valid reads the arm WITHOUT consuming it (the OK handler does that), so this is
# safe on every selection change. The value is clamped to a real checkbox value: an external
# agent's window can stamp "readonly", and its model bar arms this selector like any other, even
# though the switch itself is refused later.
switch_window_tools() {
    local armed_win armed_tools
    armed_win=$(model_switch_valid "$(pb_get "${MODEL_SWITCH_ARM_PREFIX}${window_uuid}")")
    [ -n "$armed_win" ] || { printf '%s\n' "$1"; return 0; }
    # And it has to still be open. The selector outlives the window that armed it, the stamps
    # outlive the window too, and a pick for a window that has closed falls through to opening a
    # NEW one - which should be offered the ordinary default, not a dead conversation's decision.
    chat_window_is_open "$armed_win" || { printf '%s\n' "$1"; return 0; }
    armed_tools=$(pb_get "aichatv2_tools_${armed_win}")
    case "$armed_tools" in
        true|false) printf '%s\n' "$armed_tools" ;;
        *)          printf '%s\n' "$1" ;;
    esac
}

# Column 5 (hidden) holds the full model path - the picker draws four (format icon, Model,
# tools icon, Size) and carries this one past them. See aichat.select.local.model.init.sh.
selected_path="$OMC_ACTIONUI_TABLE_10_COLUMN_5_VALUE"

# The helper rows under Model Info show only for a GGUF model that lacks a part or has a link
# (helper_paint_role, below).
helper_remove_rows "$window_uuid"

if [ -n "$selected_path" ]; then
    "$dialog_tool" "$window_uuid" $LOAD_BUTTON_ID omc_enable
    "$dialog_tool" "$window_uuid" $REVEAL_BUTTON_ID omc_enable

    # Everything below is engine-dispatched through the model library, so the pane and the
    # list badge can never disagree about a model. Note size: a GGUF is one file, an MLX
    # model is a directory of shards - stat'ing the selection directly would report an MLX
    # model as a few hundred bytes (the directory entry), not the ~4-30GB it really is.
    engine=$(model_engine "$selected_path")
    # One header read for the tools, memory and MTP answers below (gguf_info_load).
    [ "$engine" = "gguf" ] && gguf_info_load "$selected_path"

    # ── The on-device model is not a file, so most of this pane does not apply ────
    # No path to reveal, nothing to delete, no bytes to size, no date to stat, and nothing
    # to benchmark (`mlx-agent bench` measures MLX weights). Handled here and finished here
    # rather than threaded through every branch below as an exception.
    #
    # Load stays ENABLED even when the model is unavailable: pressing it is how the user
    # reaches the explanation and the Settings hop (see the ok handler). A disabled button
    # with an unusable row would state the problem and offer no way out of it.
    if [ "$engine" = "foundation" ]; then
        # Disable BEFORE probing, not after. Reveal was enabled unconditionally at the top of
        # this block, and foundation_probe spawns a subprocess - so probing first leaves Reveal
        # live for its duration with the sentinel already in the hidden column. `open -R` on a
        # non-path is only a silent no-op, but the window is real and closing it costs nothing.
        "$dialog_tool" "$window_uuid" $REVEAL_BUTTON_ID omc_disable
        "$dialog_tool" "$window_uuid" $DELETE_BUTTON_ID omc_disable
        "$dialog_tool" "$window_uuid" $BENCH_BTN_ID omc_disable

        probe=$(foundation_probe)
        reason=$(printf '%s' "$probe" | /usr/bin/cut -f1)
        summary=$(printf '%s' "$probe" | /usr/bin/cut -f2)
        # The window the agent actually reported. Present only when the model is available -
        # the agent answers and returns before it can read a context size on every other path -
        # so the rows built from it are OMITTED rather than filled with a plausible number we
        # did not measure. Printing "Context: 4096 tokens" beside "Apple Intelligence is
        # switched off" would be the exact lie this stopped hardcoding to avoid.
        window=$(printf '%s' "$probe" | /usr/bin/cut -f3)
        case "$window" in *[!0-9]*) window="" ;; esac
        # Same rule as the window: present only when the agent got far enough to measure them,
        # omitted rather than guessed. `locale_ok` is yes/no/empty, `langs` a space-joined list.
        locale_ok=$(printf '%s' "$probe" | /usr/bin/cut -f4)
        langs=$(printf '%s' "$probe" | /usr/bin/cut -f5)

        "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID \
            "Benchmarking measures a model this Mac loads. The on-device model belongs to the system, so there is nothing here to measure."

        # Tools OFF by default, though the engine supports them. Every tool definition is
        # spent from the SAME small window the conversation lives in - a handful of MCP
        # servers can take a third of it before a word is typed. Defaulting this on (as the
        # other engines do, where the window is 32k and up) would quietly make the first
        # conversation the worst one. The toggle is left to the user, and the pane says what
        # it costs whenever it knows the number.
        "$dialog_tool" "$window_uuid" $USE_TOOLS_TOGGLE_ID false

        if [ "$reason" = "available" ]; then
            status_line="Ready"
        else
            status_line="$summary"
        fi

        br="  "
        info="**Model:**    Apple Foundation Models${br}
**Engine:**   Foundation Models (on device)${br}
**Status:**   ${status_line}${br}
**Size:**     none - part of macOS, nothing to download${br}"
        if [ -n "$window" ]; then
            info="${info}
**Context:**  ${window} tokens${br}
**Tools:**    Supported, but they are spent from that same ${window}-token window${br}"
        else
            info="${info}
**Tools:**    Supported, but they are spent from the same window the conversation lives in${br}"
        fi

        # The label column is one wider than the rows above it - "Languages:" is already as
        # long as their padded field. Spelling it "Langs:" would keep the column and cost the
        # reader more than the column is worth.
        # The count is derived from the list rather than read off the agent's `languages: N
        # distinct` line so the two cannot disagree. Safe because the agent emits the whole code
        # list with a SINGLE print, so the captured line is never wrapped or partial - if that
        # ever changes, scrape the count separately instead of counting a truncated list.
        if [ -n "$langs" ]; then
            lang_count=$(printf '%s' "$langs" | /usr/bin/wc -w | /usr/bin/tr -d ' ')
            info="${info}
**Languages:** ${lang_count} supported: ${langs}${br}"
        fi

        # The warning is prose at the bottom rather than a field, because it is the one thing
        # here that changes what the user should DO, and the fields above are all facts.
        # Only when the agent actually measured a `no` - an empty locale_ok means it never got
        # far enough to say, and inventing a reassurance would be worse than saying nothing.
        # Worded to STAND ALONE rather than referring back to the Languages row: an empty
        # language list and an unsupported locale are correlated (a model reporting no
        # languages supports no locale), so "not one of them" could point at a row that was
        # never rendered. Separated from the closing advice by a blank line, not a ${br} hard
        # break, so the one sentence here that changes what the user should do does not render
        # as another line of the same generic paragraph.
        warn=""
        if [ "$locale_ok" = "no" ]; then
            warn="The on-device model does not support your current locale. It does not refuse an unsupported language - it answers in English, or answers in the requested language with confident nonsense, or stops mid-reply with what reads as a safety refusal. Prefer an MLX or GGUF model for work in your own language.

"
        fi

        gap=$(printf '\342\240\200')
        info="${info}${br}
${gap}${br}
${warn}Best for short, bounded work - quick questions, summaries, rewriting. For long conversations, large documents or a real tool surface, load an MLX or GGUF model instead."

        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID markdown "$info"
        pb_set "aichatv2_selected_model_${window_uuid}" "$selected_path"
        exit 0
    fi

    # Delete offers exactly what the handler can do, which is now both engines
    # (aichat.select.local.model.delete.sh dispatches on engine: a .gguf FILE, or an MLX model
    # DIRECTORY with its Hugging Face blobs). An unrecognised path stays disabled - that is the
    # "listed but since deleted or replaced" case, where there is nothing to offer.
    case "$engine" in
        gguf|mlx) "$dialog_tool" "$window_uuid" $DELETE_BUTTON_ID omc_enable ;;
        *)        "$dialog_tool" "$window_uuid" $DELETE_BUTTON_ID omc_disable ;;
    esac
    filename=$(model_display_label "$selected_path")
    model_size=$(model_bytes "$selected_path" "$engine")
    size_gb=$(printf "%.2f" \
        "$(echo "scale=4; $model_size / (1024*1024*1024)" | /usr/bin/bc -l 2>/dev/null)")
    modified=$(/usr/bin/stat -f "%Sm" -L "$selected_path" 2>/dev/null)

    case "$engine" in
        gguf) engine_label="GGUF (llama-server)" ;;
        mlx)  engine_label="MLX (in-process)" ;;
        *)    engine_label="Unrecognised" ;;
    esac

    # Detect cache source
    case "$selected_path" in
        */Library/Application\ Support/Cadabra/Models/*) source_label="Downloaded" ;;
        */.cache/huggingface/*)                         source_label="Hugging Face" ;;
        */.lmstudio/*)                                  source_label="LM Studio" ;;
        */.ollama/*)                                    source_label="Ollama" ;;
        */.localai/*)                                   source_label="LocalAI" ;;
        */Jan/data/models/*)                            source_label="Jan" ;;
        */nomic.ai/GPT4All/*)                           source_label="GPT4All" ;;
        *)                                              source_label="Local file" ;;
    esac

    # ── A helper file: part of what some model loads, never a chat model ──────
    # Listed so its size is visible and it can be deleted (gguf_helper_role). A part of a split
    # model whose first part is gone has no engine, but is still a file Delete can remove.
    helper_role=""
    case "$selected_path" in
        *.gguf) helper_role="$(gguf_helper_role "$selected_path")" ;;
    esac
    if [ -n "$helper_role" ]; then
        "$dialog_tool" "$window_uuid" $LOAD_BUTTON_ID omc_disable
        "$dialog_tool" "$window_uuid" $BENCH_BTN_ID omc_disable
        "$dialog_tool" "$window_uuid" $DELETE_BUTTON_ID omc_enable
        "$dialog_tool" "$window_uuid" $USE_TOOLS_TOGGLE_ID false
        "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID \
            "Benchmarking measures a model. A helper file is only loaded beside one."
        if gguf_is_whole_model "$selected_path"; then
            helper_bytes="$(gguf_model_bytes "$selected_path")"
        else
            helper_bytes="$(/usr/bin/stat -f%z -L "$selected_path" 2>/dev/null)"
        fi
        case "$helper_bytes" in ''|*[!0-9]*) helper_bytes=0 ;; esac
        helper_shared=""
        helper_other="$(gguf_shared_with "$selected_path" | /usr/bin/head -n 1)"
        if [ -n "$helper_other" ]; then
            helper_shared="**Shared:**   stored once with $(gguf_model_name "$helper_other")  
"
        fi
        case "$helper_role" in
            table) helper_about="It holds the per-layer embedding table that some models are published without, and load beside their own file. Only such a model uses it; it cannot be chatted with on its own." ;;
            drafter) helper_about="It is a DFlash drafter: a small companion model made for one particular model, to make it generate faster. The drafter guesses the next several words in one quick step, and the model then checks all the guesses at once, keeping the ones it would have written itself, so its answers stay the same. It cannot be chatted with on its own. To use it, select the model it was made for: Model Info offers the drafter there, unless that model has its own multi-token prediction (MTP) head, which chats use instead." ;;
            *)     helper_about="It holds a multi-token prediction (MTP) head, which a model published without one can load beside its own file to generate faster. It cannot be chatted with on its own." ;;
        esac
        # A drafter is a model of its own, so it is not "not a model" but not a chat model.
        helper_lead="This file is not a model."
        [ "$helper_role" = "drafter" ] && helper_lead="This file is not a chat model."
        gap=$(printf '\342\240\200')
        info="**Helper:**   $(gguf_role_label "$helper_role")  
**Size:**     $(format_bytes "$helper_bytes")  
${helper_shared}**Source:**   ${source_label}  
**Modified:** ${modified}  
**Path:**     ${selected_path}  
${gap}  
${helper_lead} ${helper_about}"
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID markdown "$info"
        pb_set "aichatv2_selected_model_${window_uuid}" "$selected_path"
        exit 0
    fi

    if model_supports_tools "$selected_path" "$engine"; then
        tools_label="Supported"
        # ON by default for a model that can drive the tool loop - but NOT when this selector is
        # about to change a running conversation's model. Then the box is that conversation's
        # decision, because it is what the switch hands to the new agent: a window that has been
        # answering without tools must not silently acquire them (and one that has been using
        # them must not silently lose them) because of what the NEXT model happens to support.
        # Only a model that can drive them can have them, so the else-branch below stays absolute.
        #
        # Decided here rather than at init, where it would be written before the rows exist and
        # overwritten by the first click - and every pick goes through a click, because Continue
        # ships disabled and this handler is what enables it.
        "$dialog_tool" "$window_uuid" $USE_TOOLS_TOGGLE_ID "$(switch_window_tools true)"
    else
        tools_label="Not detected"
        "$dialog_tool" "$window_uuid" $USE_TOOLS_TOGGLE_ID false
    fi

    br="  "
    # A split GGUF is listed by its first part; the size above is all of its parts, so say so.
    size_note=""
    # Flags only when the model carries its own MTP head (gguf_mtp_args); drives the MTP row below.
    mtp_args=""
    shared_row=""
    if [ "$engine" = "gguf" ]; then
        split_count="$(gguf_split_count "$selected_path")"
        [ -n "$split_count" ] && size_note=" in ${split_count} files"
        # A model whose engine reads part of it on demand needs less memory than its files
        # (gguf_memory_bytes), and that smaller figure is the one the RAM warning uses.
        memory_bytes="$(gguf_memory_bytes "$selected_path")"
        case "$memory_bytes" in ''|*[!0-9]*) memory_bytes="$model_size" ;; esac
        case "$model_size" in ''|*[!0-9]*) model_size=0 ;; esac
        if [ "$memory_bytes" -lt "$model_size" ]; then
            memory_gb=$(printf "%.2f" \
                "$(echo "scale=4; $memory_bytes / (1024*1024*1024)" | /usr/bin/bc -l 2>/dev/null)")
            size_note="${size_note}, about ${memory_gb} GB in memory"
        fi
        mtp_args="$(gguf_mtp_args "$selected_path")"
        # Files stored once with another model's identical file (aichat.model.sharing.library.sh).
        # Finder counts each name at full size, so this is the one place that says the space is
        # used once. A record lookup, no hashing.
        while IFS= read -r info_part; do
            [ -n "$info_part" ] || continue
            info_other="$(gguf_shared_with "$info_part" | /usr/bin/head -n 1)"
            [ -n "$info_other" ] || continue
            info_part_bytes=$(/usr/bin/stat -f%z -L "$info_part" 2>/dev/null)
            case "$info_part_bytes" in ''|*[!0-9]*) info_part_bytes=0 ;; esac
            shared_row="${shared_row}**Shared:**   $(format_bytes "$info_part_bytes") stored once with $(gguf_model_name "$info_other")${br}
"
        done <<EOF_PARTS
$(gguf_part_paths "$selected_path")
EOF_PARTS
    fi
    # A model published without the lookup table it needs cannot load as it is: no Continue and
    # no Benchmark, and Model Info says why. Linking a table under Model Info fixes it
    # (aichat.select.local.model.helper.library.sh): the facts then include the linked file, so
    # needs_table is 0. The same rows link an MTP head to a model made for one it lacks.
    table_row=""
    table_note=""
    helper_mtp_row=""
    helper_drafter_row=""
    helper_paths=""
    drafter_file=""
    needs_table=0
    if [ "$engine" = "gguf" ]; then
        # After Path, the files the table and the MTP head load from, when they are not the
        # model's own first file: a later part of a split download, or a linked file.
        helper_file="$(gguf_info_fact "$selected_path" table_file)"
        [ -n "$helper_file" ] && helper_paths="${helper_paths}${br}
**Table path:** ${helper_file}"
        helper_file="$(gguf_info_fact "$selected_path" mtp_file)"
        [ -n "$helper_file" ] && helper_paths="${helper_paths}${br}
**MTP path:**   ${helper_file}"
        drafter_file="$(gguf_info_fact "$selected_path" drafter_file)"
        [ -n "$drafter_file" ] && helper_paths="${helper_paths}${br}
**Drafter path:** ${drafter_file}"
        if gguf_needs_table "$selected_path"; then
            needs_table=1
            "$dialog_tool" "$window_uuid" $LOAD_BUTTON_ID omc_disable
        fi
        helper_paint_role "$window_uuid" "$selected_path" table "$needs_table"
        [ -n "$HELPER_INFO_ROW" ] && table_row="${HELPER_INFO_ROW}${br}
"
        table_note="$HELPER_INFO_NOTE"
        helper_paint_role "$window_uuid" "$selected_path" mtp "$(gguf_info_fact "$selected_path" mtp_missing)"
        [ -n "$HELPER_INFO_ROW" ] && helper_mtp_row="${HELPER_INFO_ROW}${br}
"
        if [ -n "$HELPER_INFO_NOTE" ]; then
            table_note="${table_note:+${table_note} }${HELPER_INFO_NOTE}"
        fi
        # A DFlash drafter: offered only when one on this Mac fits, as no header names one, and
        # never to a model with its own MTP head, which chats use instead (gguf_drafter_file).
        drafter_need="offer"
        [ -n "$mtp_args" ] && drafter_need="unused"
        helper_paint_role "$window_uuid" "$selected_path" drafter "$drafter_need"
        [ -n "$HELPER_INFO_ROW" ] && helper_drafter_row="${HELPER_INFO_ROW}${br}
"
        if [ -n "$HELPER_INFO_NOTE" ]; then
            table_note="${table_note:+${table_note} }${HELPER_INFO_NOTE}"
        fi
    fi
    mtp_row=""
    # A model with its own MTP head uses it even with a drafter linked (gguf_drafter_file).
    if [ -n "$mtp_args" ]; then
        mtp_row="**MTP:**      Yes, chats use multi-token prediction to generate faster${br}
"
    fi
    info="**Model:**    ${filename}${br}
**Engine:**   ${engine_label}${br}
**Size:**     ${size_gb} GB${size_note}${br}
${shared_row}${table_row}**Tools:**    ${tools_label}${br}
${mtp_row}${helper_mtp_row}${helper_drafter_row}**Source:**   ${source_label}${br}
**Modified:** ${modified}${br}
**Path:**     ${selected_path}${helper_paths}${br}"

    # Decode the acronyms in the filename (size, quant, Instruct, context, …).
    # Separate with a blank-looking gap line. A real blank line can't be used: this
    # SwiftUI markdown renderer (.full mode) treats it as a paragraph break, drops
    # the trailing hard break and glues the decoder onto the path. A U+2800 (Braille
    # blank) keeps the line non-empty so it stays in the same paragraph and renders
    # as a visible gap, while the two-space hard breaks give the line breaks.
    if [ -n "$table_note" ]; then
        gap=$(printf '\342\240\200')
        info="${info}${br}
${gap}${br}
${table_note}"
    fi
    glossary=$(decode_model_acronyms "$filename")
    if [ -n "$glossary" ]; then
        gap=$(printf '\342\240\200')
        info="${info}${br}
${gap}${br}
${glossary}"
    fi

    "$dialog_tool" "$window_uuid" $INFO_TEXT_ID markdown "$info"

    # ── Benchmark pane ────────────────────────────────────────────────────────
    # Remember the selection so the benchmark handler only repaints the pane if the user
    # is still looking at the model it measured (runs take minutes).
    pb_set "aichatv2_selected_model_${window_uuid}" "$selected_path"
    bench_db="$HOME/Library/Application Support/Cadabra/benchmarks.json"
    bench_text=""
    if [ -f "$bench_db" ]; then
        bench_text=$("$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3" \
            "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.bench.py" \
            lookup --db "$bench_db" --label "$filename" --model "$selected_path" 2>/dev/null)
    fi
    if [ -n "$bench_text" ]; then
        bench_pane_show "$dialog_tool" "$window_uuid" "$bench_text"
    else
        bench_pane_show "$dialog_tool" "$window_uuid" "No benchmark recorded for this model on this Mac. Run one to measure prefill and generation speed."
    fi
    # Leave the button alone while a run is in flight (the handler re-enables it). The
    # stamp is "path|epoch"; treat an old one as dead (SIGKILL'd handler) - same TTL as
    # the benchmark handler, else a wedged stamp would keep the button disabled forever.
    bench_running=$(pb_get "aichatv2_bench_running_${window_uuid}")
    bench_epoch="${bench_running##*|}"
    case "$bench_epoch" in *[!0-9]*|"") bench_epoch=0 ;; esac
    if [ "$needs_table" = "1" ]; then
        "$dialog_tool" "$window_uuid" $BENCH_BTN_ID omc_disable
    elif [ -z "$bench_running" ] || [ $(( $(/bin/date +%s) - bench_epoch )) -gt 7200 ]; then
        "$dialog_tool" "$window_uuid" $BENCH_BTN_ID omc_enable
    fi
else
    pb_set "aichatv2_selected_model_${window_uuid}" ""
    "$dialog_tool" "$window_uuid" $LOAD_BUTTON_ID omc_disable
    "$dialog_tool" "$window_uuid" $REVEAL_BUTTON_ID omc_disable
    "$dialog_tool" "$window_uuid" $DELETE_BUTTON_ID omc_disable
    "$dialog_tool" "$window_uuid" $BENCH_BTN_ID omc_disable
    "$dialog_tool" "$window_uuid" $BENCH_TEXT_ID "Select a model from the list."
    "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Select a model from the list."
fi
