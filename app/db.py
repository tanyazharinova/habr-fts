"""Слой доступа к PostgreSQL.

Вся поисковая логика (морфология, ранжирование, фасеты) остаётся в SQL-функциях БД:
search_with_ranking() и search_facets(). Здесь только вызовы этих функций.
"""
import os
from functools import lru_cache

from dotenv import load_dotenv
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

load_dotenv()

DSN = os.getenv("DATABASE_URL", "postgresql://postgres:postgres@localhost:5432/habr_db")
CANDIDATES = 500  # сколько лучших совпадений берём у search_with_ranking

pool = ConnectionPool(DSN, min_size=1, max_size=5, open=False, kwargs={"row_factory": dict_row})


def _fetch(sql, params=None):
    with pool.connection() as conn:
        return conn.execute(sql, params or {}).fetchall()


CANDIDATES_SQL = """
SELECT h.article_id AS id,
       h.article_title AS title,
       h.article_author AS author,
       h.matched_columns,
       h.full_text_with_highlight AS highlight,
       h.rank,
       a.tags,
       a.hubs
FROM search_with_ranking(%(q)s::text, %(n)s::int) h
JOIN habr_articles a ON a.id = h.article_id
ORDER BY h.rank DESC, h.article_id
"""


@lru_cache(maxsize=64)
def candidates(q):
    """Лучшие совпадения по запросу. Тяжёлый вызов делаем один раз на запрос и кэшируем:
    клики по фасетам и «Показать ещё» дальше фильтруют уже готовый список в приложении."""
    return tuple(_fetch(CANDIDATES_SQL, {"q": q, "n": CANDIDATES}))


@lru_cache(maxsize=256)
def facets(q):
    """Фасеты считает SQL-функция search_facets (теги, авторы, хабы). Результат кэшируем по запросу."""
    return _fetch("SELECT facet_type, facet_value, count FROM search_facets(%(q)s::text, 120)", {"q": q})


def article(article_id):
    rows = _fetch(
        """SELECT id, title, author, original_author, url, original_url, lead_markdown,
                  text_markdown, tags, hubs, flows, reading_time, complexity
           FROM habr_articles WHERE id = %(id)s""",
        {"id": article_id},
    )
    return rows[0] if rows else None
