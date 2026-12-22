#!/bin/sh
# Tests/83-gguf-info.test.sh - what Cadabra reads from a GGUF model's header (gguf-info).
#
# Three helpers ask it: model_supports_tools (the tools badge and checkbox), gguf_memory_bytes
# (82-gguf-memory-size covers that one) and gguf_mtp_args, which turns on multi-token prediction
# (MTP) at launch. MTP is the one where a wrong yes costs most: llama-server exits when asked for
# MTP on a model without the head, so both the layer count and the tensors must be there.
#
# The fixtures are real GGUF headers over a little data (helpers/make_gguf.py).
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

PY="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
MAKE="$OMCTEST_TESTS/helpers/make_gguf.py"
# The bundle's GGUF header reader (Tools/gguf-info, deployed by update-cadabra.sh). Every check
# below asks it, so a missing one is said once here, not as a hundred wrong answers.
READER="$OMC_APP_BUNDLE_PATH/Contents/Support/gguf-info"
[ -x "$READER" ] || check "the bundled gguf-info is present (run update-cadabra.sh)" "present" "absent"
DIR="$OMCTEST_WORK/gguf-info"
/bin/mkdir -p "$DIR/split"
MTP_ARGS="--spec-type draft-mtp --spec-draft-n-max 2"
ARCH="@general.architecture=str:qwen4exp"
# A vocabulary before the keys that matter, as in a real model: the reader has to walk it.
VOCAB="@tokenizer.ggml.tokens=strs:a,bb,ccc"

# make_gguf <file> <spec>... - a fixture with 1 KiB of data; -B keeps bytecode out of the tests tree.
make_gguf() { _out="$1"; shift; "$PY" -I -B "$MAKE" "$_out" 1024 "$@"; }

make_gguf "$DIR/mtp.gguf" "$ARCH" "$VOCAB" "@qwen4exp.nextn_predict_layers=u32:1" \
    "@qwen4exp.context_length=u32:262144" "token_embd.weight:0" "blk.40.nextn.eh_proj.weight:512"
make_gguf "$DIR/count-only.gguf" "$ARCH" "@qwen4exp.nextn_predict_layers=u32:1" "token_embd.weight:0"
make_gguf "$DIR/tensors-only.gguf" "$ARCH" "token_embd.weight:0" "blk.40.nextn.eh_proj.weight:512"
make_gguf "$DIR/count-zero.gguf" "$ARCH" "@qwen4exp.nextn_predict_layers=u32:0" \
    "blk.40.nextn.eh_proj.weight:512"
make_gguf "$DIR/count-negative.gguf" "$ARCH" "@qwen4exp.nextn_predict_layers=i32:-1" \
    "blk.40.nextn.eh_proj.weight:512"
make_gguf "$DIR/count-float.gguf" "$ARCH" "@qwen4exp.nextn_predict_layers=f32:1" \
    "blk.40.nextn.eh_proj.weight:512"
make_gguf "$DIR/count-bool.gguf" "$ARCH" "@qwen4exp.nextn_predict_layers=bool:true" \
    "blk.40.nextn.eh_proj.weight:512"
make_gguf "$DIR/tensor-elsewhere.gguf" "$ARCH" "@qwen4exp.nextn_predict_layers=u32:1" \
    "nextn.eh_proj.weight:0" "blk.40.attn_q.weight:512"
# Split: the count in part 1, the tensor in part 2, as a converter that writes the metadata first may.
make_gguf "$DIR/split/Mtp-00001-of-00002.gguf" "$ARCH" "@qwen4exp.nextn_predict_layers=u32:1" \
    "token_embd.weight:0"
make_gguf "$DIR/split/Mtp-00002-of-00002.gguf" "blk.40.nextn.eh_proj.weight:0"
make_gguf "$DIR/tools.gguf" "$ARCH" "$VOCAB" \
    "@tokenizer.chat_template=str:{% if tools %}<tool_call>{{ tools }}</tool_call>{% endif %}" \
    "token_embd.weight:0"
make_gguf "$DIR/no-tools.gguf" "$ARCH" "@tokenizer.chat_template=str:{{ messages }}" "token_embd.weight:0"
make_gguf "$DIR/no-template.gguf" "$ARCH" "token_embd.weight:0"
printf 'not a gguf file\n' > "$DIR/broken.gguf"
: > "$DIR/empty.gguf"

facts() { "$READER" facts "$@" 2>/dev/null | /usr/bin/tr '\n' ' '; }
mtp_args() { cad_call_lib aichat.library.sh gguf_mtp_args "$1"; }
tools() { cad_model_call model_supports_tools "$1" gguf; echo $?; }

section "the reader's answers"
check "a model with an MTP head" \
    "tools=false lazy_bytes=0 mtp=1 arch=qwen4exp context_length=262144 role=model needs_table=0 mtp_missing=0 helper_bytes=0 table_file= mtp_file= drafter_file= " "$(facts "$DIR/mtp.gguf")"
check "a file it cannot read gets the safe answers" \
    "tools=false lazy_bytes=0 mtp=0 arch= context_length= role=model needs_table=0 mtp_missing=0 helper_bytes=0 table_file= mtp_file= drafter_file= " "$(facts "$DIR/broken.gguf")"
check "  and so does an empty one" \
    "tools=false lazy_bytes=0 mtp=0 arch= context_length= role=model needs_table=0 mtp_missing=0 helper_bytes=0 table_file= mtp_file= drafter_file= " "$(facts "$DIR/empty.gguf")"
check "  and a missing one" \
    "tools=false lazy_bytes=0 mtp=0 arch= context_length= role=model needs_table=0 mtp_missing=0 helper_bytes=0 table_file= mtp_file= drafter_file= " "$(facts "$DIR/absent.gguf")"
"$READER" facts "$DIR/broken.gguf" > /dev/null 2>&1
check "  with status 0, so a caller reads the answers" "0" "$?"
check "dump lists the keys" "1" \
    "$("$READER" dump "$DIR/mtp.gguf" | /usr/bin/grep -c '^qwen4exp.nextn_predict_layers = 1$')"

section "MTP only with both the layer count and the tensors"
check "both: the launch options"           "$MTP_ARGS" "$(mtp_args "$DIR/mtp.gguf")"
check "the count alone is not enough"      "" "$(mtp_args "$DIR/count-only.gguf")"
check "nor the tensors alone"              "" "$(mtp_args "$DIR/tensors-only.gguf")"
check "a count of 0 is none"               "" "$(mtp_args "$DIR/count-zero.gguf")"
check "nor a negative one"                 "" "$(mtp_args "$DIR/count-negative.gguf")"
check "nor a count stored as a float"      "" "$(mtp_args "$DIR/count-float.gguf")"
check "nor as a bool"                      "" "$(mtp_args "$DIR/count-bool.gguf")"
check "a nextn tensor outside a block is not the head" "" "$(mtp_args "$DIR/tensor-elsewhere.gguf")"
check "a split model is read in all its parts" "$MTP_ARGS" \
    "$(mtp_args "$DIR/split/Mtp-00001-of-00002.gguf")"
check "  even when asked about its second part" "$MTP_ARGS" \
    "$(mtp_args "$DIR/split/Mtp-00002-of-00002.gguf")"
check "a file that is not GGUF has none"   "" "$(mtp_args "$DIR/broken.gguf")"

section "tools from the chat template"
check "a template that renders tool calls" "0" "$(tools "$DIR/tools.gguf")"
check "one that does not"                  "1" "$(tools "$DIR/no-tools.gguf")"
check "no template"                        "1" "$(tools "$DIR/no-template.gguf")"
check "a file that is not GGUF"            "1" "$(tools "$DIR/broken.gguf")"

section "one read serves every helper"
# Loaded, then the file goes: the helpers still answer from what was read.
/bin/cp "$DIR/mtp.gguf" "$DIR/gone.gguf"
check "answers come from the loaded facts" "$MTP_ARGS|1" \
    "$(cad_call_lib aichat.model.library.sh eval "gguf_info_load '$DIR/gone.gguf'; /bin/rm '$DIR/gone.gguf'; printf '%s|' \"\$(gguf_mtp_args '$DIR/gone.gguf')\"; gguf_info_fact '$DIR/gone.gguf' mtp")"
check "  and another model is read afresh" "" \
    "$(cad_call_lib aichat.library.sh eval "gguf_info_load '$DIR/mtp.gguf'; gguf_mtp_args '$DIR/count-only.gguf'")"

section "no bytecode is written into the application"
check "the reader leaves no __pycache__ beside it" "" \
    "$(/usr/bin/find "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts" -maxdepth 1 -name __pycache__)"

omctest_end
