# Database

Related: [ARCHITECTURE](ARCHITECTURE.md) · [SEARCH](SEARCH.md) · migrations in `supabase/migrations/`

Supabase Postgres (15+) with `pgvector` and `pg_trgm`. All application tables live in `public`.
Auth users live in Supabase's `auth.users`.

## 1. Principles

1. **Every user-owned row has `user_id`** (default `auth.uid()`), and **RLS is enabled on every table**.
2. **Ownership is enforced by the schema too.** Parents expose `unique (id, user_id)`; children
   reference them with composite foreign keys `(parent_id, user_id)`. A row can never point to
   another user's item, tag or collection, even from code that uses the service-role key.
3. **Provider-neutral.** No column mirrors a vendor response. Extras go in `items.metadata` (jsonb);
   the raw vendor payload, if kept, sits under `metadata.raw` and nothing reads it.
4. **Source traceability.** Every item keeps `source_url`; every chunk keeps `item_id`.
5. **Duplicates are prevented in the database**, not only in the UI.
6. **Migrations are append-only** and documented here in the same change.

## 2. Entity overview

```
auth.users 1─1 profiles
     │
     ├──< categories >──┐ (one category per item, nullable)
     ├──< tags          │
     ├──< collections   │
     │                  ▼
     ├──────────────< items >────< item_tags >──── tags
     │                  │  └─────< collection_items >── collections
     │                  ├──< notes
     │                  └──< chunks (content + tsv + embedding vector(1536))
     ├──< search_history >──< search_feedback >── items
     └──< external_api_calls (cost tracking)
```

PRD entity mapping: `users` → `auth.users` + `profiles`; `embeddings` → `chunks.embedding`;
`feedback` → `search_feedback`. `prompts`, `prompt_versions`, `relationships` are planned for Phase 3 (§6).

## 3. Enums

| Type | Values |
|---|---|
| `source_type` | `url`, `article`, `x_post`, `reddit_post`, `github_repo`, `manual_text`, `note`, `document`, `image` |
| `item_status` | `inbox`, `active`, `archived` (user lifecycle) |
| `processing_status` | `pending`, `extracting`, `embedding`, `ready`, `needs_manual`, `failed` (pipeline) |
| `tag_source` | `manual`, `suggested` |

Adding an enum value later: `alter type ... add value` in a new migration (cannot run inside a
transaction that also uses the value).

## 4. Tables (MVP, migrations 0001–0005)

### profiles
| Column | Type | Notes |
|---|---|---|
| id | uuid PK → auth.users | 1:1 |
| display_name | text | |
| settings | jsonb | UI prefs, search defaults |
| created_at / updated_at | timestamptz | |

Created automatically by trigger `on_auth_user_created`, which also seeds the 11 default categories.

### categories
| Column | Type | Notes |
|---|---|---|
| id | uuid PK | |
| user_id | uuid | |
| name | text (1–60) | |
| slug | text | kebab-case, `unique (user_id, slug)` |
| description | text | |
| position | int | display order |

### tags
Same shape as categories (`name`, `slug`, `color`), `unique (user_id, slug)`, trigram index on
`name` for autocomplete. Tag merge = update `item_tags.tag_id` then delete the old tag (in a transaction).

### items
The central table: one row per saved resource.

| Group | Columns |
|---|---|
| Identity | `id`, `user_id` |
| Source | `source_type`, `source_url` (as saved), `canonical_url` (normalized), `storage_path` |
| Content | `title`, `description`, `author`, `site_name`, `published_at`, `language`, `content_text`, `content_hash`, `metadata` |
| Organization | `category_id`, `status`, `is_read`, `archived_at` |
| Pipeline | `processing_status`, `processing_error`, `processing_attempts`, `processing_started_at`, `extractor`, `processed_at` |
| Search | `search_tsv` (generated: title A, description B, author + site C) |
| Time | `created_at`, `updated_at` |

Constraints:
- `items_has_source`: at least one of `source_url`, `content_text`, `storage_path`.
- `items_archived_consistent`: `status = 'archived'` ⇔ `archived_at is not null`.
- `(category_id, user_id) → categories(id, user_id) on delete set null (category_id)`: deleting a
  category un-categorizes items without touching `user_id`.

Indexes:
- `unique (user_id, canonical_url) where canonical_url is not null`: URL duplicates.
- `(user_id, content_hash)`: content duplicates (checked in service; not unique, because two notes can legitimately match).
- `(user_id, created_at desc)`, `(user_id, status, created_at desc)`, `(user_id, category_id)`, `(user_id, source_type)`: library views.
- Partial `(processing_status, processing_started_at)` for the cron sweeper.
- GIN on `search_tsv`, trigram GIN on `title`.

`metadata` conventions (documented keys, all optional):
```jsonc
{
  "github": { "owner": "pgvector", "repo": "pgvector", "stars": 15000, "language": "C", "topics": [] },
  "reddit": { "subreddit": "MachineLearning", "score": 512, "commentCount": 87 },
  "x":      { "handle": "someone", "postId": "123", "isThread": true },
  "document": { "mimeType": "application/pdf", "pages": 12 },
  "raw": { /* trimmed provider payload, debugging only */ }
}
```

### item_tags
`(item_id, tag_id)` PK, `user_id`, `source` (`manual` | `suggested`), `confidence` (0–1 for suggestions).
Suggested tags are shown for accept/reject; accepting flips `source` to `manual`.

### collections / collection_items
`collections(id, user_id, name unique per user, description)`;
`collection_items(collection_id, item_id, user_id, position, added_at)`.

### notes
Annotations on an item: `body` (≤ 20 000 chars), optional `quote` (the passage it refers to).
Stand-alone ideas are **items** with `source_type = 'note'` so they are searchable like everything else.
Notes are also appended to the item's chunks (see SEARCH.md §2) so they are searchable.

### chunks
Retrieval units derived from `items.content_text` (+ notes).

| Column | Notes |
|---|---|
| item_id, chunk_index | `unique (item_id, chunk_index)` |
| content | chunk text as shown in snippets |
| heading_path | e.g. `Installation > Docker` |
| token_count, start_char, end_char | offsets into `content_text` for highlighting |
| embedding | `vector(1536)`, nullable until embedded |
| embedding_model, embedded_at | which model produced the vector |
| tsv | generated: heading B, content D |

Indexes: GIN on `tsv`; **HNSW** on `embedding` with `vector_cosine_ops` (`m = 16, ef_construction = 64`);
`(user_id, item_id)`.

Re-chunking an item = delete its chunks and insert new ones in one transaction.

### search_history / search_feedback
`search_history(query, mode, filters, result_count, result_item_ids, latency_ms)`;
`search_feedback(search_id, item_id, rating -1|1, position)`, unique per `(search_id, item_id)`.
Positive feedback is a cheap source of new eval queries.

### external_api_calls
`provider`, `operation`, `status`, `units`, `unit_type`, `estimated_usd`, `latency_ms`, `error`,
optional `item_id`. Written by server code (service role); users can read their own rows.

## 5. Functions and triggers

| Name | Kind | Purpose |
|---|---|---|
| `set_updated_at()` | trigger fn | maintains `updated_at` |
| `handle_new_user()` | trigger on `auth.users` insert | create profile + default categories (`security definer`, empty `search_path`) |
| `hybrid_search(...)` | SQL fn, `security invoker` | keyword + semantic + RRF; see SEARCH.md |
| `related_items(item_id, n)` | SQL fn, `security invoker` | nearest items by chunk-centroid similarity |

## 6. Planned tables (not yet migrated)

**Phase 3: Prompt library**
```
prompts(id, user_id, title, description, use_case, category_id, is_favourite,
        current_version_id, created_at, updated_at)
prompt_versions(id, prompt_id, user_id, version int, body text,
        variables jsonb  -- [{ "name": "repository", "description": "...", "default": null }]
        , example_input text, example_output text, change_note text, created_at,
        unique (prompt_id, version))
prompt_usage(id, prompt_id, version_id, user_id, rating smallint, used_at)
prompt_items(prompt_id, item_id, user_id)   -- link prompts to reference resources
prompt_tags(prompt_id, tag_id, user_id)
```
Prompts are searchable by inserting chunks for them. Decision at Phase 3: generalize `chunks` with a
nullable `prompt_id` (+ check exactly one of `item_id`/`prompt_id`), or model a prompt as an item with
`source_type = 'prompt'` plus a `prompt_versions` side table. Record the choice as an ADR.

**Phase 3: Relationships**
```
relationship_type enum: similar_to, explains, implements, references, contradicts, extends, used_by
relationships(id, user_id, from_item_id, to_item_id, type, origin ('manual'|'suggested'),
              confidence real, explanation text, created_at,
              unique (from_item_id, to_item_id, type), check (from_item_id <> to_item_id))
```
Graph traversal via recursive CTEs; no graph database.

**Phase 4: RAG**: `qa_sessions`, `qa_messages(answer, citations jsonb[{item_id, chunk_id}])`.
**Phase 5: Feed**: `feed_sources`, `feed_entries(status: new|saved|dismissed)`, `digests`.

## 7. Migration workflow

```bash
npx supabase migration new add_reading_progress
```
```bash
npx supabase db reset
```
```bash
npm run db:types
```

1. Create a new file, never edit an applied one.
2. Apply locally with `db reset`; run tests.
3. Regenerate types; update this doc.
4. Production: review, then `npx supabase db push` (asks for confirmation in `.claude/settings.json`).
5. Destructive changes (drop column, change vector dimension) use expand → migrate → contract across
   two or more migrations.

**Changing embedding model / dimension:** add `embedding_v2 vector(N)` + its HNSW index → backfill in
batches → switch `hybrid_search` → drop old column. Never mix models within one column.

## 8. Backup, export, deletion

- Supabase daily backups (plan-dependent); plus user-facing export (`GET /api/v1/export`) to JSON and Markdown.
- Permanent delete of an item cascades to chunks, notes, tags links, collection links and feedback;
  the service also deletes its Storage object.
- Deleting the account (auth user) cascades to everything via `on delete cascade`.

## 9. Validation status

Migrations 0001–0004 were applied to a Postgres + pgvector instance with Supabase `auth` stubs and
checked for: default-category seeding, URL duplicate rejection, hybrid / keyword-only / semantic-only
search, archived filtering, category delete behaviour, RLS isolation between two users, and
rejection of cross-user foreign keys. Migration 0005 (Storage) needs a real Supabase instance.
