--
-- PostgreSQL database dump
--

\restrict zVE3fKLEgYd4uX6630ZbzQmqXvRqKtc3c0n9RDahNKaPgE621m90kxXmoNBvnX1

-- Dumped from database version 18.6
-- Dumped by pg_dump version 18.6

-- Started on 2026-12-21 19:50:14

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- TOC entry 231 (class 1255 OID 18092)
-- Name: search_by_dictionary(text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.search_by_dictionary(search_query text) RETURNS TABLE(id bigint, title text, matched_columns text, highlighted_title text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    ts_query tsquery;
BEGIN
    IF position(' ' in search_query) = 0 THEN
        ts_query := to_tsquery('russian', search_query || ':*');
    ELSE
        ts_query := websearch_to_tsquery('russian', search_query);
    END IF;

    RETURN QUERY
    SELECT 
        a.id, 
        a.title, 
        concat_ws(', ',
            CASE WHEN to_tsvector('russian', coalesce(a.title, '')) @@ ts_query THEN 'Заголовок' END,
            CASE WHEN to_tsvector('russian', coalesce(a.lead_markdown, '')) @@ ts_query THEN 'Лид' END,
            CASE WHEN to_tsvector('russian', coalesce(a.text_markdown, '')) @@ ts_query THEN 'Текст' END,
            CASE WHEN to_tsvector('russian', coalesce(a.author, '')) @@ ts_query THEN 'Автор' END,
            CASE WHEN to_tsvector('russian', coalesce(array_to_string(ARRAY(SELECT jsonb_array_elements_text(a.tags)), ' '), '')) @@ ts_query THEN 'Теги' END
        ) AS matched_columns,
        ts_headline('russian', a.title, ts_query, 'StartSel=<b>, StopSel=</b>') AS highlighted_title

    FROM 
        habr_articles a
    WHERE 
        a.search_vector @@ ts_query
        AND a.language = 'ru'
    LIMIT 20;
END;
$$;


ALTER FUNCTION public.search_by_dictionary(search_query text) OWNER TO postgres;

--
-- TOC entry 232 (class 1255 OID 18093)
-- Name: search_by_dictionary(text, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.search_by_dictionary(search_query text, limit_rows integer DEFAULT 10) RETURNS TABLE(article_id bigint, article_title text, article_author text, rank real, matched_columns text, full_text_with_highlight text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    ts_query tsquery;
BEGIN
    IF position(' ' in search_query) = 0 THEN
        ts_query := to_tsquery('russian', search_query || ':*');
    ELSE
        ts_query := websearch_to_tsquery('russian', search_query);
    END IF;

    RETURN QUERY
    SELECT 
        a.id,
        a.title,
        a.author,
        ts_rank_cd(a.search_vector, ts_query) AS rank, -- Считаем релевантность
        concat_ws(', ',
            CASE WHEN to_tsvector('russian', coalesce(a.title, '')) @@ ts_query THEN 'title' END,
            CASE WHEN to_tsvector('russian', coalesce(a.lead_markdown, '')) @@ ts_query THEN 'lead_markdown' END,
            CASE WHEN to_tsvector('russian', coalesce(a.text_markdown, '')) @@ ts_query THEN 'text_markdown' END,
            CASE WHEN to_tsvector('russian', coalesce(a.author, '')) @@ ts_query THEN 'author' END,
            CASE WHEN to_tsvector('russian', coalesce(array_to_string(ARRAY(SELECT jsonb_array_elements_text(a.tags)), ' '), '')) @@ ts_query THEN 'tags' END
        ) AS matched_columns,
        concat_ws(E'\n\n---\n\n',
            CASE WHEN to_tsvector('russian', coalesce(a.title, '')) @@ ts_query 
                 THEN 'Заголовок: ' || ts_headline('russian', a.title, ts_query, 'StartSel=<b>, StopSel=</b>') 
                 ELSE NULL END,
            CASE WHEN to_tsvector('russian', coalesce(a.lead_markdown, '')) @@ ts_query 
                 THEN 'Лид: ' || ts_headline('russian', a.lead_markdown, ts_query, 'StartSel=<b>, StopSel=</b>') 
                 ELSE NULL END,
            CASE WHEN to_tsvector('russian', coalesce(a.text_markdown, '')) @@ ts_query 
                 THEN 'Текст: ' || ts_headline('russian', a.text_markdown, ts_query, 'StartSel=<b>, StopSel=</b>') 
                 ELSE NULL END,
            CASE WHEN to_tsvector('russian', coalesce(a.author, '')) @@ ts_query 
                 THEN 'Автор: ' || ts_headline('russian', a.author, ts_query, 'StartSel=<b>, StopSel=</b>') 
                 ELSE NULL END,
            CASE WHEN to_tsvector('russian', coalesce(array_to_string(ARRAY(SELECT jsonb_array_elements_text(a.tags)), ' '), '')) @@ ts_query 
                 THEN 'Теги: ' || ts_headline('russian', array_to_string(ARRAY(SELECT jsonb_array_elements_text(a.tags)), ' '), ts_query, 'StartSel=<b>, StopSel=</b>') 
                 ELSE NULL END
        ) AS full_text_with_highlight
    FROM habr_articles a
    WHERE a.search_vector @@ ts_query AND a.language = 'ru'
    LIMIT limit_rows * 5;
END;
$$;


ALTER FUNCTION public.search_by_dictionary(search_query text, limit_rows integer) OWNER TO postgres;

--
-- TOC entry 233 (class 1255 OID 18094)
-- Name: search_facets(text, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.search_facets(search_query text, limit_rows integer DEFAULT 20) RETURNS TABLE(facet_type text, facet_value text, count bigint)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    WITH matched_articles AS (
        SELECT r.article_id
        FROM search_with_ranking(search_query, 500) r
    )
    SELECT 
        'Тег'::TEXT AS facet_type, 
        tag::TEXT AS facet_value, 
        COUNT(*)::BIGINT AS count
    FROM matched_articles m
    JOIN habr_articles a ON a.id = m.article_id
    CROSS JOIN LATERAL jsonb_array_elements_text(a.tags) AS tag
    GROUP BY tag
    
    UNION ALL
    
    SELECT 
        'Автор'::TEXT, 
        a.author::TEXT, 
        COUNT(*)::BIGINT
    FROM matched_articles m
    JOIN habr_articles a ON a.id = m.article_id
    GROUP BY a.author
    
    UNION ALL
    
    SELECT 
        'Хаб'::TEXT, 
        hub::TEXT, 
        COUNT(*)::BIGINT
    FROM matched_articles m
    JOIN habr_articles a ON a.id = m.article_id
    CROSS JOIN LATERAL jsonb_array_elements_text(a.hubs) AS hub
    GROUP BY hub
    
    ORDER BY count DESC
    LIMIT limit_rows;
END;
$$;


ALTER FUNCTION public.search_facets(search_query text, limit_rows integer) OWNER TO postgres;

--
-- TOC entry 234 (class 1255 OID 18095)
-- Name: search_with_ranking(text, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.search_with_ranking(search_query text, limit_rows integer DEFAULT 10) RETURNS TABLE(article_id bigint, article_title text, article_author text, matched_columns text, full_text_with_highlight text, rank real)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT 
        d.article_id,
        d.article_title,
        d.article_author,
        d.matched_columns,
        d.full_text_with_highlight,
        ts_rank_cd(a.search_vector, 
            CASE WHEN position(' ' in search_query) = 0 
                 THEN to_tsquery('russian', search_query || ':*')
                 ELSE websearch_to_tsquery('russian', search_query) 
            END
        ) AS rank
    FROM search_by_dictionary(search_query, limit_rows * 5) d
    JOIN habr_articles a ON a.id = d.article_id
    ORDER BY rank DESC
    LIMIT limit_rows;
END;
$$;


ALTER FUNCTION public.search_with_ranking(search_query text, limit_rows integer) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- TOC entry 219 (class 1259 OID 18096)
-- Name: habr_articles; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.habr_articles (
    id bigint NOT NULL,
    language text,
    url text,
    title text,
    text_markdown text,
    text_html text,
    author text,
    original_author text,
    original_url text,
    lead_html text,
    lead_markdown text,
    type text,
    time_published bigint,
    statistics jsonb,
    labels jsonb,
    hubs jsonb,
    flows jsonb,
    tags jsonb,
    reading_time integer,
    format text,
    complexity text,
    comments jsonb,
    search_vector tsvector
);


ALTER TABLE public.habr_articles OWNER TO postgres;

--
-- TOC entry 4759 (class 2606 OID 40167)
-- Name: habr_articles habr_articles_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.habr_articles
    ADD CONSTRAINT habr_articles_pkey PRIMARY KEY (id);


--
-- TOC entry 4760 (class 1259 OID 40168)
-- Name: habr_search_idx; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX habr_search_idx ON public.habr_articles USING gin (search_vector);


-- Completed on 2026-12-21 19:50:15

--
-- PostgreSQL database dump complete
--

\unrestrict zVE3fKLEgYd4uX6630ZbzQmqXvRqKtc3c0n9RDahNKaPgE621m90kxXmoNBvnX1

