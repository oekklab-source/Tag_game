"""法務3文書（docs/*_DRAFT.md）から、公開用の HTML を作る（KAN-19）。

    python tools/build_legal_pages.py <出力先フォルダ>

web-build.yml が呼び、GitHub Pages の /legal/ に置く。ゲーム内のリンク先は autoload/legal_docs.gd。
公開しない部分（作業メモ・実装への参照）は、原本で「<!-- 非公開 -->」と「<!-- /非公開 -->」で挟む。
挟み忘れて内部の情報が公開されないよう、公開文に残った内部リンクと作業用の語は失敗にする。
"""
import html
import re
import sys
from pathlib import Path

DOCS = Path(__file__).resolve().parent.parent / "docs"
PAGES = {"EULA_DRAFT.md": "terms.html", "PRIVACY_POLICY_DRAFT.md": "privacy.html", "TOKUSHOHO_DRAFT.md": "tokushoho.html"}
FORBIDDEN = ["KAN-", "TODO", "ドラフト", "プレースホルダ", "非公開", "autoload/", "docs/", ".gd", "オーナー"]
STYLE = ("body{max-width:46rem;margin:0 auto;padding:1.5rem 1rem 4rem;line-height:1.8;color:#222;background:#fff;"
         "font-family:system-ui,'Hiragino Sans','Yu Gothic UI',sans-serif}h1{font-size:1.5rem}h2{font-size:1.2rem;margin-top:2.2rem}"
         "h3{font-size:1rem}table{border-collapse:collapse;width:100%}th,td{border:1px solid #bbb;padding:.5rem;text-align:left;"
         "vertical-align:top;overflow-wrap:anywhere}nav{font-size:.9rem}blockquote{margin:0;padding-left:1rem;border-left:3px solid #bbb}")


def inline(text):
    def link(m):
        target = PAGES.get(m[2], m[2])
        if not (target.startswith("https://") or target in PAGES.values()):
            sys.exit(f"公開文に内部リンクが残っている: {m[0]}")
        return f'<a href="{target}">{m[1]}</a>'
    text = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", link, html.escape(text, quote=False))
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    return re.sub(r"`([^`]+)`", r"<code>\1</code>", text)


def join(lines):
    """折り返した行をつなぐ。英数字どうしの間だけ空白を入れる（日本語の途中に空白を出さない）"""
    out = lines[0].strip()
    for line in lines[1:]:
        line = line.strip()
        out += (" " if out[-1].isascii() and line[0].isascii() and out[-1].isalnum() and line[0].isalnum() else "") + line
    return inline(out)


def convert(md):
    out = []
    for block in re.split(r"\n\s*\n", md.strip()):
        lines = block.strip("\n").split("\n")
        first = lines[0]
        if heading := re.match(r"(#+) (.+)", first):
            level = len(heading[1])
            out.append(f"<h{level}>{inline(heading[2])}</h{level}>")
            if len(lines) > 1:
                out.append(convert("\n".join(lines[1:])))
        elif first.strip() == "---":
            continue
        elif first.startswith("|"):
            rows = [[inline(c.strip()) for c in re.split(r"(?<!\\)\|", line.strip())[1:-1]] for line in lines]
            out.append("<table><tr>" + "".join(f"<th>{c}</th>" for c in rows[0]) + "</tr>"
                       + "".join("<tr>" + "".join(f"<td>{c}</td>" for c in r) + "</tr>" for r in rows[2:]) + "</table>")
        elif first.startswith(">"):
            out.append("<blockquote>" + convert("\n".join(re.sub(r"^> ?", "", line) for line in lines)) + "</blockquote>")
        elif first.startswith("- "):
            items = []
            for line in lines:
                if line.startswith("- "):
                    items.append([line[2:]])
                else:
                    items[-1].append(line)
            out.append("<ul>" + "".join(f"<li>{join(i)}</li>" for i in items) + "</ul>")
        else:
            # 「収集・保存する情報:」の直後に空行なしで箇条書きが続く形
            at = next((i for i, line in enumerate(lines) if line.startswith("- ")), len(lines))
            out.append(f"<p>{join(lines[:at])}</p>")
            if at < len(lines):
                out.append(convert("\n".join(lines[at:])))
    return "\n".join(out)


def main():
    dest = Path(sys.argv[1])
    dest.mkdir(parents=True, exist_ok=True)
    for source, page in PAGES.items():
        md = (DOCS / source).read_text(encoding="utf-8").replace("\r\n", "\n")
        if md.count("<!-- 非公開 -->") != md.count("<!-- /非公開 -->"):
            sys.exit(f"{source}: 非公開の印の数が合わない")
        md = re.sub(r"<!-- 非公開 -->.*?<!-- /非公開 -->", "", md, flags=re.S)
        for word in FORBIDDEN:
            if word in md:
                sys.exit(f"{source}: 公開文に作業用の語が残っている: {word}")
        title = re.match(r"\s*# (.+)", md)[1]
        (dest / page).write_text(
            f'<!doctype html>\n<html lang="ja"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            f"<title>{html.escape(title)} - Reverse Tag!</title><style>{STYLE}</style></head><body>\n"
            '<nav><a href="terms.html">利用規約</a> / <a href="privacy.html">プライバシーポリシー</a> / '
            '<a href="tokushoho.html">特定商取引法に基づく表記</a></nav>\n'
            f"{convert(md)}\n</body></html>\n", encoding="utf-8", newline="\n")
        print(f"{source} -> {page}")


main()
