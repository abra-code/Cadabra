#!/bin/sh
# Tests/91-identical-files.test.sh - Find Identical Files, under the model picker's list.
#
# A model downloaded before Cadabra cloned repeated files, or by another app, holds its own copy
# of a file another model also has. The button checks the model files whose size another file
# shares, announces the identical ones, and on request stores them once as APFS clones
# (aichat.select.local.model.identical.sh). Whether two files share storage is read from the
# disk (their clone id), not from Cadabra's record, so these checks ask the disk too.
#
# Each section asks what a user would see: the alert, what is on disk after, and what Model Info
# and Delete say.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

cad_import_ids aichat.select.local.model.selection.changed.sh LM_

MODELS="$HOME/Library/Application Support/Cadabra/Models"
INDEX="$HOME/Library/Application Support/Cadabra/gguf-hashes.tsv"
Q1="$MODELS/q1/Fixture-Q1.gguf"
Q2="$MODELS/q2/Fixture-Q2.gguf"
Q3="$MODELS/q3/Fixture-Q3.gguf"
SIZE=307200

# clone_id <path> -> the file's clone id, read from the disk.
clone_id() {
    cad_model_call gguf_clone_identity "$1" | /usr/bin/awk '{ print $1 }'
}
same_clone() {
    if [ -n "$(clone_id "$1")" ] && [ "$(clone_id "$1")" = "$(clone_id "$2")" ]; then
        echo yes
    else
        echo no
    fi
}
same_bytes() {
    /usr/bin/cmp -s "$1" "$2"
    echo $?
}
run_identical() {
    ui_reset
    alerts_reset
    alert_answers_reset
    alert_answer "$@"
    omc_run aichat.select.local.model.identical
}

/bin/mkdir -p "$MODELS/q1" "$MODELS/q2" "$MODELS/q3"
/usr/bin/head -c "$SIZE" /dev/urandom > "$Q1"
# A plain copy, which shares nothing: what a second download of the same file leaves.
/bin/cp "$Q1" "$Q2"
# The same size and different bytes: only a checksum tells it apart.
/usr/bin/head -c "$SIZE" /dev/urandom > "$Q3"

section "a copy is found, announced, and stored once on request"
check "before: the copies share nothing on disk" "no" "$(same_clone "$Q1" "$Q2")"
run_identical 0 0
check_status "the check ran" 0
check "the alert names both copies"            "1" "$(alerts_mention "Fixture-Q1")"
check "  and the other"                        "1" "$(alerts_mention "Fixture-Q2")"
check "  and not the file of the same size"    "0" "$(alerts_mention "Fixture-Q3")"
check "  and says what storing them once frees" "1" "$(alerts_mention "Store them once to free 300 KB")"
check "the result says what was freed"         "1" "$(alerts_mention "Freed 300 KB")"
check "after: the copies share storage"        "yes" "$(same_clone "$Q1" "$Q2")"
check "  and still hold the same bytes"        "0" "$(same_bytes "$Q1" "$Q2")"
check "the different file is untouched"        "no" "$(same_clone "$Q1" "$Q3")"
check "no staging file is left"                "absent" \
    "$([ -e "$Q1.cadabra-share" ] || [ -e "$Q2.cadabra-share" ] && echo present || echo absent)"
check "the progress row is hidden again"       "0" "$(ui_visible 25)"
check "  and the button enabled again"         "1" "$(ui_enabled 26)"

section "Model Info and Delete read the sharing from the disk"
ui_reset
omc_table_cell "$LM_TABLE_ID" 5 "$Q2"
omc_run aichat.select.local.model.selection.changed
check "Model Info names the other model" "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "stored once with Fixture-Q1")"
/bin/rm -f "$INDEX"
ui_reset
omc_table_cell "$LM_TABLE_ID" 5 "$Q2"
omc_run aichat.select.local.model.selection.changed
check "with the record lost, it still knows the storage is shared" "1" \
    "$(cad_has "$(ui_value "$LM_INFO_TEXT_ID")" "stored once with another file")"

section "a second check finds nothing more to do"
run_identical 0
check "the alert says so" "1" "$(alerts_mention "No model files are identical copies of one another")"
check "  and nothing was proposed" "0" "$(alerts_mention "Store them once")"

section "Not Now changes nothing, and remembers what it checked"
# The record holds real paths (a temporary $HOME is often under /var, a link to /private/var).
Q4="$MODELS/q4/Fixture-Q4.gguf"
/bin/mkdir -p "$MODELS/q4"
/bin/cp "$Q3" "$Q4"
run_identical 1
check "the copy was proposed"                 "1" "$(alerts_mention "Fixture-Q4")"
check "  and left as it was"                  "no" "$(same_clone "$Q3" "$Q4")"
check "both are recorded with their checksum" "2" \
    "$(/usr/bin/awk -F'\t' -v a="$(/bin/realpath "$Q3")" -v b="$(/bin/realpath "$Q4")" \
        '$5 == a || $5 == b' "$INDEX" | /usr/bin/awk 'END { print NR }')"

section "a file reached through a link is replaced where its bytes are"
# The huggingface_hub layout: the model's name is a link to a file in the blobs folder. Replacing
# the link would leave that file, and its space, behind.
BLOBS="$HOME/blobs-fixture"
/bin/mkdir -p "$BLOBS" "$MODELS/linked"
/bin/cp "$Q1" "$BLOBS/0123abcd"
/bin/ln -s "$BLOBS/0123abcd" "$MODELS/linked/Fixture-L.gguf"
/bin/rm -rf "$MODELS/q4"
run_identical 0 0
check "the link is still a link"              "yes" \
    "$([ -L "$MODELS/linked/Fixture-L.gguf" ] && echo yes || echo no)"
check "the file it points to shares storage"  "yes" "$(same_clone "$Q1" "$BLOBS/0123abcd")"
check "  with the same bytes"                 "0" "$(same_bytes "$Q1" "$BLOBS/0123abcd")"

section "copies that share storage among themselves are all replaced; hard links are left alone"
/bin/rm -rf "$MODELS" "$BLOBS" "$INDEX"
/bin/mkdir -p "$MODELS/s1" "$MODELS/s2" "$MODELS/s3" "$MODELS/d" "$MODELS/t1" "$MODELS/t2" \
    "$MODELS/h1" "$MODELS/h2"
S1="$MODELS/s1/Fixture-S1.gguf"
/usr/bin/head -c "$SIZE" /dev/urandom > "$S1"
# The source: three files sharing one storage, so it is the one kept.
/bin/cp -c "$S1" "$MODELS/s2/Fixture-S2.gguf"
/bin/cp -c "$S1" "$MODELS/s3/Fixture-S3.gguf"
# A plain copy.
D="$MODELS/d/Fixture-D.gguf"
/bin/cp "$S1" "$D"
# A second plain copy, cloned once: two files on one storage, both replaced to free it.
T1="$MODELS/t1/Fixture-T1.gguf"
T2="$MODELS/t2/Fixture-T2.gguf"
/bin/cp "$S1" "$T1"
/bin/cp -c "$T1" "$T2"
# One file under two names: replacing a name would end the link and free nothing.
H1="$MODELS/h1/Fixture-H1.gguf"
H2="$MODELS/h2/Fixture-H2.gguf"
/bin/cp "$S1" "$H1"
/bin/ln "$H1" "$H2"
run_identical 0 0
check "the alert names the plain copy"         "1" "$(alerts_mention "Fixture-D")"
check "  and both clones of the other copy"    "1" "$(alerts_mention "Fixture-T2")"
check "  and not the hard-linked names"        "0" "$(alerts_mention "Fixture-H")"
check "  and counts each storage once"         "1" "$(alerts_mention "Store them once to free 600 KB")"
check "the result says what was freed"         "1" "$(alerts_mention "Freed 600 KB")"
check "the plain copy shares the source's storage" "yes" "$(same_clone "$S1" "$D")"
check "  and so do both clones of the other"   "yes" "$(same_clone "$S1" "$T1")"
check "  both of them"                         "yes" "$(same_clone "$S1" "$T2")"
check "  with the same bytes"                  "0" "$(same_bytes "$S1" "$T2")"
check "the hard-linked names are still one file" "yes" \
    "$([ "$(/usr/bin/stat -f '%i' "$H1")" = "$(/usr/bin/stat -f '%i' "$H2")" ] && echo yes || echo no)"
check "  and were not replaced"                "no" "$(same_clone "$S1" "$H1")"

section "Stop with no check running does nothing"
ui_reset
omc_run aichat.select.local.model.identical.stop
check_status "the handler succeeds" 0

/bin/rm -rf "$MODELS" "$BLOBS" "$INDEX"

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "no table clobbered by a bare value write" "" "$(ui_suspect_writes)"

omctest_end
