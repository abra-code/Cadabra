#!/bin/sh
# Tests/99-hf-drafter.test.sh - a DFlash drafter offered, downloaded and linked with its model.
#
# A repository such as Muse Glimmer's publishes a DFlash drafter, a small model made for that
# one model, beside its quants. The download pane used to list it as one more quant, fetched
# only the file selected, and left the drafter unlinked. Now the pane labels it, offers it with
# each quant through a checkbox (checked when the two fit the GPU together), fetches it after the
# model's parts, and links it once its header confirms it was made for that model.
#
# The network is the fake from 99-hf-download.test.sh (helpers/fake_curl.sh), serving real GGUF
# headers made by helpers/make_gguf.py, so the link check reads what it would read for real.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

cad_import_ids aichat.hf.browse.download.sh DL_
QUANT_TABLE_ID=213     # aichat.hf.browse.model.selection.changed.sh: QUANT_TABLE_ID
QUANT_INFO_ID=214
TOGGLE_ID=215          # aichat.hf.browse.library.sh: HF_DRAFTER_TOGGLE_ID
NOTE_ID=217            # aichat.hf.browse.library.sh: HF_DRAFTER_NOTE_ID

FAKE_CURL_DIR="$OMCTEST_WORK/fakecurl"
/bin/mkdir -p "$FAKE_CURL_DIR"
omctest_setvar CADABRA_CURL "$OMCTEST_TESTS/helpers/fake_curl.sh"
omctest_setvar FAKE_CURL_DIR "$FAKE_CURL_DIR"
# The downloader's free-space floor, zeroed for the reason 99-hf-download.test.sh gives.
omctest_setvar CADABRA_DISK_HEADROOM_GB 0

WIN="$OMC_ACTIONUI_WINDOW_UUID"
HUB="$HOME/.cache/huggingface/hub"
STORE="$HOME/Library/Application Support/Cadabra/helper-links.json"
PY="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
MAKE="$OMCTEST_TESTS/helpers/make_gguf.py"
LINKS_TOOL="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/helper_links.py"
READER="$OMC_APP_BUNDLE_PATH/Contents/Support/gguf-info"
[ -x "$READER" ] || check "the bundled gguf-info is present (run update-cadabra.sh)" "present" "absent"

REPO="fixture-org/Glim-GGUF"
REPO_DIR="$HUB/models--fixture-org--Glim-GGUF/snapshots/main"
SMALL="Glim-Q4.gguf"
BIG="Glim-Q8.gguf"
DRAFT="dflash-Glim-Q4_K_M.gguf"

# The fixtures, as 85-helper-links.test.sh makes them: a model, the drafter made for it, and a
# drafter of another width that cannot serve it.
FIX="$OMCTEST_WORK/fixtures"
make_gguf() { _out="$1"; shift; /bin/mkdir -p "${_out%/*}"; "$PY" -I -B "$MAKE" "$_out" 1024 "$@"; }
TOK="@tokenizer.ggml.model=str:gpt2"
BOS="@tokenizer.ggml.bos_token_id=u32:1"
EOS="@tokenizer.ggml.eos_token_id=u32:2"
ADD_BOS="@tokenizer.ggml.add_bos_token=bool:true"
VOCAB="@tokenizer.ggml.tokens=strs:t0,t1,t2,t3,t4,t5,t6,t7,t8,t9"
make_gguf "$FIX/model.gguf" "@general.architecture=str:glim" "@glim.embedding_length=u32:16" \
    "@glim.block_count=u32:8" "$TOK" "$BOS" "$EOS" "$ADD_BOS" "$VOCAB" "token_embd.weight:0"
drafter() { _out="$1"; shift; make_gguf "$_out" "@general.architecture=str:dflash" \
    "@dflash.embedding_length=u32:16" "@dflash.target_layers=i32s:1,3,7" \
    "$TOK" "$BOS" "$EOS" "$ADD_BOS" "$VOCAB" "$@" "fc.weight:0" "blk.0.attn_q.weight:64"; }
drafter "$FIX/drafter.gguf"
drafter "$FIX/drafter-wide.gguf" "@dflash.embedding_length=u32:32"

# The listing's sizes decide the checkbox: the small quant fits this Mac's GPU budget with the
# drafter, the big one does not. Asked of the applet, so the test holds on any Mac.
BUDGET_MIB="$(cad_call_lib aichat.library.sh gguf_drafter_budget_mib)"
case "$BUDGET_MIB" in ''|*[!0-9]*) BUDGET_MIB=0 ;; esac
[ "$BUDGET_MIB" -gt 4096 ] || check "this Mac's GPU budget can be read" "more than 4096" "$BUDGET_MIB"
MIB=1048576
DRAFT_LISTED=$(( 1800 * MIB ))
SMALL_LISTED=$(( (BUDGET_MIB - 1800 - 2048 - 500) * MIB ))
BIG_LISTED=$(( BUDGET_MIB * MIB ))

fake_reset() {
    /bin/rm -f "$FAKE_CURL_DIR/size" "$FAKE_CURL_DIR/deliver" "$FAKE_CURL_DIR/exit" "$FAKE_CURL_DIR/log"
    /bin/rm -f "$FAKE_CURL_DIR"/f_*
    : > "$FAKE_CURL_DIR/log"
    /bin/cp "$FIX/model.gguf" "$FAKE_CURL_DIR/f_${SMALL}.body"
    /bin/cp "$FIX/model.gguf" "$FAKE_CURL_DIR/f_${BIG}.body"
    /bin/cp "$FIX/drafter.gguf" "$FAKE_CURL_DIR/f_${DRAFT}.body"
    printf '%s' "{\"id\": \"$REPO\", \"downloads\": 10, \"likes\": 1, \"siblings\": [
 {\"rfilename\": \"$DRAFT\", \"size\": $DRAFT_LISTED},
 {\"rfilename\": \"$SMALL\", \"size\": $SMALL_LISTED},
 {\"rfilename\": \"$BIG\", \"size\": $BIG_LISTED}]}" > "$FAKE_CURL_DIR/f_tree.body"
}
fake_calls() { /usr/bin/grep -c -e "$1" "$FAKE_CURL_DIR/log" 2>/dev/null | /usr/bin/tr -d ' '; }
size_of() { if [ -f "$1" ]; then /usr/bin/stat -f%z -L "$1"; else echo absent; fi; }
quant_row() { ui_rows "$QUANT_TABLE_ID" | /usr/bin/awk -F'\t' -v f="$1" '$3 == f { print; exit }'; }
linked() { "$PY" -I -B "$LINKS_TOOL" --store "$STORE" get "$1" 2>/dev/null | /usr/bin/awk -F'\t' '$1 == "drafter" { print $2 }'; }
unlink_all() { /bin/rm -f "$STORE"; }
open_repo() {
    omc_table_cell 202 3 "$REPO"
    omc_run aichat.hf.browse.model.selection.changed
}
select_quant() {
    omc_table_cell 213 3 "$1"
    omc_run aichat.hf.browse.quant.selection.changed
}
# download <file> <true|false> -> Download with the box as given (the window's own value).
download() {
    omc_table_cell 202 3 "$REPO"
    omc_table_cell 213 3 "$1"
    omc_control "$TOGGLE_ID" "$2"
    cad_pb_set "hf_model_format_${WIN}" gguf
    omc_run aichat.hf.browse.download
}

section "the drafter is listed as a drafter, after the models"
fake_reset
ui_reset
open_repo
check_status "the listing loaded" 0
check "its row says what it is" "DFlash drafter: $DRAFT" "$(quant_row "$DRAFT" | /usr/bin/cut -f1)"
check "  and comes after the models" "$DRAFT" "$(ui_rows "$QUANT_TABLE_ID" | /usr/bin/tail -n 1 | /usr/bin/cut -f3)"
check "the models are listed as before" "$SMALL" "$(quant_row "$SMALL" | /usr/bin/cut -f1)"
check "the box waits for a quant, disabled" "0" "$(ui_enabled "$TOGGLE_ID")"
check "  and says the repository has a drafter" "1" "$(cad_has "$(ui_value "$NOTE_ID")" "has a DFlash drafter")"

section "a quant that fits with the drafter gets the box checked"
select_quant "$SMALL"
check "the box is enabled"  "1" "$(ui_enabled "$TOGGLE_ID")"
check "  and checked"       "true" "$(ui_value "$TOGGLE_ID")"
check "  with what it adds" "1" "$(cad_has "$(ui_value "$NOTE_ID")" "adds 1.8 GB to the download")"

section "a quant too large with it gets the box unchecked, with the reason"
select_quant "$BIG"
check "the box is enabled"  "1"     "$(ui_enabled "$TOGGLE_ID")"
check "  and unchecked"     "false" "$(ui_value "$TOGGLE_ID")"
check "  because it would not fit the GPU" "1" "$(cad_has "$(ui_value "$NOTE_ID")" "part of it would run on the slower CPU")"

section "the drafter's own row offers no box, and explains itself"
select_quant "$DRAFT"
check "the box is disabled" "0" "$(ui_enabled "$TOGGLE_ID")"
check "  and unchecked"     "false" "$(ui_value "$TOGGLE_ID")"
check "Download stays possible, to link it by hand" "1" "$(ui_enabled "$DL_DOWNLOAD_BTN_ID")"
check "the pane says it is not a chat model" "1" "$(cad_has "$(ui_value "$QUANT_INFO_ID")" "not a chat model")"

section "a repository without a drafter says so"
fake_reset
printf '%s' "{\"id\": \"$REPO\", \"siblings\": [{\"rfilename\": \"$SMALL\", \"size\": $SMALL_LISTED}]}" \
    > "$FAKE_CURL_DIR/f_tree.body"
ui_reset
open_repo
select_quant "$SMALL"
check "the box is disabled" "0" "$(ui_enabled "$TOGGLE_ID")"
check "  with the reason"   "This repository has no DFlash drafter." "$(ui_value "$NOTE_ID")"

section "Download with the box checked fetches both and links the drafter"
fake_reset
/bin/rm -rf "$REPO_DIR"
unlink_all
ui_reset
open_repo
download "$SMALL" true
check_status "the handler succeeds" 0
check "the model arrived"   "$(size_of "$FIX/model.gguf")"   "$(size_of "$REPO_DIR/$SMALL")"
check "the drafter arrived" "$(size_of "$FIX/drafter.gguf")" "$(size_of "$REPO_DIR/$DRAFT")"
check "the drafter is linked to the model" "$REPO_DIR/$DRAFT" "$(linked "$REPO_DIR/$SMALL")"
check "the pane says so" "1" "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" "Its DFlash drafter is linked to it.")"
check "the drafter is known as a helper, not a model" "drafter" "$(cad_model_call gguf_helper_role "$REPO_DIR/$DRAFT")"

section "Download with the box unchecked fetches the model alone, as before"
fake_reset
/bin/rm -rf "$REPO_DIR"
unlink_all
ui_reset
open_repo
download "$SMALL" false
check_status "the handler succeeds" 0
check "the model arrived"         "$(size_of "$FIX/model.gguf")" "$(size_of "$REPO_DIR/$SMALL")"
check "the drafter was not fetched" "0" "$(fake_calls "$DRAFT")"
check "  nor linked"                "" "$(linked "$REPO_DIR/$SMALL")"

section "checking the box for a model already here fetches only the drafter"
fake_reset
download "$SMALL" true
check_status "the handler succeeds" 0
check "the model was not fetched again" "0" "$(fake_calls "-o .*$SMALL")"
check "the drafter was"                 "1" "$(fake_calls "-o .*$DRAFT")"
check "  and linked"                    "$REPO_DIR/$DRAFT" "$(linked "$REPO_DIR/$SMALL")"

section "a second quant links the drafter already here, without fetching it again"
fake_reset
download "$BIG" true
check_status "the handler succeeds" 0
check "the drafter was only probed" "0" "$(fake_calls "-o .*$DRAFT")"
check "it is linked to the second quant" "$REPO_DIR/$DRAFT" "$(linked "$REPO_DIR/$BIG")"
unlink_all
fake_reset
download "$SMALL" true
check "with both files here, the box still links it" "$REPO_DIR/$DRAFT" "$(linked "$REPO_DIR/$SMALL")"
check "  and the pane says both" "1" \
    "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" "Already downloaded. Its DFlash drafter is linked to it.")"

section "a drafter missing from Hugging Face stops the download before anything is fetched"
fake_reset
/bin/rm -rf "$REPO_DIR"
unlink_all
printf '22' > "$FAKE_CURL_DIR/f_${DRAFT}.exit"
ui_reset
open_repo
download "$SMALL" true
check "nothing was fetched"   "0" "$(fake_calls "-fsSL -o ")"
check "the model is not here" "absent" "$(size_of "$REPO_DIR/$SMALL")"
check "the pane says how to get the model alone" "1" \
    "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" "Uncheck the drafter box to download the model alone.")"

section "a drafter made for another model is downloaded but not linked"
fake_reset
/bin/rm -rf "$REPO_DIR"
unlink_all
/bin/cp "$FIX/drafter-wide.gguf" "$FAKE_CURL_DIR/f_${DRAFT}.body"
ui_reset
open_repo
download "$SMALL" true
check_status "the handler succeeds" 0
check "both files arrived" "present present" \
    "$([ -f "$REPO_DIR/$SMALL" ] && echo present) $([ -f "$REPO_DIR/$DRAFT" ] && echo present)"
check "nothing is linked" "" "$(linked "$REPO_DIR/$SMALL")"
check "the pane says why" "1" "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" "made for another model, so it was not linked")"
/bin/rm -rf "$REPO_DIR"
unlink_all

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "no table clobbered by a bare value write" "" "$(ui_suspect_writes)"

omctest_end
