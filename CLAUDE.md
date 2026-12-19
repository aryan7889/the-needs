# CLAUDE.md

Guidance for Claude Code (and any other AI coding agent) working in this repository.
Read this file first, then the doc for the area you are changing.

## What this project is

A **private personal knowledge management and memory system**: save links, posts, repos,
articles, prompts, notes, documents and images, organize them, and find them again with
keyword + semantic (hybrid) search, even when the user cannot remember the original wording.

> Capture once. Organize intelligently. Retrieve whenever needed.

Build a reliable retrieval system first. Add generative AI and autonomous features only
when they solve a demonstrated problem.

## Source of truth

| Topic | Doc |
|---|---|
| What we are building and why, requirements | `docs/PRD.md` |
| System design, folder layout, pipelines | `docs/ARCHITECTURE.md` |
| Tables, indexes, RLS, migration rules | `docs/DATABASE.md` |
| Chunking, embeddings, hybrid search, evaluation | `docs/SEARCH.md` |
| HTTP API contract | `docs/API.md` |
| Phases, milestones, what is in scope now | `docs/ROADMAP.md` |
| Architectural decisions | `docs/decisions/NNN-*.md` |
| Retrieval evaluation set | `eval/queries.json` |

If code and docs disagree, stop and ask, or fix the doc in the same change.

## Tech stack (see ADR 001)

- **One TypeScript codebase**: Next.js (App Router) + React + TypeScript (strict) + Tailwind CSS + shadcn/ui.
- Backend logic lives in Next.js route handlers / server actions that call **services** in `src/server/`.
- **Supabase**: Postgres + `pgvector` + Auth + Storage. Row Level Security on every table.
- Validation: **Zod** at every boundary (HTTP input, extractor output, env vars).
- Background work: DB-backed `processing_status` + Next.js `after()` + cron sweeper. Inngest only when ROADMAP says so.
- Tests: **Vitest** (unit/integration), **Playwright** (a few e2e flows).
- Package manager: **npm**.

## Commands (planned; create them in Phase 0)

```bash
npm run dev          # start Next.js locally
npm run build        # production build
npm run lint         # ESLint
npm run typecheck    # tsc --noEmit
npm run test         # Vitest
npm run test:e2e     # Playwright
npm run eval         # run eval/queries.json against the search API, print Recall@k / MRR
npm run db:types     # supabase gen types typescript --local > src/types/database.ts
npx supabase start   # local Supabase (Docker)
npx supabase migration new <name>
npx supabase db reset   # local only: re-apply all migrations
```

## Repository layout (target)

```
src/
  app/                  # Next.js routes (UI pages + app/api/v1/** route handlers)
  components/           # UI components (shadcn/ui in components/ui)
  server/
    services/           # business logic: items, tags, collections, search ...
    repositories/       # all SQL / Supabase queries live here, nowhere else
    ingestion/          # pipeline: normalize -> extract -> chunk -> embed
    extractors/         # one adapter per provider (monid, readability, github, manual)
    embeddings/         # EmbeddingProvider interface + implementations
    search/             # hybrid search, query parsing, result shaping
  lib/                  # env, supabase clients, logger, errors, utils
  types/                # generated DB types + domain types
supabase/migrations/    # SQL migrations (append-only)
eval/                   # retrieval evaluation set + runner
docs/                   # product + technical docs, ADRs
```

## Rules

1. **Scope discipline.** Only build what the current ROADMAP phase lists. No RAG, feeds or
   agents until their phase. If something seems needed early, propose an ADR instead.
2. **Never couple to a provider's response shape.** Extractors (Monid, etc.) return a
   provider-specific payload that is immediately normalized to `ExtractedContent`
   (see ARCHITECTURE.md). Raw payloads may be kept in `items.metadata.raw` only.
3. **Manual fallback is mandatory.** Any extraction failure must leave the item saved with
   `processing_status = 'needs_manual'` and the original URL, never lost.
4. **Security.** Every table has RLS enabled with `user_id = auth.uid()` policies. The
   service-role key is used only in server code for background jobs, never sent to the client,
   and every service-role query filters by `user_id` explicitly. Never log secrets or full content.
5. **Migrations are append-only.** Never edit a migration that has been applied anywhere;
   add a new one. Regenerate types (`npm run db:types`) after schema changes.
   Update `docs/DATABASE.md` in the same change.
6. **SQL lives in `src/server/repositories/`.** Route handlers stay thin: parse with Zod, call a
   service, map the result to the API shape in `docs/API.md`.
7. **Search changes need evidence.** Any change to chunking, embedding model, ranking weights or
   the `hybrid_search` function must be run against `eval/queries.json` and the before/after
   metrics noted in the PR description.
8. **Track external cost.** Every paid external call (extraction, embeddings, LLM) writes a row to
   `external_api_calls`.
9. **Keep it typed.** `strict: true`, no `any` unless justified in a comment. Use generated DB types.
10. **Record decisions.** Non-obvious architectural choices get an ADR in `docs/decisions/`
    (copy the format of 001).

## Definition of done

- `npm run lint`, `npm run typecheck`, `npm run test` pass.
- New behaviour has tests (services and repositories at minimum).
- Docs touched by the change are updated (API.md for routes, DATABASE.md for schema, SEARCH.md for retrieval).
- For search work: eval metrics reported, no regression in Recall@10.

## Style

- Small, pure functions in services; side effects at the edges.
- Errors: throw typed `AppError` subclasses in services; route handlers map them to the error
  envelope in API.md.
- Names: `camelCase` in TS, `snake_case` in SQL. Dates are `timestamptz`, ISO 8601 in JSON.
- Commit messages: imperative mood, scoped (`search: add RRF weights to hybrid_search`).
