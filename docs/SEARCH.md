# Search

Related: [PRD Module C](PRD.md#module-c-intelligent-search) · [DATABASE](DATABASE.md) · `supabase/migrations/*_search_functions.sql` · `eval/queries.json`

Goal: return the right saved resource for a natural-language query **even when the user does not
remember its title or wording**. Retrieval quality is measured, not assumed.

## 1. Pipeline overview

```
Indexing (per item)                         Query time
───────────────────                         ──────────
content_text + notes                        query text + filters
      │                                           │
      ▼                                           ├──▶ websearch_to_tsquery ─▶ keyword candidates (chunks)
  chunker  ──▶ chunks.content, heading_path       │
      │         chunks.tsv (generated)            └──▶ embed(query) ─▶ pgvector cosine ─▶ semantic candidates
      ▼                                                                     │
  embed(title + heading + chunk)                         collapse chunks → items, dense ranks
      │                                                                     │
      ▼                                                         Reciprocal Rank Fusion
  chunks.embedding (vector 1536)                                            │
                                                          (optional) rerank top 30
                                                                            │
                                                     items + best passage + explanation
```

## 2. Chunking

| Rule | Value (initial; tune with eval) |
|---|---|
| Target size | ~400 tokens (≈ 1 600 chars) |
| Max size | 800 tokens |
| Overlap | ~15 % (≈ 60 tokens), only when splitting inside a section |
| Short items (< 500 tokens) | one chunk |
| Split order | Markdown headings → paragraphs → sentences → hard cut |
| `heading_path` | breadcrumb of headings above the chunk |
| Code blocks | kept whole when ≤ max size |
| Notes | each note becomes an extra chunk (`heading_path = 'Note'`) |
| Posts (X, Reddit) | post text (+ top thread replies when available) as one or few chunks |
| GitHub repos | description + topics + README chunks |

**Embedding input ≠ display text.** Each chunk is embedded as:

```
Title: {item.title}
Source: {site_name or source_type}
Section: {heading_path}

{chunk.content}
```

This "contextual header" lets a mid-article chunk still match queries about the article's subject.
The stored `content` stays clean for snippets.

## 3. Embeddings

- Default: `text-embedding-3-small`, 1536 dims, cosine distance (`<=>`). Cheap and good enough to start.
- Behind `EmbeddingProvider` (ARCHITECTURE §6.3). Candidates to compare later with the eval set:
  Voyage models (query/document input types), larger OpenAI model, a local model (e.g. via
  Transformers.js / Ollama) for zero cost and privacy.
- Batch embedding calls (≤ 100 inputs), exponential backoff on 429/5xx, log tokens + cost to
  `external_api_calls`.
- `chunks.embedding_model` records the model; one model per column (see DATABASE §7 for switching).

## 4. Keyword retrieval

- `websearch_to_tsquery('english', q)`: supports `"exact phrase"`, `-exclude`, `or`. Default is AND of terms.
- Each chunk is matched **together with its item's** `search_tsv`, so terms may be split between the
  title and the passage (`(items.search_tsv || chunks.tsv) @@ query`).
- Ranking: `ts_rank_cd` with weights title **A** > description / heading **B** > author / site **C** > body **D**.
- Known limitation: stemming does not split compounds (`pgvector` ≠ `vector`), and AND semantics can
  miss long queries. Semantic retrieval covers both; if eval shows keyword misses matter, add an
  OR-fallback query or trigram title matching.

## 5. Semantic retrieval

- Query embedded with `kind = 'query'`; nearest chunks by cosine distance over the HNSW index.
- At personal scale (≤ ~100k chunks) filters are applied in the same query; Postgres may choose an
  exact scan for heavily filtered queries, which is fast and exact at this size.
- If filtered recall drops at larger scale: raise `hnsw.ef_search` (default 40) per transaction, or
  enable pgvector iterative index scans (`hnsw.iterative_scan = relaxed_order`, pgvector ≥ 0.8).

## 6. Hybrid fusion: Reciprocal Rank Fusion

Implemented in SQL as `public.hybrid_search(...)`:

1. Filter items (owner, archived, category, tags, source types, date range, read status).
2. Take top `candidate_count` (50) chunks from each retriever.
3. Collapse to **one row per item** (best chunk), assign dense item ranks per retriever.
4. Fuse:

```
score(item) = w_kw / (k + rank_kw) + w_sem / (k + rank_sem)     k = 60, w_kw = w_sem = 1.0
```

5. Return `item_id`, best `chunk_id` + content (semantic passage preferred), both ranks, similarity, score.

Why RRF: it uses ranks, not raw scores, so BM25-like `ts_rank` and cosine similarity need no
calibration; it is robust and has only one parameter. Tune `w_kw`, `w_sem`, `k` only with eval evidence.

Modes (`mode` in the API):
- `hybrid`: both (default).
- `keyword`: `query_embedding = null` (no embedding call, works if the embedding API is down).
- `semantic`: `query_text = ''`.

The service falls back to `keyword` automatically if the embedding call fails, and says so in the response.

## 7. Result presentation

- Item card: title, source icon, site, date, category, tags, read status.
- **Best passage**: the returned chunk; keyword hits highlighted with `ts_headline` (computed in the
  service for the top results only).
- **Explanation** (C8): `matched keywords: …` when `keyword_rank` is set; `similar passage
  (similarity 0.82)` when `semantic_rank` is set; both → "strong match".
- Weak results: if the top similarity < threshold (start ~0.30, calibrate) and no keyword hit, show
  "No strong matches" above the results instead of pretending.

## 8. Reranking (optional, after MVP)

Only if eval shows MRR gains worth the latency/cost: send the top 30 (query, passage) pairs to a
cross-encoder reranker (Cohere / Voyage rerank, or a local model), reorder, keep RRF score as
tie-breaker. Behind `RERANK_PROVIDER` (default `none`).

## 9. Evaluation

The MVP is done when **Recall@10 ≥ 0.90** and **MRR ≥ 0.70** on `eval/queries.json` over ≥ 100 saved
items, with p95 latency < 800 ms.

### 9.1 Building the eval set
- Save ≥ 100 real resources across all source types and categories.
- For each target resource write 1–3 queries **without looking at it**, the way you would actually
  remember it a month later. Mix query types:

| Type | Example | Tests |
|---|---|---|
| `exact` | "pgvector" | keyword path works |
| `paraphrase` | "postgres extension for storing embeddings" | semantic path |
| `vague_memory` | "that repo someone posted about vectors inside the database" | real-world recall |
| `concept` | "how to merge results from two different rankers" | concept → passage |
| `filtered` | "AI agents articles I saved this month" + filters | filters + ranking |
| `negative` | a topic you never saved | false-positive behaviour (expect "no strong matches") |

- Identify targets by `canonical_url` (stable across re-imports), or `title_contains` for notes.
- Grade relevance: `2` = the target, `1` = acceptable alternative.

### 9.2 Metrics
- **Recall@k** (k = 5, 10): share of queries whose target appears in the top k.
- **MRR**: mean of 1 / rank of the first relevant result.
- **nDCG@10**: uses graded relevance.
- Per-type breakdown (exact / paraphrase / vague / concept) and per mode (keyword / semantic / hybrid).
- **Negative queries**: share returning "no strong matches".

### 9.3 Running
`npm run eval` (script in `eval/run.ts`, Phase 2): signs in as the eval user, runs every query in all
three modes, writes `eval/results/{timestamp}.json` (git-ignored) and prints a table. Record the
summary line in the PR description for any search change (CLAUDE.md rule 7).

### 9.4 Experiment log
Keep a short table here as experiments are run:

| Date | Change | Mode | R@5 | R@10 | MRR | Notes |
|---|---|---|---|---|---|---|
| | baseline | hybrid | | | | |

## 10. Performance budget

| Step | Budget |
|---|---|
| Query embedding | ≤ 300 ms |
| `hybrid_search` SQL | ≤ 150 ms |
| Hydrate items + snippets | ≤ 100 ms |
| Total p95 | < 800 ms |

Cache query embeddings for identical recent queries (in-memory LRU) to make re-searches instant.
