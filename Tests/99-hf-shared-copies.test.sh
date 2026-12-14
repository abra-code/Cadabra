#!/bin/sh
# Tests/99-hf-shared-copies.test.sh - identical GGUF files stored once.
#
# Publishers repeat files across quantizations: in Unsloth's Qwen4-35B-A3B repository the same
# 11.5 GB lookup table is the second part of 15 split quants. Hugging Face publishes each file's
# SHA-256 checksum (as X-Linked-Etag on the size probe), so before fetching a part the downloader
# asks whether that file is already on this Mac, and clones it instead
# (aichat.model.sharing.library.sh). Every download with a published checksum is also checked
# against it.
#
# Each section asks what a user would see: what was fetched, what is on disk, what Model Info
# and Delete say.
#
# The network is the fake from 99-hf-download.test.sh (helpers/fake_curl.sh). Its synthetic body
# is the same stream for every file, cut to the declared size, so two parts of the same size have
# the same contents: exactly the shared lookup table.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

cad_import_ids aichat.hf.browse.download.sh DL_
cad_import_ids aichat.select.local.model.selection.changed.sh LM_

FAKE_CURL_DIR="$OMCTEST_WORK/fakecurl"
/bin/mkdir -p "$FAKE_CURL_DIR"
omctest_setvar CADABRA_CURL "$OMCTEST_TESTS/helpers/fake_curl.sh"
omctest_setvar FAKE_CURL_DIR "$FAKE_CURL_DIR"
# The downloader's free-space floor, zeroed for the reason 99-hf-download.test.sh gives.
omctest_setvar CADABRA_DISK_HEADROOM_GB 0

WIN="$OMC_ACTIONUI_WINDOW_UUID"
HUB="$HOME/.cache/huggingface/hub"
INDEX="$HOME/Library/Application Support/Cadabra/gguf-hashes.tsv"

REPO="fixture-org/Fixture-Shared-GGUF"
REPO_DIR="$HUB/models--fixture-org--Fixture-Shared-GGUF/snapshots/main"
A1="QA/Fixture-QA-00001-of-00002.gguf"
A2="QA/Fixture-QA-00002-of-00002.gguf"
B1="QB/Fixture-QB-00001-of-00002.gguf"
B2="QB/Fixture-QB-00002-of-00002.gguf"
SINGLE="Fixture-Q8_0.gguf"
# Part 1 differs between the quants; part 2 is the same 20 KB in both.
A1_SIZE=30720
B1_SIZE=31744
TABLE_SIZE=20480

# synthetic_sha <bytes> -> the checksum of the fake's synthetic body cut to <bytes>.
synthetic_sha() {
    /usr/bin/seq 1 200000 | /usr/bin/tr -d '\n' | /usr/bin/head -c "$1" \
        | /usr/bin/openssl dgst -sha256 -r | /usr/bin/awk '{ print $1 }'
}
A1_SHA="$(synthetic_sha "$A1_SIZE")"
B1_SHA="$(synthetic_sha "$B1_SIZE")"
TABLE_SHA="$(synthetic_sha "$TABLE_SIZE")"

fake_reset() {
    /bin/rm -f "$FAKE_CURL_DIR/size" "$FAKE_CURL_DIR/deliver" "$FAKE_CURL_DIR/exit" \
        "$FAKE_CURL_DIR/log"
    /bin/rm -f "$FAKE_CURL_DIR"/f_*
    : > "$FAKE_CURL_DIR/log"
}
# fake_file <repo path> <size> <sha256> - what the fake declares for one file.
fake_file() {
    printf '%s' "$2" > "$FAKE_CURL_DIR/f_${1##*/}.size"
    printf '%s' "$3" > "$FAKE_CURL_DIR/f_${1##*/}.sha256"
}
fake_quants() {
    fake_file "$A1" "$A1_SIZE" "$A1_SHA"
    fake_file "$A2" "$TABLE_SIZE" "$TABLE_SHA"
    fake_file "$B1" "$B1_SIZE" "$B1_SHA"
    fake_file "$B2" "$TABLE_SIZE" "$TABLE_SHA"
}
fake_calls() {
    /usr/bin/grep -c -e "$1" "$FAKE_CURL_DIR/log" 2>/dev/null | /usr/bin/tr -d ' '
}
size_of() {
    if [ ! -f "$1" ]; then
        echo absent
        return 0
    fi
    /usr/bin/stat -f%z -L "$1" 2>/dev/null
}
# run_download <repo path of the file or first part>
run_download() {
    omc_table_cell 202 3 "$REPO"
    omc_table_cell 213 3 "$1"
    cad_pb_set "hf_model_format_${WIN}" gguf
    omc_run aichat.hf.browse.download
}
# recorded <path> -> "<sha256> <shared>" from the checksum record, or nothing.
recorded() {
    [ -f "$INDEX" ] || return 0
    REC_PATH="$1" /usr/bin/awk -F'\t' '$5 == ENVIRON["REC_PATH"] { print $1 " " $4 }' "$INDEX"
}
same_bytes() {
    /usr/bin/cmp -s "$1" "$2"
    echo $?
}

section "a download is checked against the published checksum and recorded"
fake_reset
fake_quants
/bin/rm -rf "$REPO_DIR" "$INDEX"
ui_reset
run_download "$A1"
check_status "the first quant downloads" 0
check "both parts are at their names" "$A1_SIZE $TABLE_SIZE" \
    "$(size_of "$REPO_DIR/$A1") $(size_of "$REPO_DIR/$A2")"
check "part 1 is recorded with its checksum, not shared" "$A1_SHA 0" "$(recorded "$REPO_DIR/$A1")"
check "part 2 too"                                       "$TABLE_SHA 0" "$(recorded "$REPO_DIR/$A2")"

section "a part already on this Mac is cloned, not downloaded"
fake_reset
fake_quants
ui_reset
run_download "$B1"
check_status "the second quant downloads" 0
check "its part 1 was fetched"                 "1" "$(fake_calls "-o .*${B1##*/}")"
check "its part 2 was not"                     "0" "$(fake_calls "-o .*${B2##*/}")"
check "part 2 is at its name, whole"           "$TABLE_SIZE" "$(size_of "$REPO_DIR/$B2")"
check "  with the same bytes as the other quant's" "0" "$(same_bytes "$REPO_DIR/$A2" "$REPO_DIR/$B2")"
check "  and no staging file left"             "absent" "$(size_of "$REPO_DIR/$B2.part")"
check "both copies are recorded as shared" "$TABLE_SHA 1|$TABLE_SHA 1" \
    "$(recorded "$REPO_DIR/$A2")|$(recorded "$REPO_DIR/$B2")"
check "the picker would list the new model"    "gguf" "$(cad_model_call model_engine "$REPO_DIR/$B1")"

section "Model Info says what is stored once"
ui_reset
omc_table_cell "$LM_TABLE_ID" 5 "$REPO_DIR/$B1"
omc_run aichat.select.local.model.selection.changed
check "the info pane names the shared file" "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "stored once with Fixture-QA")"

section "Delete says how much it frees, and the other model keeps its file"
ui_reset
alerts_reset
alert_answers_reset
alert_answer 0
omc_table_cell "$LM_TABLE_ID" 5 "$REPO_DIR/$B1"
omc_run aichat.select.local.model.delete
check "the alert says only part 1's bytes come back" "1" "$(alerts_mention "Deleting frees 31 KB, not 51 KB")"
check "  and names what is shared"                   "1" "$(alerts_mention "stored once with Fixture-QA")"
check "the deleted model's files are gone" "absent absent" \
    "$(size_of "$REPO_DIR/$B1") $(size_of "$REPO_DIR/$B2")"
check "the other model's part 2 is whole"   "$TABLE_SIZE" "$(size_of "$REPO_DIR/$A2")"
check "the record forgets the deleted files" "" "$(recorded "$REPO_DIR/$B2")"
check "  and keeps the other model's"        "$TABLE_SHA 1" "$(recorded "$REPO_DIR/$A2")"

section "a file the record does not know is found by its size, and checked"
/bin/rm -f "$INDEX"
fake_reset
fake_quants
ui_reset
run_download "$B1"
check_status "the second quant downloads again" 0
check "part 2 was not fetched"                "0" "$(fake_calls "-o .*${B2##*/}")"
check "  it is the other quant's bytes"       "0" "$(same_bytes "$REPO_DIR/$A2" "$REPO_DIR/$B2")"
check "the file it was found in is recorded"  "$TABLE_SHA 1" "$(recorded "$REPO_DIR/$A2")"

section "a file whose contents changed since it was recorded is not used"
/bin/rm -rf "$REPO_DIR/QB"
# Same size, different bytes: only the checksum can tell.
/usr/bin/head -c "$TABLE_SIZE" /dev/zero > "$REPO_DIR/$A2"
fake_reset
fake_quants
ui_reset
run_download "$B1"
check_status "the second quant downloads" 0
check "part 2 was fetched this time"          "1" "$(fake_calls "-o .*${B2##*/}")"
check "  and has the published contents"     "$TABLE_SHA 0" "$(recorded "$REPO_DIR/$B2")"
check "the changed file is recorded as it is now" "1" \
    "$(recorded "$REPO_DIR/$A2" | /usr/bin/grep -c -v "^$TABLE_SHA ")"

section "a file whose name holds a tab is never offered as the source"
# Its tab would split the downloader's plan line. Same size and bytes as the table, so only the
# name keeps it out.
/bin/rm -rf "$REPO_DIR/QB" "$INDEX"
/bin/rm -f "$REPO_DIR/$A2"
TABBED="$REPO_DIR/QA/Tab$(printf '\t')Name.gguf"
/usr/bin/seq 1 200000 | /usr/bin/tr -d '\n' | /usr/bin/head -c "$TABLE_SIZE" > "$TABBED"
fake_reset
fake_quants
ui_reset
run_download "$B1"
check_status "the second quant downloads" 0
check "part 2 was fetched, not cloned from the tabbed file" "1" "$(fake_calls "-o .*${B2##*/}")"
check "  and is at its own name"               "$TABLE_SIZE" "$(size_of "$REPO_DIR/$B2")"
/bin/rm -f "$TABBED"

section "a download that does not match the published checksum is refused"
fake_reset
# Declared with the checksum of different bytes.
fake_file "$SINGLE" 120 "$TABLE_SHA"
ui_reset
run_download "$SINGLE"
check "nothing is at the model's name"         "absent" "$(size_of "$REPO_DIR/$SINGLE")"
check "  and the wrong bytes are not kept"     "absent" "$(size_of "$REPO_DIR/$SINGLE.part")"
check "the pane says why" "1" \
    "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" 'did not match the checksum Hugging Face published')"
check "  and does not offer a resume of bytes it dropped" "1" \
    "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" 'start this file over')"
check "nothing was recorded"                   "" "$(recorded "$REPO_DIR/$SINGLE")"

fake_reset
fake_file "$SINGLE" 120 "$(synthetic_sha 120)"
ui_reset
run_download "$SINGLE"
check_status "with the right checksum it downloads" 0
check "the file is at its name"                "120" "$(size_of "$REPO_DIR/$SINGLE")"

section "a download with no published checksum still works"
/bin/rm -rf "$REPO_DIR"
fake_reset
printf '%s' 90 > "$FAKE_CURL_DIR/f_${SINGLE}.size"
ui_reset
run_download "$SINGLE"
check_status "it downloads" 0
check "the file is at its name"                "90" "$(size_of "$REPO_DIR/$SINGLE")"
# The earlier line for this name stays until a delete prunes it, and is ignored: the file no
# longer has the size and time it was recorded with.
check "and no checksum is vouched for it"      "" "$(cad_model_call gguf_hash_recorded "$REPO_DIR/$SINGLE")"

/bin/rm -rf "$HUB" "$INDEX"

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "no table clobbered by a bare value write" "" "$(ui_suspect_writes)"

omctest_end
