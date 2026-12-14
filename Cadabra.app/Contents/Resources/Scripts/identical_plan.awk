# identical_plan.awk - which model files to replace with clones, for
# aichat.select.local.model.identical.sh (Find Identical Files).
#
# Input 1, one checked file per clone id:
#   sha256 TAB device TAB bytes TAB clone id TAB clone count TAB path
# Input 2, every file of the same-size groups:
#   device TAB bytes TAB clone id TAB clone count TAB links TAB path
#
# Files with the same clone id already share their storage, so a set of identical files is one
# checksum on one disk with two or more clone ids. In each set the clone id with the highest
# count is kept as the source; every file of the other clone ids is replaced by a clone of it.
# A clone id that any file with more than one name (hard links) holds is left alone: those names
# share one file, so replacing one ends the link and frees nothing while another name remains,
# maybe outside the model folders. Its clone count counts the file once, not each name.
#
# Output, one line per file to replace:
#   sha256 TAB bytes TAB source path TAB source clone id TAB clone id TAB frees TAB path
# frees is the bytes replacing all of that clone id's files gives back, on its first line only,
# and 0 when the disk counts more files sharing it than the model folders hold: a file elsewhere
# keeps the storage alive.
#
# Within a clone id, the file the checksum was read from (input 1) comes last. The caller asks
# each file again before replacing it: one still sharing its storage is unchanged (a write gives
# it a new clone id), and the last one left needs the record to vouch for it. Replacing the
# checked file last keeps the others sharing with it until then. The caller's sort must keep
# this order (sort -s on the first five fields).
BEGIN { FS = OFS = "\t" }

NR == FNR {
    set = $1 FS $2
    members[set]++
    if (!(set in source_id) || $5 + 0 > source_count[set]) {
        source_path[set] = $6
        source_id[set] = $4
        source_count[set] = $5 + 0
    }
    set_of[$2 FS $4] = set
    checked[$2 FS $4] = $6
    set_bytes[set] = $3
    set_sha[set] = $1
    next
}

{
    clone = $1 FS $3
    if (!(clone in set_of)) next
    set = set_of[clone]
    if (members[set] < 2 || $3 == source_id[set]) next
    if ($5 != 1) linked[clone] = 1
    found[clone]++
    count[clone] = $4 + 0
    if ($6 == checked[clone]) {
        last[clone] = $6
        next
    }
    others[clone]++
    file[clone, others[clone]] = $6
}

END {
    for (clone in found) {
        if (clone in linked) continue
        set = set_of[clone]
        split(clone, part, FS)
        frees = (found[clone] == count[clone]) ? set_bytes[set] : 0
        n = others[clone] + 0
        if (clone in last) file[clone, ++n] = last[clone]
        for (i = 1; i <= n; i++) {
            print set_sha[set], set_bytes[set], source_path[set], source_id[set], part[2], \
                (i == 1 ? frees : 0), file[clone, i]
        }
    }
}
