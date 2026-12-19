# Roadmap

Related: [PRD](PRD.md) · [ARCHITECTURE](ARCHITECTURE.md) · [SEARCH](SEARCH.md)

Each phase has tasks (with PRD IDs), an **exit criterion** that must be met before moving on, and the
learning objectives it exercises. Work top to bottom; check boxes as you go. Time estimates assume
part-time work (~10 h/week) and are only for rough planning.

```
Phase 0  Setup ─▶ Phase 1  Foundation ─▶ Phase 2  Smart Search ─▶ ★ MVP
          ─▶ Phase 3  Prompts + Relationships ─▶ Phase 4  RAG ─▶ Phase 5  Autonomous research
```

---

## Phase 0: Setup (≈ 1 week)

Goal: an empty but deployable app with the database, auth and tooling in place.

- [ ] `npx create-next-app@latest` (TypeScript, App Router, Tailwind, ESLint, `src/`)
- [ ] Strict `tsconfig`; Prettier; path alias `@/`
- [ ] shadcn/ui init; base layout (sidebar: Inbox, Library, Search, Collections, Settings)
- [ ] Vitest + Playwright set up; `npm run test` passes with one sample test
- [ ] `src/lib/env.ts`: Zod-validated env matching `.env.example`
- [ ] Supabase CLI: `npx supabase init` (keep existing `supabase/migrations/`), `npx supabase start`
- [ ] Apply migrations 0001–0005 locally (`npx supabase db reset`); `npm run db:types`
- [ ] Supabase clients: browser, server (cookies, `@supabase/ssr`), admin (`server-only`)
- [ ] Error classes + API error mapper; pino logger
- [ ] GitHub Actions CI: lint, typecheck, test
- [ ] Create Supabase cloud project + Vercel project; deploy "hello" page; set env vars
- [ ] Configure `.mcp.json` (export `SUPABASE_PROJECT_REF`, `SUPABASE_ACCESS_TOKEN`)

**Exit:** CI green, app deployed, migrations applied to cloud, signup creates a profile with 11 categories.

Learning: project structure, TypeScript tooling, Postgres migrations, CI.

---

## Phase 1: Foundation (≈ 3 weeks)

Goal: capture and organize manually, reliably. No embeddings yet.

### Auth
- [ ] Sign up / log in / log out (email); protected `(app)` routes via middleware

### Capture
- [ ] URL normalization + canonical URL (`ingestion/normalize-url.ts`) with unit tests for X, Reddit, GitHub, UTM params (A4)
- [ ] `POST /items` for URL and manual text; duplicate detection → `409` (A1 A2 A6)
- [ ] Readability extractor (fetch + `@mozilla/readability`), SSRF guard, timeout (A3)
- [ ] GitHub extractor via REST API (repo metadata + README) (A7, cheap win)
- [ ] Pipeline runner with state machine + `after()`; `needs_manual` fallback (A5)
- [ ] `POST /items/{id}/content`, `POST /items/{id}/retry`
- [ ] Cron sweeper route + `vercel.json` cron (N3)

### Organize
- [ ] Categories CRUD (B1); Tags CRUD + autocomplete + merge (B2)
- [ ] Notes on items (B3); read/unread (B4); archive/restore/delete (B6)
- [ ] Collections CRUD + add/remove items (B8)

### UI
- [ ] Quick-save bar (paste URL or text, ⌘K)
- [ ] Inbox (pending / needs_manual / unread) (B7)
- [ ] Library with filters (category, tag, source, status, date) + cursor pagination
- [ ] Item detail: content, metadata, notes, tags, category, source link, processing status

### Quality
- [ ] Service + repository tests (Vitest against local Supabase)
- [ ] One Playwright flow: sign up → save URL → see it in library → add tag + note
- [ ] Start saving real resources daily (you need ≥ 100 for Phase 2 eval)

**Exit:** 50+ real items saved through the app, zero lost captures, every failure visible with a reason.

Learning: REST API design, validation, relational modelling, RLS, background processing basics, API integration.

---

## Phase 2: Smart Search (≈ 3–4 weeks) → ★ MVP

Goal: find anything with natural language.

### Indexing
- [ ] `EmbeddingProvider` + OpenAI implementation; cost logging to `external_api_calls` (N7)
- [ ] Chunker (structure-aware, contextual header) with unit tests (SEARCH §2)
- [ ] Pipeline: chunk → embed → `ready`; notes become chunks
- [ ] Backfill script: embed all Phase 1 items

### Retrieval
- [ ] Keyword search via `hybrid_search(q, null)` (C1)
- [ ] Semantic search via `hybrid_search('', embedding)` (C2)
- [ ] Hybrid search, RRF (C3); filters (C4)
- [ ] Snippets + highlighting with `ts_headline` (C5); explanations (C8)
- [ ] Keyword fallback when embeddings fail; weak-result notice
- [ ] Search page UI with filters and mode toggle (debug); search history (C6); 👍/👎 feedback (C7)

### Extraction breadth
- [ ] Review Monid docs → fill `extractors/monid.config.ts` (endpoints, inputs, cost) (PRD Q1)
- [ ] Monid extractor for X posts and Reddit posts with budget guard (A8)
- [ ] Document upload: signed upload, PDF/Markdown text extraction (A9)

### Evaluation
- [ ] ≥ 100 real items; write ≥ 50 queries in `eval/queries.json` (SEARCH §9)
- [ ] `eval/run.ts` + `npm run eval`: Recall@5/10, MRR, nDCG@10 per mode and query type
- [ ] Baseline recorded in SEARCH.md experiment log; tune chunk size / weights if below target

### Optional
- [ ] Browser extension MVP (Manifest V3, save current tab + selection) (A10)

**Exit (= MVP, PRD §7):** Recall@10 ≥ 0.90 and MRR ≥ 0.70 on the eval set; p95 search < 800 ms;
saving a URL becomes searchable in < 30 s p95.

Learning: embeddings, vector databases, similarity search, chunking, hybrid retrieval, evaluation.

---

## Phase 2.5: Hardening (≈ 1–2 weeks, as needed)

- [ ] Automatic tag / category suggestions (rule-based → embedding nearest-tag → LLM only if needed) (B9 B10)
- [ ] Export JSON / Markdown (N8); bookmark import (A11)
- [ ] Usage & cost page
- [ ] Reranker experiment (C10): keep only if eval MRR improves meaningfully
- [ ] Embedding model comparison on the eval set (PRD Q2)
- [ ] Decide on Inngest (ARCHITECTURE §5.3 triggers); ADR if adopted

---

## Phase 3: Prompt Library + Relationships (≈ 3–4 weeks)

- [ ] ADR: how prompts join the search index (DATABASE §6)
- [ ] Migrations: `prompts`, `prompt_versions`, `prompt_usage`, `prompt_items`, `prompt_tags`
- [ ] Prompt CRUD, immutable versions, diff view (D1 D3)
- [ ] Variables `{{name}}` parsing + fill-in form + copy (D2)
- [ ] Prompt search through the same hybrid search (D5); favourites, collections (D4)
- [ ] Examples, ratings, usage history, links to items (D6 D7 D8)
- [ ] Migration: `relationships`; manual typed links UI (E2)
- [ ] Related items panel (E1, `related_items` already exists)
- [ ] Suggested relationships with explanation (E3); simple graph view (E5)

**Exit:** prompts are used weekly from the app; related items judged useful on 10 spot checks.

Learning: versioned data modelling, templating, graph modelling in SQL (recursive CTEs).

---

## Phase 4: RAG (≈ 3 weeks)

Pre-condition: Phase 2 exit met and stable for a month of real use.

- [ ] LLM adapter interface (like embeddings); provider decision (PRD Q5)
- [ ] `POST /ask`: retrieve with `hybrid_search` → (rerank) → build context with chunk ids →
      generate with citations → stream (G1 G2 G3)
- [ ] Refuse / say "not in your library" when retrieval is weak (G4)
- [ ] Answer UI with clickable citations to items and passages
- [ ] Q&A eval set: 30 questions with expected source items; measure citation accuracy and
      faithfulness (G5)
- [ ] Cost + latency logging per answer

**Exit:** ≥ 90 % of answers cite at least one correct source; no uncited claims in spot checks.

Learning: RAG, context construction, prompt design, LLM orchestration, evaluation of generative systems.

---

## Phase 5: Autonomous Research (ongoing)

Pre-condition: capture, search and RAG reliable; costs understood.

- [ ] Move background work to Inngest (scheduled + fan-out functions)
- [ ] `feed_sources` (X accounts, subreddits, GitHub topics, RSS/blogs, arXiv categories) (F1)
- [ ] Hourly fetch → normalize → dedupe against library → score by similarity to saved items (F3)
- [ ] Daily digest + topic feed; save / dismiss actions feed back into ranking (F2 F6)
- [ ] Weekly knowledge review: resurfacing old items, review reminders (F4, B11)
- [ ] Goal-oriented research agent: given a goal, find gaps in the library and propose sources (F5)
- [ ] Hard monthly budget caps per provider

Learning: background jobs at scale, agentic workflows, recommendation and feedback loops.

---

## Decision checkpoints

| When | Decide | Record in |
|---|---|---|
| Phase 2 start | Monid endpoints and costs | ARCHITECTURE §6.2 |
| Phase 2 eval | Embedding model | ADR 002 |
| Phase 2.5 | Inngest yes/no; reranker yes/no | ADR |
| Phase 3 start | Prompt indexing model | ADR |
| Phase 4 start | LLM provider/model | ADR |
