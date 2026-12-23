#!/bin/sh
# Tests/85-helper-links.test.sh - linking a model to the helper file it loads beside its own.
#
# A model published without its per-layer lookup table (the Fable 5 distill) or made for an MTP
# head it lacks loads the missing part from a GGUF file of its own. Under Model Info, a row per
# role offers the files that fit and links the one chosen (helper_links.py). The launch then
# passes it to llama-server with --shard, its sandbox may read it, and the model counts it.
#
# What "fits" means is llama.cpp's: it checks the table's shape exactly (gguf-info fits).
#
# A DFlash drafter is linked the same way, but no header says a model has one, so its row shows
# only when a file on this Mac fits; it fits by llama.cpp's vocabulary check, the model's width
# and the layers it reads. The launch passes it with --spec-draft-model, not --shard.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

cad_import_ids aichat.select.local.model.selection.changed.sh LM_

PY="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
MAKE="$OMCTEST_TESTS/helpers/make_gguf.py"
# The bundle's GGUF header reader (Tools/gguf-info, deployed by update-cadabra.sh). Every check
# below asks it, so a missing one is said once here, not as a hundred wrong answers.
READER="$OMC_APP_BUNDLE_PATH/Contents/Support/gguf-info"
[ -x "$READER" ] || check "the bundled gguf-info is present (run update-cadabra.sh)" "present" "absent"
LINKS_TOOL="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/helper_links.py"
SANDBOX_TOOL="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/inference_sandbox.py"
MODELS="$HOME/Library/Application Support/Cadabra/Models"
STORE="$HOME/Library/Application Support/Cadabra/helper-links.json"
TABLE="per_layer_token_embd.weight"

make_gguf() { _out="$1"; shift; /bin/mkdir -p "${_out%/*}"; "$PY" -I -B "$MAKE" "$_out" 1024 "$@"; }
fits() { "$READER" fits "$@" 2>/dev/null | /usr/bin/sed 's#.*/##' | /usr/bin/tr '\n' ' '; }
fact() { "$READER" facts --links "$STORE" "$1" 2>/dev/null | /usr/bin/sed -n "s/^$2=//p"; }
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
ui_declare_ids $(for v in HELPER_TABLE_ROW_ID HELPER_TABLE_PICKER_ID HELPER_MTP_ROW_ID HELPER_MTP_PICKER_ID HELPER_TABLE_CHOOSE_ID HELPER_MTP_CHOOSE_ID HELPER_DRAFTER_ROW_ID HELPER_DRAFTER_PICKER_ID HELPER_DRAFTER_CHOOSE_ID; do cad_lib_var "$v" aichat.select.local.model.helper.library.sh; echo; done)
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
check "a whole model shows no rows"        "0 0 0" "$(shown 61) $(shown 63) $(shown 68)"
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

section "the benchmark loads the linked table"
# bench_launches <model> - runs Benchmark on <model> and prints the llama-server command line of
# each pass ("launching: ..." from aichat.bench.py, passed on in the handler's log). The fixtures
# hold no weights, so llama-server stops within seconds of starting, and each pass fails.
bench_launches() {
    _mark=$(/usr/bin/wc -l < "$OMCTEST_UI/handlers.log" 2>/dev/null | /usr/bin/tr -d ' ')
    case "$_mark" in ''|*[!0-9]*) _mark=0 ;; esac
    ui_reset
    omc_table_cell "$LM_TABLE_ID" 5 "$1"
    omc_run aichat.select.local.model.benchmark
    /usr/bin/tail -n "+$((_mark + 1))" "$OMCTEST_UI/handlers.log" | /usr/bin/grep '^launching:'
}
launches="$(bench_launches "$FABLE")"
check "one pass, as the model has no speculative decoding" "1" \
    "$(printf '%s\n' "$launches" | /usr/bin/grep -c '^launching:')"
check "  with the table, whose path has spaces" "1" "$(cad_has "$launches" "--shard $TABLE_BIG ")"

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

section "a DFlash drafter fits by llama.cpp's own checks"
# A model of 8 blocks, width 16, and a vocabulary of 10 tokens.
TOK="@tokenizer.ggml.model=str:gpt2"
BOS="@tokenizer.ggml.bos_token_id=u32:1"
EOS="@tokenizer.ggml.eos_token_id=u32:2"
ADD_BOS="@tokenizer.ggml.add_bos_token=bool:true"
VOCAB="@tokenizer.ggml.tokens=strs:t0,t1,t2,t3,t4,t5,t6,t7,t8,t9"
GLIM="$MODELS/glim/Glim-Q4.gguf"
make_gguf "$GLIM" "@general.architecture=str:glim" "@glim.embedding_length=u32:16" \
    "@glim.block_count=u32:8" "$TOK" "$BOS" "$EOS" "$ADD_BOS" "$VOCAB" "token_embd.weight:0"
# drafter <file> <spec>... - a drafter of the model's width and vocabulary, reading layers 1, 3
# and 7, with the specs given added (a key given twice: the later one is read).
drafter() { _out="$1"; shift; make_gguf "$_out" "@general.architecture=str:dflash" \
    "@dflash.embedding_length=u32:16" "@dflash.target_layers=i32s:1,3,7" \
    "$TOK" "$BOS" "$EOS" "$ADD_BOS" "$VOCAB" "$@" "fc.weight:0" "blk.0.attn_q.weight:64"; }
DRAFT_OK="$MODELS/glim/dflash-Glim.gguf"
drafter "$DRAFT_OK"
DRAFT_HEAD="$MODELS/drafters/dflash-head.gguf"
drafter "$DRAFT_HEAD" "@tokenizer.ggml.tokens=strs:x0,x1,x2,x3,x4,t5,t6,t7,t8,t9"
DRAFT_LONGER="$MODELS/drafters/dflash-longer.gguf"
drafter "$DRAFT_LONGER" "@tokenizer.ggml.tokens=strs:t0,t1,t2,t3,t4,t5,t6,t7,t8,t9,t10,t11"
DRAFT_VOCAB="$MODELS/drafters/dflash-vocab.gguf"
drafter "$DRAFT_VOCAB" "@tokenizer.ggml.tokens=strs:t0,t1,t2,t3,t4,t5,XX,t7,t8,t9"
DRAFT_BOS="$MODELS/drafters/dflash-bos.gguf"
drafter "$DRAFT_BOS" "@tokenizer.ggml.bos_token_id=u32:3"
DRAFT_TOKENIZER="$MODELS/drafters/dflash-tokenizer.gguf"
drafter "$DRAFT_TOKENIZER" "@tokenizer.ggml.model=str:llama"
DRAFT_WIDE="$MODELS/drafters/dflash-wide.gguf"
drafter "$DRAFT_WIDE" "@dflash.embedding_length=u32:32"
DRAFT_DEEP="$MODELS/drafters/dflash-deep.gguf"
drafter "$DRAFT_DEEP" "@dflash.target_layers=i32s:1,8"
check "the same vocabulary, width and layers fit" "dflash-Glim.gguf " \
    "$(fits drafter "$GLIM" -- "$DRAFT_OK" "$DRAFT_VOCAB" "$DRAFT_BOS" "$DRAFT_TOKENIZER" "$DRAFT_WIDE" "$DRAFT_DEEP")"
# llama-server asserts a DFlash drafter names target layers; one without would abort it.
DRAFT_NOLAYERS="$MODELS/drafters/dflash-nolayers.gguf"
make_gguf "$DRAFT_NOLAYERS" "@general.architecture=str:dflash" "@dflash.embedding_length=u32:16" \
    "$TOK" "$BOS" "$EOS" "$ADD_BOS" "$VOCAB" "fc.weight:0" "blk.0.attn_q.weight:64"
check "  but not one that names no target layers" "" "$(fits drafter "$GLIM" -- "$DRAFT_NOLAYERS")"
check "  tokens before id 5 are not compared, as llama.cpp does not" "dflash-head.gguf " \
    "$(fits drafter "$GLIM" -- "$DRAFT_HEAD")"
check "  and a vocabulary a few tokens longer fits" "dflash-longer.gguf " \
    "$(fits drafter "$GLIM" -- "$DRAFT_LONGER")"
check "a drafter fits no other model" "" "$(fits drafter "$GEMMA" -- "$DRAFT_OK")"
check "nor serves as a table or an MTP head" " " \
    "$(fits table "$GLIM" -- "$DRAFT_OK") $(fits mtp "$GLIM" -- "$DRAFT_OK")"
check "a model is no drafter" "" "$(fits drafter "$GLIM" -- "$GLIM" "$GEMMA")"
check "the drafter's role" "drafter" "$(fact "$DRAFT_OK" role)"

section "Model Info offers a drafter that fits"
pick "$GLIM"
check "the drafter row is shown"            "1" "$(shown 68)"
check "  asking for a GGUF file"            "1" "$(cad_has "$(row 68)" "DFlash drafter GGUF:")"
check "  offering the drafters that fit"    "1 1 0" \
    "$(cad_has "$(row 68)" "dflash-Glim") $(cad_has "$(row 68)" "dflash-longer") $(cad_has "$(row 68)" "dflash-vocab")"
check "  set to None"                       "__none__" "$(ui_value 69)"
check "Model Info says one fits"            "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**DFlash drafter:** one on this Mac fits this model, not linked")"
check "  and what a drafter is"             "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "A drafter is a small companion model")"
check "Continue is on: the model loads without one" "1" "$(ui_enabled "$LM_LOAD_BUTTON_ID")"
check "a model no drafter fits shows no drafter row" "0" \
    "$(pick "$MODELS/base/Base-00001-of-00002.gguf"; shown 68)"

section "choosing a drafter links it, and the launch loads it as a model of its own"
pick "$GLIM"
chains_reset
omc_control 69 "$DRAFT_OK"
omc_run aichat.select.local.model.helper.drafter
check "the link is stored"                  "drafter	ok	$DRAFT_OK" "$(links list "$GLIM")"
check "the facts name it"                   "$DRAFT_OK" "$(fact "$GLIM" drafter_file)"
check "  and count its size"                "$(/usr/bin/stat -f%z "$DRAFT_OK")" "$(fact "$GLIM" helper_bytes)"
check "  but do not read it as a part of the model" "model 0 0" \
    "$(fact "$GLIM" role) $(fact "$GLIM" mtp) $(fact "$GLIM" lazy_bytes)"
check "it is no --shard file"               "" "$(cad_model_call gguf_helper_files "$GLIM")"
check "the launch loads it as the drafter"  "--spec-type draft-dflash --spec-draft-model $DRAFT_OK --spec-draft-n-max 7" \
    "$(cad_model_call eval "gguf_drafter_args \"\$(gguf_drafter_file '$GLIM')\"" | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"
check "the relaunch without speculative decoding leaves it out" "" \
    "$(LAUNCH_SKIP_MTP=true cad_model_call gguf_drafter_file "$GLIM")"
# llama-server fits the model without the drafter, so the memory it leaves free includes it.
fit_target() { cad_call_lib aichat.server.library.sh eval "scan_engine_footprints() { echo '0 0'; }; compute_server_memory_args '$1'" 2>/dev/null | /usr/bin/sed -n 's/.*--fit-target \([0-9]*\).*/\1/p'; }
with_drafter="$(fit_target "$GLIM")"
links unset "$GLIM" drafter
without_drafter="$(fit_target "$GLIM")"
links set "$GLIM" drafter "$DRAFT_OK"
check "the memory left free grows by the drafter and 1 GiB for its context" "1024" \
    "$(( ${with_drafter:-0} - ${without_drafter:-0} ))"
# The benchmark loads no drafter, and asks for its memory arguments with LAUNCH_SKIP_MTP set.
bench_target="$(cad_call_lib aichat.server.library.sh eval "LAUNCH_SKIP_MTP=true; scan_engine_footprints() { echo '0 0'; }; compute_server_memory_args '$GLIM'" 2>/dev/null | /usr/bin/sed -n 's/.*--fit-target \([0-9]*\).*/\1/p')"
check "  but not for a launch without it, such as the benchmark's" "${without_drafter:-none}" "${bench_target:-empty}"
ui_reset
omc_drain_chain
check "Model Info names the drafter"        "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**DFlash drafter:** dflash-Glim")"
check "  says chats use it"                 "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "chats use it to generate faster")"
check "  and gives its path"                "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**Drafter path:** $DRAFT_OK")"
check "the Picker shows the link"           "$DRAFT_OK" "$(ui_value 69)"
"$PY" -I -B "$SANDBOX_TOOL" llama --engine-dir "$OMC_APP_BUNDLE_PATH/Contents/Support/Llama.cpp" \
    --model "$GLIM" --helper "$DRAFT_OK" --port 8123 --out "$PROFILE" 2>/dev/null
check "the engine's sandbox may read it"    "1" "$(/usr/bin/grep -c "literal \"$DRAFT_OK\"" "$PROFILE")"

section "a drafter made for another model is refused"
alerts_reset
alert_answers_reset
omc_dialog_answer choose_file "$DRAFT_VOCAB"
omc_run aichat.select.local.model.helper.choose.drafter
check "the alert says why"                  "1" "$(alerts_mention "it was made for another model")"
check "the link is unchanged"               "drafter	ok	$DRAFT_OK" "$(links list "$GLIM")"
omc_dialog_answer choose_file "$DRAFT_LONGER"
omc_run aichat.select.local.model.helper.choose.drafter
check "Choose... links one that fits"       "drafter	ok	$DRAFT_LONGER" "$(links list "$GLIM")"

section "the benchmark measures with the drafter, then without"
launches="$(bench_launches "$GLIM")"
check "two passes"                          "2" \
    "$(printf '%s\n' "$launches" | /usr/bin/grep -c '^launching:')"
# The memory policy sees the engines running on this Mac: with the GPU taken it picks the CPU
# fallback (--fit off), and then the drafter is left out, as a chat launch leaves it.
first_launch="$(printf '%s\n' "$launches" | /usr/bin/head -n 1)"
loads_drafter="$(cad_has "$first_launch" "--spec-type draft-dflash --spec-draft-model $DRAFT_LONGER --spec-draft-n-max 7")"
if [ "$(cad_has "$first_launch" "--fit off")" = "1" ]; then
    check "  the first, on the CPU fallback (the GPU is busy), leaves the drafter out" "0" "$loads_drafter"
else
    check "  the first loads the drafter"   "1" "$loads_drafter"
fi
check "  the second does not"               "0" \
    "$(cad_has "$(printf '%s\n' "$launches" | /usr/bin/sed -n 2p)" "--spec-draft-model")"
check "the pane names the drafter in what failed" "1" \
    "$(cad_has "$(ui_value "$LM_BENCH_TEXT_ID")" "With its DFlash drafter the benchmark failed")"

section "a model with its own MTP head keeps it: a drafter is neither offered nor loaded"
# The Glim model above with an MTP head in its last block. llama-server runs one kind of
# speculative decoding at a time, and the head wins (gguf_drafter_file).
GLIM_MTP="$MODELS/glimmtp/GlimMTP-Q4.gguf"
make_gguf "$GLIM_MTP" "@general.architecture=str:glim" "@glim.embedding_length=u32:16" \
    "@glim.block_count=u32:8" "@glim.nextn_predict_layers=u32:1" "$TOK" "$BOS" "$EOS" "$ADD_BOS" \
    "$VOCAB" "token_embd.weight:0" "blk.7.nextn.eh_proj.weight:512"
check "the model has its own MTP head"      "1" "$(fact "$GLIM_MTP" mtp)"
check "  and a drafter fits it"             "dflash-Glim.gguf " "$(fits drafter "$GLIM_MTP" -- "$DRAFT_OK")"
pick "$GLIM_MTP"
check "Model Info offers no drafter"        "0" "$(shown 68)"
check "  and says chats use MTP"            "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "Yes, chats use multi-token prediction")"
memory_unlinked="$(cad_model_call gguf_memory_bytes "$GLIM_MTP")"
fit_unlinked="$(fit_target "$GLIM_MTP")"
links set "$GLIM_MTP" drafter "$DRAFT_OK"
check "a linked drafter is not loaded"      "" "$(cad_model_call gguf_drafter_file "$GLIM_MTP")"
check "  the launch keeps the MTP head"     "--spec-type draft-mtp --spec-draft-n-max 2" \
    "$(cad_model_call gguf_mtp_args "$GLIM_MTP")"
check "  no memory is left free for it"     "${fit_unlinked:-none}" "$(fit_target "$GLIM_MTP")"
check "  nor counted in the model's size"   "${memory_unlinked:-none}" \
    "$(cad_model_call gguf_memory_bytes "$GLIM_MTP")"
pick "$GLIM_MTP"
check "Model Info shows the link"           "1" "$(shown 68)"
check "  as not used"                       "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "**DFlash drafter:** dflash-Glim (")"
check "  saying so"                         "1" "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" ", not used")"
check "  and why"                           "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "chats use that instead of the linked DFlash drafter")"
check "  while chats still use MTP"         "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "Yes, chats use multi-token prediction")"
/bin/mv "$DRAFT_OK" "$DRAFT_OK.away"
pick "$GLIM_MTP"
check "a missing drafter is shown as not used" "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "the linked file is missing, not used")"
check "  and not asked for again"           "0" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "Choose it again below")"
/bin/mv "$DRAFT_OK.away" "$DRAFT_OK"
links unset "$GLIM_MTP" drafter
/bin/rm -f "$GLIM_MTP"

section "deleting a linked drafter says the model loads without it"
ui_reset
alerts_reset
alert_answers_reset
alert_answer 1
omc_table_cell "$LM_TABLE_ID" 5 "$DRAFT_LONGER"
omc_run aichat.select.local.model.delete
check "the alert says so"                   "1" \
    "$(alerts_mention "Glim-Q4 uses dflash-longer.gguf to generate faster, and will load without it")"
check "  and Cancel keeps it"               "present" "$([ -e "$DRAFT_LONGER" ] && echo present || echo absent)"
alerts_reset
alert_answers_reset
alert_answer 0
omc_table_cell "$LM_TABLE_ID" 5 "$GLIM"
omc_run aichat.select.local.model.delete
check "deleting the model drops its drafter link" "" "$(links list "$GLIM")"

/bin/rm -rf "$MODELS" "$STORE"

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "no table clobbered by a bare value write" "" "$(ui_suspect_writes)"

omctest_end
