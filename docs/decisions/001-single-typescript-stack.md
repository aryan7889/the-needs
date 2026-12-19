# ADR 001: Single TypeScript stack (Next.js full-stack + Supabase)

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-19 |
| **Deciders** | Project author |
| **Related** | [ARCHITECTURE](../ARCHITECTURE.md), [PRD §4 tech stack](../PRD.md) |

## Context

The app needs a web UI, a REST API (for the UI, a browser extension and eval scripts), an ingestion
pipeline that calls external extraction and embedding APIs, and hybrid search over Postgres +
pgvector. It is built by one person, part-time, primarily for personal use, and it is also a learning
project.

The main alternative to a single codebase is a split stack: a Next.js frontend plus a separate Python
backend (FastAPI) because the AI/ML ecosystem (LangChain, LlamaIndex, sentence-transformers, rerankers)
is strongest in Python.

What the system actually needs in Phases 1–4:
- HTTP calls to hosted extraction / embedding / LLM APIs: equally easy in TypeScript.
- Chunking, RRF fusion, prompt construction: simple code, no ML library required.
- Vector search: done **inside Postgres** (pgvector + SQL function), language-agnostic.
- No model training or local GPU inference.

## Decision

Use **one TypeScript codebase**:

- **Next.js (App Router)** for UI and API (route handlers under `/api/v1`), deployed on **Vercel**.
- A **service layer** in `src/server/` holding all business logic, separate from HTTP and UI, so it
  can move into a worker or separate service later without rewrites.
- **Supabase** for Postgres + pgvector + full-text search, Auth and Storage.
- Retrieval logic (hybrid search, RRF) lives in **SQL** (`hybrid_search`), callable from any language.
- External providers behind TypeScript interfaces (`Extractor`, `EmbeddingProvider`, later `LlmProvider`).
- Background work starts with `after()` + a cron sweeper; **Inngest** (TypeScript-native) when needed.

## Consequences

### Positive
- One language, one repo, one deploy, one set of types end to end (DB types generated from schema).
- Shared Zod schemas between API, UI forms and the extension.
- Fewer moving parts: no inter-service auth, no second deploy target, no network hop between API and logic.
- Free/low-cost hosting fits personal scale (Vercel + Supabase free tiers).
- Search is portable: because it is in SQL, a future Python service could call the same function.

### Negative / risks
- Python-only libraries (some rerankers, local embedding models, document parsers) are not directly
  available. Mitigation: hosted APIs, Transformers.js / ONNX in Node, or a small Python sidecar later.
- Serverless function time limits constrain long pipelines (big PDFs, bulk import, re-embedding).
  Mitigation: idempotent steps, cron sweeper, move to Inngest when hit.
- Fewer "batteries-included" RAG frameworks. Accepted: the learning goal favours building the
  retrieval pieces explicitly anyway.

## Alternatives considered

| Option | Why not (now) |
|---|---|
| Next.js + FastAPI (Python) backend | Two deploys and languages, duplicated types, more ops, no Phase 1–4 requirement needs Python |
| Next.js + LangChain.js / LlamaIndex.TS | Heavy abstractions over simple steps; hides the concepts this project should teach. May adopt pieces later |
| Dedicated vector DB (Pinecone, Qdrant, Weaviate) | Second datastore to sync; loses joins with metadata and RLS; pgvector is enough at personal scale |
| Separate Node backend (Express/Fastify/NestJS) | Extra service with no benefit over route handlers + service layer at this size |
| Firebase / non-Postgres backend | No pgvector, weaker relational modelling, no SQL full-text search |

## Revisit when

- A required capability exists only in Python and has no acceptable hosted/JS alternative
  (e.g. a specific local reranker or OCR pipeline). → Add a **Python sidecar worker** for that job
  only, communicating via the database / queue, not a full backend rewrite.
- Background processing needs exceed what Vercel functions + Inngest handle comfortably.
- Item count grows beyond ~1M chunks and pgvector latency misses the budget in SEARCH.md §10.
