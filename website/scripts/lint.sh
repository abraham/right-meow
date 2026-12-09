#!/usr/bin/env bash
set -euo pipefail

WEBSITE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$WEBSITE_ROOT"

python3 - "$WEBSITE_ROOT" <<'PY'
import html.parser
import os
import re
import sys
from pathlib import Path
from urllib.parse import unquote

root = Path(sys.argv[1]).resolve()
index_path = root / "index.html"
errors = []

if not index_path.is_file():
    print("Website lint failed: index.html is missing.", file=sys.stderr)
    sys.exit(1)

html_text = index_path.read_text(encoding="utf-8")

if not re.match(r"^\s*<!doctype\s+html>", html_text, re.IGNORECASE):
    errors.append("index.html must start with <!doctype html>.")

class DeckValidator(html.parser.HTMLParser):
    def __init__(self):
        super().__init__()
        self.has_title = False
        self.in_title = False
        self.title_text = ""
        self.has_main = False
        self.slides = []
        self.local_refs = []
        self.external_runtime_refs = []

    def handle_starttag(self, tag, attrs):
        attr_map = dict(attrs)
        tag_lower = tag.lower()

        if tag_lower == "title":
            self.in_title = True
        elif tag_lower == "main":
            self.has_main = True
        elif tag_lower == "section" and "data-slide" in attr_map:
            self.slides.append(attr_map)

        for attr_name in ("href", "src"):
            value = attr_map.get(attr_name)
            if not value:
                continue

            if re.match(r"^(?:https?:)?//", value, re.IGNORECASE):
                # External runtime dependencies (scripts, stylesheets, preloads, images) are forbidden.
                # External <a href="..."> hyperlinks are allowed.
                if tag_lower in ("script", "link", "img", "iframe", "source", "video", "audio"):
                    self.external_runtime_refs.append(f"<{tag_lower} {attr_name}=\"{value}\">")
            elif not re.match(r"^(?:mailto:|tel:|data:|javascript:|#)", value, re.IGNORECASE):
                self.local_refs.append((tag_lower, attr_name, value))

        # Check meta og:image local asset references too
        if tag_lower == "meta" and attr_map.get("property") == "og:image":
            content = attr_map.get("content", "")
            if content and not re.match(r"^(?:https?:)?//", content, re.IGNORECASE):
                self.local_refs.append(("meta", "content", content))

    def handle_endtag(self, tag):
        if tag.lower() == "title":
            self.in_title = False
            if self.title_text.strip():
                self.has_title = True

    def handle_data(self, data):
        if self.in_title:
            self.title_text += data

parser = DeckValidator()
parser.feed(html_text)

if not parser.has_title:
    errors.append("index.html must contain a non-empty <title>.")
if not parser.has_main:
    errors.append("index.html must contain a <main> landmark.")

slide_count = len(parser.slides)
if slide_count < 1 or slide_count > 10:
    errors.append(f"Expected 1..10 slides, found {slide_count}.")

for idx, slide in enumerate(parser.slides, start=1):
    expected_num = str(idx)
    expected_id = f"slide-{idx}"
    if slide.get("data-slide") != expected_num:
        errors.append(f"Slide {idx} has data-slide={slide.get('data-slide')!r}, expected {expected_num!r}.")
    if slide.get("id") != expected_id:
        errors.append(f"Slide {idx} has id={slide.get('id')!r}, expected {expected_id!r}.")
    if slide.get("aria-roledescription") != "slide":
        errors.append(f"{expected_id} must set aria-roledescription=\"slide\".")
    if not (slide.get("aria-label") or "").strip():
        errors.append(f"{expected_id} must set a non-empty aria-label.")

for tag, attr_name, ref in parser.local_refs:
    clean = unquote(ref.split("#", 1)[0].split("?", 1)[0])
    target = (root / clean).resolve()
    try:
        target.relative_to(root)
    except ValueError:
        errors.append(f"Local reference escapes website/: <{tag} {attr_name}=\"{ref}\">")
        continue
    if not target.is_file():
        errors.append(f"Missing local asset: <{tag} {attr_name}=\"{ref}\">")

for ext in parser.external_runtime_refs:
    errors.append(f"External runtime dependency is forbidden: {ext}")

# Scan CSS & JS for external URLs or CDN imports
for css_file in sorted((root / "styles").glob("*.css")):
    content = css_file.read_text(encoding="utf-8")
    if re.search(r"(?:@import|url\s*\()\s*['\"]?(?:https?:)?//", content, re.IGNORECASE):
        errors.append(f"External URL found in {css_file.relative_to(root)}")

for js_file in sorted((root / "scripts").glob("*.js")):
    content = js_file.read_text(encoding="utf-8")
    if re.search(r"\b(?:import|export)\b[^;\n]*['\"](?:https?:)?//", content, re.IGNORECASE):
        errors.append(f"External JS import found in {js_file.relative_to(root)}")
    if re.search(r"\bfetch\s*\(\s*['\"](?:https?:)?//", content, re.IGNORECASE):
        errors.append(f"External runtime fetch found in {js_file.relative_to(root)}")

if errors:
    for err in errors:
        print(f"Website lint error: {err}", file=sys.stderr)
    sys.exit(1)

print(f"Website HTML/ARIA/asset/CDN checks passed ({slide_count} slides).")
PY

if command -v node >/dev/null 2>&1; then
    for js_file in "$WEBSITE_ROOT"/scripts/*.js; do
        node --check "$js_file"
    done
    echo "Website JavaScript syntax checks passed."
fi
