#!/bin/bash
# aichat.hf.browse.download.sh
# Downloads the selected model into the shared Hugging Face cache
# (~/.cache/huggingface/hub/models--<author>--<name>/snapshots/main/). Download-ONLY: the
# browser stays open and nothing is loaded - loading is an explicit decision made in the
# model picker, which owns the RAM warning and the agentic/regular path choice (auto-loading
# from here used to force the non-agentic regular chat path).
# Two shapes, chosen by the format stashed by model.selection.changed:
#   GGUF - one quant FILE (table 213 selection), or every part of a split one;
#          AICHAT_MODEL_PATH = that .gguf file (the first part of a split model).
#   MLX  - the whole repo tree (config + *.safetensors shards + tokenizer); AICHAT_MODEL_PATH =
#          the snapshot DIRECTORY. Resumes (skips full-size files), cancellable across the whole
#          operation, with disk + RAM preflight and a shard-completeness check.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.hf.browse.library.sh"

echo "[$(/usr/bin/basename "$0")]"

INFO_TEXT_ID=211
PROGRESS_ID=230
PROGRESS_LABEL_ID=231
DOWNLOAD_BTN_ID=222
# There is no Cancel BUTTON in this window - closing it is the red X, which the engine routes
# to aichat.hf.browse.cancel as END_CANCEL_SUBCOMMAND_ID, and that is where a download in
# progress is queried. This file used to enable and disable an id 221 that the dialog JSON has
# not declared for as long as anyone can tell: three writes into a view that does not exist,
# which omc_dialog_control accepts in silence. Tests/99-hf-download.test.sh is what noticed.
dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
window_uuid="$OMC_ACTIONUI_WINDOW_UUID"

PB_LAST_QUERY="hf_last_query_${window_uuid}"
PB_DL_PID="hf_download_pid_${window_uuid}"
PB_DL_DEST="hf_download_dest_${window_uuid}"
PB_DL_FILE="hf_download_file_${window_uuid}"
PB_DL_STOP="hf_download_stop_${window_uuid}"
# The single file currently being written (the only thing a Stop deletes). PB_DL_DEST is just
# the operation marker (a file for GGUF, a directory for MLX) so cancel can prompt across the
# whole operation; it is NOT deleted wholesale, because both formats share the repo's HF-cache
# snapshot dir - an MLX Stop must never rm -rf a GGUF file (possibly loaded) sitting alongside.
PB_DL_PARTIAL="hf_download_partial_${window_uuid}"
PB_FORMAT="hf_model_format_${window_uuid}"

# Free space this refuses to eat into, over and above the download itself. macOS needs room for
# swap and system caches, and a Mac driven to zero by a model pull is a Mac that stops working
# rather than a Mac that is merely full.
#
# Named through a variable for the same reason curl is: a test cannot free 15 GB, so with the
# number hardcoded every download test would pass or fail on how full the developer's disk
# happened to be that day - and on a machine below the bar, silently assert nothing at all.
DISK_HEADROOM_GB="${CADABRA_DISK_HEADROOM_GB:-15}"

repo_id="$OMC_ACTIONUI_TABLE_202_COLUMN_3_VALUE"
fmt="$(pb_get "$PB_FORMAT")"
echo "Repo: $repo_id  Format: $fmt"

if [ -z "$repo_id" ]; then
    echo "Missing repo, aborting"
    exit 0
fi

author="${repo_id%%/*}"
name="${repo_id##*/}"
# The canonical HF cache location, shared with other tools. snapshots/main holds the files
# directly (real files, not blob symlinks) - enough for the loader and the local picker, which
# both take a path; model_display_label renders models--<author>--<name>/snapshots/* as
# "<author>/<name>".
hf_cache="$HOME/.cache/huggingface/hub/models--${author}--${name}/snapshots/main"

# ── Shared helpers ────────────────────────────────────────────────────────────

# Bytes free for a download on the volume holding $HOME, as Finder counts them: including what
# macOS frees on demand (local Time Machine snapshots, caches), which it does as the download
# writes. df counts only blocks empty right now, which refused a 28 GB download on a Mac where
# Finder showed 205 GB free. df stays as the fallback for when that figure cannot be read.
volume_available_bytes() {
    local _reader="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/volume_available_bytes.js"
    local _bytes="$(/usr/bin/osascript -l JavaScript "$_reader" "$HOME" 2>/dev/null)"
    case "$_bytes" in ''|*[!0-9]*|0) _bytes="" ;; esac
    if [ -z "$_bytes" ]; then
        local _kb="$(/bin/df -Pk "$HOME" | /usr/bin/awk 'NR==2{print $4}')"
        case "$_kb" in ''|*[!0-9]*) _kb=0 ;; esac
        _bytes=$((_kb * 1024))
    fi
    printf '%s\n' "$_bytes"
}

reset_ui() {
    "$dialog_tool" "$window_uuid" $PROGRESS_ID omc_hide
    "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID omc_hide
    "$dialog_tool" "$window_uuid" $DOWNLOAD_BTN_ID omc_enable
}

cleanup_dl_state() {
    pb_set "$PB_DL_PID" ""
    pb_set "$PB_DL_DEST" ""
    pb_set "$PB_DL_FILE" ""
    pb_set "$PB_DL_STOP" ""
    pb_set "$PB_DL_PARTIAL" ""
    rm -f "$manifest" 2>/dev/null
}

stop_requested() { [ "$(pb_get "$PB_DL_STOP")" = "1" ]; }

# STOP_DETAIL: a sentence added to "Download stopped." for what the stop leaves behind (set while
# a model's DFlash drafter downloads, after the model itself is complete).
STOP_DETAIL=""

# stop_exit <log-msg> - user-Stop epilogue. The browser stays open for further downloads
# now, so a Stop must restore the idle UI instead of leaving a stale progress bar and a
# disabled Download button behind.
stop_exit() {
    echo "$1"
    reset_ui
    "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Download stopped.${STOP_DETAIL}"
    exit 0
}

# download_finished <label> - download-only epilogue: browser stays open, user loads the
# model explicitly from the model picker (Select Model), where the RAM warning and the
# agentic/regular decision live.
#
# Two wordings, because the next step genuinely differs. In the ordinary case the picker is a
# menu away and the user goes there when they feel like it. In the FIRST-RUN browser - the
# Mac had no model at all - closing this window IS what opens the picker (see the cancel
# handler), so telling that user to go find a menu would describe a detour around the path they
# are already on.
download_finished() {
    reset_ui
    local _more=""
    [ -n "$2" ] && _more=" $2"
    hf_first_run_armed_for "$window_uuid"
    if [ $? -eq 0 ]; then
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Downloaded \"$1\".${_more}

Close this window to pick it from the Local Models list and start chatting."
    else
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Downloaded.${_more} Load \"$1\" from the model picker (Select Model) when you want to chat with it."
    fi
}

# link_downloaded_drafter <model> <drafter> -> links the DFlash drafter downloaded with <model>
# to it, as choosing it under Model Info does, once its header confirms it was made for this
# model (gguf_helper_fits). Prints one sentence for the pane: linked, or why not.
link_downloaded_drafter() {
    if [ ! -x "$GGUF_INFO_TOOL" ]; then
        echo "Its DFlash drafter was downloaded but could not be checked, so it was not linked: link it under Model Info in Local Models."
        return 1
    fi
    local _fits
    _fits="$(gguf_helper_fits "$1" drafter "$2")"
    if [ -z "$_fits" ]; then
        echo "Its DFlash drafter was downloaded, but the file says it was made for another model, so it was not linked."
        return 1
    fi
    helper_links set "$1" drafter "$2"
    local _status=$?
    if [ "$_status" -ne 0 ]; then
        echo "Its DFlash drafter was downloaded, but the link could not be saved: link it under Model Info in Local Models."
        return 1
    fi
    # A model with its own MTP head uses that instead (gguf_drafter_file).
    local _mtp="$(gguf_mtp_args "$1")"
    if [ -n "$_mtp" ]; then
        echo "Its DFlash drafter is linked, but chats do not use it: this model has its own MTP head, which is faster."
        return 0
    fi
    echo "Its DFlash drafter is linked to it."
    return 0
}

# ══ Staged transfers ══════════════════════════════════════════════════════════
# NOTHING IS EVER WRITTEN AT THE NAME A READER LOOKS FOR. Every transfer lands in
# "<final>.part" and is renamed into place only once it is whole, because the alternative is
# what this replaces: curl writing straight to Foo-Q4_K_M.gguf, and any death the script cannot
# clean up after - a force quit, a panic, a power cut - leaving a truncated file at exactly the
# name the model picker scans for. The picker listed it, sized it, and handed a corrupt model to
# a loader that could only fail, with nothing anywhere saying why.
#
# The staging name is invisible to every reader by construction: ".part" does not match the
# picker's *.gguf scan, and it is neither config.json nor *.safetensors for the MLX one.
#
# The rename is the commit, and it is guarded by SIZE. curl exiting 0 is not proof the file is
# whole - a proxy can close a stream cleanly mid-body - so a transfer whose result does not
# match the length the server declared is rejected rather than published.
#
# ── WHAT A LEFTOVER IS ALLOWED TO BE RESUMED AGAINST ──────────────────────────
# A staging file outlives the attempt that made it, which is the point, and it is also the risk:
# the thing on the other end of the URL can change in between. Resuming then splices the head of
# one revision onto the tail of another, and because the second half IS the length the server
# now declares, the result passes the size check and gets published as a model. Right length,
# wrong contents - the one failure worse than starting over, and the exact class this whole
# change exists to stop.
#
# So a partial is only resumed against the revision it came from. Every staging file carries a
# sidecar, "<final>.part.id", holding whatever identity the caller could learn about the file it
# was fetching: the ETag for a GGUF (out of the size probe that already happens) and the git
# object id from the tree listing for an MLX shard. A leftover whose sidecar does not match what
# the server says today is not a partial of this file, and is dropped rather than continued.
#
# FAILS CLOSED. No identity, no sidecar, or an unreadable one all mean "start over": a resume
# that cannot prove what it is continuing is a resume nobody can check.

# part_id_path <part-path> - the sidecar that says which revision a staging file belongs to.
part_id_path() { printf '%s.id' "$1"; }

# part_drop <part-path> - remove a staging file and its sidecar together. They are one fact in
# two files, and a sidecar outliving its part would authorize the next transfer's leftover.
part_drop() {
    /bin/rm -f "$1"
    /bin/rm -f "$(part_id_path "$1")"
}

# prepare_part <part-path> <expected-bytes|""> <identity|""> -> complete | resume | fresh
#
# Decides what a leftover staging file is worth. "complete" is a transfer that finished and died
# before its rename - there is nothing left to fetch. "resume" is a real partial of the same
# revision. Anything else is dropped: a different revision, a size that is not smaller than the
# whole file, or no expected size to judge either against.
prepare_part() {
    if [ ! -f "$1" ]; then
        echo fresh
        return 0
    fi
    case "$2" in
        ''|*[!0-9]*|0)
            part_drop "$1"
            echo fresh
            return 0 ;;
    esac

    # Identity before size, and before the "complete" shortcut especially: a staging file that is
    # exactly the right length but belongs to a superseded revision is the most convincing wrong
    # answer this function can give.
    local want_id
    want_id="$3"
    local have_id
    have_id=$(/bin/cat "$(part_id_path "$1")" 2>/dev/null)
    if [ -z "$want_id" ] || [ "$have_id" != "$want_id" ]; then
        # To stderr, not stdout: this function's stdout IS its return value.
        echo "staging file for $1 is not this revision - starting over" >&2
        part_drop "$1"
        echo fresh
        return 0
    fi

    local have
    have=$(/usr/bin/stat -f%z -L "$1" 2>/dev/null || echo 0)
    if [ "$have" -eq "$2" ] 2>/dev/null; then
        echo complete
        return 0
    fi
    if [ "$have" -gt 0 ] 2>/dev/null && [ "$have" -lt "$2" ] 2>/dev/null; then
        echo resume
        return 0
    fi
    part_drop "$1"
    echo fresh
}

# commit_part <part-path> <final-path> <expected-bytes|""> - publish a finished transfer.
# 0 published; 1 the staging file is not the size the server declared; 2 the rename failed.
#
# Two failures rather than one because they call for opposite things. A wrong SIZE is not a
# partial transfer, it is a wrong one - resuming from it would append the tail of the file onto
# the wrong prefix - so those bytes are dropped. A failed rename leaves a whole, correct file
# staged, and the next attempt commits it without fetching anything.
commit_part() {
    case "$3" in
        ''|*[!0-9]*|0) ;;
        *)
            local have
            have=$(/usr/bin/stat -f%z -L "$1" 2>/dev/null || echo 0)
            if [ "$have" != "$3" ]; then
                echo "size mismatch on $1: got $have, expected $3"
                part_drop "$1"
                return 1
            fi ;;
    esac
    /bin/mv -f "$1" "$2"
    if [ $? -ne 0 ]; then
        echo "could not move $1 into place at $2"
        return 2
    fi
    /bin/rm -f "$(part_id_path "$1")"
    return 0
}

# transfer_file <url> <part> <resume 0|1> <base-done> <grand-total|""> - one curl, with the
# progress bar showing (base-done + bytes so far) against grand-total. Returns curl's status.
#
# One implementation for both formats: GGUF passes base-done 0 and the file's own size as the
# grand total, MLX passes the bytes of the files already done and the size of the whole tree.
transfer_file() {
    /bin/mkdir -p "$(/usr/bin/dirname "$2")"
    pb_set "$PB_DL_PARTIAL" "$2"

    if [ "$3" = "1" ]; then
        "$hf_curl" -fsSL -C - -o "$2" "$1" &
    else
        "$hf_curl" -fsSL -o "$2" "$1" &
    fi
    local pid=$!
    pb_set "$PB_DL_PID" "$pid"

    local cur done_bytes pct
    while kill -0 "$pid" 2>/dev/null; do
        case "$5" in
            ''|*[!0-9]*|0) ;;
            *)  cur=$(/usr/bin/stat -f%z -L "$2" 2>/dev/null || echo 0)
                done_bytes=$((${4:-0} + cur))
                pct=$((done_bytes * 100 / $5))
                [ "$pct" -gt 100 ] && pct=100
                "$dialog_tool" "$window_uuid" $PROGRESS_ID "$pct"
                "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID "$(format_bytes "$done_bytes") / $(format_bytes "$5") (${pct}%)"
                ;;
        esac
        sleep 0.5
    done
    local rc
    wait "$pid"
    rc=$?
    pb_set "$PB_DL_PID" ""
    return $rc
}

# fetch_verified <url> <final> <expected-bytes|""> <identity|""> <base-done> <grand-total|"">
#                [sha256]
#
# The whole staged transfer: resume what is there and is provably the same revision, fetch what
# is not, verify, rename. With a checksum, the finished file must also have it: a size check
# cannot see bytes damaged in transit, or a resume spliced onto the wrong prefix. 0 when <final> is on disk and whole. On failure it sets $fetch_detail
# to a phrase for the info pane and returns non-zero, LEAVING the staging file in place so the
# next attempt resumes rather than restarts.
fetch_verified() {
    fetch_detail=""
    local part="${2}.part"

    local stage
    stage=$(prepare_part "$part" "$3" "$4")
    if [ "$stage" != "complete" ]; then
        local resume=0
        [ "$stage" = "resume" ] && resume=1

        # Written before the first byte, so a transfer interrupted at any point leaves a staging
        # file that says what it is. Written on a resume too, which is a no-op by construction -
        # prepare_part only returns "resume" when the sidecar already says exactly this.
        printf '%s' "$4" > "$(part_id_path "$part")"

        local rc
        transfer_file "$1" "$part" "$resume" "$5" "$6"
        rc=$?

        # A resume the other end will not honor fails where a fresh transfer would have worked,
        # and the leftover the user cannot see would make every later attempt fail the same way.
        # So that case is spent once, dropped, and retried from the top.
        #
        # ONLY THAT CASE. This used to fire on any nonzero status from a resumed transfer, which
        # quietly made resume useless on the connections that need it most: a link that drops
        # after two hours returns 56, and deleting the partial on that reading means the next
        # attempt starts at zero and drops again at the same place. Progress could never exceed
        # what one unbroken connection managed. 33 is "server does not support byte ranges" and
        # 36 is "cannot continue this download"; every other status leaves the bytes alone.
        case "$rc" in
            33|36)
                if stop_requested; then return "$rc"; fi
                echo "resume refused (curl exit $rc) - retrying from the start"
                part_drop "$part"
                printf '%s' "$4" > "$(part_id_path "$part")"
                transfer_file "$1" "$part" 0 "$5" "$6"
                rc=$?
                ;;
        esac

        if [ "$rc" != 0 ]; then
            fetch_detail="transfer error ${rc}"
            return "$rc"
        fi
    fi

    # The checksum, only for a file of the declared size: a wrong size is commit_part's to
    # report, and needs no seconds of hashing to see. A mismatch drops the bytes, since resuming
    # from a wrong file can only produce another one.
    local have_bytes
    have_bytes=$(/usr/bin/stat -f%z -L "$part" 2>/dev/null || echo 0)
    if [ -n "$7" ] && { [ -z "$3" ] || [ "$have_bytes" = "$3" ]; }; then
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Checking ${2##*/} against the checksum Hugging Face published…"
        local got_sha
        got_sha="$(gguf_sha256 "$part")"
        if [ "$got_sha" != "$7" ]; then
            echo "checksum mismatch on $part: got '$got_sha', expected '$7'"
            part_drop "$part"
            fetch_detail="the download did not match the checksum Hugging Face published"
            return 1
        fi
    fi

    local commit_rc
    commit_part "$part" "$2" "$3"
    commit_rc=$?
    if [ "$commit_rc" = "1" ]; then
        fetch_detail="the download did not match the size the server declared"
        return "$commit_rc"
    fi
    if [ "$commit_rc" != 0 ]; then
        fetch_detail="the download could not be moved into place"
        return "$commit_rc"
    fi
    pb_set "$PB_DL_PARTIAL" ""
    return 0
}

# share_part <source> <final> <expected-bytes> <sha256> -> 0 when <final> is in place as a clone
# of <source>, which has the same contents (aichat.model.sharing.library.sh). Staged and
# committed like a download, so a failure leaves nothing at the model's name. 1 when the source
# no longer has the recorded contents or the clone fails; the caller then downloads the part.
share_part() {
    local part="${2}.part"
    # Asked again now: the record vouched for the source when the plan was made, and a file can
    # change in the seconds between.
    local source_sha="$(gguf_hash_recorded "$1")"
    if [ "$source_sha" != "$4" ]; then
        echo "share: $1 no longer has the recorded checksum"
        return 1
    fi
    part_drop "$part"
    /bin/mkdir -p "$(/usr/bin/dirname "$2")"
    gguf_clone_file "$1" "$part"
    local clone_rc=$?
    if [ "$clone_rc" -ne 0 ]; then
        echo "share: clone of $1 failed"
        part_drop "$part"
        return 1
    fi
    commit_part "$part" "$2" "$3"
    local commit_rc=$?
    [ "$commit_rc" -eq 0 ] || return 1
    gguf_hash_record "$4" "$2" 1
    gguf_hash_record "$4" "$1" 1
    return 0
}

# == GGUF: one quant file, or every part of a split one ========================
# A split model (see "Split GGUF models" in aichat.library.sh) is selected by its first part and
# downloaded whole: every part, into the same folder, under its own name, because that is where
# and how llama-server looks for the others. Each part goes through the same staged, size-checked,
# resumable transfer as a single file does. Parts are committed one at a time, and that is safe:
# model_engine does not call a split model a model until its last part is in place, so a model
# that is half here is never listed or loaded.
download_gguf() {
    local filename="$OMC_ACTIONUI_TABLE_213_COLUMN_3_VALUE"
    echo "GGUF file: $filename"
    if [ -z "$filename" ]; then
        echo "Missing filename, aborting"
        exit 0
    fi

    # The first part (or the one file) is what the picker lists and what the operation is named by.
    local dest_path="${hf_cache}/${filename}"
    local parts="$(gguf_part_paths "$filename")"
    local part_count="$(printf '%s\n' "$parts" | /usr/bin/awk 'NF { n++ } END { print n + 0 }')"
    echo "Destination: $dest_path  (${part_count} file(s))"

    # The repository's DFlash drafter, when its box is checked for a model (not for the drafter
    # itself): fetched after the model's parts, through the same probe, disk check and staged
    # transfer, then linked (link_downloaded_drafter). part_count stays the model's own.
    local tab="$(printf '\t')"
    local drafter_path=""
    if [ "${OMC_ACTIONUI_VIEW_215_VALUE:-false}" = "true" ] && ! hf_is_drafter_name "$filename"; then
        local drafter_entry="$(pb_get "$(hf_drafter_key)")"
        [ -n "$drafter_entry" ] && drafter_path="${drafter_entry#*$tab}"
    fi
    local files="$parts"
    [ -n "$drafter_path" ] && files="${parts}
${drafter_path}"
    echo "Drafter: ${drafter_path:-none}"

    # Commit to a download: make the window cancellable for the whole operation.
    trap cleanup_dl_state EXIT
    pb_set "$PB_DL_DEST" "$dest_path"
    pb_set "$PB_DL_FILE" "$filename"
    pb_set "$PB_DL_STOP" ""
    pb_set "$PB_DL_PID" ""

    # Probe size AND identity of every part, one request each. The ETag is what lets a leftover
    # staging file be resumed against the revision it actually came from - see prepare_part.
    # The results go into plan, one "<size><TAB><etag><TAB><sha256><TAB><source><TAB><part>" line
    # per part. The part is last, since it is the one field from the server that can hold a
    # space; <source> is a file already on this Mac with the same contents, or "-", like a size,
    # ETag or checksum not declared.
    "$dialog_tool" "$window_uuid" $DOWNLOAD_BTN_ID omc_disable
    "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Checking download size…"
    local plan=""
    local total_bytes=0
    local sizes_known=1
    local missing_bytes=0
    local missing_files=0
    local part part_enc part_url headers probe_rc part_bytes part_id part_sha part_source have
    local needs_part
    local probe_index=0
    while IFS= read -r part; do
        [ -n "$part" ] || continue
        probe_index=$((probe_index + 1))
        # URL-encode the name (spaces/#/?/% ) so an unusual quant name does not break the URL.
        part_enc="$(printf '%s' "$part" | /usr/bin/sed 's/%/%25/g; s/ /%20/g; s/#/%23/g; s/?/%3F/g')"
        part_url="https://huggingface.co/${repo_id}/resolve/main/${part_enc}"
        headers="$("$hf_curl" -fsSIL "$part_url" 2>/dev/null)"
        probe_rc=$?
        headers="$(printf '%s\n' "$headers" | /usr/bin/tr -d '\r')"
        # curl exit 22 is an HTTP error (404 for a part the repository does not have). For a
        # split model that means it can never be downloaded whole, so refuse before fetching
        # anything: parts fetched for a model that cannot complete are GBs nothing lists, loads
        # or deletes. Other failures (network) go on as before and fail, resumably, in transfer.
        if [ "$part" = "$drafter_path" ] && [ "$probe_rc" = 22 ]; then
            echo "probe of the drafter ${part} failed with HTTP error - refusing, as asked for both"
            reset_ui
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Its DFlash drafter (${part##*/}) is not available from Hugging Face. Nothing was downloaded. Uncheck the drafter box to download the model alone."
            exit 1
        fi
        if [ "$part_count" -gt 1 ] && [ "$probe_rc" = 22 ]; then
            echo "probe of ${part} failed with HTTP error - refusing a split model that cannot complete"
            reset_ui
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Part ${probe_index} of ${part_count} (${part##*/}) is not available from Hugging Face, so this model cannot be downloaded whole. Nothing was downloaded."
            exit 1
        fi
        part_bytes="$(printf '%s\n' "$headers" \
            | /usr/bin/awk '/^[Cc]ontent-[Ll]ength:/{len=$2} END{print len}')"
        part_id="$(printf '%s\n' "$headers" \
            | /usr/bin/awk '/^[Ee][Tt]ag:/{tag=$2} END{print tag}' | /usr/bin/tr -d '"')"
        # The file's SHA-256 checksum, which Hugging Face sends as X-Linked-Etag (see
        # aichat.model.sharing.library.sh). Anything that is not a checksum is ignored.
        part_sha="$(printf '%s\n' "$headers" \
            | /usr/bin/awk '/^[Xx]-[Ll]inked-[Ee][Tt]ag:/{tag=$2} END{print tag}' | /usr/bin/tr -d '"')"
        gguf_is_sha256 "$part_sha" || part_sha=""
        echo "Part ${part}: bytes '${part_bytes}'  etag: '${part_id}'  sha256: '${part_sha}'"
        if stop_requested; then stop_exit "cancelled during size probe"; fi

        # An unknown size is normalized to empty, which is what tells prepare_part it has
        # nothing to judge a leftover against and the progress bar that there is no percentage.
        case "$part_bytes" in
            ''|*[!0-9]*|0) part_bytes=""; sizes_known=0 ;;
            *) total_bytes=$((total_bytes + part_bytes)) ;;
        esac

        # Already here? Asked by SIZE rather than by "a file with that name exists", which is
        # what let a truncated download from an older build sit here forever: this path called
        # it cached and never offered to repair it, so the picker went on listing a corrupt model
        # that clicking Download could not fix. A local file that is not the length the server
        # declares is not the file the user just asked for.
        #
        # With no declared length there is nothing to compare, so an existing file is taken at
        # face value - the old behavior, kept for the case where it is the only behavior available.
        needs_part=0
        if [ -f "${hf_cache}/${part}" ]; then
            have=$(/usr/bin/stat -f%z -L "${hf_cache}/${part}" 2>/dev/null || echo 0)
            if [ -n "$part_bytes" ] && [ "$have" != "$part_bytes" ]; then
                echo "cached ${part} is $have bytes, server says $part_bytes - fetching it again"
                needs_part=1
            fi
        else
            needs_part=1
        fi

        # A part this Mac already has under another name, in another model, is cloned rather
        # than downloaded (aichat.model.sharing.library.sh): no transfer and no disk space. It
        # costs no space, so it is left out of the disk preflight below. If the clone fails
        # after all, the part is downloaded; the preflight did not count it, and a download
        # that then runs out of space fails resumably, like any other.
        part_source=""
        if [ "$needs_part" = 1 ]; then
            missing_files=$((missing_files + 1))
            if [ -n "$part_sha" ] && [ -n "$part_bytes" ]; then
                "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Checking whether ${part##*/} is already on this Mac…"
                part_source="$(gguf_find_identical "$part_sha" "$part_bytes" "${hf_cache}/${part}")"
            fi
            if [ -n "$part_source" ]; then
                echo "identical to ${part_source} - will share its storage"
            elif [ -n "$part_bytes" ]; then
                missing_bytes=$((missing_bytes + part_bytes))
            fi
        fi
        # "-" stands for an unknown size, ETag, checksum or source. An empty field cannot be
        # written: a tab is whitespace to read, so two tabs in a row read as one and every later
        # field shifts.
        plan="${plan}${part_bytes:--}${tab}${part_id:--}${tab}${part_sha:--}${tab}${part_source:--}${tab}${part}
"
    done <<EOF
$files
EOF

    if [ "$missing_files" -eq 0 ]; then
        echo "Already cached: $dest_path"
        local linked_text=""
        [ -n "$drafter_path" ] && linked_text=" $(link_downloaded_drafter "$dest_path" "${hf_cache}/${drafter_path}")"
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Already downloaded.${linked_text} Load \"${filename%.gguf}\" from the model picker (Select Model)."
        exit 0
    fi

    # Disk preflight (see DISK_HEADROOM_GB), against what is still missing: a resume of a split
    # model that already has one part must not be charged for it again.
    local safety_headroom=$((DISK_HEADROOM_GB * 1024 * 1024 * 1024))
    if [ "$missing_bytes" -gt 0 ]; then
        local avail_bytes="$(volume_available_bytes)"
        local needed=$((missing_bytes + safety_headroom))
        if [ "$avail_bytes" -lt "$needed" ] 2>/dev/null; then
            reset_ui
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Select a model from the list."
            "$alert" --level caution --title "Not Enough Disk Space" \
                "Not enough disk space to safely download this model.

Still to download: $(format_bytes "$missing_bytes")
System headroom:  $(format_bytes "$safety_headroom")
Available space:  $(format_bytes "$avail_bytes")

macOS needs free space for swap files and system caches. Free up space and try again."
            exit 0
        fi
    fi

    # (No RAM preflight here: this is a pure download now, and the load-time RAM warning
    # lives in the model picker's OK handler.)

    # Download.
    "$dialog_tool" "$window_uuid" $PROGRESS_ID omc_show
    "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID omc_show
    /bin/mkdir -p "$hf_cache"

    # The progress bar runs across all parts. The running label is transfer_file's to write;
    # this is only the state it starts in. Without every part's size there is no whole to show
    # a percentage of.
    local grand_total=""
    if [ "$sizes_known" -eq 1 ] && [ "$total_bytes" -gt 0 ]; then
        grand_total="$total_bytes"
        "$dialog_tool" "$window_uuid" $PROGRESS_ID omc_set_property "total" "100"
        "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID "0 B / $(format_bytes "$total_bytes") (0%)"
    else
        "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID "Downloading…"
    fi

    local base_done=0
    local index=0
    local fetch_rc
    local share_rc
    while IFS="$tab" read -r part_bytes part_id part_sha part_source part; do
        [ -n "$part" ] || continue
        [ "$part_bytes" = "-" ] && part_bytes=""
        [ "$part_id" = "-" ] && part_id=""
        [ "$part_sha" = "-" ] && part_sha=""
        [ "$part_source" = "-" ] && part_source=""
        index=$((index + 1))
        if stop_requested; then stop_exit "stopped before $part"; fi

        # A part already here at its declared size (the check above) is skipped, so a split
        # download that failed on its second part resumes there.
        if [ -f "${hf_cache}/${part}" ]; then
            have=$(/usr/bin/stat -f%z -L "${hf_cache}/${part}" 2>/dev/null || echo 0)
            if [ -z "$part_bytes" ] || [ "$have" = "$part_bytes" ]; then
                echo "skip (complete): $part"
                base_done=$((base_done + have))
                continue
            fi
        fi

        if [ -n "$part_source" ]; then
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "${part##*/} is already on this Mac, in $(/usr/bin/basename "$part_source"). Sharing its storage instead of downloading it…"
            share_part "$part_source" "${hf_cache}/${part}" "$part_bytes" "$part_sha"
            share_rc=$?
            if [ "$share_rc" -eq 0 ]; then
                echo "shared: $part with $part_source"
                base_done=$((base_done + ${part_bytes:-0}))
                continue
            fi
            echo "could not share $part with $part_source - downloading it instead"
        fi

        if [ "$part" = "$drafter_path" ]; then
            STOP_DETAIL=" The model is complete and can be loaded; its DFlash drafter was not downloaded or linked."
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Downloading its DFlash drafter, ${part##*/}, from Hugging Face..."
        elif [ "$part_count" -gt 1 ]; then
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Downloading ${part} (part ${index} of ${part_count}) from Hugging Face..."
        else
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Downloading ${part} from Hugging Face…"
        fi
        part_enc="$(printf '%s' "$part" | /usr/bin/sed 's/%/%25/g; s/ /%20/g; s/#/%23/g; s/?/%3F/g')"
        fetch_verified "https://huggingface.co/${repo_id}/resolve/main/${part_enc}" \
            "${hf_cache}/${part}" "$part_bytes" "$part_id" "$base_done" "$grand_total" "$part_sha"
        fetch_rc=$?
        # Recorded once it is in place and checked, so the next model that has this file as a
        # part can share it.
        if [ "$fetch_rc" = 0 ] && [ -n "$part_sha" ]; then
            gguf_hash_record "$part_sha" "${hf_cache}/${part}" 0
        fi

        if stop_requested; then stop_exit "stopped during download"; fi

        if [ "$fetch_rc" != 0 ]; then
            echo "download failed on ${part}: $fetch_detail"
            reset_ui
            # The partial is KEPT, under its staging name where nothing will offer it as a model,
            # so selecting Download again picks up where this left off. The old code deleted it
            # and sent the user back to zero bytes. Parts already finished stay too, and a split
            # model with a part missing is not listed as a model meanwhile.
            # Unless the bytes were wrong (a size or checksum that did not match), which are
            # dropped: resuming from them could only produce another wrong file.
            local retry_text="What was downloaded is kept - select Download again to resume. Check your internet connection and try again."
            if [ ! -f "${hf_cache}/${part}.part" ]; then
                retry_text="Select Download again to start this file over."
            fi
            if [ "$part" = "$drafter_path" ]; then
                "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "The model is here, but the download of its DFlash drafter failed (${fetch_detail}).

${retry_text}"
            elif [ "$part_count" -gt 1 ]; then
                "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Download failed on part ${index} of ${part_count} (${fetch_detail}).

${retry_text}"
            else
                "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Download failed (${fetch_detail}).

${retry_text}"
            fi
            exit 1
        fi
        base_done=$((base_done + ${part_bytes:-0}))
    done <<EOF
$plan
EOF

    # Success is what is on disk, not that the loop ended: a part the loop skipped by mistake
    # would otherwise be reported as downloaded while the model cannot load.
    local still_missing
    still_missing="$(gguf_parts_missing "$dest_path")"
    if [ -n "$still_missing" ]; then
        echo "download ended with files missing: $still_missing"
        reset_ui
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Download incomplete: $(printf '%s\n' "$still_missing" | /usr/bin/awk 'NF { n++ } END { print n + 0 }') of ${part_count} file(s) did not arrive. Select Download again to retry."
        exit 1
    fi

    echo "Download complete: $dest_path"
    local drafter_text=""
    if [ -n "$drafter_path" ]; then
        if [ -f "${hf_cache}/${drafter_path}" ]; then
            drafter_text="$(link_downloaded_drafter "$dest_path" "${hf_cache}/${drafter_path}")"
        else
            drafter_text="Its DFlash drafter did not arrive; select Download again to fetch it."
        fi
    fi
    download_finished "${filename%.gguf}" "$drafter_text"
}

# ══ MLX: whole repo tree ══════════════════════════════════════════════════════
download_mlx() {
    local dest_dir="$hf_cache"
    manifest="${TMPDIR:-/tmp}/aichatv2_hf_manifest_$$.tsv"
    echo "Destination dir: $dest_dir"

    # No "is it already here" shortcut before the file list, and that is the fix for a second
    # way a corrupt model used to become permanent. The check that stood here asked
    # mlx_shards_complete, which tests that every shard NAME exists - so a shard left truncated
    # at its real name by an older build satisfied it, this path reported the model as already
    # downloaded, and the loop below, whose per-file size check would have repaired it, was
    # never reached. The question is asked from the manifest instead, where there are sizes to
    # ask it with (see "nothing missing" below).

    # Commit to a download (cancellable from here, including the tree fetch / preflight window).
    trap cleanup_dl_state EXIT
    pb_set "$PB_DL_DEST" "$dest_dir"
    pb_set "$PB_DL_FILE" "$name"
    pb_set "$PB_DL_STOP" ""
    pb_set "$PB_DL_PID" ""

    # Fetch the repo file tree.
    "$dialog_tool" "$window_uuid" $DOWNLOAD_BTN_ID omc_disable
    "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Reading file list for ${name}…"
    local tree_json="${TMPDIR:-/tmp}/aichatv2_hf_tree_$$.json"
    local http_code="$("$hf_curl" -fsSL \
        "https://huggingface.co/api/models/${repo_id}/tree/main?recursive=true" \
        -o "$tree_json" -w '%{http_code}' 2>/dev/null)"
    if stop_requested; then rm -f "$tree_json"; stop_exit "cancelled during tree fetch"; fi
    if [ "$http_code" != "200" ] || [ ! -s "$tree_json" ]; then
        echo "HF tree API error: HTTP $http_code"
        reset_ui
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Could not read the model file list (HTTP ${http_code}). Check your connection and try again."
        rm -f "$tree_json"
        exit 1
    fi

    # Build a manifest of downloadable files as "<size><TAB><relpath>" lines. A temp file (not a
    # shell array) keeps this portable and lets the download loop read it with a subshell-free
    # `while read < file` so the byte counter persists.
    #
    # Three fields per line, not two: the git object id rides along as the file's IDENTITY, which
    # is what lets a staging file left by an earlier attempt be resumed against the revision it
    # came from rather than spliced onto a newer one (see prepare_part). The path stays LAST,
    # because it is the only field that can contain a space.
    : > "$manifest"
    local entries="$("$plister" get count "$tree_json" / 2>/dev/null)"
    local total_bytes=0
    local missing_bytes=0
    local missing_files=0
    local weights_bytes=0
    local file_count=0
    local tab="$(printf '\t')"
    local k=0
    while [ "$k" -lt "$entries" ]; do
        local etype="$("$plister" get value "$tree_json" "/$k/type" 2>/dev/null)"
        local epath="$("$plister" get value "$tree_json" "/$k/path" 2>/dev/null)"
        local esize="$("$plister" get value "$tree_json" "/$k/size" 2>/dev/null)"
        local eoid="$("$plister" get value "$tree_json" "/$k/oid" 2>/dev/null)"
        [ -n "$esize" ] && [ "$esize" -gt 0 ] 2>/dev/null || esize=0
        k=$((k + 1))
        [ "$etype" = "file" ] || continue
        case "${epath##*/}" in ""|.gitattributes) continue ;; esac
        printf '%s%s%s%s%s\n' "$esize" "$tab" "$eoid" "$tab" "$epath" >> "$manifest"
        file_count=$((file_count + 1))
        total_bytes=$((total_bytes + esize))
        case "$epath" in *.safetensors) weights_bytes=$((weights_bytes + esize)) ;; esac

        # What this download would actually have to fetch. A file already on disk at exactly its
        # expected size costs nothing; one that is there at the WRONG size costs all of it,
        # because it is going to be fetched again.
        #
        # ABSENCE IS COUNTED SEPARATELY FROM SIZE, and not as a nicety: a listing entry with no
        # size (or zero) normalizes to 0 above, so comparing sizes alone would score a file that
        # is not there at all as costing nothing - and with every other file present, the "nothing
        # missing" test below would call the model complete while one of its files had never
        # arrived. The HF listing always gives sizes, so this is the guard for the day it does not.
        #
        # It errs toward fetching: a NON-empty file whose entry is sizeless reads as the wrong
        # size and is fetched again on every press, since there is no length that would let it
        # read as right. Safe rather than tidy - a sizeless entry also disables the commit-time
        # size guard, so the one thing worth being sure of is that the bytes came from here.
        if [ ! -f "${dest_dir}/${epath}" ]; then
            missing_bytes=$((missing_bytes + esize))
            missing_files=$((missing_files + 1))
        else
            local ehave
            ehave=$(/usr/bin/stat -f%z -L "${dest_dir}/${epath}" 2>/dev/null || echo 0)
            if [ "$ehave" != "$esize" ]; then
                missing_bytes=$((missing_bytes + esize))
                missing_files=$((missing_files + 1))
            fi
        fi
    done
    rm -f "$tree_json"

    echo "Files: ${file_count}  total=${total_bytes}B  weights=${weights_bytes}B  missing=${missing_files} files / ${missing_bytes}B"
    if [ "$file_count" -eq 0 ]; then
        reset_ui
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "This repository has no downloadable files."
        exit 1
    fi

    # Nothing missing: every file is present at the size the listing gives for it. This is the
    # "already downloaded" the name-based check used to make before the listing existed, now
    # made from the sizes that are the only thing able to tell a whole shard from a truncated one.
    if [ "$missing_files" -eq 0 ]; then
        echo "Model already complete: $dest_dir"
        reset_ui
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Already downloaded. Load \"$(model_display_label "$dest_dir")\" from the model picker (Select Model)."
        exit 0
    fi

    # Disk preflight (see DISK_HEADROOM_GB), against what is still MISSING rather than the whole
    # tree. Charging a resume for the bytes it already has would refuse a download that needs one
    # more shard on a disk with room for exactly that - and now that "already complete" is
    # decided above, the whole-tree figure could refuse a model with nothing left to fetch at all.
    local safety_headroom=$((DISK_HEADROOM_GB * 1024 * 1024 * 1024))
    if [ "$missing_bytes" -gt 0 ]; then
        local avail_bytes="$(volume_available_bytes)"
        local needed=$((missing_bytes + safety_headroom))
        if [ "$avail_bytes" -lt "$needed" ] 2>/dev/null; then
            reset_ui
            "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Select a model from the list."
            "$alert" --level caution --title "Not Enough Disk Space" \
                "Not enough disk space to safely download this model.

Still to download: $(format_bytes "$missing_bytes")
System headroom:  $(format_bytes "$safety_headroom")
Available space:  $(format_bytes "$avail_bytes")

macOS needs free space for swap files and system caches. Free up space and try again."
            exit 0
        fi
    fi
    if stop_requested; then stop_exit "cancelled during preflight"; fi

    # (No RAM preflight here: pure download; the model picker's OK handler owns the
    # load-time RAM warning.)

    # Download all files sequentially.
    "$dialog_tool" "$window_uuid" $PROGRESS_ID omc_show
    "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID omc_show
    "$dialog_tool" "$window_uuid" $PROGRESS_ID omc_set_property "total" "100"
    "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Downloading ${name} from Hugging Face…"
    /bin/mkdir -p "$dest_dir"

    local base_done=0
    local dl_failed=""
    # Read via redirect (NOT a pipe) so base_done persists in this shell.
    local rel eoid
    while IFS="$tab" read -r esize eoid rel; do
        [ -n "$rel" ] || continue
        if stop_requested; then stop_exit "stopped before $rel"; fi
        local out="${dest_dir}/${rel}"
        /bin/mkdir -p "$(/usr/bin/dirname "$out")"

        # Skip a file already present at its full expected size (resume a partial run).
        if [ -f "$out" ] && [ "$esize" -gt 0 ] 2>/dev/null; then
            local have="$(/usr/bin/stat -f%z -L "$out" 2>/dev/null || echo 0)"
            if [ "$have" -eq "$esize" ]; then
                echo "skip (complete): $rel"
                base_done=$((base_done + esize))
                continue
            fi
        fi

        # URL-encode spaces and a few reserved chars in the repo-relative path (keep slashes).
        local rel_enc="$(printf '%s' "$rel" | /usr/bin/sed 's/%/%25/g; s/ /%20/g; s/#/%23/g; s/?/%3F/g')"

        echo "downloading: $rel (${esize}B)"
        local fetch_rc
        fetch_verified "https://huggingface.co/${repo_id}/resolve/main/${rel_enc}" \
            "$out" "$esize" "$eoid" "$base_done" "$total_bytes"
        fetch_rc=$?

        if stop_requested; then stop_exit "stopped during $rel"; fi
        if [ "$fetch_rc" != 0 ]; then
            echo "failed on $rel: $fetch_detail"
            dl_failed="$rel"
            break
        fi
        base_done=$((base_done + esize))
    done < "$manifest"

    if [ -n "$dl_failed" ]; then
        # Nothing to remove: every file that got here is either whole and at its real name, or
        # still under its staging name, where the next attempt will resume it. That is the whole
        # point of the staging - this used to delete the file that failed, because it was sitting
        # at its real name looking like a shard.
        reset_ui
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Download failed on ${dl_failed} (${fetch_detail}). What was downloaded is kept - select Download again to resume.

Check your internet connection and try again."
        exit 1
    fi

    if ! mlx_shards_complete "$dest_dir"; then
        echo "Downloaded tree is missing config.json or safetensors shards"
        reset_ui
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "The downloaded repository is missing config.json or its safetensors weights and cannot be loaded."
        exit 1
    fi

    echo "Download complete: $dest_dir"
    download_finished "$(model_display_label "$dest_dir")"
}

# ══ Dispatch ══════════════════════════════════════════════════════════════════
manifest=""
case "$fmt" in
    mlx)  download_mlx ;;
    gguf) download_gguf ;;
    *)
        echo "No format recorded for this selection"
        "$dialog_tool" "$window_uuid" $INFO_TEXT_ID "Select a model from the list."
        exit 0
        ;;
esac
