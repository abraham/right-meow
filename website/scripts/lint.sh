#!/usr/bin/env bash
set -euo pipefail

WEBSITE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$WEBSITE_ROOT"

if [[ ! -d "$WEBSITE_ROOT/node_modules" ]]; then
  echo "Website lint failed: node_modules is missing. Run 'npm --prefix website ci' first." >&2
  exit 1
fi

echo "==> Checking website formatting (Prettier)..."
npm run format:check

echo "==> Running Astro & TypeScript checks..."
npm run check

echo "==> Building Astro static site..."
npm run build

DIST_DIR="$WEBSITE_ROOT/dist"

python3 - "$DIST_DIR" <<'PY'
import html.parser
import re
import sys
from pathlib import Path
from urllib.parse import unquote

root = Path(sys.argv[1]).resolve()
index_path = root / "index.html"
errors = []

if not index_path.is_file():
    print("Website lint failed: dist/index.html is missing.", file=sys.stderr)
    sys.exit(1)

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

def validate_page(html_path: Path, expected_active_slide: int) -> int:
    html_text = html_path.read_text(encoding="utf-8")
    rel_label = str(html_path.relative_to(root))

    if not re.match(r"^\s*<!doctype\s+html>", html_text, re.IGNORECASE):
        errors.append(f"{rel_label} must start with <!doctype html>.")

    parser = DeckValidator()
    parser.feed(html_text)

    if not parser.has_title:
        errors.append(f"{rel_label} must contain a non-empty <title>.")
    if not parser.has_main:
        errors.append(f"{rel_label} must contain a <main> landmark.")

    slide_count = len(parser.slides)
    if slide_count < 1 or slide_count > 20:
        errors.append(f"{rel_label}: expected 1..20 slides, found {slide_count}.")

    for idx, slide in enumerate(parser.slides, start=1):
        expected_num = str(idx)
        expected_id = f"slide-{idx}"
        if slide.get("data-slide") != expected_num:
            errors.append(f"{rel_label}: Slide {idx} has data-slide={slide.get('data-slide')!r}, expected {expected_num!r}.")
        if slide.get("id") != expected_id:
            errors.append(f"{rel_label}: Slide {idx} has id={slide.get('id')!r}, expected {expected_id!r}.")
        if slide.get("aria-roledescription") != "slide":
            errors.append(f"{rel_label}: {expected_id} must set aria-roledescription=\"slide\".")
        if not (slide.get("aria-label") or "").strip():
            errors.append(f"{rel_label}: {expected_id} must set a non-empty aria-label.")
        classes = (slide.get("class") or "").split()
        is_active = "is-active" in classes
        if idx == expected_active_slide and not is_active:
            errors.append(f"{rel_label}: expected {expected_id} to have class is-active.")
        if idx != expected_active_slide and is_active:
            errors.append(f"{rel_label}: {expected_id} should not have class is-active.")

    for tag, attr_name, ref in parser.local_refs:
        clean = unquote(ref.split("#", 1)[0].split("?", 1)[0])
        rel = clean.lstrip("/") if clean.startswith("/") else clean
        target = (root / rel).resolve() if rel else root
        try:
            target.relative_to(root)
        except ValueError:
            errors.append(f"{rel_label}: local reference escapes website/dist/: <{tag} {attr_name}=\"{ref}\">")
            continue
        if tag == "a":
            exists = target.is_file() or (target.is_dir() and (target / "index.html").is_file())
        else:
            exists = target.is_file()
        if not exists:
            errors.append(f"{rel_label}: missing built target: <{tag} {attr_name}=\"{ref}\">")

    for ext in parser.external_runtime_refs:
        errors.append(f"{rel_label}: external runtime dependency is forbidden: {ext}")

    return slide_count

slide_count = validate_page(index_path, expected_active_slide=1)

for slide_num in range(1, slide_count + 1):
    route_page = root / str(slide_num) / "index.html"
    if not route_page.is_file():
        errors.append(f"Missing static slide route: dist/{slide_num}/index.html")
        continue
    validate_page(route_page, expected_active_slide=slide_num)

# Scan built CSS & JS under dist/ for external URLs or CDN imports
for css_file in sorted(root.rglob("*.css")):
    content = css_file.read_text(encoding="utf-8")
    if re.search(r"(?:@import|url\s*\()\s*['\"]?(?:https?:)?//", content, re.IGNORECASE):
        errors.append(f"External URL found in {css_file.relative_to(root)}")

for js_file in sorted(root.rglob("*.js")):
    content = js_file.read_text(encoding="utf-8")
    if re.search(r"\b(?:import|export)\b[^;\n]*['\"](?:https?:)?//", content, re.IGNORECASE):
        errors.append(f"External JS import found in {js_file.relative_to(root)}")
    if re.search(r"\bfetch\s*\(\s*['\"](?:https?:)?//", content, re.IGNORECASE):
        errors.append(f"External runtime fetch found in {js_file.relative_to(root)}")

if errors:
    for err in errors:
        print(f"Website lint error: {err}", file=sys.stderr)
    sys.exit(1)

print(f"Website built-output HTML/ARIA/asset/CDN checks passed ({slide_count} slides).")
PY
