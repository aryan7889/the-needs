# Product Requirements Document
## Personal Knowledge Management & Memory System

| | |
|---|---|
| **Status** | Planning |
| **Initial target** | Private, single-user personal application (multi-user safe by design) |
| **Core objective** | Capture, organize, connect and retrieve useful knowledge |
| **Owner** | Project author |
| **Related** | [ARCHITECTURE](ARCHITECTURE.md) · [DATABASE](DATABASE.md) · [SEARCH](SEARCH.md) · [API](API.md) · [ROADMAP](ROADMAP.md) |

> **Product principle:** Capture once. Organize intelligently. Retrieve whenever needed.
>
> **Architectural principle:** Build a reliable knowledge retrieval system first. Add generative AI
> and autonomous capabilities only when they solve a demonstrated problem.

---

## 1. Problem

Useful information is discovered everywhere (X, Reddit, GitHub, blogs, papers, AI chats, one's own
thinking) and saved nowhere consistent. Later, the user remembers *the idea* but not the title,
author, platform or wording, so it is effectively lost.

## 2. Goals and non-goals

### Goals
1. Saving anything takes seconds and never fails silently.
2. Saved content is organized with little manual effort (categories, tags, collections, notes).
3. A natural-language query finds the right resource without remembering its wording.
4. All data is private, exportable and traceable to its original source.
5. The project is a practical learning environment for backend, retrieval and AI engineering.

### Non-goals (for now)
- Social or sharing features, public profiles.
- Team / multi-tenant workspaces.
- A dedicated graph database (relationships live in Postgres).
- Generative answers (RAG) before retrieval is measured and reliable.
- Autonomous discovery before manual capture and search are reliable.
- Native mobile apps.

## 3. Users and use cases

**Primary user:** a developer / student / researcher who reads a lot of technical and
strategic material and wants a personal memory for it.

Representative scenarios:
- "I saw a repo on X last month that does hybrid search in Postgres. What was it?"
- "Find that Reddit thread where someone compared embedding models for code."
- "Show me everything I saved about AI agents this quarter that I haven't read."
- "I wrote a prompt for reviewing PRs in TypeScript; give me the latest version."
- "What else did I save that is related to this article?"

## 4. Modules

Each requirement has an ID used in the ROADMAP and in commits. Priority: **P0** = MVP,
**P1** = needed soon after MVP, **P2** = later.

### Module A: Capture and Ingestion
Purpose: make it easy to save information.

| ID | Requirement | Priority |
|---|---|---|
| A1 | Save a URL (any web page) | P0 |
| A2 | Manually paste / type content (text, idea, note) | P0 |
| A3 | Extract title, main content, author, source (site), publication date from supported URLs | P0 |
| A4 | Preserve the original source URL for every item, always | P0 |
| A5 | Failed extraction falls back to manual content entry; the item is never lost | P0 |
| A6 | Duplicate detection (same canonical URL or identical content) | P0 |
| A7 | Specialized handling for GitHub repositories (name, description, README, stars, language) | P1 |
| A8 | Specialized handling for X posts and Reddit posts (author, text, thread context) | P1 |
| A9 | Upload documents (PDF, Markdown, text) and images | P1 |
| A10 | Browser extension for one-click saving (URL + optional selection + note) | P1 |
| A11 | Import existing bookmarks (browser HTML export) | P2 |

**Acceptance (P0):** saving a URL returns immediately with the item in `pending`; within ~30 s it
becomes `ready` (searchable) or `needs_manual` with an explanation and a form to paste content.
Saving the same URL twice shows the existing item instead of creating a duplicate.

### Module B: Knowledge Organization
Purpose: convert saved information into an organized library.

| ID | Requirement | Priority |
|---|---|---|
| B1 | Main categories (one per item, default set provided, user-editable) | P0 |
| B2 | Custom tags (many per item), create / rename / merge / delete | P0 |
| B3 | Personal notes attached to an item | P0 |
| B4 | Read / unread status | P0 |
| B5 | Processing status visible per item | P0 |
| B6 | Archive and unarchive; permanent delete | P0 |
| B7 | Knowledge inbox: newly saved, unprocessed items | P0 |
| B8 | User-created collections (many-to-many) | P1 |
| B9 | Automatic tag and category suggestions (accept / reject) | P1 |
| B10 | Content-type classification (article, repo, post, paper, video, prompt, note) | P1 |
| B11 | Reading progress, review reminders | P2 |

Default categories: Artificial Intelligence, Machine Learning, AI Agents, Software Engineering,
DSA, Web Development, Startups, SaaS, Geopolitics, Research, Other.

Organization model:
- **Categories** = broad subjects (exactly one per item, nullable).
- **Tags** = specific concepts (many per item).
- **Collections** = user-defined groups, e.g. per project (many-to-many).
- **Relationships** = typed connections between items (Module E).

### Module C: Intelligent Search
Purpose: retrieve saved information even when the user cannot remember its original wording.

| ID | Requirement | Priority |
|---|---|---|
| C1 | Keyword search (Postgres full-text) | P0 |
| C2 | Semantic search (embeddings + pgvector) | P0 |
| C3 | Hybrid search combining both (Reciprocal Rank Fusion) | P0 |
| C4 | Filters: category, tags, source type, date range, read status, archived | P0 |
| C5 | Result shows the matched passage (snippet / highlighting) | P0 |
| C6 | Search history | P1 |
| C7 | Relevance feedback (thumbs up / down per result) | P1 |
| C8 | Result explanations ("matched keywords X", "semantically similar passage") | P1 |
| C9 | Saved searches | P2 |
| C10 | Reranking with a cross-encoder, if evaluation shows benefit | P2 |

Pipeline: embed query → semantic candidates → keyword candidates → fuse → apply filters →
(optional rerank) → return original resources with best passage. Details in [SEARCH.md](SEARCH.md).

**Acceptance (P0):** on the evaluation set in `eval/queries.json` (≥ 50 queries over ≥ 100 saved
items), hybrid search reaches **Recall@10 ≥ 0.90** and **MRR ≥ 0.70**, and p95 latency < 800 ms.

### Module D: Prompt Library (Phase 3)
Purpose: store and reuse valuable prompts.

| ID | Requirement | Priority |
|---|---|---|
| D1 | Save prompts manually, with title, description and use case | P1 |
| D2 | Reusable variables (`{{repository}}`, `{{language}}`, `{{task}}`, `{{context}}`, `{{output_format}}`) and a fill-in form | P1 |
| D3 | Prompt versions (immutable history, one current version) | P1 |
| D4 | Categorize, tag, favourite, collect prompts | P1 |
| D5 | Semantic prompt search (same hybrid search) | P1 |
| D6 | Example inputs / outputs per version | P2 |
| D7 | Effectiveness rating and usage history | P2 |
| D8 | Link prompts to reference items | P2 |

### Module E: Knowledge Relationships (Phase 3)
Purpose: discover connections between saved information.

| ID | Requirement | Priority |
|---|---|---|
| E1 | "Related items" for any item (embedding similarity) | P1 |
| E2 | Manual typed relationships: similar to, explains, implements, references, contradicts, extends, used by | P1 |
| E3 | Relationship explanations (why two items are related) | P2 |
| E4 | Topic clustering | P2 |
| E5 | Knowledge graph visualization and navigation | P2 |

Relationships are stored in PostgreSQL (`relationships` table). No graph database.

### Module F: Personal Research Feed (Phase 5)
Purpose: proactively discover useful information. Implemented only after capture and search are reliable.

| ID | Requirement | Priority |
|---|---|---|
| F1 | Monitor selected sources (X accounts, subreddits, GitHub topics, blogs, research sites) | P2 |
| F2 | Daily digest and topic-specific feed | P2 |
| F3 | Recommendations based on saved items, with duplicate detection against the library | P2 |
| F4 | Weekly knowledge review | P2 |
| F5 | Goal-oriented research and knowledge-gap identification | P2 |
| F6 | Feedback-driven ranking | P2 |

### Module G: Question Answering / RAG (Phase 4)
| ID | Requirement | Priority |
|---|---|---|
| G1 | Ask a question in natural language | P2 |
| G2 | Answer generated only from retrieved saved content | P2 |
| G3 | Every claim cites the original saved item(s) | P2 |
| G4 | "I don't know / not in your library" when retrieval is weak | P2 |
| G5 | Answer quality evaluation set | P2 |

## 5. Additional features (backlog)

Knowledge inbox (B7), personal annotations, source-quality indicators, export to Markdown and JSON,
import bookmarks, saved searches, reading progress, review reminders, project collections,
source citations, privacy controls.

## 6. Non-functional requirements

| ID | Requirement |
|---|---|
| N1 | **Private by default:** Row Level Security on every table; no public endpoints expose user data |
| N2 | **Secrets:** API keys only in server env vars; service-role key never reaches the browser |
| N3 | **Reliability:** background processing is idempotent and retryable; stuck jobs are swept |
| N4 | **Duplicate prevention** at the database level (unique constraints), not only in UI |
| N5 | **Extraction failure handling:** every failure is recorded with a reason; manual fallback offered |
| N6 | **Search performance:** p95 < 800 ms at 10k items; latency logged per search |
| N7 | **Cost tracking:** every paid external call logged with provider, units and estimated cost |
| N8 | **Data export:** full export to JSON and Markdown at any time |
| N9 | **Traceability:** every item, chunk and answer links back to its original source |
| N10 | **User control:** archive, restore and permanent delete (cascades to chunks, files, embeddings) |
| N11 | **Accessibility:** keyboard-navigable UI, WCAG AA contrast |

## 7. MVP definition

The first working release contains **only**:

1. Save a URL.
2. Manually save text.
3. Extract content from supported URLs (generic articles; GitHub if cheap).
4. Store title, content and source.
5. Create categories and tags.
6. Add personal notes.
7. Generate embeddings.
8. Search by keywords.
9. Search semantically.
10. Combine both search methods (hybrid).

Plus the minimum needed to make it usable: auth, library list with filters, item detail page,
archive/delete, duplicate detection, manual fallback.

**MVP success criterion:** a user can save 100 different resources, return later, enter a
natural-language query, and retrieve the correct saved resource without remembering its title or
original wording. Measured by `eval/queries.json` (Recall@10 ≥ 0.90).

## 8. Success metrics

| Metric | Target |
|---|---|
| Recall@10 on eval set | ≥ 0.90 (MVP) |
| MRR on eval set | ≥ 0.70 (MVP) |
| Capture success (ready without manual help) for article URLs | ≥ 85 % |
| Time from save to searchable | p95 < 30 s |
| Search latency | p95 < 800 ms |
| Lost captures | 0 |
| Monthly external API cost (personal use) | tracked; target < $5 |

## 9. Learning objectives

Backend architecture · database design · REST APIs · API integrations · embeddings · vector
databases · similarity search · hybrid retrieval · chunking · reranking · RAG · LLM orchestration ·
background jobs · agentic workflows. ROADMAP maps each phase to the objectives it exercises.

## 10. Open questions

| # | Question | Decide by |
|---|---|---|
| Q1 | Which Monid endpoints cover X, Reddit and generic articles, and at what cost per call? | Phase 2 start |
| Q2 | Embedding model: `text-embedding-3-small` vs Voyage vs local model; decide with eval data | Phase 2 eval |
| Q3 | Is a reranker worth the latency/cost at personal scale? | After MVP eval |
| Q4 | Browser extension: Manifest V3 extension vs bookmarklet first? | Phase 2 end |
| Q5 | LLM provider and model for RAG | Phase 4 start |
