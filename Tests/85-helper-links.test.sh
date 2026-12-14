#!/bin/sh
# Tests/85-helper-links.test.sh - linking a model to the helper file it loads beside its own.
#
# A model published without its per-layer lookup table (the Fable 5 distill) or made for an MTP
# head it lacks loads the missing part from a GGUF file of its own. Under Model Info, a row per
# role offers the files that fit and links the one chosen (helper_links.py). The launch then
# passes it to llama-server with --shard, its sandbox may read it, and the model counts it.
#
# What "fits" means is llama.cpp's: it checks the table's shape exactly (gguf_info.py fits).
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

cad_import_ids aichat.select.local.model.selection.changed.sh LM_

PY="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
MAKE="$OMCTEST_TESTS/helpers/make_gguf.py"
READER="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/gguf_info.py"
LINKS_TOOL="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/helper_links.py"
SANDBOX_TOOL="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/inference_sandbox.py"
MODELS="$HOME/Library/Application Support/Cadabra/Models"
STORE="$HOME/Library/Application Support/Cadabra/helper-links.json"
TABLE="per_layer_token_embd.weight"

make_gguf() { _out="$1"; shift; /bin/mkdir -p "${_out%/*}"; "$PY" -I -B "$MAKE" "$_out" 1024 "$@"; }
fits() { "$PY" -I -B "$READER" fits "$@" 2>/dev/null | /usr/bin/sed 's#.*/##' | /usr/bin/tr '\n' ' '; }
fact() { "$PY" -I -B "$READER" facts --links "$STORE" "$1" 2>/dev/null | /usr/bin/sed -n "s/^$2=//p"; }
links() { "$PY" -I -B "$LINKS_TOOL" --store "$STORE" "$@"; }

# A qwen4exp model without its table: 2 heads over rows 0-99 and 100-149, so a table needs
# width 128 and at least 150 rows. It is made for one MTP layer in block 40 of 41, width 8.
QWEN="@general.architecture=str:qwen4exp"
PLE_KEYS="@qwen4exp.ple.layers=i32s:1 @qwen4exp.embedding_length_per_layer_input=u32:128 @qwen4exp.ple.ngram_size=u32:2 @qwen4exp.ple.heads_per_ngram=u32:2 @qwen4exp.ple.head_offsets=i32s:0,100 @qwen4exp.ple.head_vocab_sizes=i32s:100,50"
FABLE="$MODELS/fable dir/Fable-Q4.gguf"
# shellcheck disable=SC2086
make_gguf "$FABLE" "$QWEN" $PLE_KEYS "@qwen4exp.block_count=u32:41" "@qwen4exp.embedding_length=u32:8" \
    "@qwen4exp.nextn_predict_layers=u32:1" "token_embd.weight:0"
TABLE_OK="$MODELS/base/Base-00002-of-00002.gguf"
make_gguf "$MODELS/base/Base-00001-of-00002.gguf" "$QWEN" $PLE_KEYS "token_embd.weight:0"
make_gguf "$TABLE_OK" "$TABLE:0:128x150"
TABLE_BIG="$MODELS/lone/Big-00002-of-00002.gguf"
make_gguf "$TABLE_BIG" "$TABLE:0:128x160"
TABLE_SHORT="$MODELS/lone/Short-00002-of-00002.gguf"
make_gguf "$TABLE_SHORT" "$TABLE:0:128x149"
TABLE_NARROW="$MODELS/lone/Narrow-00002-of-00002.gguf"
make_gguf "$TABLE_NARROW" "$TABLE:0:64x150"
MTP_OK="$MODELS/mtp/mtp-Fable.gguf"
make_gguf "$MTP_OK" "blk.40.nextn.eh_proj.weight:0:16x8" "blk.40.nextn.enorm.weight:512:8"
MTP_WRONG_BLOCK="$MODELS/mtp/mtp-Other.gguf"
make_gguf "$MTP_WRONG_BLOCK" "blk.39.nextn.eh_proj.weight:0:16x8"
# gemma4: exactly {width * block_count, vocabulary}.
GEMMA="$MODELS/gemma/Gemma-Q4.gguf"
make_gguf "$GEMMA" "@general.architecture=str:gemma4" "@gemma4.embedding_length_per_layer_input=u32:4" \
    "@gemma4.block_count=u32:3" "@tokenizer.ggml.tokens=strs:a,bb,ccc" "token_embd.weight:0"
GEMMA_TABLE="$MODELS/gemma/gemma-table.gguf"
make_gguf "$GEMMA_TABLE" "$TABLE:0:12x3"
GEMMA_WRONG="$MODELS/gemma/gemma-wrong.gguf"
make_gguf "$GEMMA_WRONG" "$TABLE:0:12x4"

section "which files fit, by llama.cpp's shapes"
check "qwen4exp: the width and enough rows fit, more rows too" \
    "Base-00002-of-00002.gguf Big-00002-of-00002.gguf " \
    "$(fits table "$FABLE" -- "$TABLE_OK" "$TABLE_BIG" "$TABLE_SHORT" "$TABLE_NARROW" "$MTP_OK" "$FABLE")"
check "gemma4: exactly width x layers by vocabulary" "gemma-table.gguf " \
    "$(fits table "$GEMMA" -- "$GEMMA_TABLE" "$GEMMA_WRONG" "$TABLE_OK")"
check "an MTP head for the model's last block fits" "mtp-Fable.gguf " \
    "$(fits mtp "$FABLE" -- "$MTP_OK" "$MTP_WRONG_BLOCK" "$TABLE_OK")"
check "a file that cannot be read fits nothing" "" "$(fits table "$FABLE" -- "$MODELS/absent.gguf")"

section "a linked table is read as part of the model"
check "before: the model needs a table"            "1" "$(fact "$FABLE" needs_table)"
check "  and is made for an MTP head it lacks"     "1" "$(fact "$FABLE" mtp_missing)"
links set "$FABLE" table "$TABLE_OK"
check "after linking: it needs none"               "0" "$(fact "$FABLE" needs_table)"
check "  and counts the table's size"              "$(/usr/bin/stat -f%z "$TABLE_OK")" "$(fact "$FABLE" helper_bytes)"
check "  and names the file that holds it"         "$TABLE_OK" "$(fact "$FABLE" table_file)"
check "the launch is given the file"               "$TABLE_OK" "$(cad_model_call gguf_helper_files "$FABLE")"
links set "$FABLE" mtp "$MTP_OK"
check "a linked MTP head turns MTP on"             "1 0" "$(fact "$FABLE" mtp) $(fact "$FABLE" mtp_missing)"
check "  and is named as its MTP file"             "$MTP_OK" "$(fact "$FABLE" mtp_file)"
check "the relaunch without MTP leaves the head out" "$TABLE_OK" \
    "$(LAUNCH_SKIP_MTP=true cad_model_call gguf_helper_files "$FABLE")"
# Two windows that write at once both keep their change (the store is locked from read to save).
CONC_STORE="$OMCTEST_WORK/concurrent-links.json"
for _i in 1 2 3 4 5 6 7 8; do
    "$PY" -I -B "$LINKS_TOOL" --store "$CONC_STORE" set "$MODELS/m$_i.gguf" table "$TABLE_OK" &
done
wait
check "writes at once keep every link" "8" \
    "$(/usr/bin/grep -c '"real": ".*/m[0-9].gguf"' "$CONC_STORE")"
printf '{not json' > "$CONC_STORE"
"$PY" -I -B "$LINKS_TOOL" --store "$CONC_STORE" set "$FABLE" table "$TABLE_OK" 2>/dev/null
check "a store that cannot be read is not replaced" "1 {not json" "$? $(/bin/cat "$CONC_STORE")"
/usr/bin/head -c 2048 /dev/zero >> "$TABLE_OK"
check "a table that changed is not used"           "1" "$(fact "$FABLE" needs_table)"
check "  and says so"                               "table	changed	$TABLE_OK" "$(links list "$FABLE" | /usr/bin/head -n 1)"
make_gguf "$TABLE_OK" "$TABLE:0:128x150"
links set "$FABLE" table "$TABLE_OK"
check "a model reached through its real path finds its links" "0" \
    "$(/bin/ln -s "$FABLE" "$MODELS/alias.gguf"; fact "$MODELS/alias.gguf" needs_table)"
/bin/rm -f "$MODELS/alias.gguf"

section "the engine's sandbox may read a linked file"
PROFILE="$OMCTEST_WORK/llama.sb"
"$PY" -I -B "$SANDBOX_TOOL" llama --engine-dir "$OMC_APP_BUNDLE_PATH/Contents/Support/Llama.cpp" \
    --model "$FABLE" --helper "$TABLE_OK" --port 8123 --out "$PROFILE" 2>/dev/null
check "the profile was written"            "0" "$?"
check "  with a read rule for the table"   "1" "$(/usr/bin/grep -c "literal \"$TABLE_OK\"" "$PROFILE")"
"$PY" -I -B "$SANDBOX_TOOL" llama --engine-dir "$OMC_APP_BUNDLE_PATH/Contents/Support/Llama.cpp" \
    --model "$FABLE" --helper "relative.gguf" --port 8123 --out "$OMCTEST_WORK/bad.sb" 2>/dev/null
check "a helper that is not an absolute path is refused" "1" "$?"

# The rows are inserted at run time, only for a model that needs them (a hidden element would
# keep its space), so their ids are not in the window's JSON.
ui_declare_ids $(for v in HELPER_TABLE_ROW_ID HELPER_TABLE_PICKER_ID HELPER_MTP_ROW_ID HELPER_MTP_PICKER_ID HELPER_TABLE_CHOOSE_ID HELPER_MTP_CHOOSE_ID; do cad_lib_var "$v" aichat.select.local.model.helper.library.sh; echo; done)
# row <row-id> -> the element inserted for that row since the last ui_reset, or nothing.
row() { /usr/bin/grep "omc_insert_element.*\"id\":$1," "$OMCTEST_UI/journal.tsv" 2>/dev/null; }
shown() { [ -n "$(row "$1")" ] && echo 1 || echo 0; }

section "Model Info offers the files that fit"
links unset "$FABLE" table
links unset "$FABLE" mtp
pick() {
    ui_reset
    omc_table_cell "$LM_TABLE_ID" 5 "$1"
    omc_run aichat.select.local.model.selection.changed
}
pick "$FABLE"
check "the embedding table row is shown"   "1" "$(shown 61)"
check "  asking for a GGUF file"           "1" "$(cad_has "$(row 61)" "Embedding table GGUF:")"
check "  offering the table that fits"     "1" "$(cad_has "$(row 61)" "Base part 2")"
check "  and the bigger one"               "1" "$(cad_has "$(row 61)" "Big part 2")"
check "  but not one too short"            "0" "$(cad_has "$(row 61)" "Short part 2")"
check "  set to None"                      "__none__" "$(ui_value 62)"
check "the MTP row is shown too"           "1" "$(shown 63)"
check "  offering the head that fits"      "1" "$(cad_has "$(row 63)" "mtp-Fable")"

check "Model Info says the table is missing" "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**Embedding table:** missing")"
check "  and how to fix it"                "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "Choose it below")"
check "Continue stays off"                 "0" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
pick "$MODELS/base/Base-00001-of-00002.gguf"
check "a whole model shows no rows"        "0 0" "$(shown 61) $(shown 63)"
check "  and the path of its table, in part 2" "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**Table path:** $TABLE_OK")"
check "  and no MTP path, as it has no MTP head" "0" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**MTP path:**")"
check "  and the last model's two rows are removed" "2" "$(ui_calls 'omc_remove_element')"

section "choosing a table links it, and the list comes back with the model selected"
pick "$FABLE"
chains_reset
omc_control 62 "$TABLE_OK"
omc_run aichat.select.local.model.helper.table
check "the link is stored"                 "table	ok	$TABLE_OK" "$(links list "$FABLE" | /usr/bin/head -n 1)"
check "the list is rebuilt"                "aichat.select.local.model.init" "$(/usr/bin/head -n 1 "$OMCTEST_UI/chain.queue")"
ui_reset
omc_drain_chain
check "the model is selected again"        "1" "$(ui_calls 'omc_select_row_with_content.*Fable-Q4.gguf')"
check "its row has no warning now"         "g.square" \
    "$(ui_rows "$LM_TABLE_ID" | /usr/bin/awk -F'\t' -v p="$FABLE" '$5 == p { print $1 }')"
check "Model Info names the table"         "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**Embedding table:** Base part 2")"
check "  and gives its path after the model's" "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "$FABLE  
**Table path:** $TABLE_OK")"
check "Continue is back"                   "1" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
check "the Picker shows the link"          "$TABLE_OK" "$(ui_value 62)"

section "a file that does not fit is refused"
alerts_reset
alert_answers_reset
omc_dialog_answer choose_file "$TABLE_SHORT"
omc_run aichat.select.local.model.helper.choose.table
check "the alert says why"                 "1" "$(alerts_mention "do not have the shape this model needs")"
check "the link is unchanged"              "table	ok	$TABLE_OK" "$(links list "$FABLE" | /usr/bin/head -n 1)"
TABLE_COMMA="$MODELS/a,b/Comma-00002-of-00002.gguf"
make_gguf "$TABLE_COMMA" "$TABLE:0:128x150"
omc_dialog_answer choose_file "$TABLE_COMMA"
omc_run aichat.select.local.model.helper.choose.table
check "a path with a comma is refused, since llama-server splits --shard at commas" "1" \
    "$(alerts_mention "whose path has a comma")"
check "  and the link is unchanged"        "table	ok	$TABLE_OK" "$(links list "$FABLE" | /usr/bin/head -n 1)"
omc_dialog_answer choose_file "$TABLE_BIG"
omc_run aichat.select.local.model.helper.choose.table
check "Choose... links a file that fits"   "table	ok	$TABLE_BIG" "$(links list "$FABLE" | /usr/bin/head -n 1)"

section "a Picker change for a model whose row was not painted is ignored"
ui_reset
omc_table_cell "$LM_TABLE_ID" 5 "$MODELS/base/Base-00001-of-00002.gguf"
omc_run aichat.select.local.model.selection.changed
omc_control 62 "$TABLE_OK"
omc_run aichat.select.local.model.helper.table
check "nothing is linked to the whole model" "" "$(links list "$MODELS/base/Base-00001-of-00002.gguf")"
omc_table_cell "$LM_TABLE_ID" 5 "$FABLE"
omc_run aichat.select.local.model.selection.changed

section "None unlinks"
omc_control 62 "__none__"
omc_run aichat.select.local.model.helper.table
check "the link is gone"                   "" "$(links list "$FABLE")"
check "the model needs a table again"      "1" "$(fact "$FABLE" needs_table)"

section "deleting a linked table warns first"
links set "$FABLE" table "$TABLE_BIG"
ui_reset
alerts_reset
alert_answers_reset
alert_answer 1
omc_table_cell "$LM_TABLE_ID" 5 "$TABLE_BIG"
omc_run aichat.select.local.model.delete
check "the alert names the model that loads it" "1" "$(alerts_mention "Fable-Q4 loads Big-00002-of-00002.gguf and will stop loading")"
check "  and Cancel keeps it"              "present" "$([ -e "$TABLE_BIG" ] && echo present || echo absent)"

section "deleting a model drops its links"
alerts_reset
alert_answers_reset
alert_answer 0
omc_table_cell "$LM_TABLE_ID" 5 "$FABLE"
omc_run aichat.select.local.model.delete
check "the model is gone"                  "absent" "$([ -e "$FABLE" ] && echo present || echo absent)"
check "  and so are its links"             "" "$(links list "$FABLE")"

/bin/rm -rf "$MODELS" "$STORE"

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "no table clobbered by a bare value write" "" "$(ui_suspect_writes)"

omctest_end
