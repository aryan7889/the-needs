# Architecture

Related: [PRD](PRD.md) · [DATABASE](DATABASE.md) · [SEARCH](SEARCH.md) · [API](API.md) · [ADR 001](decisions/001-single-typescript-stack.md)

## 1. Overview

One Next.js application (TypeScript) serves the UI and the API. Business logic lives in a service
layer under `src/server/`. Supabase provides Postgres (with `pgvector` and full-text search), Auth and
Storage. External providers (extraction, embeddings, later LLMs) sit behind small interfaces so they
can be swapped without touching the schema or the services.

```
                      ┌────────────────────────────────────────────┐
  Browser  ─────────▶ │ Next.js (Vercel)                           │
  Extension ───────▶  │                                            │
                      │  app/ (pages, server components)           │
                      │  app/api/v1/** (route handlers, Zod)       │
                      │        │                                   │
                      │        ▼                                   │
                      │  server/services   (business logic)        │
                      │        │        \                          │
                      │        ▼         ▼                         │
                      │  repositories   ingestion pipeline ──┐     │
                      │  (all SQL)      search               │     │
                      └────────┬─────────────────────────────┼─────┘
                               │                             │
              ┌────────────────▼──────────┐     ┌────────────▼──────────────┐
              │ Supabase                  │     │ External providers        │
              │  Postgres + pgvector + FTS│     │  Extractors: Monid,       │
              │  Auth (JWT, RLS)          │     │   GitHub API, Readability │
              │  Storage (uploads bucket) │     │  Embeddings: OpenAI/Voyage│
              └───────────────────────────┘     │  (Phase 4) LLM            │
                                                └───────────────────────────┘
```

## 2. Layers and responsibilities

| Layer | Location | Does | Does not |
|---|---|---|---|
| UI | `src/app/(app)/**`, `src/components` | Render, forms, optimistic updates | Talk to providers, write SQL |
| Route handlers | `src/app/api/v1/**/route.ts` | Auth check, Zod parse, call service, map errors | Contain business rules |
| Services | `src/server/services` | Business rules, orchestration, transactions | Know about HTTP |
| Repositories | `src/server/repositories` | Typed SQL / Supabase queries | Contain business rules |
| Ingestion | `src/server/ingestion` | Pipeline steps and state machine | Depend on a specific provider |
| Adapters | `src/server/extractors`, `src/server/embeddings` | Call one provider, normalize output | Leak provider types upward |
| Lib | `src/lib` | env (Zod), Supabase clients, logger, errors | Hold state |

## 3. Folder layout (target)

```
src/
├── app/
│   ├── (auth)/login, signup
│   ├── (app)/
│   │   ├── inbox/            # newly saved / needs attention
│   │   ├── library/          # all items, filters
│   │   ├── items/[id]/       # detail: content, notes, tags, related
│   │   ├── search/           # search page
│   │   ├── collections/
│   │   └── settings/         # categories, tags, export, usage & cost
│   └── api/v1/
│       ├── items/  categories/  tags/  collections/  notes/
│       ├── search/  uploads/  export/
│       └── cron/   # sweeper, protected by CRON_SECRET
├── components/ (ui/ = shadcn)
├── server/
│   ├── services/       items.ts, tags.ts, collections.ts, notes.ts, search.ts, export.ts
│   ├── repositories/   items.repo.ts, chunks.repo.ts, tags.repo.ts, ...
│   ├── ingestion/      pipeline.ts, normalize-url.ts, chunker.ts, dedupe.ts
│   ├── extractors/     types.ts, registry.ts, monid.ts, github.ts, readability.ts, manual.ts
│   ├── embeddings/     types.ts, openai.ts, voyage.ts
│   └── search/         hybrid.ts, query.ts, snippets.ts
├── lib/                env.ts, supabase/{server,browser,admin}.ts, logger.ts, errors.ts
└── types/              database.ts (generated), domain.ts
```

## 4. Authentication and authorization

- Supabase Auth (email + password or magic link; OAuth later). Sessions via `@supabase/ssr` cookies.
- The **user-scoped Supabase client** (anon key + user JWT) is the default in route handlers, so
  **RLS enforces ownership** even if a service forgets a filter.
- The **admin client** (service-role key) is used only by background pipeline steps and cron. Every
  admin query filters by `user_id` explicitly. The admin client module is `server-only`.
- Browser extension authenticates with a bearer access token obtained through the normal login flow.

## 5. Ingestion pipeline

### 5.1 State machine (`items.processing_status`)

```
           save (URL)                         save (manual text / note)
               │                                        │
               ▼                                        │
           pending ──▶ extracting ──┬─▶ embedding ◀─────┘
               ▲                    │        │
               │ retry              │        ├─▶ ready
               │                    │        └─▶ failed (embedding error, retryable)
               │                    └─▶ needs_manual (extraction failed; user pastes content)
               └──────────── user submits manual content ─┘ (goes to embedding)
```

- `pending`: row inserted, nothing done yet.
- `extracting`: an extractor is running (with `processing_started_at` for stuck detection).
- `embedding`: content stored; chunking + embedding in progress.
- `ready`: searchable.
- `needs_manual`: extraction failed or content too thin; the reason is in `processing_error`.
- `failed`: unexpected error after extraction (e.g. embedding API down); retryable.

### 5.2 Steps

1. **Normalize** (`normalize-url.ts`): trim, lower-case host, strip tracking params (`utm_*`,
   `fbclid`, `ref`, `s`, `t` for X), drop fragments, resolve `x.com`/`twitter.com`, `old.reddit.com`
   variants, normalize GitHub repo URLs to `https://github.com/{owner}/{repo}`. Result: `canonical_url`.
2. **Dedupe** (`dedupe.ts`): unique index on `(user_id, canonical_url)` and lookup on
   `(user_id, content_hash)`. Duplicate → return existing item with `409 duplicate` + its id.
3. **Insert** item (`pending`), respond to client immediately.
4. **Extract** (in `after()` callback): pick extractor by `source_type` / host from the registry,
   run with timeout, validate the result with Zod, normalize to `ExtractedContent`, store.
5. **Classify** (P1): suggest category and tags (rule-based first; LLM later if needed).
6. **Chunk** (`chunker.ts`): structure-aware chunks (see SEARCH.md).
7. **Embed**: batch chunk texts to the embedding provider, write vectors, mark `ready`.
8. **Log cost**: one `external_api_calls` row per provider call.

Each step is **idempotent**: re-running a step for an item replaces its outputs (e.g. chunks are
deleted and re-inserted in one transaction).

### 5.3 Background execution strategy

| Stage | Mechanism | Why |
|---|---|---|
| Phase 1–2 | `after()` from `next/server` runs the pipeline after the response; a Vercel Cron route `/api/v1/cron/sweep` every 10 min re-queues items stuck in `pending`/`extracting`/`embedding` for > 10 min and retries `failed` (max 3 attempts, `processing_attempts`) | Zero extra infra, enough for personal volume |
| When needed | **Inngest** functions with step-level retries, concurrency limits and scheduling | Trigger: pipelines exceed function time limits, need fan-out (bulk import, re-embedding), or Phase 5 scheduled discovery |

The pipeline is written as plain async step functions so moving to Inngest means wrapping each
step in `step.run()`, not rewriting it.

## 6. Provider adapters

### 6.1 Extractors

```ts
// src/server/extractors/types.ts
export type SourceType =
  | 'url' | 'article' | 'x_post' | 'reddit_post' | 'github_repo'
  | 'manual_text' | 'note' | 'document' | 'image';

export interface ExtractedContent {
  title: string | null;
  description: string | null;
  author: string | null;
  siteName: string | null;
  publishedAt: string | null;      // ISO 8601
  contentText: string;             // main readable text, plain or light markdown
  language: string | null;
  sourceType: SourceType;          // refined type, e.g. 'url' -> 'article'
  metadata: Record<string, unknown>; // e.g. { stars, repoLanguage, subreddit, score }
}

export interface ExtractionCost { provider: string; units: number; estimatedUsd: number }

export interface Extractor {
  name: string;                                   // 'monid' | 'github' | 'readability' | ...
  canHandle(url: URL, sourceType: SourceType): boolean;
  extract(url: URL, opts: { signal: AbortSignal }):
    Promise<{ content: ExtractedContent; cost?: ExtractionCost; raw?: unknown }>;
}
```

- `registry.ts` orders extractors by `EXTRACTOR_ORDER` and specificity: GitHub API for GitHub URLs,
  Monid for X / Reddit / sites that need it, Readability (`@mozilla/readability` + `linkedom`) as a
  free fallback for ordinary articles.
- A result with `contentText` shorter than a threshold (e.g. 200 chars for articles) counts as a
  failure → try next extractor → finally `needs_manual`.
- `raw` may be stored under `items.metadata.raw` (trimmed) for debugging; **nothing reads it**.

### 6.2 Monid integration

Monid is the external **data acquisition and API discovery layer**. Workflow:

1. Discover suitable endpoints for a source (X post, Reddit post, article ...).
2. Inspect each endpoint's input requirements and pricing.
3. Execute extraction / search.
4. Receive structured data.
5. Normalize into `ExtractedContent` inside `extractors/monid.ts`.
6. Save content, source and cost.

Rules:
- Discovery (steps 1–2) is done **at development time** and recorded in a config map
  (`extractors/monid.config.ts`: source → endpoint id, input mapping, expected cost). Runtime does not
  rediscover on every save.
- Enforce `MONID_MAX_COST_PER_CALL_USD`; refuse and fall back if an endpoint is more expensive.
- Never reference Monid field names outside `extractors/monid*.ts`.
- If Monid is unavailable, the app still works: Readability + manual entry.

> Fill in endpoint specifics after reviewing Monid's API documentation (PRD open question Q1).

### 6.3 Embeddings

```ts
export interface EmbeddingProvider {
  model: string;           // e.g. 'text-embedding-3-small'
  dimensions: number;      // must match the vector column (1536)
  embed(texts: string[], kind: 'document' | 'query'): Promise<{ vectors: number[][]; tokens: number }>;
}
```
`kind` exists because some providers (e.g. Voyage) embed queries and documents differently.
Batch up to the provider's limit; retry with exponential backoff on 429/5xx.

## 7. Search request flow

```
POST /api/v1/search { q, filters, mode }
  → services/search.ts
      → embeddings.embed([q], 'query')            (skipped for mode=keyword)
      → repositories: rpc('hybrid_search', {...})  (one SQL round trip, RLS applies)
      → load item cards for returned ids
      → build snippets / highlights (ts_headline for keyword hits, chunk text for semantic)
      → insert search_history row (async)
  ← results [{ item, score, matchedChunk, explanation }]
```
Details and tuning in [SEARCH.md](SEARCH.md).

## 8. Storage

- Private bucket `uploads`; object path `{user_id}/{item_id}/{filename}`. Storage policies restrict
  access to the owner's folder.
- Upload flow: client asks for a signed upload URL → uploads directly → calls `POST /items` with
  `storage_path` → pipeline extracts text (PDF text / Markdown; OCR for images is P2).

## 9. Error handling

- Services throw `AppError` subclasses: `ValidationError`, `NotFoundError`, `DuplicateError`,
  `ExternalServiceError`, `BudgetExceededError`.
- Route handlers map them to the error envelope in [API.md](API.md).
- Pipeline errors never propagate to the user request; they are written to `processing_error`.

## 10. Observability and cost

- Structured JSON logs (`pino`) with `requestId`, `userId`, `itemId`; never log content or secrets.
- `search_history.latency_ms` for search performance; `external_api_calls` for cost and provider latency.
- Settings page shows: items by status, failed extractions, monthly cost per provider.

## 11. Security checklist

- RLS on every table, policies `user_id = (select auth.uid())`. Composite foreign keys
  `(x_id, user_id)` prevent linking to another user's rows (see DATABASE.md).
- Zod validation on every input; URL fetches only `http(s)`, block private IP ranges (SSRF) in the
  Readability fetcher.
- Rate limit save and search endpoints per user.
- `server-only` import guard on admin client and provider adapters.
- CSP headers; no `dangerouslySetInnerHTML` of extracted content (render as text / sanitized markdown).

## 12. Deployment

- **Vercel**: app + cron (`vercel.json` cron → `/api/v1/cron/sweep`). Preview deployments use a
  separate Supabase project or branch.
- **Supabase**: migrations applied via `npx supabase db push` from CI or manually after review.
- Environments: local (Supabase CLI + Docker), preview, production. Env vars per environment in Vercel.

## 13. Future architecture (not now)

- Phase 3: `prompts`, `prompt_versions`, `relationships` tables; related-items via vector similarity.
- Phase 4: RAG service (`server/rag/`) reusing `hybrid_search` for retrieval; LLM adapter interface
  like embeddings; answers stored with citations.
- Phase 5: Inngest scheduled functions for source monitoring; `feed_sources`, `feed_entries` tables.
