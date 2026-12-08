# ^ order hunk-counter rule before the +++ rule => an added line "++x" (shown "+++x") is content, not a header; port of ~/.config/git/hooks/pre-commit

function die(msg) {
    print "extract: " msg > "/dev/stderr"
    failed = 1
    exit 2
}

function clean(s) {
    gsub(/[^ -~]/, "?", s)
    return s
}

function shq(s) {
    gsub(/'/, "'\\''", s)
    return "'" s "'"
}

# ^ external git C-quotes odd names (\a \b \t \n \v \f \r \" \\ and \ooo); core.quotePath=false keeps bytes >= 0x80 raw
function unquote(s,    out, i, len, c, oct, n) {
    out = ""
    i = 1
    len = length(s)
    while (i <= len) {
        c = substr(s, i, 1)
        if (c != "\\") { out = out c; i++; continue }
        c = substr(s, i + 1, 1)
        if (c ~ /[0-7]/) {
            oct = substr(s, i + 1, 3)
            if (oct !~ /^[0-7][0-7][0-7]$/) die("bad octal escape in a quoted path")
            n = substr(oct, 1, 1) * 64 + substr(oct, 2, 1) * 8 + substr(oct, 3, 1)
            if (n == 0 || n > 127) die("unsupported byte escape in a quoted path")
            out = out sprintf("%c", n)
            i += 4
        } else if (c == "a") { out = out sprintf("%c", 7); i += 2 }
        else if (c == "b") { out = out sprintf("%c", 8); i += 2 }
        else if (c == "t") { out = out sprintf("%c", 9); i += 2 }
        else if (c == "n") { out = out sprintf("%c", 10); i += 2 }
        else if (c == "v") { out = out sprintf("%c", 11); i += 2 }
        else if (c == "f") { out = out sprintf("%c", 12); i += 2 }
        else if (c == "r") { out = out sprintf("%c", 13); i += 2 }
        else if (c == "\"" || c == "\\") { out = out c; i += 2 }
        else die("unknown escape in a quoted path")
    }
    return out
}

# ^ security every write stays inside the scan dir => reject empty, ".", ".." components and absolute paths
function check_path(p,    n, parts, i) {
    if (p == "") die("empty path")
    if (substr(p, 1, 1) == "/") die("absolute path refused: " clean(p))
    n = split(p, parts, "/")
    for (i = 1; i <= n; i++) {
        if (parts[i] == "" || parts[i] == "." || parts[i] == "..") die("unsafe path refused: " clean(p))
    }
}

# ^ hazard a combined header has no mode => a gitlink's commit ID would reach git grep; only blob IDs are kept, a missing object is skipped
function blob_ids(args,    cmd, rc, line, parts, kept) {
    kept = ""
    cmd = "printf '%s\\n'" args " | git cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null"
    while ((rc = (cmd | getline line)) > 0) {
        split(line, parts, " ")
        if (parts[2] == "blob") kept = kept " " parts[1]
    }
    if (close(cmd) != 0 || rc < 0) die("cannot check the staged object types for private key framing")
    return kept
}

# ^ invariant the blob list uses full object IDs, not shell arguments derived from file names
# ^ perf at most 64 blob IDs per grep; cat-file opens only blobs with a private-key header
function flush_files(    slot, sha, args, cmd, rc, requested, framed) {
    args = ""
    for (slot = 1; slot <= queued; slot++) {
        sha = blobs[slot]
        if (sha == "" || sha in requested) continue
        requested[sha] = 1
        args = args " " sha
    }
    if (args != "" && parents > 0) args = blob_ids(args)
    if (args != "") {
        cmd = "git grep --threads=1 --no-color --no-textconv -l -E -e " shq("^[[:blank:]]*" substr(key_begin, 2)) \
              " -e " shq(putty_begin) args " -- 2>/dev/null || test \"$?\" -eq 1"
        while ((rc = (cmd | getline sha)) > 0) {
            if (!(sha in requested)) die("unexpected staged key blob")
            framed[sha] = 1
        }
        if (close(cmd) != 0 || rc < 0) die("cannot look for staged private key frames")
    }
    for (slot = 1; slot <= queued; slot++)
        if (blobs[slot] in framed) restore_key_frames(slot, blobs[slot])
    queued = 0
}

function finish_file(    escaped) {
    if (payload) {
        if (payload_adds) print sprintf("C\t%d\t", payload_adds) payload_path > payload_rows
        payload_adds = 0
    }
    if (out == "") return
    if (!count_only && close(out) != 0) die("write error on " clean(path))
    if (merge_counts != "") {
        escaped = path
        gsub(/%/, "%25", escaped)
        gsub(/\n/, "%0A", escaped)
        printf "%d\t%s\n", nlines - file_first_line, escaped > merge_counts
        wrote_merge_counts = 1
    }
    out = ""
    if (ranges != "") {
        print range_start, outline > ranges
        if (close(ranges) != 0) die("cannot write the added key ranges")
        ranges = ""
        last[queued] = outline
        if (queued == 64) flush_files()
    }
}

function start_file(    slash, d) {
    if (path in seen) die("file appears twice in the diff: " clean(path))
    seen[path] = 1
    nfiles++
    file_first_line = nlines
    out = root "/" path
    outline = range_start = 0
    if (count_only) return
    if (scratch != "" && !new_file && blob != "") {
        if (!scratch_ready && system("mkdir -- " shq(scratch)) != 0) die("cannot create the frame scratch directory")
        scratch_ready = 1
        queued++
        paths[queued] = path
        blobs[queued] = blob
        ranges = scratch "/" queued ".ranges"
    }
    slash = match(path, /\/[^\/]*$/)
    if (slash > 0) {
        d = substr(path, 1, slash - 1)
        if (!(d in made)) {
            if (system("mkdir -p -- " shq(root "/" d)) != 0) die("cannot create directory for " clean(path))
            made[d] = 1
        }
    }
}

function add_line(text) {
    if (path == "") die("added line outside any file")
    if (payload) {
        if (!payload_hunk_added) print "A\t" payload_hunk > payload_rows
        payload_hunk_added = 1
        payload_adds++
        print sprintf("R\t%d\t+", lineno) text > payload_rows
        return
    }
    if (out == "") start_file()
    if (lineno <= outline) die("non-increasing line numbers in " clean(path))
    if (ranges != "") {
        if (!range_start) range_start = lineno
        else if (lineno > outline + 1) {
            print range_start, outline > ranges
            range_start = lineno
        }
    }
    if (!count_only) {
        while (outline < lineno - 1) { print "" > out; outline++ }
        print text > out
    }
    outline = lineno
    nlines++
}

# ^ security the optional function label can come from removed or unscanned content => only the range fields go to the builder
function payload_header(    header, i, fields) {
    fields = parents ? parents + 3 : 4
    header = $1
    for (i = 2; i <= fields; i++) header = header " " $i
    print sprintf("H\t%d\t", ++payload_hunk) header > payload_rows
    payload_hunk_added = 0
}

# ^ invariant only original additions count; framing lines occupy their own staged line numbers
# ^ security cat-file reads the staged blob by object ID; git stderr stays private
function restore_key_frames(slot, sha,    cmd, rc, raw, line, n, begin, kind, first, touched, ppk, header, private_start, private_end,
                            frames, added_ranges, range, bounds, in_range, range_rc, last_frame) {
    frames = scratch "/frames"
    added_ranges = scratch "/" slot ".ranges"
    printf "%s", "" > frames
    range_rc = 1
    cmd = "git cat-file blob " sha " 2>/dev/null"
    while ((rc = (cmd | getline raw)) > 0) {
        n++
        if (range_rc > 0 && n > bounds[2]) {
            range_rc = (getline range < added_ranges)
            if (range_rc < 0) die("cannot read the added key ranges")
            if (range_rc > 0) split(range, bounds, " ")
        }
        in_range = (n >= bounds[1] && n <= bounds[2])
        line = raw
        sub(/^[ \t]+/, "", line)
        sub(/[ \t\r]+$/, "", line)
        if (n == 1 && raw ~ putty_begin) ppk = raw
        if (ppk != "" && !private_start && raw ~ /^Private-Lines: [0-9]+\r?$/) {
            private_start = n
            private_end = n + substr(raw, 16) + 1
        }
        if (private_start && n <= private_end && in_range) header = ppk
        if (line ~ (key_begin "$")) {
            begin = n
            kind = substr(line, 12)
            first = raw
        } else if (begin && line == "-----END " kind) {
            if (touched > begin) {
                printf "%d\t%s\n%d\t%s\n", begin, first, n, raw > frames
                last_frame = n
            }
            begin = 0
        }
        if (in_range) touched = n
    }
    if (close(cmd) != 0 || rc < 0 || n < last[slot]) die("cannot read a staged blob for private key framing")
    if (close(added_ranges) != 0 || close(frames) != 0) die("cannot close the staged key metadata")
    if (last_frame || header != "") merge_key_frames(root "/" paths[slot], last[slot], last_frame, frames, header)
}

# ^ invariant merge one row at a time; only files receiving a frame are rewritten
function merge_key_frames(file, last_added, last_frame, frames, header,    dest, line, record, next_frame, tab, n) {
    dest = scratch "/merged"
    for (n = 1; n <= last_added || n <= last_frame; n++) {
        line = ""
        if (n <= last_added && (getline line < file) != 1) die("cannot read the extracted file for private key framing")
        if (n == 1 && header != "") line = header
        if (n <= last_frame && !next_frame) {
            if ((getline record < frames) != 1) die("cannot read the staged key frame")
            tab = index(record, "\t")
            next_frame = substr(record, 1, tab - 1) + 0
        }
        if (n == next_frame) {
            line = substr(record, tab + 1)
            next_frame = 0
        }
        print line > dest
    }
    if (close(file) != 0 || close(dest) != 0) die("cannot close the framed scan file")
    if (last_frame && close(frames) != 0) die("cannot close the staged key frame")
    if (system("mv -f -- " shq(dest) " " shq(file) " 2>/dev/null && test ! -e " shq(dest)) != 0)
        die("cannot replace the framed scan file")
}

function range_count(range,    parts) {
    if (substr(range, 2) !~ /^[0-9]+(,[0-9]+)?$/) die("unparsable combined hunk range")
    split(substr(range, 2), parts, ",")
    return (parts[2] == "" ? 1 : parts[2] + 0)
}

# ^ invariant only all-plus result lines are new to every parent; the result range supplies the staged line number and row count
function combined_header(    i, result) {
    if ($1 != marks || $(parents + 3) != marks) die("unparsable combined hunk header")
    for (i = 1; i <= parents; i++) {
        if (substr($(i + 1), 1, 1) != "-") die("missing parent range in combined hunk")
        range_count($(i + 1))
    }
    result = $(parents + 2)
    if (substr(result, 1, 1) != "+") die("missing result range in combined hunk")
    new = range_count(result)
    lineno = substr(result, 2) + 0
    combined_active = 1
}

function combined_line(row,    prefix, deleted) {
    if (substr(row, 1, 1) == "\\") return
    prefix = substr(row, 1, parents)
    deleted = (prefix ~ /-/)
    if (length(prefix) != parents || prefix ~ /[^ +-]/ || (deleted && prefix ~ /\+/)) die("unexpected line inside a combined hunk")
    if (!deleted) {
        if (new <= 0) die("too many result lines in a combined hunk")
        if (prefix !~ /[^+]/) add_line(substr(row, parents + 1))
        lineno++
        new--
    }
}

BEGIN {
    if (!payload_aux) {
        root = ENVIRON["GSG_SCAN_DIR"]
        scratch = ENVIRON["GSG_EXTRACT_SCRATCH"]
        key_begin = "^-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY( BLOCK)?-----"
        putty_begin = "^PuTTY-User-Key-File-[23]: "
        if (payload) {
            payload_rows = ENVIRON["GSG_EXTRACT_PAYLOAD_ROWS"]
            if (payload_rows == "") die("GSG_EXTRACT_PAYLOAD_ROWS is not set")
        } else if (!count_only && root == "") die("GSG_SCAN_DIR is not set")
        parents = ENVIRON["GSG_MERGE_PARENT_COUNT"] + 0
        merge_counts = count_only ? "" : ENVIRON["GSG_MERGE_PATH_COUNTS"]
        for (i = 0; parents > 0 && i <= parents; i++) marks = marks "@"
    }
}

# ^ invariant deletion rows consume no result lines; the next hunk or file may begin only after the result range ends
combined_active {
    if (new == 0 && (index($0, marks " ") == 1 || $0 ~ /^diff --combined /)) combined_active = 0
    else { combined_line($0); next }
}

(old > 0 || new > 0) {
    c = substr($0, 1, 1)
    if (c == "+") { add_line(substr($0, 2)); lineno++; new-- }
    else if (c == "-") { old-- }
    else if (c == " ") {
        if (payload) print sprintf("R\t%d\t ", lineno) substr($0, 2) > payload_rows
        lineno++; old--; new--
    }
    else if (c != "\\") die("unexpected line inside a hunk")
    next
}

/^diff --(git|combined) / {
    finish_file()
    path = blob = ""
    new_file = 0
    next
}

# ^ external a combined header lists every parent's ID before ".." and carries no mode; the staged ID follows ".."
/^index [0-9a-f]+(,[0-9a-f]+)*\.\.[0-9a-f]+( [0-7]+)?$/ {
    split($2, ids, /\.\./)
    if ($3 == "" || $3 ~ /^100[0-7]+$/) {
        blob = ids[2]
        if (scratch != "" && length(blob) != 40 && length(blob) != 64) die("abbreviated staged blob ID")
    }
    next
}

/^--- / {
    finish_file()
    new_file = ($0 == "--- /dev/null")
    next
}

/^\+\+\+ / {
    finish_file()
    p = substr($0, 5)
    if (payload) gsub(/%25/, "%", p)
    sub(/\t$/, "", p)
    path = ""
    if (p == "/dev/null") next
    if (substr(p, 1, 1) == "\"") {
        if (length(p) < 2 || substr(p, length(p), 1) != "\"") die("unterminated quoted path")
        p = unquote(substr(p, 2, length(p) - 2))
    }
    if (substr(p, 1, 2) != "b/") die("diff path without the b/ prefix: " clean(p))
    p = substr(p, 3)
    check_path(p)
    path = p
    if (payload) {
        # ^ coupled with llm-payload.sh:_llm_payload_key and llm-payload.awk:unkey; encode % before tab and LF
        payload_path = path
        gsub(/%/, "%25", payload_path)
        gsub(/\t/, "%09", payload_path)
        gsub(/\n/, "%0A", payload_path)
        print "F\t" payload_path > payload_rows
    }
    next
}

/^@@@/ {
    if (parents < 2) die("combined hunk without merge parents")
    combined_header()
    if (payload) payload_header()
    next
}

/^@@ / {
    if (parents > 0) die("ordinary hunk in a combined diff")
    if ($0 !~ /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/) die("unparsable hunk header")
    split($0, f, " ")
    split(substr(f[2], 2), o, ",")
    split(substr(f[3], 2), w, ",")
    old = (o[2] == "" ? 1 : o[2] + 0)
    lineno = w[1] + 0
    new = (w[2] == "" ? 1 : w[2] + 0)
    if (payload) payload_header()
    next
}

END {
    if (payload_aux) exit
    if (!failed && (old > 0 || new > 0)) die("diff ended inside a hunk")
    if (count_only && !payload) {
        if (!failed) print nfiles + 0
        exit
    }
    if (!failed && payload) {
        finish_file()
        print "S" > payload_rows
        if (close(payload_rows) != 0) die("write error on payload records")
    }
    if (!failed && !payload) {
        finish_file()
        flush_files()
    }
    if (!failed && wrote_merge_counts && close(merge_counts) != 0) die("write error on the merge path counts")
    # ^ coupled lib/scan/extract.sh:extract_added_lines reads this file; written only after every scan file closed cleanly
    counts = ENVIRON["GSG_EXTRACT_COUNTS"]
    if (!failed && counts != "") {
        print nfiles + 0, nlines + 0 > counts
        if (close(counts) != 0) die("write error on the count file")
    }
}
