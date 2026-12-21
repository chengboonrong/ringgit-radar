# Pi self-host: measurements from this repo

Question: could the Go backend (API and nightly collector) run on the Raspberry Pi 3 Model B (aarch64, 905 MB RAM), and is a Rust port worth it? This note holds only numbers measured or counted in this repo on 2026-12-21. Hosting options (Postgres, Supabase pieces, containers) are in `pi-self-host.md`.

**Verdict: the Go binaries already fit; a Rust port is not worth it.** The API idles at about 13 MB RSS and the stripped arm64 binaries are 8 to 11 MB. A Rust port would save roughly 10 to 15 MB per process, about 1 to 2 percent of the Pi's RAM, for one to three weeks of work. The slow nightly sweep is not a CPU problem: it is a fixed 1 second pacing gap per Nintendo request plus about 23,000 sequential database round trips to Supabase in Singapore. Moving Postgres onto the Pi, or batching those statements, would shorten it; a faster language would not.

## 1. Binary sizes (linux/arm64)

Built from `backend/` with `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w"`, Go 1.27.3. All three are static, stripped ELF aarch64. `go.mod` and `go.sum` were not changed.

| Binary | Package | Size | What it is |
|---|---|---|---|
| `api` | `./cmd/api` | 10,682,528 B (10.2 MiB) | the read-only API, and the web app when `WEB_DIR` is set (`backend/cmd/api/main.go:1`) |
| `collector` | `./cmd/collector` | 10,551,456 B (10.1 MiB) | one sweep, then exit (`backend/cmd/collector/main.go:1`) |
| `site` | `./cmd/site` | 8,716,448 B (8.3 MiB) | build-time tool that writes the landing pages (`backend/cmd/site/main.go:1`); not needed on a server |

The collector build is exactly the same size as the one already in `backend/deploy/pi/collector-linux-arm64` (10,551,456 B), which `backend/deploy/pi/install.sh:6` builds the same way.

The serverless entry (`backend/serverless/handler.go`, wrapped by `backend/api/index.go:12`) is a library package for Vercel with no `main`, so it has no binary of its own. On a Pi, `cmd/api` serves the same router (`backend/serverless/handler.go:1`).

Disk is not a concern: all three binaries together are about 28.6 MiB.

## 2. API memory (RSS)

Run natively on the Mac (darwin/arm64 build, same flags) against the local `eshop_radar` Postgres (7,827 products), `RATE_LIMIT_PER_MIN=0`. The pool is lazy (`pgxpool.New` at `backend/cmd/api/main.go:52` makes no connection until the first query), so the idle number is before any database work. The load step is 24 requests, 8 in parallel, over `/v1/games?sort=discount`, `/v1/highlights`, `/v1/games?q=mario`, `/v1/ranking`, `/v1/genres` and `/v1/status/prices`; all answered 200. RSS is `ps -o rss`.

| Setting | Idle | After the 24 requests | 5 s later |
|---|---|---|---|
| default (`GOGC=100`, no limit) | 12,752 KB | 19,984 KB | 19,984 KB |
| `GOMEMLIMIT=8MiB` | 12,512 KB | 18,672 KB | 18,672 KB |
| `GOGC=50` | 12,640 KB | 19,120 KB | 19,120 KB |

Even a very tight limit (8 MiB, below the measured RSS) only cut the peak by about 1.3 MB. Most of the roughly 12.5 MB is not heap: it is the runtime, mapped binary pages and stacks, which no GC setting removes. That 12.5 MB floor is what a Rust port competes with.

An earlier sequential run (one `/healthz`, then two more requests) read 12,944 KB idle, 14,624 KB after `/healthz` and 20,848 KB after.

Caveats:

- These are darwin numbers. Linux arm64 RSS for a Go binary is usually in the same range, but it was not measured on the Pi (no SSH in this task).
- The Mac was heavily loaded during the test (load average above 700 from other work), so response times were 0.15 to 42 s and say nothing about query cost. Memory does not depend on that.
- JSON responses are small (`/v1/games` page 10.7 KB, `/v1/highlights` 5.5 KB), so the heap stays small. Under heavier traffic, RSS grows with concurrent requests; `GOMEMLIMIT` is the knob for that (section 4).

## 3. Why a sweep can run past 30 minutes

The Pi's systemd unit notes "a sweep takes about 5 to 10 minutes, but a throttled Pi (under-voltage) once needed over 30" (`backend/deploy/pi/ringgit-collector.service:13`), and the timeout was raised to 60 minutes (`:15`).

What the collector does, all on one goroutine:

- **No concurrency.** The client paces with a plain timestamp and "is for one goroutine only" (`backend/internal/nintendo/client.go:31`). The sweep calls it in a straight loop (`backend/internal/collector/sweep.go:73`, `:118`).
- **Fixed pacing.** At least 1 s between requests (`backend/internal/nintendo/client.go:50`, enforced by `pace` at `:220-228`). Retries only on network errors, 429 and 5xx, 3 attempts, backoff from 1 s doubling with jitter, or the server's `Retry-After` (`:153-185`). Any other 4xx stops the sweep (`:214-215`).
- **HTTP timeout** 30 s per request (`backend/internal/nintendo/client.go:48`).
- **Request count.** Catalogue pages of 400 rows (`client.go:24`) and price requests of 50 ids (`client.go:25`). The last local run (`collection_runs`, 2026-11-01) saw 7,827 products and 15 skipped rows, so 7,842 rows: 20 catalogue pages and 157 price requests, 177 requests in all. The pacing alone is therefore at least 176 s, about 3 minutes, whatever the hardware.
- **Database writes, one statement at a time.** Each catalogue page is one transaction with one `UpsertProduct` per product (`sweep.go:85-96`). Each price batch is one transaction with `InsertHistoryIfChanged` then `UpsertPrice` for each priced entry (`sweep.go:146-190`, statements at `:171` and `:178`). Nothing is batched or pipelined. pgx's default mode caches prepared statements, so each statement is one round trip after the first. For the last run that is 7,827 product upserts, 2 × 7,355 price statements and a `BEGIN` and `COMMIT` for each of the 177 transactions: about 22,900 round trips, made strictly in sequence.
- **Where the database is.** On the Pi, `DATABASE_URL` points at the Supabase session pooler in `ap-southeast-1` (Singapore) (`backend/deploy/pi/env.example:2-4`).

Arithmetic, not a measurement of the Pi:

| Round-trip time to the pooler | Database time (22,900 × RTT) | Plus 3 min pacing |
|---|---|---|
| 10 ms | 3.8 min | about 7 min |
| 20 ms | 7.6 min | about 11 min |
| 40 ms | 15.3 min | about 18 min |
| 80 ms | 30.5 min | about 34 min |

The 5 to 10 minutes in the unit file match a 10 to 20 ms round trip. Going past 30 minutes needs a round trip near 80 ms, or retries and backoff on the Nintendo side.

The CPU work is small: decoding about 20 catalogue pages and 157 small price responses (the stored `raw` JSON for all products is 17 MB in the local database) and building 22,900 small queries. By estimate (not measured on the Pi), even a Cortex-A53 throttled to 600 MHz handles that in seconds to a minute, not tens of minutes. For comparison, the same sweep against Postgres on the same Mac (round trips well under 1 ms) took 4 min 17 s, of which about 3 min is the pacing floor.

**Conclusion: the sweep is network-bound, not CPU-bound and not DB-CPU-bound.** About 3 minutes is the deliberate rate limit, and the rest is round-trip latency to Supabase times 22,900 sequential statements. An under-voltage Pi 3B most plausibly lost the time on the network side (its Ethernet sits on the USB bus, and an unstable link means retries and longer round trips), but this repo holds no timing from the Pi runs to prove it; see "Not measured".

What would shorten it, without a new language:

- Postgres on the Pi itself. Round trips become local (well under 1 ms), so the database share drops from minutes to seconds and the sweep approaches the 3 minute pacing floor, like the 4 min 17 s Mac run.
- Or keep Supabase and send each page and each price batch as one `pgx.Batch` (pipelined), cutting about 22,900 round trips to a few hundred. This is a code change and is not made here.

## 4. Sizing a Rust port

### Code to port

Counted from `backend/`, excluding the `.cache`, `.omc` and `deploy` folders. "Code" is non-blank, non-comment lines.

| Package | Hand-written lines (code) | Tests | Generated (sqlc) |
|---|---|---|---|
| `internal/api` | 960 (817) | 1,411 | |
| `site` | 291 (238) | 419 | |
| `internal/collector` | 243 (220) | 435 | |
| `internal/nintendo` | 242 (207) | 287 | |
| `cmd/api` | 93 (77) | 39 | |
| `internal/testdb` | 75 (65) | | |
| `cmd/collector` | 56 (47) | | |
| `internal/pricing` | 55 (48) | 37 | |
| `serverless` | 54 (45) | | |
| `cmd/site` | 34 (28) | | |
| `api` (Vercel shim) | 12 (6) | 39 | |
| `internal/db` | | | 875 |
| **Total** | **2,115 (1,798)** | **2,667** | **875** |

SQL that stays as is: 14 sqlc queries (9 in `backend/db/queries/catalog.sql`, 5 in `backend/db/queries/collector.sql`, 183 lines) and 4 migrations (`backend/db/migrations/`, 505 lines with the queries).

Embedded assets: only the `site` package embeds files (`//go:embed templates text static root`, `backend/site/site.go:17`): two `html/template` files (162 lines), three text JSON files and 536 KB of fonts and images. That is the build-time landing page tool, not a server, so a Pi port would not need it. The API serves the Flutter web build from disk via `WEB_DIR`, not from embedded files (`backend/internal/api/serve.go:129-137`).

### Dependencies and Rust equivalents

`backend/go.mod` has three direct dependencies. `golang.org/x/text` is listed but no package in the module imports it (`go mod why` reports "main module does not need package golang.org/x/text").

| Go | Used for | Rust equivalent |
|---|---|---|
| `github.com/go-chi/chi/v5` | API router (`backend/internal/api/server.go:16`) | `axum` (on `tokio` and `hyper`) |
| `github.com/jackc/pgx/v5`, `pgxpool`, `pgtype` | Postgres driver, pool, typed nulls (API, collector, sqlc output) | `tokio-postgres` with `deadpool-postgres`, or `sqlx` |
| sqlc (generated `internal/db`, 875 lines) | typed query functions | `sqlx` `query!`/`query_as!` macros checked against the schema, or hand-written structs over `tokio-postgres`; sqlc has no official Rust generator (only community plugins), so in practice Rust means leaving sqlc |
| `net/http` client | Nintendo requests | `reqwest` with `rustls` |
| `encoding/json`, `json.RawMessage` | decoding, keeping the raw row | `serde_json` with `Box<RawValue>` |
| `log/slog` | logs | `tracing` |
| `html/template`, `embed` | landing pages (build time) | `askama` or `minijinja`, `include_bytes!` or `rust-embed` |

### Effort

About 1,800 lines of hand-written Go plus 2,700 lines of tests that run against a real Postgres (`backend/internal/testdb/testdb.go`). The API part (`internal/api`, 817 code lines) carries the rate limiter, the password gate, proxy trust and the filter parsing, which all need to behave identically. A realistic estimate for one developer is 1 to 2 weeks for the API and collector with tests at parity, and up to 3 weeks with the site tool, plus a period running both side by side. This is a judgement from the line counts, not a measured figure.

### Memory: what a port would save

- Measured Go API: about 13 MB idle, about 20 MB after a small burst (section 2).
- A small Rust `axum` plus `tokio-postgres` service typically idles at a few MB. That was not measured here, so treat it as an expectation, not a number.
- So the saving is about 10 to 15 MB per long-running process. The collector is a oneshot that exits after each sweep (`Type=oneshot`, `backend/deploy/pi/ringgit-collector.service:7`), so its memory is only in use for minutes a night.
- On a 905 MB Pi that is about 1 to 2 percent of RAM. Postgres itself (default `shared_buffers` is 128 MB) and any container runtime dwarf it.

Go already has a cheaper knob. `GOMEMLIMIT` (or `runtime/debug.SetMemoryLimit`) "sets a maximum on the total amount of memory that the Go runtime can use", counted as `Sys - HeapReleased`, and "all Go programs recognize" it (Go GC guide, <https://go.dev/doc/gc-guide>, section "Memory limit"). It is a soft limit: the guide warns that a limit set too low makes the program thrash in constant GC cycles, and the runtime caps GC CPU at about 50 percent to soften that. It suits the Pi, where "the execution environment of your Go program is entirely within your control" (same guide, "Suggested uses"). Setting, say, `GOMEMLIMIT=32MiB` in the systemd unit bounds the API's heap growth under heavier load without a rewrite. At this project's response sizes it changes little today (section 2: 8 MiB took the peak from 20.0 to 18.7 MB), which is also why the Rust saving is small: the Go floor is the runtime, not garbage.

## Not measured

- Pi-side numbers: RSS of the linux/arm64 binaries on the Pi, Pi round-trip time to the Supabase pooler, CPU time of a sweep on the Pi. The task forbade SSH.
- How long the real Pi sweeps took. Supabase's `collection_runs` table records `started_at` and `finished_at` for each run, but reading it needs the production `DATABASE_URL`, which was not used. A query over that table would confirm or refute the round-trip explanation in section 3.
- Collector RSS. Running a sweep would call Nintendo and write the database, so it was not run. It holds about 7,800 ids and one 400-row page at a time (`sweep.go:70-71`, `:73-106`), so it should stay in the same tens-of-MB range as the API.
- Rust RSS. No Rust build was made.
