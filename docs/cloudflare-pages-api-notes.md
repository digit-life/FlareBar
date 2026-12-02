# Cloudflare Pages API notes

Field notes from probing the Cloudflare REST API in October 2026 while designing FlareBar.
Code comments cite this document as **"Phase 0 §N"** — the section numbers below are stable; do not renumber them.

> The probes were run once with a developer credential against a throwaway project. FlareBar itself only ever
> uses a Cloudflare API token that the user creates and pastes into the app; it never reads wrangler's OAuth
> token or config files. Every identifier in the examples below is a placeholder.

## 1. Account IDs and credentials

- `GET /accounts` is the only source of account IDs. It returns an array with one element per account the
  token can see, so `account_id` is a first-class key everywhere in the data model.
- A wrangler OAuth token cannot stand in for an API token: `POST /user/tokens` returns `9109 Unauthorized`
  and `GET /user/tokens/verify` returns `1000 Invalid API Token`.

```json
{"result":[{"id":"<32-hex account id>","name":"<account name>","type":"standard"}],"success":true}
```

## 2. PATH in GUI processes

An app launched from Finder does not inherit the login shell's `PATH` (Homebrew's `/opt/homebrew/bin` is
missing), so a GUI process cannot find `wrangler` by name. FlareBar does not shell out to wrangler.

## 3. Rate limits

- 1200 requests per 300 seconds. Response headers expose the budget:
  `ratelimit: "default";r=<remaining>;t=<seconds>` and `ratelimit-policy: "default";q=1200;w=300`.
- A serial burst of 30 requests did not trigger HTTP 429.
- `per_page` is capped at **10** for `pages/projects` and **25** for `deployments`; larger values fail with
  `8000024 Invalid list options`. Paginate with `page` / `per_page` and read `result_info.total_pages`.
  Never assume a single page.
- Polling budget: one poll round costs one request per page of projects (10 per page) for every account, plus one
  for the open project's deployments. 20 projects with the panel open is roughly 14 requests per minute, about 1.2%
  of the quota — but 120 projects at the 5-second tier would be about 65%, and 200 projects would exceed it. The
  limit is per user and shared with the dashboard, wrangler and CI, so FlareBar caps its own share at 25%: the poll
  interval is never shorter than `requests per round ÷ (4 req/s × 0.25)` seconds, and after an HTTP 429 the next
  round waits for `Retry-After` (60 seconds if the header is missing, at most 300).

## 4. Projects and deployments: Git-connected vs Direct Upload

`deployment_trigger.type` is the discriminator.

| | Git-connected project | Direct Upload project |
|---|---|---|
| `source` | `{type:"github", config:{owner, repo_name, production_branch, …}}` | `null` |
| `deployment_trigger.type` | `github:push` | `ad_hoc` |
| `env=production` | pushes to `production_branch` | uploads whose branch equals `production_branch` |
| `env=preview` | real per-branch builds | uploads to any other branch; a brand-new project has none |
| `stages[]` | queued → initialize → clone_repo → build → deploy all run | same five stage names, but `clone_repo` and `build` stay `idle` |
| `aliases` | may be `null`; use `url` as the primary link | same |

Pagination: `?per_page=5&page=1` returns `result_info {page, per_page, count, total_count, total_pages}`.

## 5. Direct Upload

Direct Upload is "get a JWT → upload assets → submit a manifest". Files are not posted to the deployments endpoint.

### 5.1 Request sequence

```
# 1) Upload JWT (GET — POST returns 1001 method_not_allowed)
GET  /accounts/{account_id}/pages/projects/{project}/upload-token        → {result:{jwt}}

# 2) Optional: which hashes are missing (server-side hash cache)
POST /pages/assets/check-missing   Bearer=JWT   {"hashes":[…]}           → array of missing hashes

# 3) Upload assets as a JSON array (base64), not multipart
POST /pages/assets/upload          Bearer=JWT
[{"key":"<hash>","value":"<base64>","metadata":{"contentType":"text/html"},"base64":true}]
                                                                         → {"result":{"successful_key_count":1,"unsuccessful_keys":[]}}

# 4) Mark ownership; a failure here is a warning, not fatal
POST /pages/assets/upsert-hashes   Bearer=JWT   {"hashes":[…]}

# 5) Submit the deployment: multipart, manifest keys must start with "/"
POST /accounts/{account_id}/pages/projects/{project}/deployments   (API token)
  -F 'manifest={"/index.html":"<hash>"};type=application/json'
  -F 'branch=main'  -F 'commit_message=…'  [-F commit_hash  -F commit_dirty]
```

FlareBar retries step 3 (`/pages/assets/upload`) up to five attempts with a 1 s / 2 s / 4 s / 8 s backoff and
fetches a fresh upload JWT when the endpoint answers 401 or error code `8000013`, mirroring wrangler
(`MAX_UPLOAD_ATTEMPTS`, `ApiErrorCodes.UNAUTHORIZED`). Buckets are keyed by hash, so re-sending one is idempotent.

### 5.2 Asset hash

`hash = blake3(base64(file) + extension).hex().slice(0, 32)`, where `extension` has no leading dot.
It is not SHA-256: a SHA-256 key passes `check-missing` and `upload`, but the deployed site then answers
HTTP 500, because the server validates keys lazily on first request. The algorithm must match wrangler's.

### 5.3 Branch → environment

| `branch` | environment |
|---|---|
| equal to the project's `production_branch` | **production** |
| anything else | **preview** |

`production_branch` is fixed when the project is created (`{"name", "production_branch"}`). Uploading to a
non-production branch is therefore enough to get a preview deployment; no second API call is needed.

### 5.4 Limits

| Item | Observed value |
|---|---|
| Single file | 25 MiB (26,214,400 bytes succeeds; 27,262,976 bytes returns an HTTP 500 HTML page) |
| Manifest entries | 20,000 (20,001 entries → `Deployments can only contain up to 20,000 files`) |
| Upload buckets | 40 MiB or 2,000 files per bucket, 3 concurrent (wrangler's constants; no separate server limit seen) |
| Asset key length | 512 characters (wrangler rejects longer keys client-side) |
| Zip archives | not unpacked by the server — the zip is served back byte-for-byte, so it must be extracted client-side |
| `functions/` | files under `functions/` in the manifest are served as plain static files; the functions do **not** run. wrangler compiles them into a separate `_worker.bundle` form field. FlareBar rejects sites with a root `functions/` directory |
| SPA fallback | any unknown path returns `200` with `index.html`, so a 404 is not a usable error signal |

### 5.5 Uploading to Git-connected projects

- A Git-connected project **accepts** an ad-hoc Direct Upload: the upload token is issued, the deployment is
  created as `preview`, and the project's production deployment is untouched. Every project can therefore be
  a drop target.
- A Direct Upload project cannot be connected to Git later: `PATCH source` fails with
  `8000069 You cannot update the source object in a Direct Uploads project.`

### 5.6 Deployment URL availability

The TLS certificate for a new project is issued asynchronously (about two minutes). A handshake failure right
after the first deployment is not a request-shape problem. Both the per-deployment URL
(`<short id>.<project>.pages.dev`) and the project apex answer `200` afterwards.

## 6. Rollback

`POST /accounts/{account_id}/pages/projects/{project}/deployments/{deployment_id}/rollback`

- Only past **production** deployments are eligible. A preview deployment is rejected with
  `8000040 You cannot rollback to a preview deployment.`
- A rollback does not create a deployment: `canonical_deployment` simply points at the target, and the
  deployment list is unchanged.
- Wrong shapes: omitting the `projects/{project}` segment returns 404; `…/pages/projects/{project}/rollback` returns 405.

## 7. Build logs

`GET /accounts/{account_id}/pages/projects/{project}/deployments/{deployment_id}/history/logs`

```json
{"result":{"total":10,"includes_container_logs":true,"data":[{"ts":"2026-01-21T08:14:08Z","line":"Cloning repository..."}]}}
```

- Git builds return hundreds of lines; a Direct Upload returns a single success line.
- `…/deployments/{id}/{anything}` is a catch-all route that returns the deployment object with `200`.
  Check the response keys, not the status, to tell a real endpoint from the catch-all.
  `/history/logs` is the only suffix that returns the log shape.
- Runtime logs: `POST …/deployments/{id}/tails` exists, but a static site answers
  `8000098 … cannot tail a static site` (Functions only).

## 8. Retry

`POST /accounts/{account_id}/pages/projects/{project}/deployments/{deployment_id}/retry`

- Retrying a failed **Git build** creates a **new** deployment for the same commit; the failed one stays as it is.
- A Direct Upload deployment cannot be retried: `8000055 You cannot retry a Direct Upload deployment.`
- FlareBar therefore offers Retry only on failed deployments whose trigger type is not `ad_hoc`.
