#!/bin/sh
# Tests/82-gguf-memory-size.test.sh - how much memory a GGUF model is counted as needing.
#
# Some architectures (Qwen4, Gemma 4, DeepSeek 4.1, Hunyuan v4 flash in llama.cpp b12977) carry
# a per-layer token lookup table that llama.cpp reads on demand from disk when it is over 4 GiB,
# so it is never in memory as a whole. Qwen4-35B-A3B UD-IQ2_XS is 22.8 GiB of files and 12.1 GiB
# in memory. Counting the files made the RAM warning, the launch memory policy and the charge
# for other running servers overstate such a model by the size of the table, which on a 32 GB
# Mac is the difference between fitting and not.
#
# The fixtures are real GGUF headers over sparse data (helpers/make_gguf.py), so a 5 GiB table
# costs a few blocks. Asked through model_memory_bytes, which the RAM warning uses, and
# model_bytes, which the picker shows and must not change.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

PY="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
MAKE="$OMCTEST_TESTS/helpers/make_gguf.py"
DIR="$OMCTEST_WORK/models"
/bin/mkdir -p "$DIR/split"
GIB=1073741824
MIB=1048576
TABLE=per_layer_token_embd.weight

# make_gguf <file> <data bytes> <name:offset>... - a fixture; -B keeps bytecode out of the tests tree.
make_gguf() { "$PY" -I -B "$MAKE" "$@"; }

# A 5 GiB table after 1 MiB of ordinary weights: the shape of Qwen4's, smaller.
make_gguf "$DIR/lazy.gguf" $(( 5 * GIB + MIB )) "token_embd.weight:0" "$TABLE:$MIB"
# The same table at 3 GiB, which llama.cpp loads like any other tensor.
make_gguf "$DIR/small-table.gguf" $(( 3 * GIB + MIB )) "token_embd.weight:0" "$TABLE:$MIB"
# A 5 GiB tensor of another name: loaded in full.
make_gguf "$DIR/big-other.gguf" $(( 5 * GIB + MIB )) "token_embd.weight:0" "blk.0.ffn_up_exps.weight:$MIB"
# A split model whose table is in part 2, as in the Qwen4 download.
make_gguf "$DIR/split/Fix-00001-of-00002.gguf" $(( 2 * MIB )) "token_embd.weight:0" "output.weight:$MIB"
make_gguf "$DIR/split/Fix-00002-of-00002.gguf" $(( 5 * GIB + MIB )) "blk.0.attn_q.weight:0" "$TABLE:$MIB"
# The table between two other tensors: sized up to the next one's offset, not the file end.
make_gguf "$DIR/middle.gguf" $(( 5 * GIB + 3 * MIB )) "token_embd.weight:0" "$TABLE:$MIB" \
    "output.weight:$(( 5 * GIB + MIB ))"
# Exactly 4 GiB, which llama.cpp loads ("<= 4 GiB" is not lazy), and one byte past it.
make_gguf "$DIR/at-4g.gguf" $(( 4 * GIB + MIB )) "token_embd.weight:0" "$TABLE:$MIB"
make_gguf "$DIR/past-4g.gguf" $(( 4 * GIB + MIB + 32 )) "token_embd.weight:0" "$TABLE:$MIB"
# Named .gguf but not one: sized by its files.
printf 'not a gguf file\n' > "$DIR/broken.gguf"

files() { cad_model_call model_bytes "$1"; }
memory() { cad_model_call model_memory_bytes "$1"; }
less_table() { echo $(( $(files "$1") - 5 * GIB )); }

section "a lookup table read on demand is not counted as memory"
check "the files are counted in full for the picker" "$(( 5 * GIB + MIB ))" \
    "$(( $(files "$DIR/lazy.gguf") / MIB * MIB ))"
check "  and memory leaves the 5 GiB table out"  "$(less_table "$DIR/lazy.gguf")" "$(memory "$DIR/lazy.gguf")"

section "only where llama.cpp reads it on demand"
check "a table of 4 GiB or less is loaded, so counted" "$(files "$DIR/small-table.gguf")" \
    "$(memory "$DIR/small-table.gguf")"
check "a large tensor of another name is counted"      "$(files "$DIR/big-other.gguf")" \
    "$(memory "$DIR/big-other.gguf")"
check "a file that is not GGUF is sized by its files"  "$(files "$DIR/broken.gguf")" \
    "$(memory "$DIR/broken.gguf")"
check "a table followed by another tensor ends where it starts" "$(less_table "$DIR/middle.gguf")" \
    "$(memory "$DIR/middle.gguf")"
check "a table of exactly 4 GiB is loaded, so counted" "$(files "$DIR/at-4g.gguf")" \
    "$(memory "$DIR/at-4g.gguf")"
check "  and one just past it is left out"             "$(( $(files "$DIR/past-4g.gguf") - 4 * GIB - 32 ))" \
    "$(memory "$DIR/past-4g.gguf")"

section "a split model is read in all its parts"
FIRST="$DIR/split/Fix-00001-of-00002.gguf"
check "the files are both parts"                 "$(( 3 * MIB + 5 * GIB ))" \
    "$(( $(files "$FIRST") / MIB * MIB ))"
check "  and the table in part 2 is left out"    "$(less_table "$FIRST")" "$(memory "$FIRST")"

section "the launch counts the same"
check "the memory policy and a running server's charge use it" "$(memory "$DIR/lazy.gguf")" \
    "$(cad_call_lib aichat.server.library.sh gguf_memory_bytes "$DIR/lazy.gguf")"

section "no bytecode is written into the application"
check "the reader leaves no __pycache__ beside it" "" \
    "$(/usr/bin/find "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts" -maxdepth 1 -name __pycache__)"

omctest_end
