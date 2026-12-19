# Knowledge App

A private personal knowledge management and memory system.

Save anything useful you find (links, X and Reddit posts, GitHub repositories, articles, prompts,
your own notes, documents, images), keep it organized, and **find it again with natural-language
search even when you no longer remember its title or wording**.

> **Capture once. Organize intelligently. Retrieve whenever needed.**

**Status:** Planning. No application code yet. The docs below define what will be built and in what order.

---

## Why

Useful information is scattered across bookmarks, chats, tabs and screenshots. A week later you
remember *the idea* but not *where it was*. This app is built to solve that one problem
reliably before anything else.

**MVP success criterion:** save 100 different resources, come back later, type a natural-language
query, and get the right resource back, without remembering its title or original wording.
This is measured with `eval/queries.json` (target Recall@10 ≥ 0.90).

## Documentation

| Doc | What it covers |
|---|---|
| [docs/PRD.md](docs/PRD.md) | Product requirements, modules, user stories, MVP scope |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | System design, folder layout, ingestion pipeline, provider adapters |
| [docs/DATABASE.md](docs/DATABASE.md) | Schema, relationships, indexes, Row Level Security, migration rules |
| [docs/SEARCH.md](docs/SEARCH.md) | Chunking, embeddings, keyword + semantic + hybrid search, evaluation |
| [docs/API.md](docs/API.md) | REST API contract (`/api/v1`) |
| [docs/ROADMAP.md](docs/ROADMAP.md) | Phases 0–5 with tasks and exit criteria |
| [docs/decisions/](docs/decisions/) | Architecture Decision Records (ADRs) |
| [CLAUDE.md](CLAUDE.md) | Working rules for AI coding agents in this repo |

## Tech stack

| Layer | Choice |
|---|---|
| Frontend | Next.js (App Router), React, TypeScript, Tailwind CSS, shadcn/ui |
| Backend | Next.js route handlers + service layer (single TypeScript codebase, see [ADR 001](docs/decisions/001-single-typescript-stack.md)) |
| Database | Supabase Postgres + `pgvector` + full-text search |
| Auth / Storage | Supabase Auth, Supabase Storage |
| Extraction | Monid API (behind an adapter), Readability fallback, GitHub API, manual entry |
| Embeddings | Hosted embedding model (default `text-embedding-3-small`, 1536 dims) behind an interface |
| Background jobs | DB status + Next.js `after()` + cron sweeper → Inngest when needed |
| Deployment | Vercel + Supabase |

## Repository layout

```
.
├── CLAUDE.md                 # rules for AI agents
├── README.md
├── .env.example              # every env var the app needs
├── .mcp.json                 # MCP servers for Claude Code (Supabase, read-only)
├── .claude/
│   ├── settings.json         # Claude Code permissions for this project
│   ├── skills/               # project skills (added later)
│   └── agents/               # project subagents (added later)
├── docs/                     # PRD, architecture, database, search, API, roadmap, ADRs
├── supabase/migrations/      # SQL migrations (MVP schema, RLS, hybrid search, storage)
└── eval/queries.json         # retrieval evaluation set
```

## Getting started (once Phase 0 is done)

Prerequisites: Node.js 20+, Docker (for local Supabase), a Supabase project, an embedding API key.

```bash
cp .env.example .env.local
```

```bash
npm install
```

```bash
npx supabase start
```

```bash
npx supabase db reset
```

```bash
npm run db:types
```

```bash
npm run dev
```

Then open http://localhost:3000, sign up, and save your first URL.

## Development workflow

1. Pick the next unchecked task in [docs/ROADMAP.md](docs/ROADMAP.md).
2. Read the relevant doc (DATABASE / SEARCH / API / ARCHITECTURE).
3. Schema change → `npx supabase migration new <name>`, never edit applied migrations.
4. Write the service + tests, then the route handler, then the UI.
5. Search change → run `npm run eval` and compare against the last recorded metrics.
6. Update docs in the same commit; add an ADR for any architectural decision.

## Principles

- Private by default: Row Level Security on every table, one user's data never leaves their rows.
- Never lose a capture: extraction failure falls back to manual entry, the source URL is always kept.
- Provider independence: external APIs are adapters; the schema never mirrors a vendor response.
- Retrieval before generation: RAG comes only after search is measured and good.
- Learn by building: each phase maps to concrete backend / retrieval / AI skills (see ROADMAP).
