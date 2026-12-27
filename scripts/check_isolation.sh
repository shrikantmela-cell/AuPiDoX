#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

resolve_python() {
    if [ -x /usr/bin/python3 ] && /usr/bin/python3 -c 'import yaml' >/dev/null 2>&1; then
        echo "/usr/bin/python3"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        echo "python3"
        return 0
    fi
    echo "ERROR: python3 is required" >&2
    return 1
}

PYTHON_BIN="$(resolve_python)"

"$PYTHON_BIN" - "$REPO_ROOT" <<'PYEOF'
import json
import os
import posixpath
import re
import shutil
import subprocess
import sys
import yaml

repo_root = sys.argv[1]
errors = []


def _try_lex_bare_regex(text: str, i: int, prev_was_comment: bool):
    """If text[i] == '/' starts an SE-0354 bare regex literal, return end_idx, else None."""
    n = len(text)
    if i + 1 >= n:
        return None
    nxt = text[i + 1]
    # Reject //, /*, newline, or leading space/tab (SE-0354)
    if nxt in (" ", "\t", "\n", "\r", "/", "*"):
        return None
    # Left-context: '/' after identifier, digit, closing delim, quote, or operator is division/operator
    if i > 0 and not prev_was_comment and text[i - 1] not in " \t\n\r([{,;:":
        return None
    j = i + 1
    last_escaped = False
    while j < n:
        c = text[j]
        if c in ("\n", "\r"):
            return None
        if c == "\\":
            if j + 1 < n and text[j + 1] not in ("\n", "\r"):
                j += 2
                last_escaped = True
                continue
            return None
        if c == "/":
            if not last_escaped and text[j - 1] in (" ", "\t"):
                return None
            return j + 1
        last_escaped = False
        j += 1
    return None


def iter_swift_tokens(text: str, start: int = 0):
    """Yield (kind, segment, start_idx, end_idx) across Swift source text.
    Kinds: 'comment', 'string_open', 'string_body', 'string_close',
           'interp_open', 'interp_end', 'regex', 'code'.
    """
    n = len(text)
    i = start
    stack = []  # entries: ["string", is_multiline, hash_count] or ["interp", paren_depth]
    prev_was_comment = False

    while i < n:
        if stack and stack[-1][0] == "string":
            _, is_multiline, k = stack[-1]
            close_delim = ('"""' if is_multiline else '"') + ("#" * k)
            if text.startswith(close_delim, i):
                end = i + len(close_delim)
                stack.pop()
                prev_was_comment = False
                yield ("string_close", text[i:end], i, end)
                i = end
                continue
            if not is_multiline and text[i] == "\n":
                # Recover on malformed unclosed single-line string literal.
                stack.pop()
                prev_was_comment = False
                yield ("code", "\n", i, i + 1)
                i += 1
                continue
            esc_prefix = "\\" + ("#" * k)
            if text.startswith(esc_prefix, i):
                after = i + len(esc_prefix)
                if after < n and text[after] == "(":
                    end = after + 1
                    stack.append(["interp", 1])
                    prev_was_comment = False
                    yield ("interp_open", text[i:end], i, end)
                    i = end
                    continue
                end = min(n, after + 1)
                prev_was_comment = False
                yield ("string_body", text[i:end], i, end)
                i = end
                continue
            prev_was_comment = False
            yield ("string_body", text[i], i, i + 1)
            i += 1
            continue

        # Code mode (top-level or inside string interpolation)
        if text.startswith("//", i):
            nl = text.find("\n", i + 2)
            end = n if nl == -1 else nl
            prev_was_comment = True
            yield ("comment", text[i:end], i, end)
            i = end
            continue
        if text.startswith("/*", i):
            j = i + 2
            bdepth = 1
            while j < n and bdepth > 0:
                if text.startswith("/*", j):
                    bdepth += 1
                    j += 2
                elif text.startswith("*/", j):
                    bdepth -= 1
                    j += 2
                else:
                    j += 1
            prev_was_comment = True
            yield ("comment", text[i:j], i, j)
            i = j
            continue

        ch = text[i]
        if ch == "#" or ch == '"':
            k = 0
            while i + k < n and text[i + k] == "#":
                k += 1
            if i + k < n and text[i + k] == '"':
                is_multiline = text.startswith('"""', i + k)
                delim_end = i + k + (3 if is_multiline else 1)
                stack.append(["string", is_multiline, k])
                prev_was_comment = False
                yield ("string_open", text[i:delim_end], i, delim_end)
                i = delim_end
                continue
            if k >= 1 and i + k < n and text[i + k] == "/":
                # Extended regex literal #/.../# (prevents '"' or '/*' inside regex from desyncing)
                close_rx = "/" + ("#" * k)
                end_rx = text.find(close_rx, i + k + 1)
                end = n if end_rx == -1 else end_rx + len(close_rx)
                prev_was_comment = False
                yield ("regex", text[i:end], i, end)
                i = end
                continue
            if k > 0:
                prev_was_comment = False
                yield ("code", text[i:i + k], i, i + k)
                i += k
                continue

        if ch == "/":
            rx_end = _try_lex_bare_regex(text, i, prev_was_comment)
            if rx_end is not None:
                prev_was_comment = False
                yield ("regex", text[i:rx_end], i, rx_end)
                i = rx_end
                continue

        if stack and stack[-1][0] == "interp":
            if ch == "(":
                stack[-1][1] += 1
                prev_was_comment = False
                yield ("code", "(", i, i + 1)
                i += 1
                continue
            if ch == ")":
                stack[-1][1] -= 1
                prev_was_comment = False
                if stack[-1][1] == 0:
                    stack.pop()
                    yield ("interp_end", ")", i, i + 1)
                else:
                    yield ("code", ")", i, i + 1)
                i += 1
                continue

        prev_was_comment = False
        yield ("code", ch, i, i + 1)
        i += 1


def strip_swift_comments(text: str) -> str:
    out = []
    for kind, seg, _, _ in iter_swift_tokens(text):
        if kind == "comment":
            nl_count = seg.count("\n")
            if nl_count:
                out.append("\n" * nl_count)
            elif seg.startswith("/*"):
                # Preserve token separation (e.g. import/*x*/CoreStorage -> import CoreStorage).
                out.append(" ")
        else:
            out.append(seg)
    return "".join(out)


def neutralize_swift_strings(text: str) -> str:
    """Replace string and extended-regex literals (including interpolations) with empty literals."""
    out = []
    str_depth = 0
    for kind, seg, _, _ in iter_swift_tokens(text):
        if kind == "string_open":
            if str_depth == 0:
                out.append('""')
            str_depth += 1
        elif kind == "string_close":
            str_depth = max(0, str_depth - 1)
        elif kind == "regex":
            if str_depth == 0:
                nl_count = seg.count("\n")
                out.append("\n" * nl_count if nl_count else " ")
        elif str_depth == 0:
            out.append(seg)
    return "".join(out)


def extract_balanced(text: str, open_idx: int, open_ch: str, close_ch: str):
    n = len(text)
    if open_idx < 0 or open_idx >= n or text[open_idx] != open_ch:
        raise ValueError(f"Expected '{open_ch}' at {open_idx}")
    depth = 0
    str_depth = 0
    for kind, seg, idx, _ in iter_swift_tokens(text, start=open_idx):
        if kind == "string_open":
            str_depth += 1
            continue
        if kind == "string_close":
            str_depth = max(0, str_depth - 1)
            continue
        if kind != "code":
            continue
        # Only track delimiters in code tokens (including interpolations where () balance cleanly).
        for off, ch in enumerate(seg):
            if ch == open_ch:
                depth += 1
            elif ch == close_ch:
                depth -= 1
                if depth == 0:
                    close_pos = idx + off
                    return text[open_idx + 1:close_pos], close_pos
    raise ValueError(f"Unbalanced {open_ch}{close_ch} starting at {open_idx}")


def find_matching_gt(text: str, lt_idx: int) -> int:
    """Find matching '>' for generic clause starting at lt_idx, handling nested '<...>' and '->'."""
    n = len(text)
    if lt_idx < 0 or lt_idx >= n or text[lt_idx] != "<":
        raise ValueError(f"Expected '<' at {lt_idx}")
    depth = 0
    i = lt_idx
    while i < n:
        if text.startswith("->", i):
            i += 2
            continue
        ch = text[i]
        if ch == "<":
            depth += 1
        elif ch == ">":
            depth -= 1
            if depth == 0:
                return i
        elif ch in "{};":
            raise ValueError(f"Unexpected '{ch}' inside generic clause at {i}")
        i += 1
    raise ValueError(f"Unbalanced '<>' starting at {lt_idx}")


def extract_top_level_members(block_inner: str) -> str:
    out = []
    depth = 0
    str_depth = 0
    for kind, seg, _, _ in iter_swift_tokens(block_inner):
        if kind == "string_open":
            if str_depth == 0 and depth == 0:
                out.append('""')
            str_depth += 1
            continue
        if kind == "string_close":
            str_depth = max(0, str_depth - 1)
            continue
        if kind != "code":
            continue
        for ch in seg:
            if ch == "{":
                if depth == 0 and str_depth == 0:
                    out.append("{")
                depth += 1
            elif ch == "}":
                depth = max(0, depth - 1)
                if depth == 0 and str_depth == 0:
                    out.append("}")
            elif depth == 0 and str_depth == 0:
                out.append(ch)
    return "".join(out)


def split_top_level_csv(text: str):
    items = []
    cur = []
    p_depth = b_depth = c_depth = 0
    str_depth = 0
    for kind, seg, _, _ in iter_swift_tokens(text):
        if kind == "string_open":
            str_depth += 1
            cur.append(seg)
            continue
        if kind == "string_close":
            str_depth = max(0, str_depth - 1)
            cur.append(seg)
            continue
        if kind != "code" or str_depth > 0:
            cur.append(seg)
            continue
        for ch in seg:
            if ch == "(":
                p_depth += 1
            elif ch == ")":
                p_depth -= 1
            elif ch == "[":
                b_depth += 1
            elif ch == "]":
                b_depth -= 1
            elif ch == "{":
                c_depth += 1
            elif ch == "}":
                c_depth -= 1
            elif ch == "," and p_depth == 0 and b_depth == 0 and c_depth == 0:
                item = "".join(cur).strip()
                if item:
                    items.append(item)
                cur = []
                continue
            cur.append(ch)
    tail = "".join(cur).strip()
    if tail:
        items.append(tail)
    return items


IMPORT_PREFIX = (
    r"(?:^|;)[ \t]*"
    r"(?:@[A-Za-z_][A-Za-z0-9_]*(?:\s*\((?:[^()]|\([^()]*\))*\)\s*|\s+)"
    r"|(?:public|package|internal|fileprivate|private)\s+)*"
    r"import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
)

_ATTR_RE = r"@[A-Za-z_][A-Za-z0-9_]*(?:\s*\((?:[^()]|\([^()]*\))*\))?\s*"

TYPEALIAS_HEAD_RE = re.compile(r"\btypealias\s+(`?[A-Za-z_][A-Za-z0-9_]*`?)")
TYPEALIAS_RHS_RE = re.compile(
    r"\s*=\s*(`?[A-Za-z_][A-Za-z0-9_]*`?(?:\s*\.\s*`?[A-Za-z_][A-Za-z0-9_]*`?)*)"
)


def _strip_bt(ident: str) -> str:
    return ident.strip("`").strip()


def collect_vault_grant_names(neutralized_files) -> set[str]:
    """Collect VaultAccessGrant and all transitive typealias names across Sources/."""
    alias_edges = {}  # lhs -> list[(rhs_full_norm, rhs_leaf)]
    for _, grant_code in neutralized_files:
        for m in TYPEALIAS_HEAD_RE.finditer(grant_code):
            lhs = _strip_bt(m.group(1))
            pos = m.end()
            while pos < len(grant_code) and grant_code[pos].isspace():
                pos += 1
            if pos < len(grant_code) and grant_code[pos] == "<":
                try:
                    pos = find_matching_gt(grant_code, pos) + 1
                except ValueError:
                    continue
            rhs_m = TYPEALIAS_RHS_RE.match(grant_code, pos)
            if not rhs_m:
                continue
            parts = [_strip_bt(p) for p in rhs_m.group(1).split(".")]
            rhs_full = ".".join(parts)
            rhs_leaf = parts[-1]
            alias_edges.setdefault(lhs, []).append((rhs_full, rhs_leaf))

    grant_names = {"VaultAccessGrant"}
    changed = True
    while changed:
        changed = False
        for lhs, targets in alias_edges.items():
            if lhs in grant_names:
                continue
            for rhs_full, rhs_leaf in targets:
                if rhs_leaf in grant_names or rhs_full in grant_names:
                    grant_names.add(lhs)
                    changed = True
                    break
    return grant_names


def build_vault_grant_header_re(grant_names: set[str]):
    name_alt = "|".join(re.escape(n) for n in sorted(grant_names, key=len, reverse=True))
    return re.compile(
        rf"(?:^|[;\n\}}])[ \t]*(?P<prefix>(?:{_ATTR_RE}|(?:public|open|package|internal|fileprivate|private|final|indirect|nonisolated|MainActor)\s+)*)"
        rf"(?P<kind>struct|class|actor|enum|extension)\s+"
        rf"(?:`?[A-Za-z_][A-Za-z0-9_]*`?(?:\s*\.\s*`?[A-Za-z_][A-Za-z0-9_]*`?)*\s*\.\s*)?"
        rf"`?(?:{name_alt})`?(?![A-Za-z0-9_])[^{{;]*\{{",
        re.M,
    )

INIT_MOD_RE = re.compile(
    rf"(?:^|[;\}}\s\)])(?P<mods>(?:{_ATTR_RE}|(?:public|open|package|internal|fileprivate|private|convenience|required|override|final|nonisolated(?:\s*\([^)]*\))?|mutating|nonmutating|dynamic)\s+)*)"
    r"init\b\s*[?!]?\s*(?P<after>[<(])",
    re.M,
)


class OpenStepParser:
    def __init__(self, text: str):
        self.text = text
        self.n = len(text)
        self.pos = 0

    def skip_ws_and_comments(self):
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch.isspace():
                self.pos += 1
            elif self.text.startswith("//", self.pos):
                nl = self.text.find("\n", self.pos)
                self.pos = self.n if nl == -1 else nl + 1
            elif self.text.startswith("/*", self.pos):
                end = self.text.find("*/", self.pos + 2)
                if end == -1:
                    raise ValueError("Unterminated block comment in pbxproj")
                self.pos = end + 2
            else:
                break

    def parse(self):
        self.skip_ws_and_comments()
        val = self.parse_value()
        self.skip_ws_and_comments()
        if self.pos != self.n:
            raise ValueError(f"Trailing content at pos {self.pos}")
        return val

    def parse_value(self):
        self.skip_ws_and_comments()
        if self.pos >= self.n:
            raise ValueError("Unexpected EOF")
        ch = self.text[self.pos]
        if ch == "{":
            return self.parse_dict()
        if ch == "(":
            return self.parse_array()
        if ch == '"':
            return self.parse_quoted()
        return self.parse_bare()

    def parse_dict(self):
        self.pos += 1  # {
        result = {}
        while True:
            self.skip_ws_and_comments()
            if self.pos >= self.n:
                raise ValueError("Unterminated dict")
            if self.text[self.pos] == "}":
                self.pos += 1
                return result
            key = self.parse_string_or_bare()
            self.skip_ws_and_comments()
            if self.pos >= self.n or self.text[self.pos] != "=":
                raise ValueError(f"Expected '=' after key {key} at {self.pos}")
            self.pos += 1
            val = self.parse_value()
            self.skip_ws_and_comments()
            if self.pos >= self.n or self.text[self.pos] != ";":
                raise ValueError(f"Expected ';' after value for {key} at {self.pos}")
            self.pos += 1
            result[key] = val

    def parse_array(self):
        self.pos += 1  # (
        result = []
        while True:
            self.skip_ws_and_comments()
            if self.pos >= self.n:
                raise ValueError("Unterminated array")
            if self.text[self.pos] == ")":
                self.pos += 1
                return result
            val = self.parse_value()
            result.append(val)
            self.skip_ws_and_comments()
            if self.pos < self.n and self.text[self.pos] == ",":
                self.pos += 1
            elif self.pos < self.n and self.text[self.pos] == ")":
                continue
            else:
                raise ValueError(f"Expected ',' or ')' in array at {self.pos}")

    def parse_string_or_bare(self):
        self.skip_ws_and_comments()
        if self.pos < self.n and self.text[self.pos] == '"':
            return self.parse_quoted()
        return self.parse_bare()

    def parse_quoted(self):
        self.pos += 1  # opening "
        chars = []
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch == "\\":
                self.pos += 1
                if self.pos >= self.n:
                    raise ValueError("Unterminated escape in string")
                esc = self.text[self.pos]
                mapping = {"n": "\n", "r": "\r", "t": "\t", '"': '"', "\\": "\\"}
                chars.append(mapping.get(esc, esc))
                self.pos += 1
            elif ch == '"':
                self.pos += 1
                return "".join(chars)
            else:
                chars.append(ch)
                self.pos += 1
        raise ValueError("Unterminated quoted string")

    def parse_bare(self):
        start = self.pos
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch.isspace() or ch in "{}()=;," or self.text.startswith("//", self.pos) or self.text.startswith("/*", self.pos):
                break
            self.pos += 1
        if self.pos == start:
            raise ValueError(f"Unexpected char '{self.text[self.pos]}' at {self.pos}")
        return self.text[start:self.pos]


# 1. Check Package.swift
SPM_TARGET_POLICY = {
    "CoreAI": {"dump_type": "regular", "allowed_deps": set()},
    "CoreSecurity": {"dump_type": "regular", "allowed_deps": {"COpenSSLLinux"}},
    "CoreMonetization": {"dump_type": "regular", "allowed_deps": set()},
    "CoreStorage": {"dump_type": "regular", "allowed_deps": {"CoreSecurity", "CSQLiteLinux"}},
    "CoreSearch": {"dump_type": "regular", "allowed_deps": {"CoreStorage", "CoreSecurity", "CoreAI"}},
}

pkg_path = os.path.join(repo_root, "Package.swift")
if not os.path.isfile(pkg_path):
    errors.append("Missing Package.swift")
else:
    pkg_raw = open(pkg_path, "r", encoding="utf-8").read()
    pkg_text = strip_swift_comments(pkg_raw)
    pkg_no_str = neutralize_swift_strings(pkg_text)
    if re.search(r"#\s*(?:if|elseif|else|endif)\b", pkg_no_str):
        errors.append("Package.swift must not contain #if/#elseif/#else/#endif conditional directives")

    pkg_stripped = pkg_text.strip()
    pkg_header_m = re.match(
        r"^import\s+PackageDescription\s+let\s+package\s*=\s*Package\s*\(",
        pkg_stripped,
    )
    if not pkg_header_m:
        errors.append(
            "Package.swift must contain only 'import PackageDescription' followed by 'let package = Package(...)'"
        )
    else:
        try:
            pkg_args_inner, pkg_close_idx = extract_balanced(
                pkg_stripped, pkg_header_m.end() - 1, "(", ")"
            )
            trailing = pkg_stripped[pkg_close_idx + 1:].strip()
            if trailing:
                errors.append(
                    f"Package.swift must not contain statements after Package(...) (found: {trailing[:80]})"
                )
            targets_exprs = []
            for parg in split_top_level_csv(pkg_args_inner):
                pm_deps = re.match(r"^dependencies\s*:\s*(.+)$", parg, re.S)
                if pm_deps:
                    dval = pm_deps.group(1).strip()
                    if not re.fullmatch(r"\[\s*\]", dval):
                        errors.append(f"Package.swift: package-level dependencies must be [] (found {dval})")
                pm_targets = re.match(r"^targets\s*:\s*(.+)$", parg, re.S)
                if pm_targets:
                    targets_exprs.append(pm_targets.group(1).strip())
            if len(targets_exprs) != 1:
                errors.append("Package.swift must declare targets: [...] exactly once inside Package(...)")
            else:
                texpr = targets_exprs[0]
                if not texpr.startswith("["):
                    errors.append("Package.swift: targets must use a single inline array literal")
                else:
                    t_inner, t_close = extract_balanced(texpr, 0, "[", "]")
                    if t_close != len(texpr) - 1:
                        errors.append(
                            "Package.swift: targets must use a single inline array literal (no '+' or trailing expression)"
                        )
                    else:
                        for t_item in split_top_level_csv(t_inner):
                            tm = re.match(r"^\.(systemLibrary|target|executableTarget|testTarget)\s*\(", t_item)
                            if not tm:
                                errors.append(f"Package.swift: disallowed expression in targets array: {t_item[:80]}")
                                continue
                            _, item_close = extract_balanced(t_item, tm.end() - 1, "(", ")")
                            if item_close != len(t_item) - 1:
                                errors.append(f"Package.swift: trailing expression on target entry: {t_item[:80]}")
        except ValueError as exc:
            errors.append(f"Package.swift structural parse error: {exc}")

    if re.search(r"\.package\s*\(", pkg_text):
        errors.append("Package.swift must have zero external .package(...) dependencies")
    pkg_targets = {}
    pkg_target_order = []
    for m in re.finditer(r"\.(systemLibrary|target|executableTarget|testTarget)\s*\(", pkg_text):
        kind = m.group(1)
        args, _ = extract_balanced(pkg_text, m.end() - 1, "(", ")")
        top_args = split_top_level_csv(args)
        tname = None
        dep_exprs = []
        for arg in top_args:
            nm = re.match(r'^name\s*:\s*(.+)$', arg, re.S)
            if nm:
                nval = nm.group(1).strip()
                lit = re.fullmatch(r'"([^"\\]+)"', nval)
                if not lit:
                    errors.append(f"Package.swift: target name must be a literal string (found {nval})")
                else:
                    tname = lit.group(1)
                continue
            dm = re.match(r'^dependencies\s*:\s*(.+)$', arg, re.S)
            if dm:
                dep_exprs.append(dm.group(1).strip())
        if not tname:
            continue
        dep_items = []
        if len(dep_exprs) > 1:
            errors.append(f"Package.swift: target {tname} must specify dependencies at most once")
        for dep_expr in dep_exprs:
            if not dep_expr.startswith("["):
                errors.append(f"Package.swift: target {tname} must use an inline array literal for dependencies")
                continue
            try:
                deps_inner, close_idx = extract_balanced(dep_expr, 0, "[", "]")
            except ValueError:
                errors.append(f"Package.swift: target {tname} has unbalanced dependencies array")
                continue
            if close_idx != len(dep_expr) - 1:
                errors.append(
                    f"Package.swift: target {tname} must use a single inline array literal for dependencies (no '+' or trailing expression)"
                )
                continue
            dep_items = split_top_level_csv(deps_inner)

        parsed_deps = []
        for item in dep_items:
            lit_m = re.fullmatch(r'"([^"\\]+)"', item)
            if lit_m:
                parsed_deps.append((lit_m.group(1), item))
                continue
            call_m = re.match(r'^\.(target|byName)\s*\(', item)
            if call_m:
                try:
                    call_inner, call_close = extract_balanced(item, call_m.end() - 1, "(", ")")
                except ValueError:
                    errors.append(f"Package.swift: target {tname} has malformed dependency {item}")
                    continue
                if call_close != len(item) - 1:
                    errors.append(
                        f"Package.swift: target {tname} dependency must be a single literal or .target/.byName call (found {item})"
                    )
                    continue
                call_args = split_top_level_csv(call_inner)
                name_lit = re.fullmatch(r'name\s*:\s*"([^"\\]+)"', call_args[0]) if call_args else None
                if not name_lit:
                    errors.append(f"Package.swift: target {tname} dependency {item} must use a literal name")
                    continue
                parsed_deps.append((name_lit.group(1), item))
                continue
            errors.append(
                f"Package.swift: target {tname} dependency must be a string literal or .target/.byName with literal name (found {item})"
            )

        pkg_targets[tname] = (kind, parsed_deps)
        pkg_target_order.append(tname)

    shim_owner = {"CSQLiteLinux": "CoreStorage", "COpenSSLLinux": "CoreSecurity"}
    shim_seen = {"CSQLiteLinux": False, "COpenSSLLinux": False}
    for tname in pkg_target_order:
        kind, parsed_deps = pkg_targets[tname]
        for dep_name, item in parsed_deps:
            if dep_name in shim_owner:
                allowed_target = shim_owner[dep_name]
                if tname != allowed_target or kind != "target":
                    errors.append(f"Package.swift: {tname} must not depend on Linux shim {dep_name}")
                elif not re.fullmatch(
                    rf'\.target\(\s*name:\s*"{dep_name}"\s*,\s*condition:\s*\.when\(\s*platforms:\s*\[\s*\.linux\s*\]\s*\)\s*\)',
                    item,
                ):
                    errors.append(
                        f'Package.swift: {dep_name} in {tname} must use .target(name: "{dep_name}", condition: .when(platforms: [.linux]))'
                    )
                else:
                    shim_seen[dep_name] = True
    for shim, seen in shim_seen.items():
        if not seen:
            errors.append(f"Package.swift: expected Linux-gated dependency for {shim} in {shim_owner[shim]}")

    for tname, spec in SPM_TARGET_POLICY.items():
        if tname not in pkg_targets:
            errors.append(f"Package.swift: missing {tname} target")
        else:
            kind, parsed_deps = pkg_targets[tname]
            if kind != "target":
                errors.append(f"Package.swift: {tname} must be a .target")
            for dep_name, _ in parsed_deps:
                if dep_name not in spec["allowed_deps"]:
                    errors.append(f"Package.swift: {tname} has forbidden dependency {dep_name}")

    swift_bin = shutil.which("swift")
    if swift_bin:
        proc = subprocess.run(
            [swift_bin, "package", "dump-package", "--package-path", repo_root],
            capture_output=True,
            text=True,
            timeout=30,
        )
        if proc.returncode != 0:
            errors.append(f"Package.swift: 'swift package dump-package' failed: {proc.stderr.strip()}")
        else:
            try:
                dump = json.loads(proc.stdout)
                if dump.get("dependencies"):
                    errors.append("Package.swift (dump-package): must have zero external dependencies")
                dump_targets = {t.get("name"): t for t in dump.get("targets", []) if t.get("name")}
                for tname, spec in SPM_TARGET_POLICY.items():
                    dt = dump_targets.get(tname)
                    if not dt:
                        errors.append(f"Package.swift (dump-package): missing target {tname}")
                        continue
                    if dt.get("type") != spec["dump_type"]:
                        errors.append(
                            f"Package.swift (dump-package): {tname} must have type {spec['dump_type']} (found {dt.get('type')})"
                        )
                    for dep_obj in dt.get("dependencies", []):
                        if not isinstance(dep_obj, dict) or len(dep_obj) != 1:
                            errors.append(f"Package.swift (dump-package): {tname} has unexpected dependency {dep_obj}")
                            continue
                        dep_kind, dep_val = next(iter(dep_obj.items()))
                        if dep_kind not in ("byName", "target") or not isinstance(dep_val, list) or not dep_val:
                            errors.append(f"Package.swift (dump-package): {tname} has disallowed dependency kind {dep_obj}")
                            continue
                        dep_name = dep_val[0]
                        cond = dep_val[1] if len(dep_val) > 1 else None
                        if dep_name not in spec["allowed_deps"]:
                            errors.append(
                                f"Package.swift (dump-package): {tname} has forbidden dependency {dep_name}"
                            )
                        elif dep_name in ("CSQLiteLinux", "COpenSSLLinux"):
                            if dep_kind != "target" or cond != {"platformNames": ["linux"]}:
                                errors.append(
                                    f"Package.swift (dump-package): {dep_name} in {tname} must be Linux-conditioned"
                                )
            except Exception as exc:
                errors.append(f"Package.swift (dump-package) JSON error: {exc}")

FORBIDDEN_LDFLAGS_RE = re.compile(
    r"(?:"
    r"-l\s*(?:Core|Feature|DesignSystem|sqlite3?)"
    r"|lib(?:Core|Feature|DesignSystem|sqlite3?)"
    r"|BUILT_PRODUCTS_DIR"
    r"|-framework\s+(?:Core|Feature|DesignSystem)"
    r"|\b(?:Core(?:Security|Storage|Search|AI|Monetization)|Feature[A-Za-z0-9_]*|DesignSystem)\b"
    r")"
)

# 2. Check project.yml
yml_path = os.path.join(repo_root, "project.yml")
if not os.path.isfile(yml_path):
    errors.append("Missing project.yml")
else:
    with open(yml_path, "r", encoding="utf-8") as f:
        yml_data = yaml.safe_load(f)
    if "packages" in yml_data:
        errors.append("project.yml must not declare a top-level packages: key")
    raw_yml = open(yml_path, "r", encoding="utf-8").read()
    for shim in ("CSQLiteLinux", "COpenSSLLinux"):
        if shim in raw_yml:
            errors.append(f"project.yml must never reference Linux shim {shim}")
    targets = yml_data.get("targets", {})
    for leaf in ("CoreAI", "CoreSecurity", "CoreMonetization", "DesignSystem"):
        deps = targets.get(leaf, {}).get("dependencies", [])
        if deps:
            errors.append(f"project.yml: {leaf} must have empty dependencies, found {deps}")

    storage_deps = targets.get("CoreStorage", {}).get("dependencies", [])
    for d in storage_deps:
        if not (
            isinstance(d, dict)
            and (d == {"target": "CoreSecurity"} or d == {"sdk": "libsqlite3.tbd"})
        ):
            errors.append(f"project.yml: CoreStorage has forbidden dependency {d}")

    search_deps = targets.get("CoreSearch", {}).get("dependencies", [])
    for d in search_deps:
        if not (
            isinstance(d, dict)
            and set(d.keys()) == {"target"}
            and d.get("target") in {"CoreStorage", "CoreSecurity", "CoreAI"}
        ):
            errors.append(f"project.yml: CoreSearch has forbidden dependency {d}")

    widget_deps = targets.get("AuPiDoXWidgets", {}).get("dependencies", [])
    for d in widget_deps:
        if isinstance(d, dict) and str(d.get("target", "")).startswith("Core"):
            errors.append(f"project.yml: AuPiDoXWidgets must not depend on {d}")
    if widget_deps:
        errors.append(f"project.yml: AuPiDoXWidgets must have empty dependencies, found {widget_deps}")

    def _check_yml_ldflags(settings_dict, scope: str):
        if not isinstance(settings_dict, dict):
            return
        for k, v in settings_dict.items():
            if k == "OTHER_LDFLAGS" or str(k).startswith("OTHER_LDFLAGS["):
                joined = " ".join(str(x) for x in v) if isinstance(v, list) else str(v)
                if FORBIDDEN_LDFLAGS_RE.search(joined):
                    errors.append(f"project.yml: {scope} OTHER_LDFLAGS contains forbidden reference: {joined}")
            elif isinstance(v, dict):
                _check_yml_ldflags(v, f"{scope}.{k}")

    _check_yml_ldflags(yml_data.get("settings", {}), "base")
    _check_yml_ldflags(targets.get("AuPiDoXWidgets", {}).get("settings", {}), "AuPiDoXWidgets")

# 3. Check project.pbxproj
pbx_path = os.path.join(repo_root, "AuPiDoX.xcodeproj", "project.pbxproj")
if not os.path.isfile(pbx_path):
    errors.append("Missing AuPiDoX.xcodeproj/project.pbxproj")
else:
    pbx_raw = open(pbx_path, "r", encoding="utf-8").read()
    for forbidden in ("XCLocalSwiftPackageReference", "XCRemoteSwiftPackageReference", "CSQLiteLinux", "COpenSSLLinux"):
        if forbidden in pbx_raw:
            errors.append(f"project.pbxproj contains forbidden reference: {forbidden}")
    try:
        pbx = OpenStepParser(pbx_raw).parse()
        objects = pbx.get("objects", {})
        parent_of = {}
        for gid, obj in objects.items():
            if isinstance(obj, dict) and obj.get("isa") in ("PBXGroup", "PBXVariantGroup", "XCVersionGroup"):
                for cid in obj.get("children", []):
                    parent_of[cid] = gid

        def resolve_pbx_path(ref_id: str) -> str:
            if not ref_id:
                return ""
            parts = []
            cur_id = ref_id
            seen = set()
            while cur_id and cur_id not in seen:
                seen.add(cur_id)
                obj = objects.get(cur_id)
                if not isinstance(obj, dict):
                    return ""
                st = obj.get("sourceTree", "<group>")
                p = obj.get("path", "")
                if p:
                    parts.append(p)
                if st == "<group>":
                    cur_id = parent_of.get(cur_id)
                elif st == "SOURCE_ROOT":
                    break
                else:
                    return f"__UNEXPECTED_SOURCETREE__:{st}:{p}"
            if not parts:
                return ""
            return posixpath.normpath(posixpath.join(*reversed(parts)))

        native_targets = {
            v.get("name"): v
            for v in objects.values()
            if isinstance(v, dict) and v.get("isa") == "PBXNativeTarget"
        }
        local_product_refs = {
            t.get("productReference")
            for t in native_targets.values()
            if t.get("productReference")
        }
        PBX_DAG_POLICY = {
            "CoreAI": {"targets": set(), "sdks": set()},
            "CoreSecurity": {"targets": set(), "sdks": set()},
            "CoreMonetization": {"targets": set(), "sdks": set()},
            "DesignSystem": {"targets": set(), "sdks": set()},
            "CoreStorage": {"targets": {"CoreSecurity"}, "sdks": {"usr/lib/libsqlite3.tbd"}},
            "CoreSearch": {"targets": {"CoreStorage", "CoreSecurity", "CoreAI"}, "sdks": set()},
        }
        product_ref_to_target = {
            t.get("productReference"): tname
            for tname, t in native_targets.items()
            if t.get("productReference")
        }
        for tname, policy in PBX_DAG_POLICY.items():
            t = native_targets.get(tname)
            if not t:
                errors.append(f"project.pbxproj missing target {tname}")
                continue
            if t.get("packageProductDependencies"):
                errors.append(f"project.pbxproj: {tname} must have zero packageProductDependencies")
            for did in t.get("dependencies", []):
                dep_obj = objects.get(did, {})
                dep_target_id = dep_obj.get("target", "")
                dep_target_name = objects.get(dep_target_id, {}).get("name", did)
                if dep_target_name not in policy["targets"]:
                    errors.append(f"project.pbxproj: {tname} has forbidden target dependency {dep_target_name}")
            for pid in t.get("buildPhases", []):
                phase = objects.get(pid, {})
                if phase.get("isa") != "PBXFrameworksBuildPhase":
                    continue
                for bfid in phase.get("files", []):
                    bf = objects.get(bfid, {})
                    if bf.get("productRef"):
                        errors.append(f"project.pbxproj: {tname} must not link Swift package products")
                        continue
                    fref_id = bf.get("fileRef", "")
                    fref = objects.get(fref_id, {})
                    linked_target = product_ref_to_target.get(fref_id)
                    if linked_target:
                        if linked_target not in policy["targets"]:
                            errors.append(f"project.pbxproj: {tname} must not link {linked_target}")
                    else:
                        raw_p = fref.get("path", "")
                        norm_p = posixpath.normpath(raw_p) if raw_p else ""
                        if not (
                            fref.get("sourceTree") == "SDKROOT"
                            and norm_p in policy["sdks"]
                            and ".." not in raw_p.split("/")
                        ):
                            errors.append(f"project.pbxproj: {tname} has forbidden framework/lib {raw_p or fref_id or bfid}")
        w = native_targets.get("AuPiDoXWidgets")
        if not w:
            errors.append("project.pbxproj missing target AuPiDoXWidgets")
        else:
            def _check_pbx_config_list(cfg_list_id: str, scope: str):
                cfg_list = objects.get(cfg_list_id, {})
                for cid in cfg_list.get("buildConfigurations", []):
                    cfg = objects.get(cid, {})
                    bs = cfg.get("buildSettings", {})
                    if not isinstance(bs, dict):
                        continue
                    for k, v in bs.items():
                        if k == "OTHER_LDFLAGS" or k.startswith("OTHER_LDFLAGS["):
                            joined = " ".join(str(x) for x in v) if isinstance(v, list) else str(v)
                            if FORBIDDEN_LDFLAGS_RE.search(joined):
                                errors.append(
                                    f"project.pbxproj: {scope} ({cfg.get('name', cid)}) OTHER_LDFLAGS contains forbidden reference: {joined}"
                                )

            _check_pbx_config_list(w.get("buildConfigurationList", ""), "AuPiDoXWidgets")
            root_proj_obj = objects.get(pbx.get("rootObject", ""), {})
            if isinstance(root_proj_obj, dict):
                _check_pbx_config_list(root_proj_obj.get("buildConfigurationList", ""), "PBXProject")

            if w.get("dependencies"):
                errors.append("project.pbxproj: AuPiDoXWidgets must have zero target dependencies")
            if w.get("packageProductDependencies"):
                errors.append("project.pbxproj: AuPiDoXWidgets must have zero packageProductDependencies")
            for sgid in w.get("fileSystemSynchronizedGroups", []):
                sresolved = resolve_pbx_path(sgid)
                if not sresolved or not (sresolved == "Sources/Widgets" or sresolved.startswith("Sources/Widgets/")):
                    errors.append(
                        f"project.pbxproj: AuPiDoXWidgets synchronized group must be under Sources/Widgets/ (found {sresolved or sgid})"
                    )
            for pid in w.get("buildPhases", []):
                phase = objects.get(pid, {})
                if phase.get("isa") == "PBXFrameworksBuildPhase":
                    for bfid in phase.get("files", []):
                        bf = objects.get(bfid, {})
                        if bf.get("productRef"):
                            errors.append("project.pbxproj: AuPiDoXWidgets must not link Swift package products")
                            continue
                        fref_id = bf.get("fileRef", "")
                        fref = objects.get(fref_id, {})
                        raw_path = fref.get("path", "")
                        fname = raw_path or fref.get("name", "")
                        source_tree = fref.get("sourceTree", "")
                        norm_path = posixpath.normpath(raw_path) if raw_path else ""
                        has_traversal = (
                            not raw_path
                            or raw_path.startswith("/")
                            or ".." in raw_path.split("/")
                            or norm_path.startswith("..")
                            or norm_path.startswith("/")
                        )
                        is_system_framework = (
                            bool(fref)
                            and source_tree == "SDKROOT"
                            and not has_traversal
                            and norm_path.endswith(".framework")
                            and (
                                norm_path.startswith("System/Library/Frameworks/")
                                or norm_path.startswith("System/Library/PrivateFrameworks/")
                            )
                            and not re.search(
                                r"(?:^|/)(?:Core(?:Security|Storage|Search|AI|Monetization)|Feature[A-Za-z0-9_]*|DesignSystem)\.framework$",
                                norm_path,
                            )
                        )
                        if (
                            fref_id in local_product_refs
                            or source_tree == "BUILT_PRODUCTS_DIR"
                            or fname.endswith(".a")
                            or not is_system_framework
                        ):
                            errors.append(
                                f"project.pbxproj: AuPiDoXWidgets must not link library {fname or fref_id or bfid}"
                            )
                elif phase.get("isa") == "PBXSourcesBuildPhase":
                    for bfid in phase.get("files", []):
                        bf = objects.get(bfid, {})
                        fref_id = bf.get("fileRef", "")
                        resolved = resolve_pbx_path(fref_id)
                        if not resolved or not resolved.startswith("Sources/Widgets/"):
                            errors.append(
                                f"project.pbxproj: AuPiDoXWidgets must only compile files under Sources/Widgets/ (found {resolved or fref_id or bfid})"
                            )
    except Exception as exc:
        errors.append(f"project.pbxproj parse error: {exc}")

# 4. Source code isolation checks
def iter_swift_files(rel_dir: str):
    base = os.path.join(repo_root, rel_dir)
    if not os.path.isdir(base):
        return []
    found = []
    for root, _, files in os.walk(base):
        for fn in sorted(files):
            if fn.endswith(".swift"):
                found.append(os.path.join(root, fn))
    return found


# CoreSecurity checks
sec_files = iter_swift_files("Sources/CoreSecurity")
if not sec_files:
    errors.append("Sources/CoreSecurity has no Swift files")
for path in sec_files:
    rel = os.path.relpath(path, repo_root)
    code = strip_swift_comments(open(path, "r", encoding="utf-8").read())
    code_no_strings = neutralize_swift_strings(code)
    for forbidden_import in ("CoreStorage", "CoreSearch", "CoreAI", "CoreMonetization", "SwiftUI"):
        if re.search(rf"{IMPORT_PREFIX}{forbidden_import}\b", code_no_strings, re.M):
            errors.append(f"{rel}: forbidden import {forbidden_import}")
    if re.search(rf"{IMPORT_PREFIX}UIKit\b", code_no_strings, re.M):
        if "Clipboard" not in rel or "#if canImport(UIKit)" not in code_no_strings:
            errors.append(f"{rel}: UIKit import only allowed under #if canImport(UIKit) in Clipboard")

# CoreAI checks
ai_files = iter_swift_files("Sources/CoreAI")
if not ai_files:
    errors.append("Sources/CoreAI has no Swift files")
for path in ai_files:
    rel = os.path.relpath(path, repo_root)
    code = strip_swift_comments(open(path, "r", encoding="utf-8").read())
    code_no_strings = neutralize_swift_strings(code)
    for forbidden_import in ("CoreStorage", "CoreSecurity", "CoreSearch", "CoreMonetization"):
        if re.search(rf"{IMPORT_PREFIX}{forbidden_import}\b", code_no_strings, re.M):
            errors.append(f"{rel}: CoreAI forbidden import {forbidden_import}")
    if re.search(r"\b(VaultStore|VaultDatabase|VaultAccessGrant|MainDatabase|vault_store|main_notes)\b", code):
        errors.append(f"{rel}: CoreAI must never reference Vault or Database concrete types")

# MainSearch checks (M2+)
for path in iter_swift_files("Sources/CoreSearch/MainSearch"):
    rel = os.path.relpath(path, repo_root)
    code = strip_swift_comments(open(path, "r", encoding="utf-8").read())
    if re.search(r"\b(VaultStore|VaultDatabase|VaultAccessGrant|VaultSearchableStore|vault_store)\b", code):
        errors.append(f"{rel}: MainSearch must never reference Vault types")

# Widgets checks (M5+)
for path in iter_swift_files("Sources/Widgets"):
    rel = os.path.relpath(path, repo_root)
    code = strip_swift_comments(open(path, "r", encoding="utf-8").read())
    code_no_strings = neutralize_swift_strings(code)
    if re.search(rf"{IMPORT_PREFIX}Core(Security|Storage|Search|AI|Monetization)\b", code_no_strings, re.M):
        errors.append(f"{rel}: Widgets must never import Core* modules")
    if re.search(r"\b(VaultStore|VaultDatabase|VaultAccessGrant|vault_store|main_notes)\b", code):
        errors.append(f"{rel}: Widgets must never reference Vault or DB internals")

# WidgetBridge checks (M2+)
for path in iter_swift_files("Sources/CoreStorage/WidgetBridge"):
    rel = os.path.relpath(path, repo_root)
    code = strip_swift_comments(open(path, "r", encoding="utf-8").read())
    if re.search(r"\b(VaultStore|VaultDatabase|VaultAccessGrant|vault_store)\b", code):
        errors.append(f"{rel}: WidgetBridge must never reference Vault types")

# All Sources checks (zero third-party analytics/ads + VaultAccessGrant init exposure)
sources_grant_codes = []
for path in iter_swift_files("Sources"):
    rel = os.path.relpath(path, repo_root)
    code = strip_swift_comments(open(path, "r", encoding="utf-8").read())
    grant_code = neutralize_swift_strings(code)
    if re.search(rf"{IMPORT_PREFIX}(Firebase|GoogleMobileAds|AppTrackingTransparency|AdSupport|Mixpanel|Amplitude|Segment|Sentry|Crashlytics)\b", grant_code, re.M):
        errors.append(f"{rel}: Forbidden third-party analytics/ad SDK import")
    sources_grant_codes.append((rel, grant_code))

vault_grant_names = collect_vault_grant_names(sources_grant_codes)
vault_grant_header_re = build_vault_grant_header_re(vault_grant_names)
for rel, grant_code in sources_grant_codes:
    for gm in vault_grant_header_re.finditer(grant_code):
        prefix = gm.group("prefix") or ""
        kind = gm.group("kind")
        inner, _ = extract_balanced(grant_code, gm.end() - 1, "{", "}")
        members = extract_top_level_members(inner)
        is_exposed_ext = (kind == "extension") and bool(re.search(r"\b(public|open|package)\b", prefix))
        for im in INIT_MOD_RE.finditer(members):
            if im.group("after") == "<":
                try:
                    gt_idx = find_matching_gt(members, im.end() - 1)
                except ValueError:
                    continue
                if not members[gt_idx + 1:].lstrip().startswith("("):
                    continue
            mods = im.group("mods") or ""
            if re.search(r"\b(public|open|package)\b", mods):
                errors.append(f"{rel}: VaultAccessGrant must NOT expose a public/open/package init")
            elif is_exposed_ext and not re.search(r"\b(internal|fileprivate|private)\b", mods):
                errors.append(f"{rel}: VaultAccessGrant extension must NOT expose an inherited public/open/package init")

# Vault CoreSpotlight ban (M2/M5+)
for subdir in ("Sources/CoreStorage/VaultStore", "Sources/CoreSearch/VaultSearch", "Sources/Features/Vault"):
    for path in iter_swift_files(subdir):
        rel = os.path.relpath(path, repo_root)
        code = strip_swift_comments(open(path, "r", encoding="utf-8").read())
        if re.search(r"\b(CoreSpotlight|CSSearchableItem|CSSearchableIndex)\b", code):
            errors.append(f"{rel}: Vault must never use CoreSpotlight")

if errors:
    print("ISOLATION CHECK FAILED:")
    for err in errors:
        print(f"  - {err}")
    sys.exit(1)

print("ISOLATION CHECK PASSED (0 violations)")
PYEOF
