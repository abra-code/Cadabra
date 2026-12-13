#!/bin/sh
# aichat.model.glossary.library.sh
# Turns a model name / GGUF filename / MLX folder name into a short "Name decoder": one terse
# line per acronym (size, quantization, recipe, Instruct/Chat, context, MoE, reasoning, ...).
# The full explanations live in the Model Guide help window (the ? button,
# Help/model_guide.html); these lines are quick reminders and use the same words. Output is
# markdown in ONE paragraph (bold label + two-space hard break - blank lines must be avoided,
# the SwiftUI .full renderer drops them).
# Two entry points, sourced by the "Model Info" handlers:
#   decode_model_acronyms  - whole name; used by both windows' info panes
#   decode_quant_acronyms  - quantization and recipe lines only; used by the HF quant table
[ -n "${__AICHAT_GLOSSARY_LIB:-}" ] && return 0
__AICHAT_GLOSSARY_LIB=1
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.library.sh"

# __GLO_BR is the two-space markdown hard line break (same trick the info panes use
# for their key/value lines). Kept in a var so the trailing spaces survive editing.
__GLO_BR="  "

# _glo <text> - append one decoded entry (one line) to the global $out.
_glo() {
    out="${out}${1}${__GLO_BR}
"
}

# _emit_quant <name> - append the quantization line for the type found in <name> (Q4_K_M,
# IQ4_NL, UD-Q4_K_XL, MXFP4, TQ1_0, F16/BF16/F32, MLX 4bit, ...), then one line for each
# recipe or calibration tag (UD, imatrix, GSQ-RCO, QAT, DWQ, mixed_3_6).
_emit_quant() {
    _q_base="$1"
    _q_lower=$(printf '%s' "$_q_base" | /usr/bin/tr 'A-Z' 'a-z')
    # MLX mixed precision, spelled mixed_3_6 or mixed-3-6bit; its bit count is not a plain MLX quant.
    _q_mixed=$(printf '%s' "$_q_lower" | /usr/bin/grep -oE 'mixed[-_][0-9]+[-_][0-9]+' | /usr/bin/head -1 | /usr/bin/tr '-' '_')

    # Leftmost match wins, so "iq4_xs" is never read as "q4" and "bf16" never as "f16".
    _q=$(printf '%s' "$_q_lower" | /usr/bin/grep -oE 'mxfp4(_moe)?|mxfp8|nvfp4|tq[12]_0|iq[0-9](_(xxs|xs|nl|s|m|xl))?|q[0-9](_k(_(s|m|l|xl))?|_[0-9])?|bf16|fp16|f16|f32' | /usr/bin/head -1)
    if [ -n "$_q" ]; then
        _qup=$(printf '%s' "$_q" | /usr/bin/tr 'a-z' 'A-Z')
        case "$_qup" in
            F32)
                _glo "**F32** - 32-bit, maximum quality, very large" ;;
            F16|FP16|BF16)
                _glo "**${_qup}** - 16-bit, full quality, large and slow" ;;
            MXFP4_MOE)
                _glo "**MXFP4_MOE** - 4-bit float in the expert layers, best if the model was released in it" ;;
            MXFP4|NVFP4)
                _glo "**${_qup}** - 4-bit float with block scales, best if the model was released in it" ;;
            MXFP8)
                _glo "**MXFP8** - 8-bit float with block scales, near-lossless" ;;
            TQ1_0|TQ2_0)
                # Unsloth's UD-TQ1_0 holds no ternary tensors: it is an IQ1_S-based mix.
                case "$_q_lower" in
                    *ud-tq[12]_0*)
                        _glo "**${_qup}** - Unsloth's name for a 1-bit mix (mostly IQ1_S), not ternary" ;;
                    *)
                        _glo "**${_qup}** - ternary (-1, 0, +1), only for models trained that way" ;;
                esac ;;
            *)
                _q_bits=$(printf '%s' "$_qup" | /usr/bin/grep -oE '[0-9]+' | /usr/bin/head -1)
                _q_parts="${_q_bits}-bit"
                case "$_qup" in
                    IQ[123]*) _q_parts="${_q_parts}, i-quant (codebook)" ;;
                    IQ*)      _q_parts="${_q_parts}, i-quant" ;;
                    *K*)      _q_parts="${_q_parts}, k-quant" ;;
                    Q1_0|Q2_0|Q8_0) : ;;
                    Q[0-9]_[0-9]) _q_parts="${_q_parts}, legacy" ;;
                esac
                case "$_qup" in
                    *_NL)  _q_parts="${_q_parts}, non-linear levels" ;;
                    *_XXS) _q_parts="${_q_parts}, extra-extra small" ;;
                    *_XS)  _q_parts="${_q_parts}, extra small" ;;
                    *_XL)  _q_parts="${_q_parts}, XL mix" ;;
                    *_L)   _q_parts="${_q_parts}, large mix" ;;
                    *_M)   _q_parts="${_q_parts}, medium mix" ;;
                    *_S)   _q_parts="${_q_parts}, small mix" ;;
                esac
                case "$_q_bits" in
                    8) _q_parts="${_q_parts}, near-lossless" ;;
                    6) _q_parts="${_q_parts}, near-full quality" ;;
                    5) _q_parts="${_q_parts}, high quality" ;;
                    4) _q_parts="${_q_parts}, good balance" ;;
                    3) _q_parts="${_q_parts}, lower quality" ;;
                    2) _q_parts="${_q_parts}, low quality" ;;
                    1) _q_parts="${_q_parts}, minimal quality" ;;
                esac
                _glo "**${_qup}** - ${_q_parts}"
                ;;
        esac
    else
        # MLX folder names: Qwen3-8B-4bit, gemma-3-27b-it-qat-4bit, ...-8bit.
        _q_mlx=$(printf '%s' "$_q_lower" | /usr/bin/grep -oE '(^|[-_.])[0-9]+-?bit($|[-_.])' | /usr/bin/head -1 | /usr/bin/grep -oE '[0-9]+')
        if [ -n "$_q_mlx" ] && [ -z "$_q_mixed" ]; then
            _q_parts="MLX ${_q_mlx}-bit, evenly spaced levels"
            case "$_q_mlx" in
                8) _q_parts="${_q_parts}, near-lossless" ;;
                6) _q_parts="${_q_parts}, near-full quality" ;;
                5) _q_parts="${_q_parts}, high quality" ;;
                4) _q_parts="${_q_parts}, good balance" ;;
                3) _q_parts="${_q_parts}, lower quality" ;;
                2) _q_parts="${_q_parts}, low quality" ;;
            esac
            _glo "**${_q_mlx}bit** - ${_q_parts}"
        fi
    fi

    # Recipes and calibration. Unsloth Dynamic sits right before the type: ...-UD-Q4_K_XL.
    case "$_q_lower" in
        *-ud-q[0-9]*|*-ud-iq[0-9]*|*-ud-tq[0-9]*|ud-q[0-9]*|ud-iq[0-9]*|ud-tq[0-9]*)
            _glo "**UD** - Unsloth Dynamic, sensitive tensors kept at more bits, better for its size" ;;
    esac
    # mradermacher's calibrated files: Model.i1-Q4_K_M.gguf; others say imatrix or imat.
    _q_imat=$(printf '%s' "$_q_lower" | /usr/bin/grep -oE '(^|[-_.])(i1|imat|imatrix)($|[-_.])' | /usr/bin/head -1)
    if [ -n "$_q_imat" ]; then
        _glo "**imatrix** - calibrated on sample text, better at low bits"
    fi
    case "$_q_lower" in
        *gsq*)
            _glo "**GSQ-RCO** - optimized rounding and per-tensor mix, standard GGUF types" ;;
    esac
    _q_qat=$(printf '%s' "$_q_lower" | /usr/bin/grep -oE '(^|[-_.])qat($|[-_.])' | /usr/bin/head -1)
    if [ -n "$_q_qat" ]; then
        _glo "**QAT** - trained for quantization, keeps quality at 4-bit"
    fi
    case "$_q_lower" in
        *dwq*)
            _glo "**DWQ** - MLX quant tuned to match the full model, better than plain" ;;
    esac
    if [ -n "$_q_mixed" ]; then
        _glo "**${_q_mixed}** - MLX mixed precision, sensitive layers get more bits"
    fi
}

# decode_model_acronyms <model-name-or-filename>
# Prints a markdown "Name decoder" section, or nothing if no acronyms are recognized.
decode_model_acronyms() {
    _dma_name="$1"
    [ -z "$_dma_name" ] && return 0

    _dma_base="${_dma_name%.gguf}"
    _dma_base="${_dma_base%.GGUF}"
    _dma_lower=$(printf '%s' "$_dma_base" | /usr/bin/tr 'A-Z' 'a-z')

    out=""

    # -- Effective parameters (Gemma 3n and later): E2B, E4B -------------------------------
    # 'E' = effective size (runs in less memory than its raw parameters; a per-layer table
    # stays on disk). Detected before the plain size below so the 'NB' grep doesn't
    # mislabel the E-number as a raw parameter count.
    _dma_eff=$(printf '%s' "$_dma_base" | /usr/bin/grep -oiE '(^|[-_.])e[0-9]+b' | /usr/bin/grep -oiE 'e[0-9]+b' | /usr/bin/head -1)
    if [ -n "$_dma_eff" ]; then
        _dma_eff_up=$(printf '%s' "$_dma_eff" | /usr/bin/tr 'a-z' 'A-Z')
        _glo "**${_dma_eff_up}** - effective parameters, runs light for its true size"
    else
        # -- Parameter count: 7B, 8B, 70B, 1.5B, 405B ... --------------------------------
        # The number must stand alone: "4bit" is an MLX quantization, not 4B, and the
        # "3B" in "A3B" is the active count, handled with MoE below. An 'x' may precede
        # it (8x7B).
        _dma_size=$(printf '%s' "$_dma_lower" | /usr/bin/grep -oE '(^|[^a-wyz0-9.])[0-9]+(\.[0-9]+)?b($|[^a-z0-9])' | /usr/bin/head -1 | /usr/bin/grep -oE '[0-9]+(\.[0-9]+)?b')
        if [ -n "$_dma_size" ]; then
            _dma_size_up=$(printf '%s' "$_dma_size" | /usr/bin/tr 'a-z' 'A-Z')
            _glo "**${_dma_size_up}** - parameters, bigger = smarter, slower, heavier"
        else
            # Very small models are sized in millions (135M, 270M). Treat a number >= 50
            # followed by 'm' as a parameter count; smaller values are a context length.
            _dma_mil=$(printf '%s' "$_dma_lower" | /usr/bin/grep -oE '[0-9]+m' | /usr/bin/head -1)
            _dma_mnum="${_dma_mil%m}"
            if [ -n "$_dma_mnum" ] && [ "$_dma_mnum" -ge 50 ] 2>/dev/null; then
                _glo "**${_dma_mnum}M** - million parameters, tiny and fast, limited ability"
            fi
        fi
    fi

    # -- Mixture-of-Experts: MoE, 8x7B, A3B (active-billions suffix) ----------------------
    case "$_dma_lower" in
        *moe*|*[0-9]x[0-9]*b*|*-a[0-9]*b*|*_a[0-9]*b*)
            _dma_active=$(printf '%s' "$_dma_base" | /usr/bin/grep -oiE 'a[0-9]+(\.[0-9]+)?b' | /usr/bin/head -1)
            if [ -n "$_dma_active" ]; then
                _dma_act_disp=$(printf '%s' "$_dma_active" | /usr/bin/tr 'a-z' 'A-Z')
                _glo "**MoE / ${_dma_act_disp}** - only part runs per token, fast, but loads fully"
            else
                _glo "**MoE** - few experts per token, fast for its size, loads fully"
            fi
            ;;
    esac

    # -- Quantization, recipe and calibration ----------------------------------------------
    _emit_quant "$_dma_base"

    # -- File format, from a repository name (Qwen4-35B-A3B-GGUF, ...-MLX-4bit) -----------
    case "$_dma_lower" in
        *gguf*)
            _glo "**GGUF** - llama.cpp format" ;;
        *mlx*)
            _glo "**MLX** - Apple MLX format, runs in-process" ;;
    esac

    # -- Split model: -00001-of-00002 -------------------------------------------------------
    _dma_split=$(printf '%s' "$_dma_lower" | /usr/bin/grep -oE '[0-9]{5}-of-[0-9]{5}' | /usr/bin/head -1)
    if [ -n "$_dma_split" ]; then
        _dma_part=$(printf '%s' "${_dma_split%%-of-*}" | /usr/bin/sed 's/^0*//')
        _dma_parts=$(printf '%s' "${_dma_split##*-of-}" | /usr/bin/sed 's/^0*//')
        _glo "**Part ${_dma_part} of ${_dma_parts}** - split model, all parts needed in one folder"
    fi

    # -- Instruction / chat tuning vs. raw base model ---------------------------------------
    case "$_dma_lower" in
        *instruct*|*-it-*|*-it|*_it_*|*_it|*-chat*|*chat-*|*-sft*)
            _glo "**Instruct / Chat** - follows instructions and tools, use for chat/agents" ;;
        *-base|*-base-*|*_base|*-pt|*-pt-*)
            _glo "**base / pt** - text completion only, not for chat/tools" ;;
    esac

    # -- Not chat models at all --------------------------------------------------------------
    case "$_dma_lower" in
        *embed*|*rerank*)
            _glo "**Embedding / Reranker** - for search, not a chat model" ;;
    esac

    # -- Context window: 4k, 32k, 128k ... (lower-case 'k' is reliably context) -------------
    _dma_ctx=$(printf '%s' "$_dma_lower" | /usr/bin/grep -oE '[0-9]+k' | /usr/bin/head -1)
    if [ -n "$_dma_ctx" ]; then
        _glo "**${_dma_ctx}** - context window, longer input, more memory"
    fi

    # -- Distillation ------------------------------------------------------------------------
    case "$_dma_lower" in
        *distill*)
            _glo "**Distill** - mimics a bigger model, small and fast" ;;
    esac

    # -- Reasoning / chain-of-thought models -------------------------------------------------
    case "$_dma_lower" in
        *-r1*|*deepseek-r1*|*qwq*|*thinking*|*reason*)
            _glo "**Reasoning (R1 / QwQ / Thinking)** - thinks before answering, smarter, slower" ;;
    esac

    # -- Multi-token prediction head ---------------------------------------------------------
    _dma_mtp=$(printf '%s' "$_dma_lower" | /usr/bin/grep -oE '(^|[-_.])mtp($|[-_.])' | /usr/bin/head -1)
    if [ -n "$_dma_mtp" ]; then
        _glo "**MTP** - multi-token prediction, faster generation"
    fi

    # -- Vision / audio / multimodal ---------------------------------------------------------
    case "$_dma_lower" in
        *omni*)
            _glo "**Omni** - also takes images and audio" ;;
        *-vl*|*vision*|*llava*)
            _glo "**VL / Vision** - also reads images, needs projector + memory" ;;
    esac

    # -- Domain specialists: code / math -----------------------------------------------------
    case "$_dma_lower" in
        *coder*|*-code*|*codestral*|*math*)
            _glo "**Coder / Math** - specialized for code/math" ;;
    esac

    # -- Vendor size tier (label, not a parameter count) -------------------------------------
    case "$_dma_lower" in
        *mini*|*-small*|*-medium*|*-large*|*nano*|*tiny*|*micro*)
            _dma_tier=$(printf '%s' "$_dma_lower" | /usr/bin/grep -oiE 'mini|small|medium|large|nano|tiny|micro' | /usr/bin/head -1)
            _glo "**${_dma_tier}** - vendor size tier, check the nB number" ;;
    esac

    # -- Safety-stripped variants ------------------------------------------------------------
    case "$_dma_lower" in
        *abliterat*|*uncensored*|*heretic*|*-dolphin*|*dolphin-*)
            _glo "**Uncensored** - fewer refusals, less predictable" ;;
    esac

    # -- Version tag: v0.2, v1.6, v2 ... -----------------------------------------------------
    _dma_ver=$(printf '%s' "$_dma_lower" | /usr/bin/grep -oiE 'v[0-9]+(\.[0-9]+)*' | /usr/bin/head -1)
    if [ -n "$_dma_ver" ]; then
        _glo "**${_dma_ver}** - version, higher = newer"
    fi

    # Nothing recognized: emit nothing so the caller can skip the section.
    [ -z "$out" ] && return 0

    printf '%s' "**Name decoder**${__GLO_BR}
${out}"
}

# decode_quant_acronyms <quant-filename>
# Prints just the quantization and recipe lines for a chosen quant file, or nothing if no
# quant token is found. Used by the HF quant-table selection.
decode_quant_acronyms() {
    [ -z "$1" ] && return 0
    out=""
    _dq_base="${1%.gguf}"
    _dq_base="${_dq_base%.GGUF}"
    _emit_quant "$_dq_base"
    [ -z "$out" ] && return 0
    printf '%s' "$out"
}
