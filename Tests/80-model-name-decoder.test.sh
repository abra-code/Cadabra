#!/bin/sh
# Tests/80-model-name-decoder.test.sh - the Name decoder in Model Info (decode_model_acronyms,
# decode_quant_acronyms in aichat.model.glossary.library.sh) reads current GGUF and MLX names:
# non-linear and extra-small I-quants, Unsloth Dynamic, imatrix, GSQ-RCO, QAT, MLX bits, DWQ,
# mixed precision, ternary and float types, split parts, and an MLX "4bit" that is not a size.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

GLOSSARY="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.glossary.library.sh"

# decoded <function> <name>  ->  the decoder's lines.
decoded() {
    ( . "$GLOSSARY" >/dev/null 2>&1
      "$1" "$2" )
}

# has <function> <name> <start of a line>  ->  yes or no.
has() {
    _out="$(decoded "$1" "$2")"
    case "$_out" in
        *"$3"*) echo yes ;;
        *)      echo no ;;
    esac
}

M=decode_model_acronyms
Q=decode_quant_acronyms

# -----------------------------------------------------------------------------------------
section "a split Unsloth Dynamic GGUF"
N="Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf"
check "size"                "yes" "$(has $M "$N" '**35B** - parameters')"
check "active experts"      "yes" "$(has $M "$N" '**MoE / A3B** - only part runs per token')"
check "the quant"           "yes" "$(has $M "$N" '**IQ4_XS** - 4-bit, i-quant, extra small, good balance')"
check "the recipe"          "yes" "$(has $M "$N" '**UD** - Unsloth Dynamic')"
check "the part"            "yes" "$(has $M "$N" '**Part 1 of 2** - split model')"
check "no part in the quant table" "no" "$(has $Q "$N" 'Part 1')"

section "non-linear, codebook, k-quant and legacy types"
check "IQ4_NL is non-linear" "yes" "$(has $M "Qwen4-35B-A3B-UD-IQ4_NL-00001-of-00002.gguf" '**IQ4_NL** - 4-bit, i-quant, non-linear levels, good balance')"
check "IQ3_XXS is a codebook quant" "yes" "$(has $Q "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf" '**IQ3_XXS** - 3-bit, i-quant (codebook), extra-extra small, lower quality')"
check "GSQ-RCO is named"     "yes" "$(has $Q "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf" '**GSQ-RCO** - ')"
check "Q4_K_XL is a k-quant mix" "yes" "$(has $Q "Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf" '**Q4_K_XL** - 4-bit, k-quant, XL mix')"
check "Q4_0 is legacy"       "yes" "$(has $M "Llama-3.2-1B-Instruct-Q4_0.gguf" '**Q4_0** - 4-bit, legacy, good balance')"
check "Q8_0 is not called legacy" "no" "$(has $M "Llama-3.2-1B-Instruct-Q8_0.gguf" 'legacy')"
check "imatrix from i1"      "yes" "$(has $M "Mistral-Small-3.2-24B-Instruct-2506.i1-Q4_K_M.gguf" '**imatrix** - calibrated')"
check "no imatrix without a tag" "no" "$(has $M "Llama-3.2-1B-Instruct-Q4_0.gguf" 'imatrix')"

section "float and ternary types"
check "MXFP4"                "yes" "$(has $M "gpt-oss-20b-MXFP4.gguf" '**MXFP4** - 4-bit float')"
check "MXFP4_MOE"            "yes" "$(has $M "gpt-oss-120b-MXFP4_MOE.gguf" '**MXFP4_MOE** - 4-bit float in the expert layers')"
check "TQ1_0 is ternary"     "yes" "$(has $M "bitnet-b1.58-2B-4T-TQ1_0.gguf" '**TQ1_0** - ternary')"
check "  and the size is 2B" "yes" "$(has $M "bitnet-b1.58-2B-4T-TQ1_0.gguf" '**2B** - parameters')"
check "Unsloth's UD-TQ1_0 is not ternary" "yes" "$(has $Q "DeepSeek-R1-0528-UD-TQ1_0.gguf" '**TQ1_0** - Unsloth')"
check "  nor called ternary" "no"  "$(has $Q "DeepSeek-R1-0528-UD-TQ1_0.gguf" 'ternary (')"
check "  and is Unsloth Dynamic" "yes" "$(has $Q "DeepSeek-R1-0528-UD-TQ1_0.gguf" '**UD** - Unsloth Dynamic')"

section "MLX names"
check "4bit is a quant"      "yes" "$(has $M "phi-4-mini-instruct-4bit" '**4bit** - MLX 4-bit')"
check "  not a 4B size"      "no"  "$(has $M "phi-4-mini-instruct-4bit" '**4B**')"
check "QAT"                  "yes" "$(has $M "gemma-3-27b-it-qat-4bit" '**QAT** - trained for quantization')"
check "  with its size"      "yes" "$(has $M "gemma-3-27b-it-qat-4bit" '**27B** - parameters')"
check "DWQ"                  "yes" "$(has $M "Qwen3-8B-DWQ-4bit" '**DWQ** - MLX quant')"
check "mixed precision"      "yes" "$(has $M "Qwen3-30B-A3B-mixed_3_6" '**mixed_3_6** - MLX mixed precision')"
check "mixed precision with hyphens" "yes" "$(has $M "Qwen3-235B-A22B-mixed-3-6bit" '**mixed_3_6** - MLX mixed precision')"
check "  is not a plain 6bit" "no" "$(has $M "Qwen3-235B-A22B-mixed-3-6bit" '**6bit**')"
check "  nor with -6-bit"    "no"  "$(has $M "gemma-2-9b-it-mixed-3-6-bit" '**6bit**')"
check "an MLX repository"   "yes" "$(has $M "Qwen3-8B-MLX-4bit" '**MLX** - Apple MLX format')"

section "other tags"
check "a GGUF repository"    "yes" "$(has $M "Qwen4-35B-A3B-GGUF" '**GGUF** - llama.cpp format')"
check "embedding models are not chat models" "yes" "$(has $M "Qwen3-Embedding-0.6B-Q8_0.gguf" '**Embedding / Reranker** - for search')"
check "Omni"                 "yes" "$(has $M "Qwen3-Omni-30B-A3B-Instruct-Q4_K_M.gguf" '**Omni** - ')"
check "Heretic is uncensored" "yes" "$(has $M "gemma-3-12b-it-heretic-Q4_K_M.gguf" '**Uncensored** - ')"
check "MTP"                  "yes" "$(has $M "GLM-4.5-Air-MTP-Q4_K_M.gguf" '**MTP** - multi-token prediction')"

section "plain ASCII"
check "the decoder's output" "" "$(decoded $M "Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf" | LC_ALL=C /usr/bin/grep -n '[^ -~]' | /usr/bin/head -3)"
check "the decoder's source" "" "$(LC_ALL=C /usr/bin/grep -n '[^	 -~]' "$GLOSSARY" | /usr/bin/head -3)"

omctest_end
