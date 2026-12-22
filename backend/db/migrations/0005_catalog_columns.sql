-- The catalog view unpacked each product's compressed raw json about a dozen times per row, for every product
-- on every list request: 5 to 8 seconds on the Pi. Postgres now unpacks it once, when the sweep writes the
-- product, into generated columns, and the view only reads those. What depends on the clock (on_sale) or can
-- change without a sweep (removed_products) is still worked out per request.

-- Generated columns allow no subqueries and only immutable functions, hence these two.
CREATE FUNCTION json_texts(j jsonb) RETURNS text[] LANGUAGE sql IMMUTABLE PARALLEL SAFE AS
$$ SELECT CASE WHEN jsonb_typeof(j) = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(j)) ELSE ARRAY[]::text[] END $$;

-- Immutable in fact: a yyyy-mm-dd date reads the same under every DateStyle. A date that does not exist
-- (2026-02-31) gives NULL, so one bad source item cannot fail the sweep.
CREATE FUNCTION iso_date(t text) RETURNS date LANGUAGE sql IMMUTABLE PARALLEL SAFE AS
$$ SELECT CASE WHEN t ~ '^\d{4}-\d{2}-\d{2}' AND pg_input_is_valid(substr(t, 1, 10), 'date') THEN substr(t, 1, 10)::date END $$;

-- The view goes first: a reader locks the view, then products, and taking them the other way round deadlocks
-- with a live API.
DROP VIEW catalog;

ALTER TABLE products
    ADD COLUMN category text NOT NULL GENERATED ALWAYS AS (
        CASE raw->>'sctg' WHEN 'dl_soft' THEN 'game' WHEN 'bundle' THEN 'bundle' WHEN 'aoc' THEN 'addon' ELSE 'other' END) STORED,
    ADD COLUMN release_date date GENERATED ALWAYS AS (iso_date(raw->>'dsdate')) STORED,
    ADD COLUMN sdate text NOT NULL GENERATED ALWAYS AS (coalesce(raw->>'sdate', '')) STORED,
    ADD COLUMN image text NOT NULL GENERATED ALWAYS AS (coalesce(raw->>'iurl', '')) STORED,
    ADD COLUMN screenshots text[] NOT NULL GENERATED ALWAYS AS (json_texts(raw->'sslurl')) STORED,
    ADD COLUMN dcolors text[] NOT NULL GENERATED ALWAYS AS (json_texts(raw->'dcolors')) STORED,
    ADD COLUMN genres text[] NOT NULL GENERATED ALWAYS AS (json_texts(raw->'genre')) STORED,
    ADD COLUMN description text NOT NULL GENERATED ALWAYS AS (coalesce(raw->>'text', '')) STORED,
    ADD COLUMN tagline text NOT NULL GENERATED ALWAYS AS (coalesce(raw->'hcopy'->>0, '')) STORED,
    ADD COLUMN players text NOT NULL GENERATED ALWAYS AS (coalesce(raw->'player'->>0, '')) STORED,
    ADD COLUMN addons text[] NOT NULL GENERATED ALWAYS AS (json_texts(raw->'cnsuid')) STORED,
    -- ponytail: a keyword match on the title, so "Comic Strip" or "Dirty Rally" are flagged too and
    -- anything with a tame title slips through; a reviewed per-nsuid list is the next step
    ADD COLUMN flagged boolean NOT NULL GENERATED ALWAYS AS (
        title ~* '\m(hentai|panty|panties|waifus?|catgirls?|dirty|erotic|sexy|nsfw|strip)\M') STORED;

-- The same columns, names, types and order as before.
CREATE VIEW catalog AS
SELECT
    x.nsuid,
    x.title,
    x.publisher,
    x.category,
    x.platform,
    x.release_date::date AS release_date,
    x.sdate::text AS sdate,
    x.image::text AS image,
    x.screenshots,
    x.dcolors,
    x.genres,
    x.description::text AS description,
    x.tagline::text AS tagline,
    x.players::text AS players,
    x.addons,
    x.source_status,
    x.currency,
    x.regular_minor,
    x.discount_minor,
    x.discount_start,
    x.discount_end,
    x.sales_status,
    x.checked_at,
    x.on_sale::boolean AS on_sale,
    (CASE WHEN x.on_sale THEN x.discount_minor ELSE x.regular_minor END)::bigint AS price_minor,
    CASE WHEN x.on_sale THEN x.regular_minor - x.discount_minor ELSE 0::bigint END AS saved_minor,
    -- floor, so a percentage never overstates the saving
    CASE WHEN x.on_sale THEN ((x.regular_minor - x.discount_minor) * 100 / x.regular_minor)::int ELSE 0 END AS percent_off,
    x.flagged::boolean AS flagged
FROM (
    SELECT
        p.nsuid,
        p.title,
        p.publisher,
        p.category,
        CASE p.platform WHEN '05_BEE' THEN 'switch2' WHEN '1_HAC' THEN 'switch' ELSE 'other' END AS platform,
        p.release_date,
        p.sdate,
        p.image,
        p.screenshots,
        p.dcolors,
        p.genres,
        p.description,
        p.tagline,
        p.players,
        p.addons,
        p.source_status,
        pr.currency,
        pr.regular_minor,
        pr.discount_minor,
        pr.discount_start,
        pr.discount_end,
        pr.sales_status,
        pr.checked_at,
        p.flagged,
        coalesce(pr.discount_minor IS NOT NULL
            AND pr.regular_minor > 0
            AND pr.discount_minor < pr.regular_minor
            AND now() >= pr.discount_start
            AND now() < pr.discount_end, false) AS on_sale
    FROM products p
    LEFT JOIN prices pr ON pr.nsuid = p.nsuid AND pr.region = 'MY'
    WHERE NOT EXISTS (SELECT 1 FROM removed_products r WHERE r.nsuid = p.nsuid)
) x;
