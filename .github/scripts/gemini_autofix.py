#!/usr/bin/env python3
"""
Targeted xcodebuild error auto-fixer for Avenger-Browser.

Reads Xcode/Swift compiler errors from build.log, builds compact context windows
(plus a Swift-aware brace-balance report), requests targeted search-and-replace
patches from the Gemini API, validates safety invariants, and writes a PR report.
"""

from __future__ import annotations

import difflib
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Dict, List, Optional, Tuple

ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
TIMESTAMP_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z\s+")
ERROR_RE = re.compile(
    r"^(?P<path>.+?):(?P<line>\d+)(?::(?P<col>\d+))?:\s*(?:fatal\s+)?error:\s*(?P<msg>.+?)(?:\s*\(in target .+\))?$"
)
DECL_RE = re.compile(
    r"^\s*(?:(?:private|fileprivate|internal|public|open|final|@MainActor)\s+)*"
    r"(?:struct|class|enum|actor|extension|protocol)\s+([A-Za-z_][A-Za-z0-9_]*)"
)

MAX_ERRORS = 12
MAX_FILES = 3
CONTEXT_RADIUS = 60
MAX_SINGLE_PATCH_SHRINK = 200
MAX_TOTAL_SHRINK_LINES = 250
MAX_TOTAL_SHRINK_RATIO = 0.15


def set_output(key: str, value: str) -> None:
    out_path = os.environ.get("GITHUB_OUTPUT")
    safe_val = value.replace("\r", " ").replace("\n", " ").strip()
    if out_path:
        with open(out_path, "a", encoding="utf-8") as fh:
            fh.write(f"{key}={safe_val}\n")
    else:
        print(f"[OUTPUT] {key}={safe_val}")


def write_summary(summary_path: Path, markdown: str) -> None:
    summary_path.parent.mkdir(parents=True, exist_ok=True)
    summary_path.write_text(markdown, encoding="utf-8")


def parse_xcode_errors(log_text: str, repo_root: Path) -> List[Dict]:
    root_resolved = repo_root.resolve()
    root_prefix = str(root_resolved).replace("\\", "/") + "/"
    sources_dir = (root_resolved / "Sources").resolve()

    seen = set()
    errors: List[Dict] = []

    for raw in log_text.splitlines():
        line = TIMESTAMP_RE.sub("", ANSI_RE.sub("", raw).strip())
        match = ERROR_RE.match(line)
        if not match:
            continue

        raw_path = match.group("path").strip().replace("\\", "/")
        line_no = int(match.group("line"))
        col_no = int(match.group("col")) if match.group("col") else 1
        msg = match.group("msg").strip()

        if "/build/" in raw_path or "/SourcePackages/" in raw_path or "/.github/" in raw_path:
            continue

        rel_str: Optional[str] = None
        if raw_path.startswith(root_prefix):
            candidate = Path(raw_path).resolve()
            try:
                rel_str = candidate.relative_to(root_resolved).as_posix()
            except ValueError:
                continue
        elif "/Sources/" in raw_path:
            rel_str = "Sources/" + raw_path.rsplit("/Sources/", 1)[1]
        elif raw_path.startswith("Sources/"):
            rel_str = raw_path
        else:
            continue

        rel_path = Path(rel_str)
        if not (rel_str.startswith("Sources/") and rel_str.endswith(".swift")):
            continue
        if ".." in rel_path.parts:
            continue

        target = (root_resolved / rel_path).resolve()
        try:
            target.relative_to(sources_dir)
        except ValueError:
            continue
        if not target.is_file():
            continue

        key = (rel_str, line_no, msg.lower())
        if key in seen:
            continue
        seen.add(key)
        errors.append({
            "file": rel_str,
            "line": line_no,
            "col": col_no,
            "message": msg,
        })

    return errors


def scan_swift_braces(source: str) -> Tuple[List[Tuple[int, int, str]], List[Tuple[int, int, str]]]:
    lines = source.splitlines()
    n = len(source)
    i = 0
    line = 1
    col = 1

    brace_stack: List[Tuple[int, int, str]] = []
    unmatched_close: List[Tuple[int, int, str]] = []
    interp_stack: List[Dict[str, object]] = []

    def advance(count: int = 1) -> None:
        nonlocal i, line, col
        for _ in range(count):
            if i < n:
                if source[i] == "\n":
                    line += 1
                    col = 1
                else:
                    col += 1
                i += 1

    def scan_string(hashes: int, triple: bool) -> None:
        nonlocal i
        closing_delim = ('"""' if triple else '"') + ("#" * hashes)
        escape_seq = "\\" + ("#" * hashes)
        interp_seq = escape_seq + "("
        while i < n:
            if source.startswith(interp_seq, i):
                advance(len(interp_seq))
                interp_stack.append({"paren_depth": 1, "hashes": hashes, "triple": triple})
                return
            if source.startswith(closing_delim, i):
                advance(len(closing_delim))
                return
            if source.startswith(escape_seq, i):
                advance(len(escape_seq))
                if i < n:
                    advance(1)
                continue
            if not triple and source[i] == "\n":
                advance(1)
                return
            advance(1)

    while i < n:
        ch = source[i]
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            while i < n and source[i] != "\n":
                advance(1)
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            advance(2)
            depth = 1
            while i < n and depth > 0:
                if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    advance(2)
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    advance(2)
                else:
                    advance(1)
            continue
        if ch == "#":
            j = i
            while j < n and source[j] == "#":
                j += 1
            hashes = j - i
            if j < n and source[j] == '"':
                triple = source.startswith('"""', j)
                advance(hashes + (3 if triple else 1))
                scan_string(hashes, triple)
                continue
        if ch == '"':
            triple = source.startswith('"""', i)
            advance(3 if triple else 1)
            scan_string(0, triple)
            continue
        if interp_stack:
            if ch == "(":
                interp_stack[-1]["paren_depth"] = int(interp_stack[-1]["paren_depth"]) + 1
                advance(1)
                continue
            if ch == ")":
                new_depth = int(interp_stack[-1]["paren_depth"]) - 1
                interp_stack[-1]["paren_depth"] = new_depth
                advance(1)
                if new_depth == 0:
                    frame = interp_stack.pop()
                    scan_string(int(frame["hashes"]), bool(frame["triple"]))
                continue

        if ch == "{":
            txt = lines[line - 1].strip()[:90] if line - 1 < len(lines) else ""
            brace_stack.append((line, col, txt))
        elif ch == "}":
            txt = lines[line - 1].strip()[:90] if line - 1 < len(lines) else ""
            if brace_stack:
                brace_stack.pop()
            else:
                unmatched_close.append((line, col, txt))
        advance(1)

    return brace_stack, unmatched_close


def format_brace_report(source: str) -> str:
    unclosed, unmatched = scan_swift_braces(source)
    if not unclosed and not unmatched:
        return "Brace scan: balanced (0 unclosed '{', 0 unmatched '}')."
    parts = [f"Brace scan: {len(unclosed)} unclosed '{{', {len(unmatched)} unmatched '}}'."]
    if unclosed:
        parts.append("Remaining unclosed '{' (last 8):")
        for ln, cl, txt in unclosed[-8:]:
            parts.append(f"  line {ln}:{cl}: {txt}")
    if unmatched:
        parts.append("Unmatched '}' (first 8):")
        for ln, cl, txt in unmatched[:8]:
            parts.append(f"  line {ln}:{cl}: {txt}")
    return "\n".join(parts)


def build_context_windows(lines: List[str], error_lines: List[int], radius: int = CONTEXT_RADIUS) -> str:
    n = len(lines)
    if n == 0:
        return ""
    ranges: List[Tuple[int, int]] = []
    for ln in sorted(set(error_lines)):
        s = max(1, ln - radius)
        e = min(n, ln + radius)
        if ranges and s <= ranges[-1][1] + 5:
            ranges[-1] = (ranges[-1][0], max(ranges[-1][1], e))
        else:
            ranges.append((s, e))
    chunks = []
    for s, e in ranges:
        body = "\n".join(f"{idx:5d}: {lines[idx - 1]}" for idx in range(s, e + 1))
        chunks.append(f"--- Lines {s}-{e} ---\n{body}")
    return "\n\n".join(chunks)


def build_outline(lines: List[str]) -> str:
    hits = []
    for idx, text in enumerate(lines, start=1):
        if DECL_RE.match(text):
            hits.append(f"  line {idx}: {text.strip()[:90]}")
    if len(hits) > 80:
        hits = hits[:40] + ["  ..."] + hits[-40:]
    return "\n".join(hits)


def call_gemini(api_key: str, model: str, prompt: str) -> Dict:
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"
    payload = {
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {
            "temperature": 0.1,
            "responseMimeType": "application/json",
        },
    }
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": api_key,
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=90) as resp:
            raw_body = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        err_text = exc.read().decode("utf-8", errors="replace")[:500]
        raise RuntimeError(f"Gemini API HTTP {exc.code}: {err_text}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"Gemini API network error: {exc.reason}") from exc

    candidates = raw_body.get("candidates") or []
    if not candidates:
        raise RuntimeError("Gemini API returned no candidates.")
    parts = (candidates[0].get("content") or {}).get("parts") or []
    text = "".join(p.get("text", "") for p in parts).strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*", "", text)
        text = re.sub(r"\s*```$", "", text)
    return json.loads(text)


def validate_and_apply_patches(
    repo_root: Path,
    patches: List[Dict],
) -> Tuple[List[str], List[str], str]:
    root_resolved = repo_root.resolve()
    sources_dir = (root_resolved / "Sources").resolve()

    modified_files: Dict[str, str] = {}
    original_files: Dict[str, str] = {}
    newline_styles: Dict[str, str] = {}
    notes: List[str] = []

    for idx, patch in enumerate(patches, start=1):
        rel = str(patch.get("file", "")).strip().replace("\\", "/")
        search = patch.get("search", "")
        replace = patch.get("replace", "")

        if not rel.startswith("Sources/") or not rel.endswith(".swift") or ".." in Path(rel).parts:
            notes.append(f"Skipped patch #{idx}: disallowed path `{rel}`.")
            continue
        if not isinstance(search, str) or not isinstance(replace, str) or not search:
            notes.append(f"Skipped patch #{idx}: empty or invalid search/replace text.")
            continue
        if search == replace:
            notes.append(f"Skipped patch #{idx}: no-op replacement in `{rel}`.")
            continue

        target = (root_resolved / rel).resolve()
        try:
            target.relative_to(sources_dir)
        except ValueError:
            notes.append(f"Skipped patch #{idx}: path escapes `Sources/`.")
            continue
        if not target.is_file():
            notes.append(f"Skipped patch #{idx}: file `{rel}` not found.")
            continue

        if rel not in original_files:
            with open(target, "r", encoding="utf-8", newline="") as fh:
                raw_text = fh.read()
            newline_styles[rel] = "\r\n" if "\r\n" in raw_text else "\n"
            normalized = raw_text.replace("\r\n", "\n")
            original_files[rel] = normalized
            modified_files[rel] = normalized

        search_norm = search.replace("\r\n", "\n")
        replace_norm = replace.replace("\r\n", "\n")

        cur = modified_files[rel]
        count = cur.count(search_norm)
        if count != 1:
            notes.append(
                f"Skipped patch #{idx} in `{rel}`: search block matched {count} times (must match exactly once)."
            )
            continue

        shrink = len(search_norm.splitlines()) - len(replace_norm.splitlines())
        if shrink > MAX_SINGLE_PATCH_SHRINK:
            notes.append(
                f"Skipped patch #{idx} in `{rel}`: shrinks file by {shrink} lines (safety limit {MAX_SINGLE_PATCH_SHRINK})."
            )
            continue

        modified_files[rel] = cur.replace(search_norm, replace_norm, 1)

    changed_paths: List[str] = []
    diffs: List[str] = []

    for rel, updated in modified_files.items():
        orig = original_files[rel]
        if updated == orig:
            continue

        orig_lines = orig.splitlines()
        new_lines = updated.splitlines()
        total_shrink = len(orig_lines) - len(new_lines)
        if (
            len(orig_lines) >= 200
            and total_shrink > MAX_TOTAL_SHRINK_LINES
            and total_shrink > int(len(orig_lines) * MAX_TOTAL_SHRINK_RATIO)
        ):
            notes.append(
                f"Reverted `{rel}`: total deletion ({total_shrink} lines) exceeds safety threshold."
            )
            continue

        before_u, before_c = scan_swift_braces(orig)
        after_u, after_c = scan_swift_braces(updated)
        if not before_u and not before_c and (after_u or after_c):
            notes.append(
                f"Reverted `{rel}`: patch introduced a brace imbalance "
                f"({len(after_u)} unclosed '{{', {len(after_c)} unmatched '}}')."
            )
            continue
        if after_u or after_c:
            notes.append(
                f"Warning for `{rel}`: after patching, brace scan still shows "
                f"{len(after_u)} unclosed '{{', {len(after_c)} unmatched '}}'."
            )

        out_text = updated.replace("\n", newline_styles[rel])
        with open(root_resolved / rel, "w", encoding="utf-8", newline="") as fh:
            fh.write(out_text)
        changed_paths.append(rel)

        diff = difflib.unified_diff(
            orig_lines,
            new_lines,
            fromfile=f"a/{rel}",
            tofile=f"b/{rel}",
            lineterm="",
            n=3,
        )
        diffs.append("\n".join(diff))

    return changed_paths, notes, "\n\n".join(diffs)


def main() -> int:
    repo_root = Path.cwd()
    log_path = Path(os.environ.get("BUILD_LOG", "build.log"))
    summary_path = Path(os.environ.get("SUMMARY_PATH", "autofix_summary.md"))
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    model = os.environ.get("GEMINI_MODEL", "gemini-2.5-flash").strip() or "gemini-2.5-flash"
    run_url = os.environ.get("RUN_URL", "").strip()

    if not api_key:
        print("GEMINI_API_KEY is not set; skipping auto-fix.")
        set_output("patch_applied", "false")
        return 0

    if not log_path.is_file():
        print(f"Build log not found at {log_path}; skipping auto-fix.")
        set_output("patch_applied", "false")
        return 0

    log_text = log_path.read_text(encoding="utf-8", errors="replace")
    errors = parse_xcode_errors(log_text, repo_root)
    if not errors:
        print("No actionable Sources/*.swift compiler errors found in build log.")
        set_output("patch_applied", "false")
        return 0

    errors = errors[:MAX_ERRORS]
    by_file: Dict[str, List[Dict]] = {}
    for err in errors:
        by_file.setdefault(err["file"], []).append(err)

    selected_files = list(by_file.keys())[:MAX_FILES]
    context_sections: List[str] = []
    for rel in selected_files:
        text = (repo_root / rel).read_text(encoding="utf-8").replace("\r\n", "\n")
        lines = text.splitlines()
        err_lines = [e["line"] for e in by_file[rel]]
        brace_report = format_brace_report(text)
        outline = build_outline(lines)
        windows = build_context_windows(lines, err_lines)
        err_list = "\n".join(f"  line {e['line']}:{e['col']}: {e['message']}" for e in by_file[rel])
        context_sections.append(
            f"=== FILE: {rel} ({len(lines)} lines) ===\n"
            f"Compiler errors:\n{err_list}\n\n"
            f"{brace_report}\n\n"
            f"Type outline:\n{outline}\n\n"
            f"{windows}"
        )

    prompt = (
        "You are fixing Swift/SwiftUI compilation errors in Avenger-Browser "
        "(iOS 16.0 target, Swift 5, Xcode release build, dependency VLCKitSPM 3.6.0).\n"
        "Return ONLY valid JSON matching this schema:\n"
        "{\n"
        '  "summary": "Short 1-line PR title suffix (max 65 chars)",\n'
        '  "explanation": "Concise markdown bullet list explaining each fix",\n'
        '  "patches": [\n'
        '    {"file": "Sources/ContentView.swift", "search": "EXACT verbatim code WITHOUT line numbers", "replace": "corrected code"}\n'
        "  ]\n"
        "}\n\n"
        "Strict rules:\n"
        "1. Do NOT rewrite whole files. Emit only minimal, targeted search-and-replace patches.\n"
        "2. Copy each `search` string verbatim from the code windows, WITHOUT the `12345: ` line-number prefix.\n"
        "3. Include enough surrounding lines in `search` so it matches EXACTLY ONCE in the file.\n"
        "4. Fix only the reported compiler errors (plus any directly linked brace/line mismatch). "
        "Preserve all unrelated code, iOS 16 compatibility, and formatting.\n"
        "5. Never modify files outside `Sources/*.swift`.\n"
        "6. If you cannot safely determine a fix from the provided windows, return `\"patches\": []`.\n\n"
        + "\n\n".join(context_sections)
    )

    print(f"Sending {len(errors)} error(s) across {len(selected_files)} file(s) to Gemini model '{model}'...")
    try:
        result = call_gemini(api_key, model, prompt)
    except Exception as exc:
        print(f"Auto-fix API call failed safely: {exc}")
        set_output("patch_applied", "false")
        return 0

    patches = result.get("patches") or []
    if not isinstance(patches, list) or not patches:
        print("Gemini returned no patches; skipping PR creation.")
        set_output("patch_applied", "false")
        return 0

    changed_paths, notes, diff_text = validate_and_apply_patches(repo_root, patches)
    if not changed_paths:
        print("No valid patches applied after safety checks:")
        for note in notes:
            print(" -", note)
        set_output("patch_applied", "false")
        return 0

    summary_line = str(result.get("summary") or "Fix xcodebuild errors").strip()[:70]
    explanation = str(result.get("explanation") or "- Applied targeted fix for compiler errors.").strip()
    pr_title = f"AI Fix: {summary_line}"

    diff_preview = diff_text
    if len(diff_preview) > 12000:
        diff_preview = diff_preview[:12000] + "\n... (diff truncated in PR body)"

    error_md = "\n".join(f"- `{e['file']}:{e['line']}:{e['col']}` — {e['message']}" for e in errors)
    notes_md = ("\n### Validation Notes\n" + "\n".join(f"- {n}" for n in notes)) if notes else ""
    run_md = f"\n- **Failed build run:** {run_url}" if run_url else ""

    pr_body = (
        f"## Automated `xcodebuild` Fix Proposal\n\n"
        f"This PR was generated automatically from a failed `build-ipa.yml` build using `{model}`.{run_md}\n"
        f"Review the diff carefully before merging to `main`.\n\n"
        f"### Errors Addressed\n{error_md}\n\n"
        f"### Proposed Changes\n{explanation}\n"
        f"{notes_md}\n\n"
        f"### Modified Files\n" + "\n".join(f"- `{p}`" for p in changed_paths) + "\n\n"
        f"<details><summary>Unified diff preview</summary>\n\n```diff\n{diff_preview}\n```\n</details>\n"
    )

    write_summary(summary_path, pr_body)
    set_output("patch_applied", "true")
    set_output("pr_title", pr_title)
    print(f"Applied patches to: {', '.join(changed_paths)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
