#!/usr/bin/env bash
set -euo pipefail

# Keeps the triage table and the issue blocks of a deep-review report. Commands:
#   load   <report>            Add the triage table if the report has none. Otherwise add an open
#                              row inside the table for each issue that lacks one. Create the
#                              returns directory. Print each row that is not fixed, rejected, or
#                              skipped.
#   ingest <report> [<name>...] Record each return file in the returns directory, then delete it.
#                              With names, record only those files. A name is a file name without
#                              `.txt`, such as `LOG-2` or `LOG-2+LOG-3`.
#   wave   <report> <size>     Set the next queued units to in-progress, and print them. <size> is
#                              the most units to start, which is the number of free slots.
#                              A confirmed-alt issue gets a fix: line, which no `set` can erase.
#                              A unit that a fixer already blocked once gets a model: line.
#   set    <report> <ID> [status=<status>] [note=<text>|note+=<text>] [reason=<text>]
#                              <status> is queued, in-progress, skipped, or blocked. skipped and
#                              blocked need a reason, which the resolution block records.
#                              A value of `-` reads that text from stdin. Pass free text this way,
#                              through a heredoc with a quoted delimiter, so the shell expands
#                              nothing in it. Only one of note=, note+=, and reason= may be `-`.
#                              note= replaces the note. note+= appends the text to the note after a
#                              space, or replaces the note when it holds only the placeholder `—`.
# The returns directory is the report path without `.md`, plus `.returns`. Each subagent writes
# its return block to `<returns directory>/<ID>.txt`. A fixer unit of several rows uses the first ID
# of each row, joined with `+`, as in `LOG-2+LOG-3.txt`. A file MUST hold one block per row in its
# name and no other block.

usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; f = 1; next } f { exit }' "$0" >&2
  exit 2
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

IFS= read -r -d '' PROG <<'AWK' || true
function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function fatal(msg) { print "ERROR: " msg > "/dev/stderr"; exit 1 }
function reject(msg) { print "ERROR: " RET ": " msg > "/dev/stderr"; BAD = 1 }
function is_fence(line) { return line ~ /^[ \t]*(```|~~~)/ }
function fence_open(line,   run) {
  if (!match(line, /^[ \t]*(```+|~~~+)/)) return 0
  run = RLENGTH
  FIND = match(line, /[`~]/) - 1
  FCH = substr(line, FIND + 1, 1)
  FLEN = run - FIND
  if (FCH == "`" && substr(line, run + 1) ~ /`/) return 0
  return 1
}
function fence_close(line,   run, ind) {
  if (!match(line, /^[ \t]*(```+|~~~+)[ \t\r]*$/)) return 0
  ind = match(line, /[`~]/) - 1
  if (substr(line, ind + 1, 1) != FCH || ind > FIND) return 0
  gsub(/[ \t\r]/, "", line)
  return length(line) >= FLEN
}
function flat(s) { gsub(/[\r\n]+/, " ", s); return trim(s) }

function esc(s) { gsub(/\|/, "\\|", s); return s }

function split_row(line, cells,   n, i, c, cur) {
  line = trim(line)
  sub(/^\|/, "", line)
  if (line ~ /[^\\]\|$/) line = substr(line, 1, length(line) - 1)
  n = 1
  cur = ""
  for (i = 1; i <= length(line); i++) {
    c = substr(line, i, 1)
    if (c == "\\" && substr(line, i + 1, 1) == "|") { cur = cur "\\|"; i++ }
    else if (c == "|") { cells[n++] = trim(cur); cur = "" }
    else cur = cur c
  }
  cells[n] = trim(cur)
  return n
}

function row_text(r,   k, s) {
  s = "|"
  for (k = 1; k <= COL_NOTE; k++) s = s " " ROW[r, k] " |"
  return s
}

function ticks(list,   n, i, a, f, out) {
  if (tolower(trim(list)) == "none") return ""
  n = split(list, a, ",")
  out = ""
  for (i = 1; i <= n; i++) {
    f = a[i]
    gsub(/`/, "", f)
    f = trim(f)
    while (f ~ /^\.\//) f = substr(f, 3)
    sub(/:[0-9]+(-[0-9]+)?$/, "", f)
    if (f != "") out = out (out == "" ? "" : ", ") "`" f "`"
  }
  return out
}

function bad_path(list,   n, t, i) {
  n = tokens(ticks(list), t)
  for (i = 1; i <= n; i++) if (t[i] ~ /^\// || t[i] ~ /[ \t]/) return t[i]
  return ""
}

function tokens(cell, arr,   n) {
  split("", arr)
  n = 0
  while (match(cell, /`[^`]+`/)) {
    arr[++n] = substr(cell, RSTART + 1, RLENGTH - 2)
    cell = substr(cell, RSTART + RLENGTH)
  }
  return n
}

function union_files(cell,   n, t, i, seen, out) {
  n = tokens(cell, t)
  out = ""
  for (i = 1; i <= n; i++) {
    if (t[i] in seen) continue
    seen[t[i]] = 1
    out = out (out == "" ? "" : ", ") "`" t[i] "`"
  }
  return out
}

function ids_in(s, own,   n, a, i, skip, id, out) {
  n = split(own, a, ",")
  for (i = 1; i <= n; i++) skip[trim(a[i])] = 1
  out = ""
  while (match(s, /[A-Z]+-[0-9]+/)) {
    id = substr(s, RSTART, RLENGTH)
    s = substr(s, RSTART + RLENGTH)
    if (id in skip) continue
    skip[id] = 1
    out = out (out == "" ? "" : ", ") id
  }
  return out
}

function first_id(cell,   a) { split(cell, a, ","); return trim(a[1]) }

function read_return(   line, key) {
  line = $0
  if (is_fence(line)) return
  if (match(line, /^[A-Z]+:/)) {
    key = substr(line, 1, RLENGTH - 1)
    if (key ~ /^(ID|VERDICT|JUDGMENT|RISK|FOOTPRINT|GROUP|REASON|FIX|OPTIONS|RECOMMEND|STATUS|FILES|TESTS|NOTE|NEEDS)$/) {
      if (key == "ID" || NB == 0) NB++
      FIELD[NB, key] = trim(substr(line, RLENGTH + 1))
      CUR = key
      return
    }
    reject("unknown key " key ": in the return block. Use only the keys in the return format.")
    return
  }
  if (CUR != "" && trim(line) != "")
    FIELD[NB, CUR] = FIELD[NB, CUR] (FIELD[NB, CUR] == "" ? "" : (CUR == "OPTIONS" ? "\n" : " ")) trim(line)
}

function word(b, key,   v) {
  v = tolower(FIELD[b, key])
  gsub(/[`*]/, "", v)
  return trim(v)
}

function add_row(i,   c, n, k, a, m) {
  n = split_row(LINE[i], c)
  if (n != COL_NOTE) fatal("the triage row at line " i " has " n " cells, but the table has 8 columns. Fix the row, then run the command again.")
  NROW++
  ROW_LINE[NROW] = i
  for (k = 1; k <= COL_NOTE; k++) ROW[NROW, k] = c[k]
  m = split(c[COL_ID], a, ",")
  for (k = 1; k <= m; k++) {
    if (trim(a[k]) !~ /^[A-Z]+-[0-9]+$/) fatal("the ID cell of the triage row at line " i " holds \"" trim(a[k]) "\", which is not an ID. Fix the row, then run the command again.")
    ROW_OF[trim(a[k])] = NROW
  }
}

function index_report(   i, fence, lvl, open, rest, id, ids, title, parts, k) {
  fence = 0
  open = 0
  for (i = 1; i <= N; i++) {
    if (fence) {
      INCODE[i] = 1
      if (fence_close(LINE[i])) fence = 0
      continue
    }
    if (fence_open(LINE[i])) { INCODE[i] = 1; fence = 1; continue }
    if (!match(LINE[i], /^#+ /)) {
      if (TRI && !TRI_END && LINE[i] ~ /^\|[ \t]*[A-Z]+-[0-9]+/) add_row(i)
      continue
    }
    lvl = RLENGTH - 1
    if (lvl > 3) continue
    if (open) { SEC_END[open] = i - 1; open = 0 }
    if (lvl <= 2) {
      if (SUM && !SUM_END) SUM_END = i - 1
      if (TRI && !TRI_END) TRI_END = i - 1
      if (LINE[i] ~ /^## Summary[ \t]*$/) SUM = i
      if (LINE[i] ~ /^## Triage[ \t]*$/) TRI = i
    }
    if (lvl == 3 && LINE[i] ~ /^### \[/) {
      rest = substr(LINE[i], 5)
      ids = ""
      while (match(rest, /^\[[A-Z]+-[0-9]+\]/)) {
        id = substr(rest, 2, RLENGTH - 2)
        ids = ids (ids == "" ? "" : ", ") id
        rest = substr(rest, RLENGTH + 1)
        if (!match(rest, /^ \[/)) break
        rest = substr(rest, 2)
      }
      title = trim(rest)
      if (ids == "" || rest !~ /^[ \t]/ || title == "" || title ~ /^[\[\/,;&]/)
        fatal("the heading at line " i " is not in the form \"### [ID] [ID] title\", with each ID in its own brackets and one space between. Fix the heading, then run the command again.")
      open = ++NSEC
      SEC_START[NSEC] = i
      SEC_IDS[NSEC] = ids
      SEC_TITLE[NSEC] = title
      split(ids, parts, ", ")
      for (k in parts) SEC_OF[parts[k]] = NSEC
    }
  }
  if (open) SEC_END[open] = N
  if (SUM && !SUM_END) SUM_END = N
  if (TRI && !TRI_END) TRI_END = N
}

function new_row(k,   r) {
  r = ++NROW
  ROW[r, COL_ID] = SEC_IDS[k]
  ROW[r, COL_TITLE] = esc(SEC_TITLE[k])
  ROW[r, COL_VERDICT] = ROW[r, COL_JUDGMENT] = ROW[r, COL_RISK] = ROW[r, COL_FILES] = ROW[r, COL_NOTE] = "—"
  ROW[r, COL_STATUS] = "open"
  return r
}

function do_load(   k, r, s, i, m, a, j, has) {
  if (TRI) {
    for (i = TRI + 1; i <= TRI_END; i++) if (!INCODE[i] && LINE[i] ~ /^\|/) ADD_AFTER = i
    for (k = 1; k <= NSEC; k++) {
      m = split(SEC_IDS[k], a, ", ")
      has = 0
      for (j = 1; j <= m; j++) if (a[j] in ROW_OF) has = 1
      if (has) continue
      if (!ADD_AFTER) fatal("the triage table has no header row, so new rows have no place to go. Fix the table, then run the command again.")
      r = new_row(k)
      for (j = 1; j <= m; j++) ROW_OF[a[j]] = r
      ADD_TEXT = ADD_TEXT row_text(r) "\n"
    }
  } else {
    if (!SUM) fatal("the report has no \"## Summary\" section, so the triage table has no place to go. Check that the file is a deep-review report.")
    if (!NSEC) fatal("the report has no issues. Each issue starts with a \"### [ID]\" heading.")
    for (k = 1; k <= NSEC; k++) {
      ROW[k, COL_ID] = SEC_IDS[k]
      ROW[k, COL_TITLE] = esc(SEC_TITLE[k])
      ROW[k, COL_VERDICT] = ROW[k, COL_JUDGMENT] = ROW[k, COL_RISK] = ROW[k, COL_FILES] = ROW[k, COL_NOTE] = "—"
      ROW[k, COL_STATUS] = "open"
    }
    NROW = NSEC
    INSERT_AFTER = SUM_END
  }
  for (r = 1; r <= NROW; r++) {
    s = ROW[r, COL_STATUS]
    if (s == "fixed" || s == "rejected" || s == "skipped") { DONE[s]++; continue }
    print row_text(r)
  }
  print "Done: " (DONE["fixed"] + 0) " fixed, " (DONE["rejected"] + 0) " rejected, " (DONE["skipped"] + 0) " skipped."
}

function check_validation(b, id,   v, j, k) {
  v = word(b, "VERDICT")
  j = word(b, "JUDGMENT")
  k = word(b, "RISK")
  if (v !~ /^(confirmed|confirmed-alt|rejected|unclear)$/) { reject(id ": VERDICT must be confirmed, confirmed-alt, rejected, or unclear."); return }
  if (FIELD[b, "REASON"] == "") reject(id ": REASON is empty.")
  if (v !~ /^confirmed/) return
  if (j !~ /^(mechanical|choice|design)$/) reject(id ": JUDGMENT must be mechanical, choice, or design.")
  if (k !~ /^(low|medium|high)$/) reject(id ": RISK must be low, medium, or high.")
  if (ticks(FIELD[b, "FOOTPRINT"]) == "") reject(id ": FOOTPRINT is empty.")
  if (bad_path(FIELD[b, "FOOTPRINT"]) != "") reject(id ": FOOTPRINT entry \"" bad_path(FIELD[b, "FOOTPRINT"]) "\" must be one path relative to the repository root.")
  if (v == "confirmed-alt" && FIELD[b, "FIX"] == "") reject(id ": FIX is empty, but the verdict is confirmed-alt.")
  if (j == "choice" && (FIELD[b, "OPTIONS"] == "" || FIELD[b, "RECOMMEND"] == "")) reject(id ": OPTIONS and RECOMMEND are required, because the judgment is choice.")
}

function check_fix(b, id,   s) {
  s = word(b, "STATUS")
  if (s !~ /^(fixed|blocked)$/) { reject(id ": STATUS must be fixed or blocked."); return }
  if (FIELD[b, "NOTE"] == "") reject(id ": NOTE is empty.")
  if (s == "fixed" && ticks(FIELD[b, "FILES"]) == "" && tolower(trim(FIELD[b, "FILES"])) != "none") reject(id ": FILES is empty, but the status is fixed.")
  if (bad_path(FIELD[b, "NEEDS"]) != "") reject(id ": NEEDS entry \"" bad_path(FIELD[b, "NEEDS"]) "\" must be one path relative to the repository root.")
}

function options(s,   n, a, i, t, out) {
  n = split(s, a, "\n")
  out = ""
  for (i = 1; i <= n; i++) {
    t = trim(a[i])
    sub(/^[-*][ \t]+/, "", t)
    if (t == "") continue
    if (t ~ /^[A-Z][.)]/) t = "(" substr(t, 1, 1) ") " trim(substr(t, 3))
    out = out (out == "" ? "" : " ") t
  }
  return out
}

function apply_validation(b, id,   r, k, v, j, rk, st, blk, g) {
  r = ROW_OF[id]
  k = SEC_OF[id]
  if (ROW[r, COL_STATUS] != "open") { print id ": ignored, because its status is " ROW[r, COL_STATUS] ", not open."; return }
  v = word(b, "VERDICT")
  j = word(b, "JUDGMENT")
  rk = word(b, "RISK")
  ROW[r, COL_VERDICT] = v
  blk = "- **Validation:** " v "\n  - Evidence: " flat(FIELD[b, "REASON"])
  if (v ~ /^confirmed/) {
    ROW[r, COL_JUDGMENT] = j
    ROW[r, COL_RISK] = rk
    ROW[r, COL_FILES] = esc(ticks(FIELD[b, "FOOTPRINT"]))
    st = (j == "mechanical" && rk != "high") ? "queued" : "awaiting-decision"
    if (v == "confirmed-alt") {
      blk = blk "\n  - Fix: " flat(FIELD[b, "FIX"])
    }
    if (j == "choice") blk = blk "\n  - Options: " options(FIELD[b, "OPTIONS"]) "\n  - Recommend: " flat(FIELD[b, "RECOMMEND"])
    g = ids_in(FIELD[b, "GROUP"], ROW[r, COL_ID])
    if (g != "") blk = blk "\n  - Group: " g
  } else {
    st = v
    NEWR[k] = "- **Resolution:** " v
  }
  ROW[r, COL_STATUS] = st
  ROW_DIRTY[r] = 1
  NEWV[k] = blk
  SEC_DIRTY[k] = 1
  print id ": " v (v ~ /^confirmed/ ? ", " j ", " rk : "") " -> " st
}

function has_changed(k,   i) {
  for (i = SEC_START[k]; i <= SEC_END[k]; i++) if (!INCODE[i] && LINE[i] ~ /^[ \t]+- Changed:/) return 1
  return 0
}

function keep_changed(new, old,   n, a, i, out) {
  if (old !~ /\n[ \t]+- Changed:/) return new
  if (new == "") return old
  n = split(old, a, "\n")
  out = new
  for (i = 2; i <= n; i++) if (a[i] !~ /^[ \t]+- Reason:/) out = out "\n" a[i]
  return out
}

function apply_fix(b, id,   r, k, s, files, tests, needs, blk, nn, i, t, have, added) {
  r = ROW_OF[id]
  k = SEC_OF[id]
  if (r in APPLIED) return
  APPLIED[r] = 1
  if (ROW[r, COL_STATUS] != "in-progress") { print id ": ignored, because its status is " ROW[r, COL_STATUS] ", not in-progress."; return }
  s = word(b, "STATUS")
  tests = flat(FIELD[b, "TESTS"])
  if (tests == "") tests = "not run"
  needs = ticks(FIELD[b, "NEEDS"])
  nn = tokens(ROW[r, COL_FILES], t)
  for (i = 1; i <= nn; i++) have[t[i]] = 1
  nn = tokens(needs, t)
  added = ""
  for (i = 1; i <= nn; i++) if (!(t[i] in have)) added = added (added == "" ? "" : ", ") "`" t[i] "`"
  if (s == "fixed") {
    files = ticks(FIELD[b, "FILES"])
    ROW[r, COL_STATUS] = "fixed"
    if (has_changed(k)) ROW[r, COL_FILES] = esc(union_files(ROW[r, COL_FILES] ", " files))
    else ROW[r, COL_FILES] = files == "" ? "—" : esc(files)
    NEWR[k] = "- **Resolution:** fixed\n  - Changed: " (files == "" ? "none" : files) ".\n  - Tests: " tests "\n  - Note: " flat(FIELD[b, "NOTE"])
    print id ": fixed"
  } else if (added != "") {
    ROW[r, COL_STATUS] = "queued"
    ROW[r, COL_FILES] = esc(union_files(ROW[r, COL_FILES] ", " needs))
    print id ": queued, with " added " added to the footprint"
  } else if (index(ROW[r, COL_NOTE], RETRY) == 0) {
    ROW[r, COL_STATUS] = "queued"
    ROW[r, COL_NOTE] = (ROW[r, COL_NOTE] == "—" || ROW[r, COL_NOTE] == "" ? "" : ROW[r, COL_NOTE] " ") esc(RETRY " " flat(FIELD[b, "NOTE"]))
    print id ": queued for one retry on the session default model. " flat(FIELD[b, "NOTE"])
  } else {
    ROW[r, COL_STATUS] = "blocked"
    blk = "- **Resolution:** blocked\n  - Reason: " flat(FIELD[b, "NOTE"])
    if (tests !~ /(^|— *)not run/) blk = blk "\n  - Tests: " tests
    NEWR[k] = blk
    print id ": blocked. " flat(FIELD[b, "NOTE"])
  }
  ROW_DIRTY[r] = 1
  SEC_DIRTY[k] = 1
}

function check_rows(   a, i, b, s, rest, id, r, row, named, got, nn) {
  s = RET
  sub(/^.*\//, "", s)
  sub(/\.txt$/, "", s)
  nn = split(s, a, "+")
  for (i = 1; i <= nn; i++) {
    if (!(a[i] in ROW_OF)) { reject("the file name names " a[i] ", which has no row in the triage table."); return }
    named[ROW_OF[a[i]]] = 1
  }
  for (b = 1; b <= NB; b++) {
    rest = FIELD[b, "ID"]
    row = ""
    while (match(rest, /[A-Z]+-[0-9]+/)) {
      id = substr(rest, RSTART, RLENGTH)
      rest = substr(rest, RSTART + RLENGTH)
      if (!(id in ROW_OF)) continue
      r = ROW_OF[id]
      if (row != "" && row != r) { reject("block " b " has an ID: line that spans more than one row. Write one block per row."); return }
      row = r
    }
    if (row != "") got[row] = 1
  }
  for (r in got) if (!(r in named)) { reject("the file holds a block for a row that its name does not list."); return }
  for (r in named) if (!(r in got)) { reject("the file holds no block for a row that its name lists."); return }
}

function do_ingest(   b, id) {
  if (!TRI) fatal("the report has no triage table. Run load first.")
  if (!NB) { reject("the file holds no return block. A block starts with an ID: line."); return }
  for (b = 1; b <= NB; b++) {
    id = ""
    if (match(FIELD[b, "ID"], /[A-Z]+-[0-9]+/)) id = substr(FIELD[b, "ID"], RSTART, RLENGTH)
    BID[b] = id
    if (id == "") reject("block " b " has no ID.")
    else if (!(id in ROW_OF) || !(id in SEC_OF)) reject(id " has no row in the triage table, or no issue heading.")
    else if (FIELD[b, "VERDICT"] != "") check_validation(b, id)
    else if (FIELD[b, "STATUS"] != "") check_fix(b, id)
    else reject(id ": the block has neither a VERDICT nor a STATUS line.")
  }
  if (BAD) return
  check_rows()
  if (BAD) return
  for (b = 1; b <= NB; b++) {
    if (FIELD[b, "VERDICT"] != "") apply_validation(b, BID[b])
    else apply_fix(b, BID[b])
  }
}

function find(x) { while (PARENT[x] != x) x = PARENT[x]; return x }
function join(x, y) { x = find(x); y = find(y); if (x < y) PARENT[y] = x; else if (y < x) PARENT[x] = y }

function group_of(r,   k, i) {
  k = SEC_OF[first_id(ROW[r, COL_ID])]
  if (k) for (i = SEC_START[k]; i <= SEC_END[k]; i++) if (LINE[i] ~ /^[ \t]+- Group: /) return LINE[i]
  # Reports from the old skill keep the group in the Note cell. Other IDs in the note are unrelated.
  if (match(ROW[r, COL_NOTE], /Group:[^.]*/)) return substr(ROW[r, COL_NOTE], RSTART, RLENGTH)
  return ""
}

function pick(u,   n, a, i, r, m, names) {
  n = split(trim(UROWS[u]), a, " ")
  for (i = 1; i <= n; i++) {
    r = a[i] + 0
    ROW[r, COL_STATUS] = "in-progress"
    ROW_DIRTY[r] = 1
    PICKED[r] = 1
  }
  print "UNIT " UIDS[u]
  print "  footprint: " (UUNK[u] ? "unknown, so this unit runs alone" : UFILES[u])
  if (UNOTE[u] != "") { gsub(/\\\|/, "|", UNOTE[u]); print "  note: " UNOTE[u] }
  if (UFIX[u] != "") print "  fix: " UFIX[u]
  if (UMODEL[u]) print "  model: session default"
  names = ""
  m = split(trim(UROWS[u]), a, " ")
  for (i = 1; i <= m; i++) names = names (names == "" ? "" : "+") first_id(ROW[a[i] + 0, COL_ID])
  print "  return: " ENVIRON["TRIAGE_RETURNS"] "/" names ".txt"
}

function do_wave(   QUEUE, size, r, i, j, m, a, nq, nu, u, root, t, c, chosen, clash, left, busy) {
  if (!TRI) fatal("the report has no triage table. Run load first.")
  size = ENVIRON["TRIAGE_SIZE"] + 0
  nq = 0
  for (r = 1; r <= NROW; r++) {
    if (ROW[r, COL_STATUS] == "queued") { QUEUE[++nq] = r; PARENT[r] = r }
    if (ROW[r, COL_STATUS] == "in-progress") { busy = 1; c = tokens(ROW[r, COL_FILES], t); for (j = 1; j <= c; j++) USED[t[j]] = 1 }
  }
  if (!nq) { print "No queued issues."; return }
  for (i = 1; i <= nq; i++) {
    m = split(ids_in(group_of(QUEUE[i]), ""), a, ", ")
    for (j = 1; j <= m; j++)
      if ((a[j] in ROW_OF) && ROW[ROW_OF[a[j]], COL_STATUS] == "queued") join(QUEUE[i], ROW_OF[a[j]])
  }
  nu = 0
  for (i = 1; i <= nq; i++) {
    r = QUEUE[i]
    root = find(r)
    if (!(root in UNIT)) { UNIT[root] = ++nu; UFIRST[nu] = r }
    u = UNIT[root]
    UIDS[u] = UIDS[u] (UIDS[u] == "" ? "" : ", ") ROW[r, COL_ID]
    UROWS[u] = UROWS[u] " " r
    if (index(ROW[r, COL_NOTE], RETRY)) UMODEL[u] = 1
    if (ROW[r, COL_NOTE] != "—" && ROW[r, COL_NOTE] != "") UNOTE[u] = UNOTE[u] (UNOTE[u] == "" ? "" : " ") first_id(ROW[r, COL_ID]) ": " ROW[r, COL_NOTE]
    if (ROW[r, COL_VERDICT] == "confirmed-alt") UFIX[u] = UFIX[u] (UFIX[u] == "" ? "" : " ") first_id(ROW[r, COL_ID]) ": the validator's fix, in the Fix line of its Validation block."
    if (!tokens(ROW[r, COL_FILES], t)) UUNK[u] = 1
    UFILES[u] = union_files(UFILES[u] ", " ROW[r, COL_FILES])
  }
  chosen = 0
  for (u = 1; u <= nu && chosen < size; u++) {
    if (UUNK[u]) {
      if (chosen || busy) continue
      pick(u)
      break
    }
    c = tokens(UFILES[u], t)
    clash = 0
    for (j = 1; j <= c; j++) if (t[j] in USED) clash = 1
    if (clash) continue
    for (j = 1; j <= c; j++) USED[t[j]] = 1
    pick(u)
    chosen++
  }
  left = 0
  for (i = 1; i <= nq; i++) if (!(QUEUE[i] in PICKED)) left++
  if (left == nq) print "No queued unit can start until the in-progress fixers return."
  print "Queued after this wave: " left
}

function do_set(   id, r, k, st) {
  if (!TRI) fatal("the report has no triage table. Run load first.")
  id = ENVIRON["TRIAGE_ID"]
  if (!(id in ROW_OF)) fatal(id " has no row in the triage table. Run load to list the rows.")
  r = ROW_OF[id]
  st = ENVIRON["TRIAGE_STATUS"]
  if (st != "") {
    if (!(id in SEC_OF)) fatal(id " has no issue heading, so its resolution block has no place to go.")
    k = SEC_OF[id]
    ROW[r, COL_STATUS] = st
    NEWR[k] = (st == "skipped" || st == "blocked") ? ("- **Resolution:** " st "\n  - Reason: " flat(ENVIRON["TRIAGE_REASON"])) : ""
    SEC_DIRTY[k] = 1
  }
  if (ENVIRON["TRIAGE_NOTE_SET"] == "2") {
    if (flat(ENVIRON["TRIAGE_NOTE"]) != "")
      ROW[r, COL_NOTE] = (ROW[r, COL_NOTE] == "—" || ROW[r, COL_NOTE] == "" ? "" : ROW[r, COL_NOTE] " ") esc(flat(ENVIRON["TRIAGE_NOTE"]))
  } else if (ENVIRON["TRIAGE_NOTE_SET"] == "1") ROW[r, COL_NOTE] = (flat(ENVIRON["TRIAGE_NOTE"]) == "" ? "—" : esc(flat(ENVIRON["TRIAGE_NOTE"])))
  ROW_DIRTY[r] = 1
  print ROW[r, COL_ID] ": " ROW[r, COL_STATUS] " | " ROW[r, COL_NOTE]
}

function emit_section(k,   i, line, b, nb, inblk, oldv, oldr, v, res) {
  nb = 0
  inblk = ""
  oldv = ""
  oldr = ""
  for (i = SEC_START[k]; i <= SEC_END[k]; i++) {
    line = LINE[i]
    if (!INCODE[i] && line ~ /^- \*\*Validation:\*\*/) { inblk = "v"; oldv = line; continue }
    if (!INCODE[i] && line ~ /^- \*\*Resolution:\*\*/) { inblk = "r"; oldr = line; continue }
    if (inblk != "" && line ~ /^[ \t]+[^ \t]/) {
      if (inblk == "v") oldv = oldv "\n" line
      else oldr = oldr "\n" line
      continue
    }
    inblk = ""
    b[++nb] = line
  }
  while (nb > 0 && trim(b[nb]) == "") nb--
  v = (k in NEWV) ? NEWV[k] : oldv
  res = (k in NEWR) ? keep_changed(NEWR[k], oldr) : oldr
  for (i = 1; i <= nb; i++) print b[i] > OUT
  if ((v != "" || res != "") && b[nb] !~ /^- /) print "" > OUT
  if (v != "") print v > OUT
  if (res != "") print res > OUT
  if (SEC_END[k] < N) print "" > OUT
}

function emit_table(   r) {
  if (trim(LINE[INSERT_AFTER]) != "") print "" > OUT
  print "## Triage" > OUT
  print "" > OUT
  print "| ID | Title | Verdict | Judgment | Risk | Status | Files Touched | Note |" > OUT
  print "| --- | --- | --- | --- | --- | --- | --- | --- |" > OUT
  for (r = 1; r <= NROW; r++) print row_text(r) > OUT
  print "" > OUT
}

function render(   i, r, k) {
  for (r = 1; r <= NROW; r++) if (ROW_DIRTY[r]) ROWAT[ROW_LINE[r]] = r
  for (k = 1; k <= NSEC; k++) if (SEC_DIRTY[k]) SECAT[SEC_START[k]] = k
  for (i = 1; i <= N; i++) {
    if (i in ROWAT) print row_text(ROWAT[i]) > OUT
    else if (i in SECAT) { k = SECAT[i]; emit_section(k); i = SEC_END[k] }
    else print LINE[i] > OUT
    if (i == INSERT_AFTER) emit_table()
    if (ADD_TEXT != "" && i == ADD_AFTER) printf "%s", ADD_TEXT > OUT
  }
  close(OUT)
}

BEGIN {
  MODE = ENVIRON["TRIAGE_MODE"]
  RET = ENVIRON["TRIAGE_RET"]
  OUT = ENVIRON["TRIAGE_OUT"]
  RETRY = "Retry after a blocked return. The first fixer wrote:"
  COL_ID = 1; COL_TITLE = 2; COL_VERDICT = 3; COL_JUDGMENT = 4
  COL_RISK = 5; COL_STATUS = 6; COL_FILES = 7; COL_NOTE = 8
}
RET != "" && FILENAME == RET { read_return(); next }
{ LINE[++N] = $0 }
END {
  index_report()
  if (MODE == "load") do_load()
  else if (MODE == "ingest") do_ingest()
  else if (MODE == "wave") do_wave()
  else if (MODE == "set") do_set()
  if (BAD) exit 3
  render()
}
AWK

# awk exits 3 when it rejects a return file, and the report is then left unchanged. ingest then exits 3.
rewrite() {
  local tmp code=0
  tmp="$(mktemp "$REPORT.XXXXXX")" ||
    die "cannot create a temporary file next to '$REPORT'. Check that its folder is writable."
  # The copy carries the report's file mode to the temporary file before awk overwrites its content.
  cp -p "$REPORT" "$tmp"
  export TRIAGE_MODE="$1" TRIAGE_RET="${2:-}" TRIAGE_OUT="$tmp"
  awk "$PROG" ${2:+"$2"} "$REPORT" || code=$?
  if [ "$code" -eq 0 ] && ! cmp -s "$tmp" "$REPORT"; then
    mv "$tmp" "$REPORT"
  else
    rm -f "$tmp"
  fi
  return "$code"
}

CMD="${1:-}"
REPORT="${2:-}"
[ -n "$CMD" ] && [ -n "$REPORT" ] || usage
shift 2
[ -f "$REPORT" ] || die "no report at '$REPORT'. Pass the path of a deep-review report."
# awk reads an operand like OUT=x.md as a variable assignment, not a file.
case "$REPORT" in /*) ;; *) REPORT="./$REPORT" ;; esac
export TRIAGE_RETURNS="${REPORT%.md}.returns"

case "$CMD" in
  load)
    [ "$#" -eq 0 ] || usage
    mkdir -p "$TRIAGE_RETURNS" ||
      die "cannot create '$TRIAGE_RETURNS'. Check that the report's folder is writable."
    echo "RETURNS=$TRIAGE_RETURNS"
    rewrite load
    ;;
  ingest)
    files=()
    if [ "$#" -eq 0 ]; then
      files=("$TRIAGE_RETURNS"/*.txt)
    else
      for a in "$@"; do
        case "$a" in
          '' | *[!A-Za-z0-9+-]*) die "'$a' is not a return file name. Pass names like LOG-2 or LOG-2+LOG-3." ;;
        esac
        files+=("$TRIAGE_RETURNS/$a.txt")
      done
    fi
    found=0
    failed=0
    for f in "${files[@]}"; do
      if [ ! -f "$f" ]; then
        [ "$#" -eq 0 ] || { echo "ERROR: no return file '$f'." >&2; [ "$failed" -ne 0 ] || failed=1; }
        continue
      fi
      found=1
      code=0
      rewrite ingest "$f" || code=$?
      case "$code" in
        0) rm -f "$f" ;;
        3) echo "ERROR: kept '$f'. Run its subagent again, then run ingest again." >&2; failed=3 ;;
        *) exit "$code" ;;
      esac
    done
    [ "$found" -eq 1 ] || [ "$#" -gt 0 ] || echo "No return files in '$TRIAGE_RETURNS'."
    exit "$failed"
    ;;
  wave)
    [ "$#" -eq 1 ] || usage
    size="$1"
    case "$size" in
      '' | *[!0-9]* | 0) die "wave size '$size' is not a positive whole number." ;;
    esac
    export TRIAGE_SIZE="$size"
    rewrite wave
    ;;
  set)
    ID="${1:-}"
    [ -n "$ID" ] || usage
    shift
    [ "$#" -gt 0 ] || usage
    status=""
    note=""
    reason=""
    note_set=0
    for a in "$@"; do
      case "$a" in
        status=*) status="${a#status=}" ;;
        note=*) note="${a#note=}"; note_set=1 ;;
        note+=*) note="${a#note+=}"; note_set=2 ;;
        reason=*) reason="${a#reason=}" ;;
        *) die "unknown setting '$a'. Use status=, note=, note+=, or reason=." ;;
      esac
    done
    if [ "$note" = "-" ] && [ "$reason" = "-" ]; then
      die "only one of note=, note+=, and reason= may be - (stdin)."
    fi
    if [ "$note" = "-" ]; then note=$(cat); fi
    if [ "$reason" = "-" ]; then reason=$(cat); fi
    case "$status" in
      '' | queued | in-progress) [ -z "$reason" ] || die "reason= applies only to status=skipped or status=blocked." ;;
      skipped | blocked) [ -n "$reason" ] || die "status=$status needs reason=<text> for the resolution block." ;;
      *) die "status '$status' is not queued, in-progress, skipped, or blocked." ;;
    esac
    export TRIAGE_ID="$ID" TRIAGE_STATUS="$status" TRIAGE_NOTE="$note" TRIAGE_NOTE_SET="$note_set"
    export TRIAGE_REASON="$reason"
    rewrite set
    ;;
  *) usage ;;
esac
