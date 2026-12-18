"""Validate project-relative Markdown links, media and preview dependencies offline."""
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parent.parent
docs = [*ROOT.glob("*.md"), *ROOT.joinpath("Docs").rglob("*.md")]
issues = []
checked = 0
for doc in docs:
    body = doc.read_text(encoding="utf-8")
    for link in re.findall(r'\]\(([^)]+)\)|(?:href|srcset|src)="([^"]+)"', body):
        url = urlsplit(link[0] or link[1])
        if url.scheme or not url.path:
            continue
        file = (doc.parent / unquote(url.path)).resolve()
        if ROOT not in file.parents or not file.exists():
            issues.append(f"{doc.name} links to a missing or external path: {url.path}")
        checked += 1
html = (ROOT / "Preview/Senvo.html").read_text(encoding="utf-8")
if "default-src 'none'" not in html or re.search(r'(?:href|src)="https?://', html):
    issues.append("The demo must remain self-contained and offline.")
if issues:
    raise SystemExit("\n".join(issues))
print(f"Checked {checked} local references across {len(docs)} documents and the demo policy.")
