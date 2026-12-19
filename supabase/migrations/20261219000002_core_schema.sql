-- =============================================================================
-- 0002 Core MVP schema (Phase 1 + Phase 2)
-- Tables: profiles, categories, tags, items, item_tags, collections,
--         collection_items, notes, chunks, search_history, search_feedback,
--         external_api_calls
-- Every user-owned table carries user_id. Child tables reference their parent
-- with a composite FK (parent_id, user_id) -> parent(id, user_id) so a row can
-- never point at another user's data, even through the service-role key.
-- See docs/DATABASE.md
-- =============================================================================

-- -----------------------------------------------------------------------------
-- profiles: 1:1 with auth.users (PRD entity "users")
-- -----------------------------------------------------------------------------
create table public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  display_name text,
  settings     jsonb not null default '{}'::jsonb,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create trigger profiles_set_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- categories: broad subjects, one per item
-- -----------------------------------------------------------------------------
create table public.categories (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 60),
  slug        text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  description text,
  position    int not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (user_id, slug),
  unique (id, user_id)
);

create trigger categories_set_updated_at
  before update on public.categories
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- tags: specific concepts, many per item
-- -----------------------------------------------------------------------------
create table public.tags (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 60),
  slug       text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  color      text,
  created_at timestamptz not null default now(),
  unique (user_id, slug),
  unique (id, user_id)
);

create index tags_name_trgm_idx on public.tags using gin (name extensions.gin_trgm_ops);

-- -----------------------------------------------------------------------------
-- items: every saved resource (link, post, repo, note, document, image ...)
-- -----------------------------------------------------------------------------
create table public.items (
  id                    uuid primary key default gen_random_uuid(),
  user_id               uuid not null default auth.uid() references auth.users (id) on delete cascade,

  -- source
  source_type           public.source_type not null,
  source_url            text,                 -- exactly what the user saved
  canonical_url         text,                 -- normalized, used for duplicate detection
  storage_path          text,                 -- uploads bucket path for documents / images

  -- extracted / entered content
  title                 text,
  description           text,
  author                text,
  site_name             text,
  published_at          timestamptz,
  language              text,
  content_text          text,                 -- full readable text (chunks are derived from it)
  content_hash          text,                 -- sha256 of normalized content_text
  metadata              jsonb not null default '{}'::jsonb,  -- provider-neutral extras; raw payload under metadata.raw

  -- organization
  category_id           uuid,
  status                public.item_status not null default 'inbox',
  is_read               boolean not null default false,
  archived_at           timestamptz,

  -- pipeline
  processing_status     public.processing_status not null default 'pending',
  processing_error      text,
  processing_attempts   int not null default 0,
  processing_started_at timestamptz,
  extractor             text,                 -- which adapter produced the content
  processed_at          timestamptz,

  -- item-level keyword index (title > description > author/site)
  search_tsv tsvector generated always as (
    setweight(to_tsvector('english'::regconfig, coalesce(title, '')), 'A') ||
    setweight(to_tsvector('english'::regconfig, coalesce(description, '')), 'B') ||
    setweight(to_tsvector('english'::regconfig, coalesce(author, '') || ' ' || coalesce(site_name, '')), 'C')
  ) stored,

  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),

  unique (id, user_id),
  foreign key (category_id, user_id)
    references public.categories (id, user_id) on delete set null (category_id),
  constraint items_has_source check (
    source_url is not null or content_text is not null or storage_path is not null
  ),
  constraint items_archived_consistent check (
    (status = 'archived') = (archived_at is not null)
  )
);

-- Duplicate prevention (PRD A6 / N4)
create unique index items_user_canonical_url_uidx
  on public.items (user_id, canonical_url) where canonical_url is not null;
create index items_user_content_hash_idx
  on public.items (user_id, content_hash) where content_hash is not null;

-- Library listing and filters
create index items_user_created_idx    on public.items (user_id, created_at desc);
create index items_user_status_idx     on public.items (user_id, status, created_at desc);
create index items_user_category_idx   on public.items (user_id, category_id);
create index items_user_source_idx     on public.items (user_id, source_type);
create index items_processing_idx      on public.items (processing_status, processing_started_at)
  where processing_status in ('pending', 'extracting', 'embedding', 'failed');
create index items_search_tsv_idx      on public.items using gin (search_tsv);
create index items_title_trgm_idx      on public.items using gin (title extensions.gin_trgm_ops);

create trigger items_set_updated_at
  before update on public.items
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- item_tags: many-to-many items <-> tags
-- -----------------------------------------------------------------------------
create table public.item_tags (
  item_id    uuid not null,
  tag_id     uuid not null,
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  source     public.tag_source not null default 'manual',
  confidence real check (confidence is null or confidence between 0 and 1),
  created_at timestamptz not null default now(),
  primary key (item_id, tag_id),
  foreign key (item_id, user_id) references public.items (id, user_id) on delete cascade,
  foreign key (tag_id, user_id)  references public.tags (id, user_id)  on delete cascade
);

create index item_tags_tag_idx on public.item_tags (tag_id);

-- -----------------------------------------------------------------------------
-- collections: user-defined groups (e.g. per project)
-- -----------------------------------------------------------------------------
create table public.collections (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 100),
  description text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (id, user_id),
  unique (user_id, name)
);

create trigger collections_set_updated_at
  before update on public.collections
  for each row execute function public.set_updated_at();

create table public.collection_items (
  collection_id uuid not null,
  item_id       uuid not null,
  user_id       uuid not null default auth.uid() references auth.users (id) on delete cascade,
  position      int not null default 0,
  added_at      timestamptz not null default now(),
  primary key (collection_id, item_id),
  foreign key (collection_id, user_id) references public.collections (id, user_id) on delete cascade,
  foreign key (item_id, user_id)       references public.items (id, user_id)       on delete cascade
);

create index collection_items_item_idx on public.collection_items (item_id);

-- -----------------------------------------------------------------------------
-- notes: personal notes / annotations attached to an item
-- (stand-alone ideas are items with source_type = 'note')
-- -----------------------------------------------------------------------------
create table public.notes (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  item_id    uuid not null,
  body       text not null check (char_length(body) between 1 and 20000),
  quote      text,                       -- optional highlighted passage the note refers to
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (item_id, user_id) references public.items (id, user_id) on delete cascade
);

create index notes_item_idx on public.notes (item_id, created_at);

create trigger notes_set_updated_at
  before update on public.notes
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- chunks: retrieval units derived from items.content_text (+ notes)
-- PRD entity "embeddings": the vector lives on the chunk row.
-- Dimension 1536 = EMBEDDING_DIMENSIONS. Changing it needs a new migration.
-- -----------------------------------------------------------------------------
create table public.chunks (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null default auth.uid() references auth.users (id) on delete cascade,
  item_id         uuid not null,
  chunk_index     int not null check (chunk_index >= 0),
  content         text not null,
  heading_path    text,                  -- e.g. "Install > Docker" for structure-aware chunks
  token_count     int,
  start_char      int,
  end_char        int,
  embedding       extensions.vector(1536),
  embedding_model text,
  embedded_at     timestamptz,
  tsv tsvector generated always as (
    setweight(to_tsvector('english'::regconfig, coalesce(heading_path, '')), 'B') ||
    setweight(to_tsvector('english'::regconfig, content), 'D')
  ) stored,
  created_at      timestamptz not null default now(),
  unique (item_id, chunk_index),
  foreign key (item_id, user_id) references public.items (id, user_id) on delete cascade
);

create index chunks_user_item_idx on public.chunks (user_id, item_id);
create index chunks_tsv_idx       on public.chunks using gin (tsv);
-- Approximate nearest neighbour index (cosine distance)
create index chunks_embedding_hnsw_idx on public.chunks
  using hnsw (embedding extensions.vector_cosine_ops)
  with (m = 16, ef_construction = 64);

-- -----------------------------------------------------------------------------
-- search_history + search_feedback (relevance feedback, eval data)
-- -----------------------------------------------------------------------------
create table public.search_history (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  query        text not null,
  mode         text not null default 'hybrid' check (mode in ('hybrid', 'keyword', 'semantic')),
  filters      jsonb not null default '{}'::jsonb,
  result_count int not null default 0,
  result_item_ids uuid[] not null default '{}',
  latency_ms   int,
  created_at   timestamptz not null default now(),
  unique (id, user_id)
);

create index search_history_user_created_idx on public.search_history (user_id, created_at desc);

create table public.search_feedback (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  search_id  uuid not null,
  item_id    uuid not null,
  rating     smallint not null check (rating in (-1, 1)),
  position   int,                        -- rank at which the item was shown
  created_at timestamptz not null default now(),
  unique (search_id, item_id),
  foreign key (search_id, user_id) references public.search_history (id, user_id) on delete cascade,
  foreign key (item_id, user_id)   references public.items (id, user_id)          on delete cascade
);

-- -----------------------------------------------------------------------------
-- external_api_calls: cost and reliability tracking for paid providers (N7)
-- -----------------------------------------------------------------------------
create table public.external_api_calls (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references auth.users (id) on delete cascade,
  item_id       uuid references public.items (id) on delete set null,
  provider      text not null,           -- 'monid' | 'openai' | 'voyage' | 'github' | 'anthropic'
  operation     text not null,           -- 'extract' | 'embed' | 'rerank' | 'generate'
  status        text not null check (status in ('success', 'error')),
  units         numeric,                 -- tokens, credits, requests ...
  unit_type     text,
  estimated_usd numeric(12, 6),
  latency_ms    int,
  error         text,
  created_at    timestamptz not null default now()
);

create index external_api_calls_user_created_idx on public.external_api_calls (user_id, created_at desc);

-- -----------------------------------------------------------------------------
-- New user bootstrap: profile + default categories (PRD §4 B1)
-- -----------------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id) values (new.id);

  insert into public.categories (user_id, name, slug, position)
  select new.id, c.name, c.slug, c.position
  from (values
    ('Artificial Intelligence', 'artificial-intelligence', 1),
    ('Machine Learning',        'machine-learning',        2),
    ('AI Agents',               'ai-agents',               3),
    ('Software Engineering',    'software-engineering',    4),
    ('DSA',                     'dsa',                     5),
    ('Web Development',         'web-development',         6),
    ('Startups',                'startups',                7),
    ('SaaS',                    'saas',                    8),
    ('Geopolitics',             'geopolitics',             9),
    ('Research',                'research',               10),
    ('Other',                   'other',                  11)
  ) as c(name, slug, position);

  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();
