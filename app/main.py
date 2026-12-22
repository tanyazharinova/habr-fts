import html
import re
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from pathlib import Path
from urllib.parse import urlencode

import psycopg
from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import HTMLResponse
from fastapi.staticfiles import StaticFiles
from fastapi.templating import Jinja2Templates
from markdown_it import MarkdownIt
from markupsafe import Markup

from . import db

BASE = Path(__file__).parent
EXAMPLES = ["реклама", "Яндекс", "поисковые системы", "Prototype", "Google AdSense"]
COLUMN_LABELS = {"title": "заголовок", "lead_markdown": "лид", "text_markdown": "текст",
                 "author": "автор", "tags": "теги"}
FACETS = [("Тег", "Теги", "tag"), ("Хаб", "Хабы", "hub"), ("Автор", "Авторы", "author")]
SECTION_SEP = "\n\n---\n\n"
SECTIONS = ("Заголовок", "Лид", "Текст", "Автор", "Теги")
PAGE = 20

_executor = ThreadPoolExecutor(2)
md = MarkdownIt("default")  # HTML внутри markdown отключён, XSS через текст статьи не пройдёт


@asynccontextmanager
async def lifespan(app):
    db.pool.open(wait=True, timeout=10)
    yield
    db.pool.close()


app = FastAPI(title="Поиск по статьям Хабра", lifespan=lifespan)
app.mount("/static", StaticFiles(directory=BASE / "static"), name="static")
templates = Jinja2Templates(directory=BASE / "templates")


def qs(**kw):
    return "/?" + urlencode({k: v for k, v in kw.items() if v not in (None, "")})


def plural(n):
    n, n1 = abs(n) % 100, abs(n) % 10
    if 10 < n < 20 or n1 == 0 or n1 >= 5:
        return "статей"
    return "статья" if n1 == 1 else "статьи"


def as_list(v):
    if v is None:
        return []
    return [str(x) for x in v] if isinstance(v, list) else [str(v)]


def hl(s):
    """Экранирует текст и превращает <b>…</b> от ts_headline в <mark>…</mark>."""
    e = html.escape(s or "")
    return Markup(e.replace("&lt;b&gt;", "<mark>").replace("&lt;/b&gt;", "</mark>"))


def clean_query(q):
    """Приводим к нижнему регистру и убираем знаки, на которых to_tsquery() падает («c++», «a:b»)."""
    q = re.sub(r"[^\w\s-]", " ", q or "", flags=re.UNICODE)
    return re.sub(r"\s+", " ", q).strip().lower()[:200]


def parse_highlight(raw):
    parts = {}
    for chunk in (raw or "").split(SECTION_SEP):
        label, _, body = chunk.partition(": ")
        if label in SECTIONS and body:
            parts[label] = body
    return parts


def build_hit(r, max_rank):
    parts = parse_highlight(r["highlight"])
    snippets = [(k, hl(parts[k])) for k in ("Лид", "Текст", "Теги") if k in parts]
    cols = [COLUMN_LABELS.get(c.strip(), c.strip()) for c in (r["matched_columns"] or "").split(",") if c.strip()]
    return {
        "id": r["id"],
        "title": hl(parts["Заголовок"]) if "Заголовок" in parts else r["title"],
        "author": r["author"],
        "columns": cols,
        "snippets": snippets,
        "rank": float(r["rank"] or 0),
        "rank_pct": round(100 * float(r["rank"] or 0) / max_rank) if max_rank else 0,
    }


def build_facets(q, facet_rows, active):
    rows = [r for r in facet_rows if r["facet_value"]]
    groups = []
    for ftype, title, key in FACETS:
        items = [r for r in rows if r["facet_type"] == ftype][:8]
        if not items:
            continue
        top = max(r["count"] for r in items)
        out = []
        for r in items:
            on = active[key] == r["facet_value"]
            params = {**active, key: None if on else r["facet_value"]}
            out.append({"value": r["facet_value"], "count": r["count"], "active": on,
                        "pct": round(100 * r["count"] / top), "href": qs(q=q, **params)})
        groups.append({"title": title, "entries": out})
    return groups


def search_context(q, tag, hub, author, limit):
    active = {"tag": tag or None, "hub": hub or None, "author": author or None}
    ctx = {"q": q, "limit": limit, "active": active, "has_query": False, "results": [],
           "facet_groups": [], "total": 0, "capped": False, "error": None, "examples": EXAMPLES}
    q_clean = clean_query(q)
    if not q_clean:
        return ctx
    ctx["has_query"] = True
    try:
        rows_f = _executor.submit(db.candidates, q_clean)   # выдача и фасеты считаются параллельно
        facets_f = _executor.submit(db.facets, q_clean)
        rows, facet_rows = rows_f.result(), facets_f.result()
        found = [r for r in rows
                 if (not active["tag"] or active["tag"] in as_list(r["tags"]))
                 and (not active["hub"] or active["hub"] in as_list(r["hubs"]))
                 and (not active["author"] or r["author"] == active["author"])]
        shown = found[:limit]
        max_rank = max((float(r["rank"] or 0) for r in shown), default=0)
        ctx["results"] = [build_hit(r, max_rank) for r in shown]
        ctx["total"] = len(found)
        ctx["capped"] = not any(active.values()) and len(rows) >= db.CANDIDATES
        ctx["facet_groups"] = build_facets(q, facet_rows, active)
    except psycopg.Error as e:
        ctx["error"] = str(e).strip().splitlines()[0]
    return ctx


templates.env.globals.update(qs=qs, plural=plural, as_list=as_list)


@app.get("/", response_class=HTMLResponse)
def index(request: Request, q: str = "", tag: str | None = None, hub: str | None = None,
          author: str | None = None, limit: int = Query(PAGE, ge=1, le=db.CANDIDATES)):
    ctx = search_context(q, tag, hub, author, limit)
    ctx["page"] = PAGE
    htmx = request.headers.get("HX-Request") and not request.headers.get("HX-History-Restore-Request")
    resp = templates.TemplateResponse(request, "_results.html" if htmx else "index.html", ctx)
    resp.headers["Vary"] = "HX-Request"
    return resp


@app.get("/article/{article_id}", response_class=HTMLResponse)
def article(request: Request, article_id: int, q: str = ""):
    try:
        a = db.article(article_id)
    except psycopg.Error as e:
        raise HTTPException(500, str(e).strip().splitlines()[0])
    if not a:
        raise HTTPException(404, "Статья не найдена")
    ctx = {"a": a, "q": q,
           "lead": Markup(md.render(a["lead_markdown"])) if a["lead_markdown"] else "",
           "body": Markup(md.render(a["text_markdown"])) if a["text_markdown"] else ""}
    return templates.TemplateResponse(request, "article.html", ctx)
