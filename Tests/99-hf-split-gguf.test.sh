#!/bin/sh
# Tests/99-hf-split-gguf.test.sh - models published as several GGUF files.
#
# A model too large for one file comes in parts named "<stem>-00001-of-00002.gguf" and so on.
# llama-server is given the first part and opens the others from the same folder, so to Cadabra
# a split model is its first part, with the other parts going wherever it goes. Before this file
# existed the download pane listed the first part with only its own size, fetched only that
# file, and the picker then listed it as a model that could not load, with part 2 as a second
# "model" beside it.
#
# Each section asks what a user would see: the row in the download pane, what lands on disk,
# what the picker offers, and what Delete removes. Model facts are asked through the applet's
# own model_engine, model_bytes and model_any_installed, since those are what the picker, the
# RAM check and the first-run check ask.
#
# The network is the fake from 99-hf-download.test.sh (helpers/fake_curl.sh).
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

cad_import_ids aichat.hf.browse.download.sh DL_
cad_import_ids aichat.select.local.model.selection.changed.sh LM_
QUANT_TABLE_ID=213   # aichat.hf.browse.model.selection.changed.sh: QUANT_TABLE_ID

FAKE_CURL_DIR="$OMCTEST_WORK/fakecurl"
/bin/mkdir -p "$FAKE_CURL_DIR"
omctest_setvar CADABRA_CURL "$OMCTEST_TESTS/helpers/fake_curl.sh"
omctest_setvar FAKE_CURL_DIR "$FAKE_CURL_DIR"
# The downloader's free-space floor, zeroed for the reason 99-hf-download.test.sh gives.
omctest_setvar CADABRA_DISK_HEADROOM_GB 0

WIN="$OMC_ACTIONUI_WINDOW_UUID"
HUB="$HOME/.cache/huggingface/hub"
MODELS="$HOME/Library/Application Support/Cadabra/Models"

REPO="fixture-org/Fixture-Split-GGUF"
REPO_DIR="$HUB/models--fixture-org--Fixture-Split-GGUF/snapshots/main"
PART1="Q2/Fixture-Q2-00001-of-00002.gguf"
PART2="Q2/Fixture-Q2-00002-of-00002.gguf"
PART1_SIZE=300
PART2_SIZE=200

fake_reset() {
    /bin/rm -f "$FAKE_CURL_DIR/size" "$FAKE_CURL_DIR/deliver" "$FAKE_CURL_DIR/exit" \
        "$FAKE_CURL_DIR/log"
    /bin/rm -f "$FAKE_CURL_DIR"/f_*
    : > "$FAKE_CURL_DIR/log"
}
# The sizes the fake declares for the two parts. Per file, keyed by the URL's last component.
fake_parts() {
    printf '%s' "$PART1_SIZE" > "$FAKE_CURL_DIR/f_${PART1##*/}.size"
    printf '%s' "$PART2_SIZE" > "$FAKE_CURL_DIR/f_${PART2##*/}.size"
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
run_split_download() {
    omc_table_cell 202 3 "$REPO"
    omc_table_cell 213 3 "$PART1"
    cad_pb_set "hf_model_format_${WIN}" gguf
    omc_run aichat.hf.browse.download
}
# quant_row <file> -> the download pane's row whose hidden column 3 is <file>.
quant_row() {
    ui_rows "$QUANT_TABLE_ID" | /usr/bin/awk -F'\t' -v f="$1" '$3 == f { print; exit }'
}

section "the download pane lists a split model once, with the size of all its parts"
# The repository listing, as the Hugging Face model API gives it. Sizes are large enough to show
# in the pane's GB column: part 1 alone is 1.5 GB, the model is 2.5 GB. The "Broken" model lacks
# its second part, and mmproj is a vision projector, never a model.
fake_reset
printf '%s' '{"id": "fixture-org/Fixture-Split-GGUF", "downloads": 10, "likes": 1, "siblings": [
 {"rfilename": "Fixture-Q8_0.gguf", "size": 1073741824},
 {"rfilename": "Q2/Fixture-Q2-00001-of-00002.gguf", "size": 1610612736},
 {"rfilename": "Q2/Fixture-Q2-00002-of-00002.gguf", "size": 1073741824},
 {"rfilename": "Broken/Fixture-B-00001-of-00003.gguf", "size": 1073741824},
 {"rfilename": "Broken/Fixture-B-00003-of-00003.gguf", "size": 1073741824},
 {"rfilename": "mmproj-F16.gguf", "size": 1073741824}]}' > "$FAKE_CURL_DIR/f_tree.body"
ui_reset
omc_table_cell 202 3 "$REPO"
omc_run aichat.hf.browse.model.selection.changed
check_status "the listing loaded" 0
check "the split model has one row, named without the part numbers" \
    "Q2/Fixture-Q2 (2 parts)" "$(quant_row "$PART1" | /usr/bin/cut -f1)"
check "  sized as both parts together"         "2.5 GB" "$(quant_row "$PART1" | /usr/bin/cut -f2)"
check "  and part 2 has no row of its own"     ""       "$(quant_row "$PART2")"
check "a model in one file is listed as before" \
    "Fixture-Q8_0.gguf	1.0 GB" "$(quant_row "Fixture-Q8_0.gguf" | /usr/bin/cut -f1,2)"
check "a repository missing a part says so in the row" \
    "Broken/Fixture-B (3 parts, 1 missing from the repository)" \
    "$(quant_row "Broken/Fixture-B-00001-of-00003.gguf" | /usr/bin/cut -f1)"
check "the projector is still left out"        ""       "$(quant_row "mmproj-F16.gguf")"

section "downloading a split model fetches every part, under its own name"
fake_reset
fake_parts
/bin/rm -rf "$REPO_DIR"
ui_reset
run_split_download
check_status "the handler succeeds" 0
check "both parts are at their real names" "$PART1_SIZE $PART2_SIZE" \
    "$(size_of "$REPO_DIR/$PART1") $(size_of "$REPO_DIR/$PART2")"
check "no staging file survives" "absent absent" \
    "$(size_of "$REPO_DIR/$PART1.part") $(size_of "$REPO_DIR/$PART2.part")"
check "the picker would list it"         "gguf" "$(cad_model_call model_engine "$REPO_DIR/$PART1")"
check "  sized as both parts"            "500"  "$(cad_model_call model_bytes "$REPO_DIR/$PART1")"
check "  and the first-run check finds a model" "0" "$(cad_model_call model_any_installed; echo $?)"
check "part 2 is not a model of its own" ""     "$(cad_model_call model_engine "$REPO_DIR/$PART2")"
check "each part was probed and fetched once" "2 2" \
    "$(fake_calls '-fsSIL') $(fake_calls '-fsSL -o ')"

section "a split model whose last part dies halfway is not offered, and resumes there"
fake_reset
fake_parts
/bin/rm -rf "$REPO_DIR"
printf '50' > "$FAKE_CURL_DIR/f_${PART2##*/}.deliver"
printf '18' > "$FAKE_CURL_DIR/f_${PART2##*/}.exit"
ui_reset
run_split_download
check "part 1 arrived whole"                   "$PART1_SIZE" "$(size_of "$REPO_DIR/$PART1")"
check "part 2 is only staged"                  "absent"      "$(size_of "$REPO_DIR/$PART2")"
check "  and what arrived of it is kept"       "50"          "$(size_of "$REPO_DIR/$PART2.part")"
# The point of the whole section: part 1 sits at its real name, and it is not a model yet.
check "the picker sees no model there"         ""   "$(cad_model_call model_engine "$REPO_DIR/$PART1")"
check "and the first-run check sees none"      "1"  "$(cad_model_call model_any_installed; echo $?)"
check "the pane names the part that failed"    "1" \
    "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" 'part 2 of 2')"

fake_reset
fake_parts
ui_reset
run_split_download
check_status "Download again succeeds" 0
check "part 1 was not fetched again"           "0" "$(fake_calls "-o .*${PART1##*/}")"
check "part 2 was resumed, not restarted"      "1" "$(fake_calls "-C - -o .*${PART2##*/}")"
check "both parts are whole now" "$PART1_SIZE $PART2_SIZE" \
    "$(size_of "$REPO_DIR/$PART1") $(size_of "$REPO_DIR/$PART2")"
check "and the picker lists it"                "gguf" "$(cad_model_call model_engine "$REPO_DIR/$PART1")"

section "a split model the repository lacks a part of is refused before anything is fetched"
# Otherwise the parts that do exist would land on disk for a model that can never load, where
# the picker does not list them and Delete cannot reach them.
fake_reset
fake_parts
/bin/rm -rf "$REPO_DIR"
printf '22' > "$FAKE_CURL_DIR/f_${PART2##*/}.exit"
ui_reset
run_split_download
check "nothing was transferred"                "0" "$(fake_calls '-fsSL -o ')"
check "  and nothing landed on disk"           "absent" "$(size_of "$REPO_DIR/$PART1")"
check "the pane names the missing part"        "1" \
    "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" 'Part 2 of 2')"

/bin/rm -rf "$REPO_DIR"
fake_reset
fake_parts
ui_reset
run_split_download
check_status "with the part back, it downloads" 0

section "a split model already here is not downloaded again"
fake_reset
fake_parts
ui_reset
run_split_download
check "the pane says it is already downloaded" "1" \
    "$(cad_has "$(ui_value "$DL_INFO_TEXT_ID")" 'Already downloaded')"
check "  and nothing was transferred"          "0" "$(fake_calls '-fsSL -o ')"

# The model facts and picker sections below count what is installed; this one is not theirs.
/bin/rm -rf "$HUB"

section "what is a model: the first part, and only with every part beside it"
/bin/mkdir -p "$MODELS/split"
SPLIT1="$MODELS/split/Split-Q4-00001-of-00002.gguf"
SPLIT2="$MODELS/split/Split-Q4-00002-of-00002.gguf"
/usr/bin/head -c 1000 /dev/zero > "$SPLIT1"
check "a first part alone is not a model"           "" "$(cad_model_call model_engine "$SPLIT1")"
check "  and does not count as installed"           "1" "$(cad_model_call model_any_installed; echo $?)"
check "  and the alert says what is missing"        "1" \
    "$(cad_has "$(cad_model_call gguf_split_problem "$SPLIT1")" 'Split-Q4-00002-of-00002.gguf')"
/usr/bin/head -c 500 /dev/zero > "$SPLIT2"
check "with every part there it is"                 "gguf" "$(cad_model_call model_engine "$SPLIT1")"
check "  measured as all its parts"                 "1500" "$(cad_model_call model_bytes "$SPLIT1")"
check "  and counts as installed"                   "0" "$(cad_model_call model_any_installed; echo $?)"
check "a later part is never a model of its own"    "" "$(cad_model_call model_engine "$SPLIT2")"
check "  and the alert points at the first part"    "1" \
    "$(cad_has "$(cad_model_call gguf_split_problem "$SPLIT2")" 'Open the first part, "Split-Q4-00001-of-00002.gguf"')"
# Leading zeros are a file-name convention, not part of the number a person reads.
check "the part count reads without leading zeros"  "2" "$(cad_model_call gguf_split_count "$SPLIT1")"
/bin/rm -f "$SPLIT1"
check "a lone later part does not count as installed" "1" "$(cad_model_call model_any_installed; echo $?)"
/usr/bin/head -c 1000 /dev/zero > "$SPLIT1"

section "the picker lists a split model once, by its first part"
/usr/bin/head -c 2048 /dev/zero > "$MODELS/Single-Q4_K_M.gguf"
ui_reset
omc_run aichat.select.local.model.init
check_status "init ran" 0
picker_paths="$(ui_rows "$LM_TABLE_ID" | /usr/bin/cut -f5)"
check "the first part is listed"     "1" "$(printf '%s\n' "$picker_paths" | /usr/bin/grep -c -x -F "$SPLIT1")"
check "part 2 is not"                "0" "$(printf '%s\n' "$picker_paths" | /usr/bin/grep -c -x -F "$SPLIT2")"
check "a model in one file still is" "1" \
    "$(printf '%s\n' "$picker_paths" | /usr/bin/grep -c -x -F "$MODELS/Single-Q4_K_M.gguf")"

ui_reset
omc_table_cell "$LM_TABLE_ID" 5 "$SPLIT1"
omc_run aichat.select.local.model.selection.changed
check "the info pane says how many files the size covers" "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" 'in 2 files')"

section "Delete removes every part"
# A folder holding only the model's parts: offered, and removed, as a folder.
ui_reset
alerts_reset
alert_answers_reset
alert_answer 0
omc_table_cell "$LM_TABLE_ID" 5 "$SPLIT1"
omc_run aichat.select.local.model.delete
check "the user was asked about both files" "1" "$(alerts_mention "model's 2 files")"
check "the folder is gone"                  "absent" \
    "$([ -d "$MODELS/split" ] && echo present || echo absent)"

# Beside other files: the parts go, the rest stays.
/usr/bin/head -c 1000 /dev/zero > "$MODELS/Other-00001-of-00002.gguf"
/usr/bin/head -c 500 /dev/zero > "$MODELS/Other-00002-of-00002.gguf"
ui_reset
alerts_reset
alert_answers_reset
alert_answer 0
omc_table_cell "$LM_TABLE_ID" 5 "$MODELS/Other-00001-of-00002.gguf"
omc_run aichat.select.local.model.delete
check "both parts are gone" "absent absent" \
    "$(size_of "$MODELS/Other-00001-of-00002.gguf") $(size_of "$MODELS/Other-00002-of-00002.gguf")"
check "the model beside them stays"        "2048" "$(size_of "$MODELS/Single-Q4_K_M.gguf")"

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "no table clobbered by a bare value write" "" "$(ui_suspect_writes)"

omctest_end
