# API

Related: [ARCHITECTURE](ARCHITECTURE.md) · [DATABASE](DATABASE.md) · [SEARCH](SEARCH.md)

REST API served by Next.js route handlers under **`/api/v1`**. Used by the web UI (server
components may call services directly), the browser extension, and the eval runner.

## 1. Conventions

| Topic | Rule |
|---|---|
| Base path | `/api/v1` |
| Format | JSON, `Content-Type: application/json`, UTF-8 |
| Naming | `camelCase` JSON fields; DB `snake_case` is mapped in the service layer |
| IDs | UUID strings |
| Dates | ISO 8601 with timezone (`2026-12-19T10:00:00Z`) |
| Auth | Supabase session cookie (web) **or** `Authorization: Bearer <access_token>` (extension, scripts) |
| Validation | Zod schema per route; failures return `400 validation_error` with field details |
| Pagination | cursor-based: `?limit=20&cursor=<opaque>`; response has `nextCursor` (null at end) |
| Idempotency | `POST /items` is naturally idempotent per URL (duplicate → existing item) |
| Rate limits | per user: save 60/min, search 120/min; `429 rate_limited` with `Retry-After` |
| Versioning | breaking changes → `/api/v2`; additive changes are allowed in v1 |

### Error envelope

```json
{
  "error": {
    "code": "duplicate",
    "message": "This URL is already in your library.",
    "details": { "existingItemId": "5b0e…" }
  }
}
```

| HTTP | code | When |
|---|---|---|
| 400 | `validation_error` | Bad input (`details.fields`) |
| 401 | `unauthorized` | No / invalid session |
| 404 | `not_found` | Missing or not owned (never reveal which) |
| 409 | `duplicate` | Same canonical URL already saved |
| 409 | `invalid_state` | e.g. manual content submitted for an item that is `ready` |
| 422 | `extraction_failed` | Only on synchronous extraction endpoints (none in v1) |
| 429 | `rate_limited` | Too many requests |
| 502 | `upstream_error` | Embedding / extraction provider failed during a request |
| 500 | `internal_error` | Unexpected |

## 2. Resource shapes

### Item (list view)
```json
{
  "id": "uuid",
  "sourceType": "article",
  "sourceUrl": "https://example.com/post?utm_source=x",
  "canonicalUrl": "https://example.com/post",
  "title": "Hybrid search in Postgres",
  "description": "…",
  "author": "Jane Doe",
  "siteName": "example.com",
  "publishedAt": "2026-11-02T00:00:00Z",
  "category": { "id": "uuid", "name": "Web Development", "slug": "web-development" },
  "tags": [{ "id": "uuid", "name": "pgvector", "slug": "pgvector", "source": "manual" }],
  "status": "inbox",
  "isRead": false,
  "processingStatus": "ready",
  "processingError": null,
  "createdAt": "…",
  "updatedAt": "…"
}
```

### Item (detail) adds
```json
{
  "contentText": "full text…",
  "metadata": { "github": { "stars": 15000 } },
  "notes": [{ "id": "uuid", "body": "…", "quote": null, "createdAt": "…" }],
  "collections": [{ "id": "uuid", "name": "Thesis" }],
  "storageUrl": "signed URL (documents/images, 10 min)"
}
```

## 3. Endpoints

### Items

| Method | Path | Purpose | PRD |
|---|---|---|---|
| POST | `/items` | Save a URL, text, note or uploaded file | A1 A2 A9 |
| GET | `/items` | List with filters | B |
| GET | `/items/{id}` | Detail | |
| PATCH | `/items/{id}` | Update title, category, status, isRead, description | B1 B4 B6 |
| DELETE | `/items/{id}` | Permanent delete (cascades, removes file) | N10 |
| POST | `/items/{id}/content` | Submit manual content after failed extraction | A5 |
| POST | `/items/{id}/retry` | Re-run the pipeline | N3 |
| PUT | `/items/{id}/tags` | Replace the item's tags | B2 |
| GET | `/items/{id}/related` | Related items (`related_items` fn) | E1 |

**POST `/items`**: one of `url`, `text`, `storagePath`.
```json
// save a URL
{ "url": "https://github.com/pgvector/pgvector", "categoryId": null, "tagIds": [], "note": "for search phase" }
// save manual text / idea
{ "text": "Idea: weekly review ritual…", "title": "Weekly review idea", "sourceType": "note" }
// after uploading to Storage via /uploads/sign
{ "storagePath": "<user>/<item>/paper.pdf", "title": "Paper" }
```
Responses:
- `202 Accepted` → `{ "item": Item }` with `processingStatus: "pending"` (URL / file) or
  `"embedding"` (text). Poll `GET /items/{id}` or use Supabase Realtime on the row.
- `409 duplicate` → `details.existingItemId`.

**GET `/items`** query params:
`status` (`inbox|active|archived`, default excludes archived), `categoryId`, `tagId` (repeatable),
`sourceType` (repeatable), `isRead`, `processingStatus`, `collectionId`, `from`, `to`,
`sort` (`createdAt|publishedAt|title`, default `-createdAt`), `limit` (≤ 100), `cursor`.
→ `{ "items": Item[], "nextCursor": "…" | null }`

**POST `/items/{id}/content`** (item must be `needs_manual` or `failed`)
```json
{ "title": "optional override", "contentText": "pasted article text…" }
```
→ `202` with item in `embedding`.

**PUT `/items/{id}/tags`**
```json
{ "tagIds": ["uuid"], "newTags": ["hybrid search"] }
```
New tag names are created (slugified) in the same transaction. → `{ "tags": Tag[] }`

### Categories, tags, collections, notes

| Method | Path | Body / notes |
|---|---|---|
| GET | `/categories` | with `itemCount` |
| POST | `/categories` | `{ name, description? }` |
| PATCH | `/categories/{id}` | `{ name?, description?, position? }` |
| DELETE | `/categories/{id}` | items become uncategorized |
| GET | `/tags?q=` | autocomplete (trigram), with `itemCount` |
| POST | `/tags` | `{ name, color? }` |
| PATCH | `/tags/{id}` | rename / recolor |
| POST | `/tags/{id}/merge` | `{ intoTagId }` |
| DELETE | `/tags/{id}` | |
| GET / POST | `/collections` | `{ name, description? }` |
| PATCH / DELETE | `/collections/{id}` | |
| POST | `/collections/{id}/items` | `{ itemIds: [] }` |
| DELETE | `/collections/{id}/items/{itemId}` | |
| POST | `/items/{id}/notes` | `{ body, quote? }` → re-chunks item notes |
| PATCH / DELETE | `/notes/{id}` | |

### Search

**POST `/search`**
```json
{
  "q": "postgres extension for storing embeddings",
  "mode": "hybrid",
  "filters": {
    "categoryIds": [], "tagIds": [], "sourceTypes": ["github_repo"],
    "from": null, "to": null, "isRead": null, "includeArchived": false
  },
  "limit": 20
}
```
→ `200`
```json
{
  "searchId": "uuid",
  "mode": "hybrid",
  "fallback": null,
  "weakResults": false,
  "latencyMs": 212,
  "results": [
    {
      "item": { "...Item (list view)": "" },
      "score": 0.0328,
      "keywordRank": 1,
      "semanticRank": 1,
      "similarity": 0.81,
      "passage": { "chunkId": "uuid", "text": "pgvector supports HNSW…", "highlighted": "…<mark>postgres</mark>…" },
      "explanation": ["matched keywords: postgres", "similar passage (0.81)"]
    }
  ]
}
```
`fallback: "keyword"` when the embedding provider failed and keyword-only results were returned.

| Method | Path | Purpose | PRD |
|---|---|---|---|
| POST | `/search/{searchId}/feedback` | `{ itemId, rating: 1 \| -1, position }` | C7 |
| GET | `/search/history?limit=` | recent searches | C6 |

### Uploads

**POST `/uploads/sign`** `{ filename, mimeType, sizeBytes }` → `{ itemId, storagePath, signedUploadUrl, token }`.
The client uploads directly to Supabase Storage, then calls `POST /items` with `storagePath`.
Limits: 20 MB; PDF, text, Markdown, PNG, JPEG, WebP, GIF.

### Export

**GET `/export?format=json|markdown`** → file download.
JSON: all items (with content, tags, notes, collections), categories, tags, collections.
Markdown: zip with one `.md` per item (YAML front matter: source URL, dates, tags, category).

### Usage

**GET `/usage?month=2026-12`** → items by processing status, external calls and cost per provider.

### Cron (internal)

**POST `/cron/sweep`**, header `Authorization: Bearer ${CRON_SECRET}`.
Re-queues stuck items and retries `failed` ones (max 3 attempts). Not callable by users.

## 4. Browser extension contract (Phase 2)

1. User logs in through the web app; extension stores the Supabase session (refreshes tokens).
2. Click → `POST /api/v1/items` with `{ url, note?, selectionText? }` and bearer token.
   `selectionText` is stored as a note with `quote`.
3. Show "Saved" / "Already saved (open)" from the `202` / `409` response.

## 5. Planned (later phases)

- Phase 3: `/prompts`, `/prompts/{id}/versions`, `/prompts/{id}/render` (fill variables),
  `/relationships`.
- Phase 4: `POST /ask` `{ question, filters }` → `{ answer, citations: [{ itemId, chunkId, quote }] }`,
  streamed via SSE.
- Phase 5: `/feed`, `/feed/sources`, `/digests`.
