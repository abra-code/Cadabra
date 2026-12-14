#!/bin/bash
# aichat.select.local.model.identical.sh
# Find Identical Files: the square.on.square button under the model picker's list. Finds model
# files that are identical copies of one another and, when the user agrees, stores them once.
#
# Publishers repeat files across quantizations (the same 11.5 GB lookup table is the second part
# of 15 of Unsloth's Qwen4-35B-A3B quants), and a model downloaded before Cadabra cloned such
# files, or by another app, holds its own copy. The downloader shares new files as they arrive
# (aichat.model.sharing.library.sh); this is the same for the files already here.
#
# The click starts the check, with no question first:
#   1. Every .gguf under the model folders is listed with its size. Only files whose exact size
#      another file also has can be identical, which is usually a handful.
#   2. Files that already share storage (one APFS clone id) need no reading.
#   3. The rest are hashed, with a progress bar in bytes and a Stop button. A file the checksum
#      record vouches for (unchanged since it was recorded) is not read again, and every finished
#      file is recorded, so a stopped check continues where it stopped.
#   4. The result is announced: none found, or the identical files with the space that storing
#      them once frees, and a choice to do it.
#   5. Each file is replaced by a clone of the one kept, made under a temporary name beside it,
#      checked to be a clone, then renamed over it. Every model keeps working, and each can still
#      be deleted on its own.
#
# Nothing here runs in the background or without the click, and only APFS disks are touched:
# elsewhere cp -c makes a full copy, which frees nothing.
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.library.sh"

echo "[$(/usr/bin/basename "$0")]"

PROGRESS_ROW_ID=25
FIND_BTN_ID=26
PROGRESS_ID=27
PROGRESS_LABEL_ID=28
IDENTICAL_RUNNING_TTL=7200

dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
window_uuid="$OMC_ACTIONUI_WINDOW_UUID"
running_key="$(identical_running_key "$window_uuid")"
stop_key="$(identical_stop_key "$window_uuid")"
pid_key="$(identical_pid_key "$window_uuid")"

# One run per window. The stamp is epoch-suffixed and TTL-bounded, as the benchmark's is, so a
# killed handler (SIGKILL skips the trap) cannot block the button for good.
prev="$(pb_get "$running_key")"
case "$prev" in
    ''|*[!0-9]*) ;;
    *)
        if [ $(( $(/bin/date +%s) - prev )) -le "$IDENTICAL_RUNNING_TTL" ]; then
            echo "a check is already running in this window"
            exit 0
        fi
        echo "ignoring stale running stamp" ;;
esac
pb_set "$running_key" "$(/bin/date +%s)"
pb_set "$stop_key" ""

work_dir="$cadabra_run_dir/identical-$$"
/bin/mkdir -p "$work_dir"
finish() {
    pb_set "$running_key" ""
    pb_set "$pid_key" ""
    pb_set "$stop_key" ""
    "$dialog_tool" "$window_uuid" $PROGRESS_ROW_ID omc_hide
    "$dialog_tool" "$window_uuid" $FIND_BTN_ID omc_enable
    /bin/rm -rf "$work_dir"
}
trap finish EXIT
"$dialog_tool" "$window_uuid" $FIND_BTN_ID omc_disable

stop_requested() { [ "$(pb_get "$stop_key")" = "1" ]; }

# announce <text> - the result, in an alert the user dismisses.
announce() {
    "$alert" --level note --title "Identical Model Files" "$1"
}

# file_label <path> -> how the alerts name a file: its model, and which part of it.
file_label() {
    local _name="$(gguf_model_name "$1")"
    local _index="$(gguf_split_index "$1")"
    if [ -n "$_index" ]; then
        printf '%s part %s\n' "$_name" "$_index"
    else
        printf '%s\n' "$_name"
    fi
}

tab="$(printf '\t')"

# ── 1. Files whose size another file has too, on a disk that can clone ────────
gguf_identical_listing > "$work_dir/listing"
/usr/bin/awk -F'\t' 'NR == FNR { n[$1 FS $2]++; next } n[$1 FS $2] > 1' \
    "$work_dir/listing" "$work_dir/listing" > "$work_dir/same"
: > "$work_dir/apfs"
checked_devices=""
while IFS="$tab" read -r device bytes path; do
    case " $checked_devices " in *" $device "*) continue ;; esac
    checked_devices="$checked_devices $device"
    gguf_volume_clones "$path" && printf '%s\n' "$device" >> "$work_dir/apfs"
done < "$work_dir/same"
/usr/bin/awk -F'\t' 'NR == FNR { ok[$1] = 1; next } ($1 in ok)' \
    "$work_dir/apfs" "$work_dir/same" > "$work_dir/candidates"
candidate_count="$(/usr/bin/awk 'END { print NR }' "$work_dir/candidates")"
echo "same-size files on clone-capable disks: $candidate_count"

no_identical_text="No model files are identical copies of one another."
if [ "$candidate_count" -lt 2 ]; then
    announce "$no_identical_text"
    exit 0
fi

# ── 2. Their clone ids, so files that already share storage are read once ─────
# The link count too: a file with two names (hard links) has one clone id and a clone count of
# 1 for both. Replacing one name would end the link, and free nothing while the other name, maybe
# outside the model folders, keeps the file. Such a file is never replaced (identical_plan.awk).
set --
: > "$work_dir/linked"
while IFS="$tab" read -r device bytes path; do
    set -- "$@" "$path"
    links="$(/usr/bin/stat -f '%l' "$path" 2>/dev/null)"
    printf '%s\t%s\t%s\t%s\n' "$device" "$bytes" "$links" "$path" >> "$work_dir/linked"
done < "$work_dir/candidates"
file_identity clones "$@" > "$work_dir/ids"
# device TAB bytes TAB clone id TAB clone count TAB links TAB path, for files whose clone id was
# read.
/usr/bin/awk -F'\t' 'NR == FNR { if ($1 != "-") { id[$3] = $1; count[$3] = $2 }; next }
    ($4 in id) { print $1, $2, id[$4], count[$4], $3, $4 }' OFS='\t' \
    "$work_dir/ids" "$work_dir/linked" > "$work_dir/cands"
# One file per clone id, only in size groups that hold two or more clone ids.
/usr/bin/awk -F'\t' 'NR == FNR { if (!seen[$1 FS $2 FS $3]++) ids[$1 FS $2]++; next }
    ids[$1 FS $2] > 1 && !rep[$1 FS $2 FS $3]++' \
    "$work_dir/cands" "$work_dir/cands" > "$work_dir/reps"

# ── 3. Hash what the record does not vouch for ────────────────────────────────
set --
hash_bytes=0
while IFS="$tab" read -r device bytes clone_id clone_count links path; do
    [ -n "$(gguf_hash_recorded "$path")" ] && continue
    set -- "$@" "$path"
    hash_bytes=$((hash_bytes + bytes))
done < "$work_dir/reps"
hash_total=$#
echo "files to hash: $hash_total ($hash_bytes bytes)"

if [ "$hash_total" -gt 0 ]; then
    py="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
    tool="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/file_identity.py"
    "$dialog_tool" "$window_uuid" $PROGRESS_ID 0
    "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID "Checking model files…"
    "$dialog_tool" "$window_uuid" $PROGRESS_ROW_ID omc_show
    : > "$work_dir/results"
    "$py" -I -B "$tool" sha256 --status "$work_dir/status" "$@" > "$work_dir/results" 2>/dev/null &
    hash_pid=$!
    pb_set "$pid_key" "$hash_pid"
    hash_files=""
    for path in "$@"; do
        hash_files="${hash_files}${path}
"
    done
    while kill -0 "$hash_pid" 2>/dev/null; do
        if stop_requested; then
            kill "$hash_pid" 2>/dev/null
            break
        fi
        done_bytes="$(/bin/cat "$work_dir/status" 2>/dev/null)"
        case "$done_bytes" in ''|*[!0-9]*) done_bytes=0 ;; esac
        pct=0
        [ "$hash_bytes" -gt 0 ] && pct=$((done_bytes * 100 / hash_bytes))
        [ "$pct" -gt 100 ] && pct=100
        finished="$(/usr/bin/awk 'END { print NR }' "$work_dir/results")"
        current=$((finished + 1))
        [ "$current" -gt "$hash_total" ] && current="$hash_total"
        current_path="$(printf '%s' "$hash_files" | /usr/bin/sed -n "${current}p")"
        "$dialog_tool" "$window_uuid" $PROGRESS_ID "$pct"
        "$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID \
            "Checking ${current} of ${hash_total}: ${current_path##*/} ($(format_bytes "$done_bytes") of $(format_bytes "$hash_bytes"))"
        /bin/sleep 0.5
    done
    wait "$hash_pid" 2>/dev/null
    pb_set "$pid_key" ""
    # Every finished file is recorded, a stopped run's included: the next check skips them. Only
    # while it still has the size and time it had when it was read: one written to since then
    # no longer has that checksum.
    while IFS="$tab" read -r kind sha read_stamp path; do
        [ "$kind" = "sha256" ] || continue
        [ "$(gguf_file_stamp "$path")" = "$read_stamp" ] || continue
        gguf_hash_record "$sha" "$path" 0
    done < "$work_dir/results"
    if stop_requested; then
        echo "stopped by the user"
        exit 0
    fi
fi

# ── 4. The identical files, and what storing them once frees ──────────────────
# The clone ids are read again: a checksum stands for every file of its clone id only when the
# file it was read from kept that id through the reading. A file that shares its storage gets a
# new id when it is written to, so other files of its old id may not hold what was read.
set --
while IFS="$tab" read -r device bytes clone_id clone_count links path; do
    set -- "$@" "$path"
done < "$work_dir/reps"
file_identity clones "$@" > "$work_dir/ids_after"
: > "$work_dir/repsha"
while IFS="$tab" read -r device bytes clone_id clone_count links path; do
    # The path through the environment, not -v: awk -v reads backslashes in it as escapes.
    id_after="$(IDENTICAL_PATH="$path" /usr/bin/awk -F'\t' \
        '$3 == ENVIRON["IDENTICAL_PATH"] { print $1; exit }' "$work_dir/ids_after")"
    [ "$id_after" = "$clone_id" ] || continue
    sha="$(gguf_hash_recorded "$path")"
    [ -n "$sha" ] || continue
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sha" "$device" "$bytes" "$clone_id" "$clone_count" "$path" \
        >> "$work_dir/repsha"
done < "$work_dir/reps"
/usr/bin/awk -f "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/identical_plan.awk" \
    "$work_dir/repsha" "$work_dir/cands" | /usr/bin/sort -s -t "$tab" -k1,5 > "$work_dir/plan"

frees_total=0
list_text=""
last_sha=""
while IFS="$tab" read -r sha bytes source_path source_id clone_id frees path; do
    frees_total=$((frees_total + frees))
    if [ "$sha" != "$last_sha" ]; then
        list_text="${list_text}
$(format_bytes "$bytes") each:
  $(file_label "$source_path")
"
        last_sha="$sha"
    fi
    list_text="${list_text}  $(file_label "$path")
"
done < "$work_dir/plan"

if [ -z "$list_text" ]; then
    announce "$no_identical_text"
    exit 0
fi
# Identical copies whose storage files outside the model folders also hold: storing them once
# here would give nothing back, so there is nothing to offer, but "none found" would be untrue.
if [ "$frees_total" -le 0 ]; then
    announce "These model files are identical copies:
${list_text}
Storing them once would free no space: files outside the model folders also use their storage."
    exit 0
fi

# The progress row, and its Stop button, are not shown while the question is asked.
"$dialog_tool" "$window_uuid" $PROGRESS_ROW_ID omc_hide
"$alert" --level caution --title "Identical Model Files" --ok "Store Once" --cancel "Not Now" \
    "These model files are identical copies:
${list_text}
Store them once to free $(format_bytes "$frees_total")? Every model keeps working, and each can still be deleted on its own."
answer=$?
[ "$answer" -eq 0 ] || exit 0

# ── 5. Replace each copy with a clone of the one kept ─────────────────────────
pb_set "$stop_key" ""
"$dialog_tool" "$window_uuid" $PROGRESS_LABEL_ID "Storing identical files once…"
"$dialog_tool" "$window_uuid" $PROGRESS_ROW_ID omc_show
freed=0
failed=0
stopped=0
# The plan's lines of one clone id are adjacent (sorted). Its storage comes back only when every
# one of its files was replaced, so its frees are counted when the next clone id starts.
group=""
group_frees=0
group_ok=0
while IFS="$tab" read -r sha bytes source_path source_id clone_id frees path; do
    if [ "$sha $clone_id" != "$group" ]; then
        [ "$group_ok" -eq 1 ] && freed=$((freed + group_frees))
        group="$sha $clone_id"
        group_frees=0
        group_ok=1
    fi
    [ "$frees" -gt 0 ] && group_frees="$frees"
    # Each replacement is whole on its own, so a Stop between two leaves nothing half done.
    if stop_requested; then
        echo "stopped by the user"
        stopped=1
        group_ok=0
        break
    fi
    # Asked again now: the files may have changed since they were checked. A file whose storage
    # nothing else shares keeps its clone id when it is written to, so for it the record must
    # still vouch for the checksum (its size and time unchanged). One that shares its storage
    # gets a new id when written to.
    source_now="$(gguf_clone_identity "$source_path")"
    target_now="$(gguf_clone_identity "$path")"
    target_count="${target_now#* }"
    target_vouched=0
    if [ -n "$target_now" ] && [ "$target_count" -ge 2 ]; then
        target_vouched=1
    elif [ "$(gguf_hash_recorded "$path")" = "$sha" ]; then
        target_vouched=1
    fi
    if [ "$(gguf_hash_recorded "$source_path")" != "$sha" ] \
        || [ "${source_now% *}" != "$source_id" ] || [ "${target_now% *}" != "$clone_id" ] \
        || [ "$target_vouched" -ne 1 ]; then
        echo "changed since the check, left as it is: $path"
        failed=$((failed + 1))
        group_ok=0
        continue
    fi
    staged="${path}.cadabra-share"
    /bin/rm -f "$staged"
    gguf_clone_file "$source_path" "$staged"
    clone_rc=$?
    staged_now="$(gguf_clone_identity "$staged")"
    # The source asked again too: written to between the check above and the clone, it would
    # keep its clone id when nothing else shared its storage.
    if [ "$clone_rc" -ne 0 ] || [ "${staged_now% *}" != "$source_id" ] \
        || [ "$(gguf_hash_recorded "$source_path")" != "$sha" ]; then
        echo "clone of $source_path failed: $path left as it is"
        /bin/rm -f "$staged"
        failed=$((failed + 1))
        group_ok=0
        continue
    fi
    /bin/mv -f "$staged" "$path"
    mv_rc=$?
    if [ "$mv_rc" -ne 0 ]; then
        echo "could not move the clone over $path"
        /bin/rm -f "$staged"
        failed=$((failed + 1))
        group_ok=0
        continue
    fi
    gguf_hash_record "$sha" "$path" 1
    gguf_hash_record "$sha" "$source_path" 1
    echo "stored once: $path (clone of $source_path)"
done < "$work_dir/plan"
[ "$group_ok" -eq 1 ] && freed=$((freed + group_frees))

result_text="Freed $(format_bytes "$freed"). The identical files are now stored once."
if [ "$stopped" -eq 1 ]; then
    result_text="Stopped. Freed $(format_bytes "$freed"). The files not reached yet were left as they were."
fi
if [ "$failed" -gt 0 ]; then
    result_text="${result_text}

${failed} file(s) changed since the check or could not be replaced, and were left as they were."
fi
announce "$result_text"
exit 0
