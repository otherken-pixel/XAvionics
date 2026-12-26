#!/usr/bin/env python3
"""Generate docs/manual/web/index.html from the Pilot's Guide Markdown chapters."""

from __future__ import annotations

import html
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANUAL = ROOT / "docs" / "manual"
OUT = MANUAL / "web" / "index.html"


def slug(text: str) -> str:
    text = text.strip().lower()
    text = re.sub(r"[^a-z0-9]+", "-", text)
    return text.strip("-")


def inline(text: str) -> str:
    text = html.escape(text)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", text)
    return text


def render_markdown(source: str) -> str:
    lines = source.splitlines()
    out: list[str] = []
    i = 0
    in_list = False
    in_table = False

    def close_list() -> None:
        nonlocal in_list
        if in_list:
            out.append("</ul>")
            in_list = False

    def close_table() -> None:
        nonlocal in_table
        if in_table:
            out.append("</tbody></table>")
            in_table = False

    while i < len(lines):
        line = lines[i]
        stripped = line.strip()

        if stripped.startswith("|") and stripped.endswith("|"):
            close_list()
            cells = [c.strip() for c in stripped.strip("|").split("|")]
            if all(re.fullmatch(r":?-{3,}:?", c.replace(" ", "")) for c in cells):
                i += 1
                continue
            tag_row = "th" if not in_table else "td"
            if not in_table:
                out.append("<table><thead><tr>" + "".join(f"<th>{inline(c)}</th>" for c in cells) + "</tr></thead><tbody>")
                in_table = True
            else:
                out.append("<tr>" + "".join(f"<td>{inline(c)}</td>" for c in cells) + "</tr>")
            i += 1
            continue
        close_table()

        if not stripped:
            close_list()
            i += 1
            continue
        if stripped == "---":
            close_list()
            out.append("<hr>")
            i += 1
            continue
        if stripped.startswith("#"):
            close_list()
            level = len(stripped) - len(stripped.lstrip("#"))
            title = stripped[level:].strip()
            out.append(f'<h{level} id="{slug(title)}">{inline(title)}</h{level}>')
            i += 1
            continue
        if stripped.startswith("> "):
            close_list()
            out.append(f"<blockquote>{inline(stripped[2:])}</blockquote>")
            i += 1
            continue
        if re.match(r"^[-*] ", stripped) or re.match(r"^\d+\. ", stripped):
            if not in_list:
                out.append("<ul>")
                in_list = True
            item = re.sub(r"^([-*] |\d+\. )", "", stripped)
            out.append(f"<li>{inline(item)}</li>")
            i += 1
            continue

        close_list()
        out.append(f"<p>{inline(stripped)}</p>")
        i += 1

    close_list()
    close_table()
    return "\n".join(out)


def main() -> None:
    manifest = json.loads((MANUAL / "manifest.json").read_text(encoding="utf-8"))
    nav = []
    articles = []
    for chapter in manifest["chapters"]:
        body = (MANUAL / chapter["file"]).read_text(encoding="utf-8")
        nav.append(
            f'<a href="#{chapter["id"]}">{html.escape(chapter["title"])}</a>'
        )
        articles.append(
            f'<article id="{chapter["id"]}"><p class="kicker">Chapter {chapter["order"]}</p>'
            f"{render_markdown(body)}</article>"
        )

    page = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{html.escape(manifest["title"])}</title>
  <style>
    :root {{
      --bg: #0b0d10;
      --panel: #14181e;
      --text: #e8edf2;
      --muted: #9aa7b5;
      --cyan: #00e5ff;
      --line: #2a313a;
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      font: 16px/1.55 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      background: var(--bg);
      color: var(--text);
    }}
    header {{
      padding: 20px 24px;
      border-bottom: 1px solid var(--line);
      background: #07090c;
    }}
    header h1 {{ margin: 0 0 6px; font-size: 22px; }}
    header p {{ margin: 0; color: var(--muted); }}
    .layout {{ display: grid; grid-template-columns: 240px 1fr; min-height: calc(100vh - 84px); }}
    nav {{
      padding: 18px;
      border-right: 1px solid var(--line);
      background: var(--panel);
    }}
    nav a {{
      display: block;
      color: var(--cyan);
      text-decoration: none;
      margin: 0 0 10px;
    }}
    main {{ padding: 24px 32px 64px; max-width: 920px; }}
    article {{ margin-bottom: 48px; }}
    .kicker {{ color: var(--cyan); text-transform: uppercase; letter-spacing: 0.08em; font-size: 12px; }}
    h1, h2, h3 {{ line-height: 1.25; }}
    h2 {{ color: #fff; border-bottom: 1px solid var(--line); padding-bottom: 6px; }}
    code {{ background: #1c232c; padding: 1px 5px; border-radius: 4px; }}
    table {{ border-collapse: collapse; width: 100%; margin: 12px 0 20px; }}
    th, td {{ border: 1px solid var(--line); padding: 8px 10px; text-align: left; }}
    th {{ background: #1a2129; }}
    blockquote {{
      margin: 12px 0;
      padding: 8px 12px;
      border-left: 3px solid var(--cyan);
      color: var(--muted);
    }}
    @media (max-width: 800px) {{
      .layout {{ grid-template-columns: 1fr; }}
      nav {{ border-right: 0; border-bottom: 1px solid var(--line); }}
    }}
    @media print {{
      nav {{ display: none; }}
      .layout {{ display: block; }}
      body {{ background: #fff; color: #111; }}
    }}
  </style>
</head>
<body>
  <header>
    <h1>{html.escape(manifest["title"])}</h1>
    <p>Offline XAVIONICS manual generated from docs/manual. Not for flight.</p>
  </header>
  <div class="layout">
    <nav>
      {"".join(nav)}
    </nav>
    <main>
      {"".join(articles)}
    </main>
  </div>
</body>
</html>
"""
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(page, encoding="utf-8")
    print(f"Wrote {OUT}")


if __name__ == "__main__":
    main()
