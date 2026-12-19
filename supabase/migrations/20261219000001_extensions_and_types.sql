-- =============================================================================
-- 0001 Extensions, enum types and shared helper functions
-- See docs/DATABASE.md
-- =============================================================================

create extension if not exists vector with schema extensions;   -- pgvector
create extension if not exists pg_trgm with schema extensions;  -- fuzzy title / tag matching

-- What kind of thing an item is. 'url' is the initial value for an unclassified
-- link; extraction refines it (e.g. to 'article' or 'github_repo').
create type public.source_type as enum (
  'url',
  'article',
  'x_post',
  'reddit_post',
  'github_repo',
  'manual_text',
  'note',
  'document',
  'image'
);

-- Library lifecycle (user-controlled).
create type public.item_status as enum ('inbox', 'active', 'archived');

-- Ingestion pipeline state (system-controlled). See docs/ARCHITECTURE.md §5.1
create type public.processing_status as enum (
  'pending',
  'extracting',
  'embedding',
  'ready',
  'needs_manual',
  'failed'
);

create type public.tag_source as enum ('manual', 'suggested');

-- Keeps updated_at current on every UPDATE.
create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;
