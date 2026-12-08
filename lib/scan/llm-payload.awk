# ^ security under LC_ALL=C each invalid UTF-8 byte or ASCII control other than tab contributes one question mark
function utf8_width(text, i,    a, b, c, d) {
    a = bytes[substr(text, i, 1)]
    if (a < 128) return 1
    b = bytes[substr(text, i + 1, 1)]
    if (b < 128 || b > 191) return 0
    if (a >= 194 && a <= 223) return 2
    c = bytes[substr(text, i + 2, 1)]
    if (c < 128 || c > 191) return 0
    if (a >= 224 && a <= 239 && !(a == 224 && b < 160) && !(a == 237 && b > 159)) return 3
    d = bytes[substr(text, i + 3, 1)]
    if (d < 128 || d > 191) return 0
    if (a >= 240 && a <= 244 && !(a == 240 && b < 144) && !(a == 244 && b > 143)) return 4
    return 0
}

function wire(text,    i, c, width, out, part) {
    gsub(/[\001-\010\012-\037\177]/, "?", text)
    if (text !~ /[\200-\377]/) return text
    for (i = 1; i <= length(text); i += width) {
        width = utf8_width(text, i)
        c = "?"
        if (width) c = substr(text, i, width)
        else width = 1
        part = part c
        if (length(part) >= 1024) { out = out part; part = "" }
    }
    return out part
}

# ^ coupled with extract.awk and llm-payload.sh:_llm_payload_path; decode %25 after %0A and %09
function unkey(key) {
    gsub(/%0A/, "\n", key)
    gsub(/%09/, "\t", key)
    gsub(/%25/, "%", key)
    return key
}

function quoted(path,    i, c, n, width, out, quote) {
    if (substr(path, 1, 1) == ":") path = "./" path
    for (i = 1; i <= length(path); i += width) {
        c = substr(path, i, 1)
        n = bytes[c]
        width = utf8_width(path, i)
        if (c in escapes) { out = out escapes[c]; quote = 1 }
        else if (n < 32 || n == 127 || !width) { out = out sprintf("\\%03o", n); width = quote = 1 }
        else out = out substr(path, i, width)
    }
    return quote ? "\"" out "\"" : out
}

function payload_error() {
    failed = 1
    exit 1
}

function scope_close() {
    if (scope_file != "" && close(scope_file) != 0) payload_error()
    scope_file = ""
}

# ^ security MSYS can alias these components or address a device or alternate stream => withhold their context without opening them
function windows_unsafe(p,    i, parts, n) {
    if (p != wire(p)) return 1
    n = split(toupper(p), parts, "/")
    for (i = 1; i <= n; i++) {
        if (parts[i] ~ /[\t:<>|?*"\\]/ || parts[i] ~ /[ .]$/ ||
            parts[i] ~ /^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM([0-9]|\302[\271\262\263])|LPT([0-9]|\302[\271\262\263]))[ ]*(\.|$)/) return 1
    }
    return 0
}

function scope_row(text, lineno,    dest, parent, prior, parts, count, i) {
    if (key in local_failed) return
    if (scope_file == "") {
        # ^ external APFS rejects invalid UTF-8 path names
        if ((windows && windows_unsafe(raw)) || (macos && raw != wire(raw))) {
            print key > (dir "/local-failed")
            wrote_failed = 1
            local_failed[key] = 1
            return
        }
        dest = dir "/context/" raw
        parent = dest
        sub(/\/[^\/]*$/, "", parent)
        if (!(parent in made)) {
            if (system("mkdir -p -- " shq(parent) " 2>/dev/null") != 0) payload_error()
            made[parent] = 1
        }
        # ^ security an alias on a case folding or normalizing filesystem must never replace another path's scan input
        if ((getline prior < dest) >= 0) payload_error()
        scope_file = dest
        scope_line = 0
    }
    if (lineno <= scope_line) payload_error()
    for (; scope_line < lineno - 1; scope_line++) print "" > scope_file
    # ^ coupled _llm_payload_extract escapes NUL and percent; restore each NUL with printf to keep scanner input byte-exact
    if (index(text, "%00")) {
        count = split(text, parts, /%00/)
        for (i = 1; i < count; i++) {
            if (index(parts[i], "%25")) gsub(/%25/, "%", parts[i])
            printf "%s", parts[i] > scope_file
            printf "%c", 0 > scope_file
        }
        text = parts[count]
    }
    if (index(text, "%25")) gsub(/%25/, "%", text)
    print text > scope_file
    print key "\t" sprintf("%d", lineno) > (dir "/positions")
    wrote_positions = 1
    scope_line++
}

function read_selection(    file, line, rc, tab, kind, k) {
    file = dir (phase == "context" ? "/candidates" : "/selection")
    while ((rc = (getline line < file)) > 0) {
        tab = index(line, "\t")
        if (!tab) payload_error()
        kind = substr(line, 1, tab - 1)
        k = substr(line, tab + 1)
        if (kind == "path") names[++name_count] = k
        else class[k] = kind
    }
    if (rc < 0 || close(file) != 0) payload_error()
}

function read_index(file, into, value,    line, rc) {
    while ((rc = (getline line < file)) > 0) into[line] = value
    if (rc < 0 || close(file) != 0) payload_error()
}

function check_hits(    line, rc, file, hit, scope_paths) {
    file = dir "/positions"
    while ((rc = (getline line < file)) > 0) {
        if (line in hits) hits[line] = 1
        scope_paths[substr(line, 1, index(line, "\t") - 1)] = 1
    }
    if (rc < 0 || close(file) != 0) payload_error()
    for (hit in hits) {
        if (hit !~ /^[^\t]+\t[1-9][0-9]*$/) payload_error()
        if (hits[hit]) continue
        line = substr(hit, 1, index(hit, "\t") - 1)
        if (!(line in scope_paths)) payload_error()
        local_failed[line] = 1
    }
}

BEGIN {
    for (byte = 0; byte <= 255; byte++) bytes[sprintf("%c", byte)] = byte
    if (phase == "literal" || phase == "header") next_mode = 1
    if (!next_mode) {
        escapes["\a"] = "\\a"; escapes["\b"] = "\\b"; escapes["\t"] = "\\t"; escapes["\n"] = "\\n"
        escapes["\v"] = "\\v"; escapes["\f"] = "\\f"; escapes["\r"] = "\\r"
        escapes["\""] = "\\\""; escapes["\\"] = "\\\\"
        dir = ENVIRON["LP_DIR"]
        read_selection()
        read_index(dir "/active", active, 1)
        if (phase == "render") {
            read_index(dir "/local-failed", local_failed, 1)
            read_index(dir "/failed", local_failed, 1)
            read_index(dir "/hits", hits, 0)
            check_hits()
            printf "%s", "" > (dir "/manifest")
            printf "%s", "" > (dir "/unscanned")
        }
    }
}

function finish_chunk() {
    if (body != "" && close(body) != 0) payload_error()
    body = ""
    added_count = row_bytes = 0
}

function manifest(kind, written, original,    file) {
    file = dir "/manifest"
    printf "%s%c", kind, 0 > file
    printf "%s", written > file
    printf "%c", 0 > file
    printf "%s", original > file
    printf "%c", 0 > file
}

function render_row(marker, text, number,    row, i, section) {
    row = sprintf("%5d  %s  ", number, marker) text
    section = (key == "" ? ":paths" : encoded)
    if (length(row) + 1 > 262144) {
        manifest_unscanned(number)
        return
    }
    if (body == "") {
        body = dir "/body." ++chunks
        emitted_file = emitted_hunk = ""
    }
    if (emitted_file != section) {
        print "=== " section "  [" (key == "" ? "code" : class[key]) "]" > body
        emitted_file = section
        emitted_hunk = ""
        if (key != "" && !(key in mapped)) {
            manifest("file", section, raw)
            mapped[key] = 1
        }
    }
    if (key != "" && emitted_hunk != hunk) {
        print hunk_header > body
        for (i = 1; i <= overlap_count; i++) {
            print overlap[i] > body
            row_bytes += length(overlap[i]) + 1
        }
        emitted_hunk = hunk
    }
    print row > body
    row_bytes += length(row) + 1
    if (marker == "+") added_count++
    if (key != "" && !parents) {
        if (overlap_count == 3) {
            overlap[1] = overlap[2]
            overlap[2] = overlap[3]
            overlap_count--
        }
        overlap[++overlap_count] = sprintf("%5d     ", number) text
    }
    if (key == "") manifest("path", number, raw)
    if (row_bytes >= 102400 || added_count >= 2000) finish_chunk()
}

function manifest_unscanned(number,    file) {
    file = dir "/unscanned"
    printf "%s%c", (key == "" ? "path" : "file"), 0 > file
    printf "%s", raw > file
    printf "%c%d%c", 0, number, 0 > file
}

phase == "literal" {
    if (NR > 1) printf "%s", wire(previous) "?"
    previous = $0
    next
}

phase == "header" {
    print wire($0)
    next
}

/^F\t/ {
    if (phase == "context") scope_close()
    key = substr($0, 3)
    raw = unkey(key)
    if (phase == "render" && key in class) encoded = quoted(raw)
    next
}

/^H\t/ {
    hunk = $2
    in_hunk = (hunk in active)
    hunk_header = substr($0, length(hunk) + 4)
    overlap_count = 0
    next
}

/^R\t/ && in_hunk && key in class {
    number = $2 + 0
    row_start = length($2) + 4
    marker = substr($0, row_start, 1)
    text = substr($0, row_start + 1)
    if (phase == "context") scope_row(text, number)
    else {
        if (marker == " " && (key in local_failed || (key "\t" number) in hits)) text = "[withheld]"
        if (index(text, "%00")) gsub(/%00/, "?", text)
        if (index(text, "%25")) gsub(/%25/, "%", text)
        # ^ perf wire preserves the byte count => never recode an oversized content row
        if (length(text) + length(sprintf("%5d", number)) + 6 > 262144) manifest_unscanned(number)
        else render_row(marker, wire(text), number)
    }
}

# ^ coupled lib/scan/extract.awk supplies shq; the payload records never enter its diff rules
{ next }

END {
    if (failed) exit 1
    if (phase == "literal" && NR) printf "%s", wire(substr(previous, 1, length(previous) - 1))
    if (phase == "context") {
        scope_close()
        if (wrote_failed && close(dir "/local-failed") != 0) payload_error()
        if (wrote_positions && close(dir "/positions") != 0) payload_error()
        print "ready" > (dir "/context-complete")
        if (close(dir "/context-complete") != 0) payload_error()
    }
    if (phase == "render") {
        key = ""
        for (i_name = 1; i_name <= name_count; i_name++) {
            raw = unkey(names[i_name])
            render_row("+", quoted(raw), i_name)
        }
        finish_chunk()
        if (close(dir "/manifest") != 0 || close(dir "/unscanned") != 0) payload_error()
        print chunks + 0 > (dir "/chunk-count")
        if (close(dir "/chunk-count") != 0) payload_error()
    }
}
