#!/bin/sh
# Tests/84-helper-files.test.sh - helper GGUF files, and models published without their table.
#
# Some models load part of themselves from a separate file: the per-layer lookup table (every
# second part of Unsloth's split Qwen4 quants is exactly that), or an MTP head; or it is a DFlash
# drafter, a small model of its own that speeds one particular model up. Such a helper is never a
# chat model. The picker lists a helper on its own after every model, with a puzzle
# piece, and nothing loads it as a model. A model published without the table it needs (the
# Fable 5 distill) is marked, and refused with the reason instead of llama-server's
# "tensor not found".
#
# The fixtures are real GGUF headers over a little data (helpers/make_gguf.py).
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

cad_import_ids aichat.select.local.model.selection.changed.sh LM_
# Model Info's helper rows are inserted at run time, so their ids are not in the window's JSON.
ui_declare_ids $(for v in HELPER_TABLE_ROW_ID HELPER_TABLE_PICKER_ID HELPER_MTP_ROW_ID HELPER_MTP_PICKER_ID HELPER_TABLE_CHOOSE_ID HELPER_MTP_CHOOSE_ID HELPER_DRAFTER_ROW_ID HELPER_DRAFTER_PICKER_ID HELPER_DRAFTER_CHOOSE_ID; do cad_lib_var "$v" aichat.select.local.model.helper.library.sh; echo; done)

PY="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
MAKE="$OMCTEST_TESTS/helpers/make_gguf.py"
# The bundle's GGUF header reader (Tools/gguf-info, deployed by update-cadabra.sh). Every check
# below asks it, so a missing one is said once here, not as a hundred wrong answers.
READER="$OMC_APP_BUNDLE_PATH/Contents/Support/gguf-info"
[ -x "$READER" ] || check "the bundled gguf-info is present (run update-cadabra.sh)" "present" "absent"
MODELS="$HOME/Library/Application Support/Cadabra/Models"
TABLE="per_layer_token_embd.weight"
QWEN="@general.architecture=str:qwen4exp"
PLE="@qwen4exp.ple.layers=i32s:1"
WIDTH="@qwen4exp.embedding_length_per_layer_input=u32:128"

make_gguf() { _out="$1"; shift; /bin/mkdir -p "${_out%/*}"; "$PY" -I -B "$MAKE" "$_out" 1024 "$@"; }
facts() { "$READER" facts "$@" 2>/dev/null | /usr/bin/sed -n -e 's/^role=//p' -e 's/^needs_table=//p' | /usr/bin/tr '\n' ' '; }
role_of() { "$READER" facts "$@" 2>/dev/null | /usr/bin/sed -n 's/^role=//p'; }
needs_of() { "$READER" facts "$@" 2>/dev/null | /usr/bin/sed -n 's/^needs_table=//p'; }

FULL="$MODELS/full/Full-Q4.gguf"
FABLE="$MODELS/fable/Fable-Q4.gguf"
GEMMA="$MODELS/gemma/Gemma-Q4.gguf"
GEMMA_FULL="$MODELS/gemma/GemmaFull-Q4.gguf"
NOPLE="$MODELS/nople/NoPle-Q4.gguf"
NOKEYS="$MODELS/nople/NoKeys-Q4.gguf"
BASE1="$MODELS/split/Base-00001-of-00002.gguf"
BASE2="$MODELS/split/Base-00002-of-00002.gguf"
LONE="$MODELS/orphan/Lone-00002-of-00002.gguf"
LONE_MODEL="$MODELS/orphan/Half-00002-of-00002.gguf"
MTP="$MODELS/mtp/mtp-Thing.gguf"

make_gguf "$FULL" "$QWEN" "$PLE" "$WIDTH" "token_embd.weight:0" "$TABLE:512"
make_gguf "$FABLE" "$QWEN" "$PLE" "$WIDTH" "token_embd.weight:0" "blk.40.nextn.eh_proj.weight:512"
make_gguf "$GEMMA" "@general.architecture=str:gemma4" "@gemma4.embedding_length_per_layer_input=u32:256" \
    "token_embd.weight:0"
# An architecture llama.cpp is not known to build the table for: never refused for want of one.
OTHER="$MODELS/other/Other-Q4.gguf"
make_gguf "$OTHER" "@general.architecture=str:somearch" \
    "@somearch.embedding_length_per_layer_input=u32:256" "token_embd.weight:0"
make_gguf "$GEMMA_FULL" "@general.architecture=str:gemma4" \
    "@gemma4.embedding_length_per_layer_input=u32:256" "token_embd.weight:0" "$TABLE:512"
# llama.cpp builds the qwen4exp table only when ple.layers is present.
make_gguf "$NOPLE" "$QWEN" "@qwen4exp.ple.ngram_size=u32:3" "$WIDTH" "token_embd.weight:0"
make_gguf "$NOKEYS" "$QWEN" "$WIDTH" "token_embd.weight:0"
make_gguf "$BASE1" "$QWEN" "$PLE" "$WIDTH" "token_embd.weight:0"
make_gguf "$BASE2" "$TABLE:0"
make_gguf "$LONE" "$TABLE:0"
make_gguf "$LONE_MODEL" "blk.3.attn_q.weight:0"
make_gguf "$MTP" "blk.40.nextn.eh_proj.weight:0" "blk.40.nextn.enorm.weight:512"
# A drafter has many tensors, as a model does: its architecture alone says what it is.
DRAFTER="$MODELS/drafter/dflash-Thing.gguf"
make_gguf "$DRAFTER" "@general.architecture=str:dflash" "@dflash.embedding_length=u32:16" \
    "@tokenizer.chat_template=str:{% if tools %}<tool_call>{% endif %}" \
    "fc.weight:0" "blk.0.attn_q.weight:64" "blk.0.ffn_up.weight:128" "output_norm.weight:256"

section "what the header says a file is"
check "a model with its table"                 "model 0 " "$(facts "$FULL")"
check "a model published without it"          "model 1 " "$(facts "$FABLE")"
check "gemma4 without its table"               "model 1 " "$(facts "$GEMMA")"
check "  and with it"                          "model 0 " "$(facts "$GEMMA_FULL")"
check "an unknown architecture with a width needs none" "model 0 " "$(facts "$OTHER")"
check "qwen4exp without ple.layers needs none" "model 0 " "$(facts "$NOPLE")"
check "  nor without any ple key"               "model 0 " "$(facts "$NOKEYS")"
check "a split model holds it in part 2"       "model 0 " "$(facts "$BASE1" "$BASE2")"
check "the table on its own"                   "table 0 " "$(facts "$LONE")"
check "an MTP head on its own"                 "mtp 0 "   "$(facts "$MTP")"
check "a DFlash drafter"                       "drafter 0 " "$(facts "$DRAFTER")"
check "a part with other tensors is no helper" "model 0 " "$(facts "$LONE_MODEL")"

section "the list: helpers last, with a puzzle piece"
ui_reset
omc_run aichat.select.local.model.init
rows="$(ui_rows "$LM_TABLE_ID")"
row_for() { printf '%s\n' "$rows" | /usr/bin/awk -F'\t' -v p="$1" '$5 == p { print; exit }'; }
field() { row_for "$1" | /usr/bin/cut -f"$2"; }
check "the lone table is listed"                "Embedding table: Lone part 2" "$(field "$LONE" 2)"
check "  with the puzzle piece"                 "puzzlepiece.extension" "$(field "$LONE" 1)"
check "  and no tools mark"                     "" "$(field "$LONE" 3)"
check "the MTP head is listed"                  "MTP head: mtp-Thing" "$(field "$MTP" 2)"
check "  with the puzzle piece"                 "puzzlepiece.extension" "$(field "$MTP" 1)"
check "the drafter is listed"                  "DFlash drafter: dflash-Thing" "$(field "$DRAFTER" 2)"
check "  with the puzzle piece"                 "puzzlepiece.extension" "$(field "$DRAFTER" 1)"
check "  and no tools mark, whatever its template says" "" "$(field "$DRAFTER" 3)"
check "the three are the last rows" "3" \
    "$(printf '%s\n' "$rows" | /usr/bin/tail -n 3 | /usr/bin/grep -c '^puzzlepiece.extension	')"
check "a split model's part 2 belongs to its model" "" "$(row_for "$BASE2")"
check "  which is listed once, as a model"      "g.square" "$(field "$BASE1" 1)"
check "  named without its part counter"        "Base" "$(field "$BASE1" 2)"
check "a lone part with other tensors is not listed" "" "$(row_for "$LONE_MODEL")"
check "the model without its table is marked"   "exclamationmark.triangle" "$(field "$FABLE" 1)"
check "  and one with it is not"                "g.square" "$(field "$FULL" 1)"

section "Model Info and Continue"
pick() {
    ui_reset
    omc_table_cell "$LM_TABLE_ID" 5 "$1"
    omc_run aichat.select.local.model.selection.changed
}
pick "$LONE"
check "a helper cannot be continued with"       "0" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
check "  nor benchmarked"                       "0" "$(ui_enabled "$LM_BENCH_BTN_ID")"
check "  but can be deleted"                    "1" "$(ui_enabled "$LM_DELETE_BUTTON_ID")"
check "Model Info says what it is"              "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**Helper:**   Embedding table")"
check "  and that it is not a model"            "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "This file is not a model")"
pick "$MTP"
check "an MTP head is described as one"         "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "multi-token prediction (MTP) head")"
check "  and cannot be continued with"          "0" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
pick "$DRAFTER"
check "a drafter is described as one"          "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**Helper:**   DFlash drafter")"
check "  as not a chat model"                   "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "This file is not a chat model. It is a DFlash drafter")"
check "  and where it is used"                  "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "select the model it was made for")"
check "  and cannot be continued with"          "0" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
check "  nor benchmarked"                       "0" "$(ui_enabled "$LM_BENCH_BTN_ID")"
pick "$FABLE"
check "a model without its table cannot be continued with" "0" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
check "  nor benchmarked"                       "0" "$(ui_enabled "$LM_BENCH_BTN_ID")"
check "Model Info says the table is missing"    "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**Embedding table:** missing")"
check "  and why"                               "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "loads only with its embedding table, which was published as a separate GGUF file")"
pick "$FULL"
check "a model with its table can be continued with" "1" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
check "  and says nothing about a table"        "0" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "Embedding table")"

section "nothing loads them as a chat model"
chains_reset
alerts_reset
alert_answers_reset
for path in "$LONE" "$FABLE" "$MTP" "$DRAFTER"; do
    ui_reset
    omc_table_cell "$LM_TABLE_ID" 5 "$path"
    omc_run aichat.select.local.model.ok
done
check "Continue on a table explains it is not a model" "1" \
    "$(alerts_mention "Lone-00002-of-00002\" is not a model")"
check "Continue on the model explains the missing table" "1" \
    "$(alerts_mention "\"Fable-Q4\" was published without its per-layer embedding table")"
check "Continue on an MTP head explains it"     "1" "$(alerts_mention "\"mtp-Thing\" is not a model")"
check "Continue on a drafter explains it"      "1" "$(alerts_mention "\"dflash-Thing\" is a DFlash drafter, not a chat model")"
check "  and how to use it"                    "1" "$(alerts_mention "link the drafter under Model Info")"
check "nothing was loaded"                      "" "$(/bin/cat "$OMCTEST_UI/chain.log" 2>/dev/null)"
alerts_reset
ui_reset
omc_table_cell "$LM_TABLE_ID" 5 "$LONE"
omc_run aichat.select.local.model.benchmark
check "Benchmark on a lone table explains it, though it has no engine" "1" \
    "$(alerts_mention "Lone-00002-of-00002\" is not a model")"
check "the engine refuses the table-less model too" "1" \
    "$(cad_model_call eval "model_alert_gguf_problem '$FABLE'; echo \$?" | /usr/bin/tail -n 1 | /usr/bin/grep -c '^0$')"
check "  and lets a whole model through"        "1" \
    "$(cad_model_call eval "model_alert_gguf_problem '$FULL'; echo \$?" | /usr/bin/tail -n 1)"

section "a helper can be deleted"
ui_reset
alerts_reset
alert_answers_reset
alert_answer 0
omc_table_cell "$LM_TABLE_ID" 5 "$LONE"
omc_run aichat.select.local.model.delete
check "the file is gone" "absent" "$([ -e "$LONE" ] && echo present || echo absent)"
check "  and the other files stay" "present present" \
    "$([ -e "$LONE_MODEL" ] && echo present || echo absent) $([ -e "$BASE2" ] && echo present || echo absent)"

/bin/rm -rf "$MODELS"

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "no table clobbered by a bare value write" "" "$(ui_suspect_writes)"

omctest_end
