-- =============================================================================
-- 0004 Search functions (PRD Module C). See docs/SEARCH.md
--
-- hybrid_search: keyword (Postgres FTS) + semantic (pgvector cosine) candidates,
-- collapsed to one row per item, fused with Reciprocal Rank Fusion (RRF).
--
--   score(item) = full_text_weight / (rrf_k + keyword_rank)
--               + semantic_weight  / (rrf_k + semantic_rank)
--
-- Modes: pass query_embedding = null for keyword-only; pass query_text = ''
-- for semantic-only. SECURITY INVOKER, so RLS applies, plus an explicit
-- auth.uid() filter.
-- =============================================================================

create or replace function public.hybrid_search(
  query_text          text,
  query_embedding     extensions.vector(1536),
  match_count         int                  default 20,
  filter_category_ids uuid[]               default null,
  filter_tag_ids      uuid[]               default null,
  filter_source_types public.source_type[] default null,
  filter_from         timestamptz          default null,
  filter_to           timestamptz          default null,
  filter_is_read      boolean              default null,
  include_archived    boolean              default false,
  full_text_weight    float                default 1.0,
  semantic_weight     float                default 1.0,
  rrf_k               int                  default 60,
  candidate_count     int                  default 50
)
returns table (
  item_id        uuid,
  chunk_id       uuid,
  chunk_content  text,
  keyword_rank   int,
  semantic_rank  int,
  similarity     float,
  score          float
)
language sql
stable
security invoker
set search_path = public, extensions
as $$
  with
  filtered_items as (
    select i.id, i.search_tsv
    from public.items i
    where i.user_id = (select auth.uid())
      and (include_archived or i.status <> 'archived')
      and (filter_category_ids is null or i.category_id = any (filter_category_ids))
      and (filter_source_types is null or i.source_type = any (filter_source_types))
      and (filter_from is null or i.created_at >= filter_from)
      and (filter_to is null or i.created_at < filter_to)
      and (filter_is_read is null or i.is_read = filter_is_read)
      and (filter_tag_ids is null or exists (
            select 1 from public.item_tags it
            where it.item_id = i.id and it.tag_id = any (filter_tag_ids)))
  ),
  q as (
    select websearch_to_tsquery('english'::regconfig, coalesce(query_text, '')) as tsq
  ),
  -- keyword candidates at chunk level. Each chunk is matched together with its
  -- item's title/description/author vector, so query terms may be split across
  -- the title and the passage. Weights: title A > description/heading B > author C > body D.
  keyword_chunks as (
    select
      c.id      as chunk_id,
      c.item_id,
      row_number() over (
        order by ts_rank_cd(fi.search_tsv || c.tsv, q.tsq) desc
      ) as rn
    from public.chunks c
    join filtered_items fi on fi.id = c.item_id
    cross join q
    where numnode(q.tsq) > 0
      and (fi.search_tsv || c.tsv) @@ q.tsq
    order by rn
    limit candidate_count
  ),
  -- semantic candidates at chunk level (cosine distance)
  semantic_chunks as (
    select
      c.id      as chunk_id,
      c.item_id,
      1 - (c.embedding <=> query_embedding) as similarity,
      row_number() over (order by c.embedding <=> query_embedding) as rn
    from public.chunks c
    join filtered_items fi on fi.id = c.item_id
    where query_embedding is not null
      and c.embedding is not null
    order by c.embedding <=> query_embedding
    limit candidate_count
  ),
  -- collapse to one row per item; dense item ranks
  keyword_items as (
    select
      k.item_id,
      (array_agg(k.chunk_id order by k.rn))[1]   as chunk_id,
      row_number() over (order by min(k.rn))     as rank_ix
    from keyword_chunks k
    group by k.item_id
  ),
  semantic_items as (
    select
      s.item_id,
      (array_agg(s.chunk_id order by s.rn))[1]   as chunk_id,
      max(s.similarity)                          as similarity,
      row_number() over (order by min(s.rn))     as rank_ix
    from semantic_chunks s
    group by s.item_id
  ),
  fused as (
    select
      coalesce(k.item_id, s.item_id)  as item_id,
      coalesce(s.chunk_id, k.chunk_id) as chunk_id,   -- prefer the semantically best passage
      k.rank_ix                        as keyword_rank,
      s.rank_ix                        as semantic_rank,
      s.similarity,
      coalesce(full_text_weight / (rrf_k + k.rank_ix), 0.0)
        + coalesce(semantic_weight / (rrf_k + s.rank_ix), 0.0) as score
    from keyword_items k
    full outer join semantic_items s on s.item_id = k.item_id
  )
  select
    f.item_id,
    f.chunk_id,
    c.content,
    f.keyword_rank::int,
    f.semantic_rank::int,
    f.similarity::float,
    f.score::float
  from fused f
  join public.chunks c on c.id = f.chunk_id
  order by f.score desc, f.similarity desc nulls last
  limit match_count;
$$;

comment on function public.hybrid_search is
  'Hybrid keyword + semantic search over chunks, fused per item with RRF. See docs/SEARCH.md';

-- -----------------------------------------------------------------------------
-- related_items: nearest items to a given item by mean chunk embedding (Phase 3 E1,
-- cheap enough to ship early for the item detail page).
-- -----------------------------------------------------------------------------
create or replace function public.related_items(
  source_item_id uuid,
  match_count    int default 10
)
returns table (item_id uuid, similarity float)
language sql
stable
security invoker
set search_path = public, extensions
as $$
  with src as (
    select avg(c.embedding) as centroid
    from public.chunks c
    where c.item_id = source_item_id
      and c.user_id = (select auth.uid())
      and c.embedding is not null
  ),
  nearest as (
    select c.item_id, 1 - (c.embedding <=> src.centroid) as sim
    from public.chunks c
    cross join src
    join public.items i on i.id = c.item_id
    where src.centroid is not null
      and c.user_id = (select auth.uid())
      and c.item_id <> source_item_id
      and c.embedding is not null
      and i.status <> 'archived'
    order by c.embedding <=> src.centroid
    limit match_count * 5
  )
  select n.item_id, max(n.sim)::float as similarity
  from nearest n
  group by n.item_id
  order by similarity desc
  limit match_count;
$$;

grant execute on function public.hybrid_search to authenticated;
grant execute on function public.related_items to authenticated;
