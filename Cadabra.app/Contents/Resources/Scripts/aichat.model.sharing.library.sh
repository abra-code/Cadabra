#!/bin/bash
# aichat.model.sharing.library.sh
# Identical GGUF files stored once: a record of each file's checksum, and APFS clones.
#
# Publishers repeat files across quantizations. Unsloth's Qwen4-35B-A3B repository has 23 split
# quants whose second parts are only 4 distinct files: the same 11.5 GB lookup table is the
# second part of 15 of them. llama-server opens a split model's parts by name, from one folder,
# so every model needs its own copy under its own name. A clone is that copy at no cost: two
# names that share their storage on disk until one of them is written, which a model file never
# is after it arrives. Each name is still a whole file. Deleting one frees nothing and leaves the
# other working; deleting the last frees the space. Nothing has to know which came first.
#
# Hugging Face publishes the SHA-256 checksum of every large file. The size probe the downloader
# already sends returns it as X-Linked-Etag (the plain ETag after the redirect is a storage id,
# not the checksum). So before fetching a part, the downloader asks whether a file with that
# checksum is already on this disk, and clones it instead of downloading it.
#
# The record (GGUF_HASH_INDEX) holds the checksum of each file Cadabra has downloaded, cloned or
# checked, with the size and modification time it had then, so a file that changed since is not
# trusted. A file that is not in the record is checked only when its size is exactly the size of
# the file about to be downloaded: hashing runs at about 2.4 GB/s on one core of an M1 Pro, the
# chip's own limit, so it costs about 5 seconds for an 11.5 GB file, once.
#
# One line per file: "<sha256> TAB <bytes> TAB <mtime> TAB <shared 0|1> TAB <path>". The path is
# last because it is the one field that can hold spaces; a path with a tab or a newline in it is
# never recorded. shared is 1 for a file Cadabra cloned or cloned from: two recorded files with
# the same checksum may also be two separate downloads, which share nothing.
[ -n "${__AICHAT_MODEL_SHARING_LIB:-}" ] && return 0
__AICHAT_MODEL_SHARING_LIB=1

GGUF_HASH_INDEX="$HOME/Library/Application Support/Cadabra/gguf-hashes.tsv"

# gguf_is_sha256 <text> -> 0 when <text> is a SHA-256 checksum: 64 lowercase hex digits.
gguf_is_sha256() {
    [ "${#1}" -eq 64 ] || return 1
    case "$1" in
        *[!0-9a-f]*) return 1 ;;
    esac
    return 0
}

# gguf_sha256 <path> -> the file's SHA-256 checksum. Nothing, and status 1, when it cannot be
# read. openssl rather than shasum: shasum is Perl and several times slower on a 20 GB file.
gguf_sha256() {
    local _out
    _out="$(/usr/bin/openssl dgst -sha256 -r "$1" 2>/dev/null)"
    _out="${_out%% *}"
    gguf_is_sha256 "$_out" || return 1
    printf '%s\n' "$_out"
}

# gguf_file_stamp <path> -> "<bytes> <mtime>" of the file a path names (links followed), or
# nothing when there is none.
gguf_file_stamp() {
    /usr/bin/stat -L -f '%z %m' "$1" 2>/dev/null
}

# gguf_file_device <path> -> the device number of the disk holding <path>, or of its nearest
# folder that exists (a download's folder may not exist yet). Clones work only within one disk.
gguf_file_device() {
    local _dir="$1"
    while [ ! -e "$_dir" ] && [ "$_dir" != "/" ] && [ -n "$_dir" ]; do
        _dir="$(/usr/bin/dirname "$_dir")"
    done
    /usr/bin/stat -L -f '%d' "$_dir" 2>/dev/null
}

# gguf_volume_clones <path> -> 0 when the disk holding <path> (or its nearest folder that exists)
# is APFS, the only kind that can clone. On any other kind (an exFAT or Mac OS Extended external
# disk) cp -c silently makes a full copy: disk space the preflight did not count, and two files
# that would be reported as sharing storage they do not share. 1 also when it cannot be told.
gguf_volume_clones() {
    local _dir="$1"
    while [ ! -e "$_dir" ] && [ "$_dir" != "/" ] && [ -n "$_dir" ]; do
        _dir="$(/usr/bin/dirname "$_dir")"
    done
    local _df
    _df="$(/bin/df -P "$_dir" 2>/dev/null)"
    # The mount point is everything after the fifth column; it can hold spaces.
    local _mount_point="$(printf '%s\n' "$_df" \
        | /usr/bin/awk 'NR == 2 { sub(/^[^ ]+ +[^ ]+ +[^ ]+ +[^ ]+ +[^ ]+ +/, ""); print }')"
    [ -n "$_mount_point" ] || return 1
    local _mounts="$(/sbin/mount 2>/dev/null)"
    case "$_mounts" in
        *" on $_mount_point (apfs,"*) return 0 ;;
    esac
    return 1
}

# gguf_path_recordable <path> -> 0 when <path> can be a record line: no tab, no newline.
gguf_path_recordable() {
    local _tab="$(printf '\t')"
    local _nl="$(printf '\nx')"
    _nl="${_nl%x}"
    case "$1" in
        *"$_tab"*|*"$_nl"*) return 1 ;;
    esac
    return 0
}

# gguf_hash_record <sha256> <path> <shared 0|1> -> records <path> as having that checksum, with
# its current size and time. Replaces any earlier line for the path. 1 when nothing was written.
gguf_hash_record() {
    gguf_is_sha256 "$1" || return 1
    gguf_path_recordable "$2" || return 1
    local _stamp="$(gguf_file_stamp "$2")"
    [ -n "$_stamp" ] || return 1
    local _shared="0"
    [ "$3" = "1" ] && _shared="1"
    local _dir="$(/usr/bin/dirname "$GGUF_HASH_INDEX")"
    /bin/mkdir -p "$_dir"
    local _tmp="$GGUF_HASH_INDEX.$$.tmp"
    if [ -f "$GGUF_HASH_INDEX" ]; then
        # The path through the environment, not -v: awk -v reads backslashes in it as escapes.
        GGUF_RECORD_PATH="$2" /usr/bin/awk -F'\t' '$5 != ENVIRON["GGUF_RECORD_PATH"]' \
            "$GGUF_HASH_INDEX" > "$_tmp"
    else
        : > "$_tmp"
    fi
    local _status=$?
    if [ "$_status" -ne 0 ]; then
        /bin/rm -f "$_tmp"
        return 1
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "${_stamp% *}" "${_stamp#* }" "$_shared" "$2" >> "$_tmp"
    /bin/mv -f "$_tmp" "$GGUF_HASH_INDEX"
}

# gguf_hash_recorded <path> -> the recorded checksum of <path>, only while the file still has the
# size and time it had when it was recorded. Nothing otherwise.
gguf_hash_recorded() {
    [ -f "$GGUF_HASH_INDEX" ] || return 0
    local _stamp="$(gguf_file_stamp "$1")"
    [ -n "$_stamp" ] || return 0
    GGUF_RECORD_PATH="$1" GGUF_RECORD_STAMP="$_stamp" /usr/bin/awk -F'\t' '
        $5 == ENVIRON["GGUF_RECORD_PATH"] && ($2 " " $3) == ENVIRON["GGUF_RECORD_STAMP"] {
            print $1
            exit
        }' "$GGUF_HASH_INDEX"
}

# gguf_hash_prune -> drops the lines of files that are gone or have changed. Run after a delete.
gguf_hash_prune() {
    [ -f "$GGUF_HASH_INDEX" ] || return 0
    local _tmp="$GGUF_HASH_INDEX.$$.tmp"
    : > "$_tmp"
    local _sha _bytes _mtime _shared _path _stamp
    while IFS="$(printf '\t')" read -r _sha _bytes _mtime _shared _path; do
        [ -n "$_path" ] || continue
        _stamp="$(gguf_file_stamp "$_path")"
        [ "$_stamp" = "$_bytes $_mtime" ] || continue
        printf '%s\t%s\t%s\t%s\t%s\n' "$_sha" "$_bytes" "$_mtime" "$_shared" "$_path" >> "$_tmp"
    done < "$GGUF_HASH_INDEX"
    /bin/mv -f "$_tmp" "$GGUF_HASH_INDEX"
}

# gguf_find_identical <sha256> <bytes> <destination> -> the path of a file already on the
# destination's disk whose contents have that checksum, or nothing (status 1).
#
# The record is asked first. Then every .gguf of exactly <bytes> under the model folders
# (model_scan_roots) that the record does not vouch for is hashed, recorded, and compared. That
# is usually no file at all, and rarely more than one. The caller says what is happening first:
# hashing a large file takes seconds.
gguf_find_identical() {
    gguf_is_sha256 "$1" || return 1
    case "$2" in ''|*[!0-9]*) return 1 ;; esac
    local _device="$(gguf_file_device "$3")"
    [ -n "$_device" ] || return 1
    gguf_volume_clones "$3" || return 1
    local _tab="$(printf '\t')"
    local _sha _bytes _mtime _shared _path
    if [ -f "$GGUF_HASH_INDEX" ]; then
        while IFS="$_tab" read -r _sha _bytes _mtime _shared _path; do
            [ "$_sha" = "$1" ] && [ "$_bytes" = "$2" ] || continue
            [ "$_path" != "$3" ] || continue
            [ "$(gguf_file_stamp "$_path")" = "$_bytes $_mtime" ] || continue
            [ "$(gguf_file_device "$_path")" = "$_device" ] || continue
            printf '%s\n' "$_path"
            return 0
        done < "$GGUF_HASH_INDEX"
    fi
    local _root _candidate _known _hash
    while IFS= read -r _root; do
        [ -d "$_root" ] || continue
        while IFS= read -r _candidate; do
            [ -n "$_candidate" ] || continue
            [ "$_candidate" != "$3" ] || continue
            # A tab in the path would split the downloader's plan line, shifting its fields.
            gguf_path_recordable "$_candidate" || continue
            [ "$(gguf_file_device "$_candidate")" = "$_device" ] || continue
            _known="$(gguf_hash_recorded "$_candidate")"
            # Recorded and current: the loop over the record above already compared it.
            [ -z "$_known" ] || continue
            _hash="$(gguf_sha256 "$_candidate")"
            [ -n "$_hash" ] || continue
            gguf_hash_record "$_hash" "$_candidate" 0
            if [ "$_hash" = "$1" ]; then
                printf '%s\n' "$_candidate"
                return 0
            fi
        done <<EOF
$(/usr/bin/find -L "$_root" -name '*.gguf' -type f -size "${2}c" 2>/dev/null)
EOF
    done <<EOF
$(model_scan_roots)
EOF
    return 1
}

# gguf_clone_file <source> <destination> -> 0 when <destination> is a clone of <source> with the
# same size. The caller has checked that both are on one disk: across disks cp -c silently makes
# a full copy instead. A link to a file (a huggingface_hub snapshot entry) is followed, so the
# clone is of the file itself.
gguf_clone_file() {
    /bin/cp -c "$1" "$2"
    local _status=$?
    [ "$_status" -eq 0 ] || return 1
    local _from="$(/usr/bin/stat -L -f '%z' "$1" 2>/dev/null)"
    local _to="$(/usr/bin/stat -L -f '%z' "$2" 2>/dev/null)"
    [ -n "$_from" ] && [ "$_from" = "$_to" ]
}

# gguf_model_name <path> -> the model a GGUF file belongs to, named as the picker lists it:
# "Qwen4-35B-A3B-UD-IQ4_NL" for either part of that split model. What Model Info and Delete name
# as the other side of a shared file: its folder is often just "main".
gguf_model_name() {
    local _name="${1##*/}"
    _name="${_name%$GGUF_SPLIT_SUFFIX_GLOB}"
    printf '%s\n' "${_name%.gguf}"
}

# gguf_shared_with <path> -> the other files that share <path>'s storage, one per line: recorded
# with the same checksum, both as shared (cloned), both unchanged, on the same disk.
gguf_shared_with() {
    [ -f "$GGUF_HASH_INDEX" ] || return 0
    local _mine="$(gguf_hash_recorded "$1")"
    [ -n "$_mine" ] || return 0
    local _tab="$(printf '\t')"
    local _self_shared
    _self_shared="$(GGUF_RECORD_PATH="$1" /usr/bin/awk -F'\t' \
        '$5 == ENVIRON["GGUF_RECORD_PATH"] { print $4; exit }' "$GGUF_HASH_INDEX")"
    [ "$_self_shared" = "1" ] || return 0
    local _device="$(gguf_file_device "$1")"
    local _sha _bytes _mtime _shared _path
    while IFS="$_tab" read -r _sha _bytes _mtime _shared _path; do
        [ "$_sha" = "$_mine" ] && [ "$_shared" = "1" ] || continue
        [ "$_path" != "$1" ] || continue
        [ "$(gguf_file_stamp "$_path")" = "$_bytes $_mtime" ] || continue
        [ "$(gguf_file_device "$_path")" = "$_device" ] || continue
        printf '%s\n' "$_path"
    done < "$GGUF_HASH_INDEX"
}
