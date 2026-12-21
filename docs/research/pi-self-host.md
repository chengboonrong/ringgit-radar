# Moving Ringgit Radar off Supabase (and maybe Vercel) onto the home Raspberry Pi 3B

Studied 2026-12-21. Question: can Postgres, the API and the site leave Supabase Free and Vercel Hobby and run on the Pi 3 Model B (aarch64, 905 MB RAM, about 757 MB free at idle, SD card root, `get_throttled` = `0x50005`)? Would a Rust port of the Go backend be needed to make it fit?
Labels: **OBSERVED** (source URL or `file:line`), **MEASURED** (run locally on the Mac for this note), **INFERRED**, **UNKNOWN**.

## Answer

- **Yes, it fits, without Supabase and without Rust.** The app only needs plain Postgres plus two small Go binaries. Self-hosted Supabase does not fit: it asks for 4 GB RAM minimum.
- **Recommended:** Postgres 17 + `cmd/api` + `cloudflared` on the Pi, all under systemd with no containers. Keep Vercel Hobby only as the static site and CDN, with `/v1/*` rewritten to the Pi through a Cloudflare Tunnel. Fix the power supply first.
- **Rust port: not worth it.** The Go processes take tens of MB. The sweep's time goes into deliberate 1 s pacing and about 22,000 sequential DB round trips to a remote database. Rust changes neither.
- **Colima: no** on a Pi, since on Linux it runs a QEMU VM. **Kiri:** a 7-week-old Rust Docker-compatible runtime that runs straight on the host kernel on Linux arm64. It is plausible, but not needed and not tested on Raspberry Pi OS.

## 1. The real workload (from the repo)

- OBSERVED: the release is static site + one Go function on Vercel (`sin1`), Postgres on Supabase Free (Singapore), and the sweep and backup on the Pi (README.md:31). The app never uses the Supabase SDK: everything goes through `DATABASE_URL` with pgx (backend/cmd/api/main.go:52, backend/cmd/collector/main.go:29-30).
- OBSERVED: Vercel serves `public/` as static files (38 MB in total, MEASURED `du -sh backend/public`): the landing pages at `/`, `/zh/` and `/ms/`, and the Flutter app at `/app/`. Only `/v1/*` and `/healthz` go to `api/index.go` (backend/vercel.json:5-15, README.md:45).
- OBSERVED: the API is read-only GET endpoints: `/v1/games`, `/v1/games/{nsuid}`, `/v1/highlights`, `/v1/ranking`, `/v1/genres` with `s-maxage=600, stale-while-revalidate=1800`, and `/v1/status/prices` with `s-maxage=60` (backend/internal/api/server.go:41-50). So a CDN in front absorbs most traffic, and the origin sees roughly one miss per URL every 10 minutes (INFERRED).
- OBSERVED: `cmd/api` can already run as one long-lived server. It has a fail-closed exposure check, a rate limit (600/min default) and a `TRUST_PROXY=cloudflare` mode that reads `Cf-Connecting-Ip` (backend/cmd/api/main.go:1-4,36-46; backend/internal/api/limit.go:85,93-98).
- OBSERVED: data size. Run 1 recorded 7,827 products, 7,355 prices and 788 live sales (PRODUCT.md:47). MEASURED on the Mac's local copy (run 1 only): database 31 MB in total; `products` 20 MB, of which 13 MB is TOAST (the `raw` JSONB); `prices` 1.1 MB; `price_history` 0.9 MB. Supabase Free allows 500 MB and Neon Free 1 GB (section 3), so size is no problem on any option for years. Growth is only `price_history` rows on price changes (INFERRED).
- OBSERVED: what a sweep does. Catalogue pages of 400 rows and price batches of 50 ids (backend/internal/nintendo/client.go:24-25), with a 1 s minimum gap between requests (client.go:43-51). Then one `UpsertProduct` per product (backend/internal/collector/sweep.go:87-94), and one `InsertHistoryIfChanged` plus one `UpsertPrice` per priced entry (sweep.go:171-183). Everything runs sequentially on one goroutine (client.go:31).
  - INFERRED: about 21 catalogue pages + 157 price requests = about 180 requests, so at least 3 minutes is spent in pacing alone, by design. And about 7,800 + 2 × 7,355 ≈ 22,500 sequential SQL round trips. Against a remote pooler, each round trip pays home-to-Singapore latency. Against a local socket they cost almost nothing.
  - OBSERVED: a sweep "takes about 4 to 5 minutes" (README.md:31). The README does not say where it was measured. INFERRED: probably on the Mac against local Postgres, which ran the interim sweeps (README.md:21, 47). If so, 4 to 5 minutes is roughly the 3-minute pacing floor plus fetch time, with almost no DB cost. On the Pi against Supabase it is "about 5 to 10 minutes, but a throttled Pi (under-voltage) once needed over 30" (backend/deploy/pi/ringgit-collector.service:13-15).
  - UNKNOWN: how the 30+ minutes split between CPU, network and DB. `sweep.go:116` logs "catalogue done", so `journalctl -u ringgit-collector -o short-precise` already shows how long each phase took. Read it before optimising anything.
- MEASURED (on a heavily loaded Mac, load average above 200, so treat these as rough): `cmd/api` RSS was about 15 MB at idle and about 20 MB after 20 `/v1/games` requests. Latency numbers from that run are meaningless and are not used here.
- MEASURED: `EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM catalog` touches about 216,000 shared buffers (about 1.7 GB of page reads from cache). The `catalog` view pulls a dozen fields out of each product's TOASTed `raw` JSONB on every list query (backend/db/migrations/0004_removed_products.sql:14-92). **This, not Go, is the CPU hot spot on a Pi 3.** CDN caching hides it. If cache misses turn out slow on the Pi, the fix is in SQL (a materialised view refreshed after each sweep, or real columns), not a language port (INFERRED).

## 2. The Pi itself

- OBSERVED: `0x50005` = bits 0 (`0x1`, under-voltage detected), 2 (`0x4`, currently throttled), 16 (`0x10000`, under-voltage has occurred) and 18 (`0x40000`, throttling has occurred) (https://github.com/raspberrypi/documentation/blob/master/documentation/asciidoc/computers/os/graphics-utilities.adoc, `get_throttled` table, lines 45-84). So the Pi is short of voltage and throttled right now.
- OBSERVED: a Pi 3 Model B needs a 5.1 V supply, and Raspberry Pi recommends a 2.5 A supply (power-supplies.adoc lines 3, 11, 59-60, https://github.com/raspberrypi/documentation/blob/master/documentation/asciidoc/computers/raspberry-pi/power-supplies.adoc). Under-voltage means the supply fell below 4.63 V (±5%), and "Low quality power supplies can corrupt storage or cause unpredictable behaviour" (same file, lines 202-204).
  - INFERRED: this matters more once the **only** copy of the database lives on this SD card. Fix the PSU and cable before moving the database, and confirm `get_throttled` reads `0x0` after a sweep.
- SD card wear: INFERRED, not looked up. The nightly write volume is small: about 22k row writes plus WAL, a few MB, and one dump. Wear is a smaller risk than corruption from bad power. A USB SSD is optional hardening; an off-box backup is not optional (section 5).
- OBSERVED: Raspberry Pi OS follows Debian. Debian 12 (bookworm) ships PostgreSQL 15 and Debian 13 (trixie) ships PostgreSQL 17, with an arm64 build (https://packages.debian.org/bookworm/postgresql, https://packages.debian.org/trixie/postgresql, https://packages.debian.org/trixie/arm64/postgresql-17/download). Existing dumps come from PG 17 (Supabase, backend/deploy/pi/install.sh:32; MEASURED local Mac PG 17.9), and `pg_restore` must be at least the dump's major version (README.md:46). So the Pi needs PG 17: trixie, or PGDG on bookworm.

## 3. Options and memory budgets

The Pi has about 757 MB available at idle (owner's reading). Process numbers below are INFERRED estimates unless marked MEASURED.

### (a) Full self-hosted Supabase on the Pi: no

- OBSERVED: the documented minimum is 4 GB RAM, 2 cores and a 40 GB SSD; 8 GB and 4 cores are recommended (https://supabase.com/docs/guides/self-hosting/docker, "System requirements").
- OBSERVED: the compose file runs studio, api-gw (Envoy), auth (GoTrue), rest (PostgREST), realtime (Elixir), storage, imgproxy, meta, functions (edge-runtime), db and supavisor (https://github.com/supabase/supabase/blob/master/docker/docker-compose.yml, service keys at lines 15-581).
- INFERRED: the app uses none of these except `db`. Removing services is allowed (same docs page). With everything removed you are left with "Postgres in a container", which is option (b) with extra overhead.

### Containers: Colima, Kiri, Docker

- OBSERVED: Colima means "Containers on Lima". It supports macOS and Linux, and its default VM has 2 CPUs, 2 GiB memory and 100 GiB storage (https://github.com/abiosoft/colima README, "What is with the name?", "Customizing the VM"). Lima on a Linux host uses QEMU (https://lima-vm.io/docs/config/vmtype/ flowchart). **A VM inside a 905 MB Pi is not workable, and it is pointless on Linux, which runs containers natively.**
- OBSERVED: "Kiri" most plausibly means **libracoder/kiri**. It is "a tiny, fast container runtime for macOS, Windows and Linux", written in Rust and Docker-API compatible, under Apache-2.0. The repo was created 2026-11-02, latest release v0.3.3 on 2026-12-14, with `kiri_0.3.3_arm64.deb` and `kiri-lite_0.3.3_arm64.deb` assets (`gh api repos/libracoder/kiri`, its README and releases). On Linux hosts the agent runs "on the host's kernel" with no VM, on arm64 and x86-64; it is "tested on Ubuntu and Fedora" (docs/features.md lines 7, 204-208). It claims its daemon uses "about 15 MB" (README).
  - UNKNOWN: whether it works on Raspberry Pi OS or on a Pi 3's kernel; the docs do not mention Raspberry Pi. It is also very young. Other repos called "kiri" (a KiCad diff tool, a KWin script, a screenshot tool, KIRI Engine) are unrelated. **If the owner meant something else, this guess is wrong; ask.**
- OBSERVED: Docker Engine itself supports Debian bookworm and trixie on arm64 and armhf (https://docs.docker.com/engine/install/debian/, "OS requirements").
- INFERRED: none is needed. Postgres from apt plus static Go binaries under systemd is what the Pi already does for the collector (backend/deploy/pi/install.sh, ringgit-collector.service). It also avoids a container daemon, image layers on the SD card and a second networking layer.

### (b) Plain Postgres + Go API on the Pi behind Cloudflare Tunnel: fits (recommended)

| Process | Estimate | Basis |
|---|---|---|
| OS + existing services | ~150 MB | 905 − 757 (owner's reading) |
| Postgres 17, `shared_buffers=64MB`, `max_connections=20` | ~100-150 MB | the default `shared_buffers` is 128 MB; for under 1 GB of RAM "a smaller percentage of RAM is appropriate" (https://www.postgresql.org/docs/17/runtime-config-resource.html, `shared_buffers`); `work_mem` defaults to 4 MB per operation (MEASURED `show work_mem`) |
| `cmd/api` | ~20-30 MB | MEASURED about 15 to 20 MB on macOS; Linux arm64 is UNKNOWN until measured |
| `cloudflared` | ~30-50 MB | UNKNOWN: the docs call it "a lightweight daemon" but give no figure (https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/); measure it |
| collector (nightly) and `pg_dump` (nightly), never together | ~30-60 MB | INFERRED: the backup runs 2 h after the sweep (ringgit-backup.timer:5-6) |
| **Total at peak** | **~350-450 MB of 905** | leaves page cache for a 31 MB database |

- Go memory guard: `GOMEMLIMIT` is a soft limit on the runtime's total memory (https://go.dev/doc/gc-guide, "Memory limit"). The same guide warns: "Don't set a memory limit to avoid out-of-memory conditions when a program is already close to its environment's memory limits". Setting about 64 MiB on `cmd/api` is a cheap backstop here, not a necessity.
- **Vercel to home Postgres over a tunnel is not viable.** Cloudflare Tunnel carries non-HTTP TCP only with `cloudflared` on the client side too (https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/use-cases/ssh/ssh-cloudflared-authentication/), and a Vercel Go function cannot run that client (INFERRED). Exposing 5432 on the home router is the alternative, and it is a bad idea. So **the API moves to the Pi**, next to Postgres.
- Tunnel: `cloudflared` makes "outbound-only connections" and needs no public IP (Cloudflare Tunnel overview above); there are Linux ARM64 binaries and `.deb` packages (https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/downloads/). UNKNOWN: whether `snitco.com` is on Cloudflare DNS. A named tunnel with a public hostname needs a Cloudflare zone.
- **Two ways to put a CDN in front:**
  - **(b1) Keep Vercel Hobby for static + CDN, rewrite `/v1/*` to the Pi (recommended).** Vercel rewrites to external origins act as a reverse proxy. Vercel honours upstream `cache-control` on them by default for projects created on or after 2026-04-06 (this repo's first commit is 2026-11-03, so the project is probably newer; confirm in the dashboard) (https://vercel.com/docs/rewrites, "Rewrites to external origins", "Caching rewrites to external origins"). The site, the landing pages and redirects stay exactly as they are, and only `vercel.json` changes. If the Pi is down, the static site still loads and cached answers keep serving for up to `stale-while-revalidate`.
    - **Required code follow-up:** behind Vercel → Cloudflare → Pi, both `Cf-Connecting-Ip` and the last `X-Forwarded-For` entry are Vercel's address, not the visitor's (limit.go:93-105). So the per-IP rate limit would put all visitors in a few shared buckets. Vercel forwards the visitor as `x-real-ip`/`x-forwarded-for` and can attach a secret origin header (Vercel rewrites doc, "Identifying the visitor at your origin", "Restricting your origin to Vercel traffic"). Either run with `RATE_LIMIT_PER_MIN=0` at first (the CDN absorbs load), or add a trust mode that checks the secret and reads `x-real-ip`.
  - **(b2) Drop Vercel and serve everything from the Pi through Cloudflare.** This needs code: `WEB_DIR` serves *one* Flutter build at `/`, and any non-file path falls back to the root `index.html` (backend/internal/api/serve.go:26,152-155). So `/zh/`, `/ms/` and `/app/*` deep links would break, and the redirects in `vercel.json` would be lost. Also, Cloudflare "does not cache HTML or JSON by default" and caches by file extension (https://developers.cloudflare.com/cache/concepts/default-cache-behavior/). `/v1/*` needs a Cache Rule set to "Eligible for cache" that follows the origin's `cache-control` (https://developers.cloudflare.com/cache/how-to/cache-rules/settings/). It is possible, but more work for no saving: Vercel Hobby costs nothing.

### (c) Managed free Postgres elsewhere, Pi as collector + backup only

- Supabase Free: "Free projects are paused after 1 week of inactivity. Limit of 2 active projects." The plan gives 500 MB database, 500 MB RAM and 5 GB egress (https://supabase.com/pricing). The failing project matches a paused or removed project (INFERRED from the symptoms). UNKNOWN, check in the dashboard: whether it can still be restored, and for how long. This affects where the newest data is (section 5). A nightly sweep writes, but writes may not count as "activity" by Supabase's rule (UNKNOWN). The pause happened anyway.
- Neon Free: 1 GB storage per project, 100 CU-hours per project per month ("enough to run a 0.25 CU compute ... for 400 hours/month"), scale to zero after 5 minutes (cannot be disabled), 5 GB network transfer per project per month (https://neon.com/docs/introduction/plans). Singapore `aws-ap-southeast-1` is available (https://neon.com/docs/introduction/regions). INFERRED: with the CDN in front, wakes are few, so 400 compute-hours is probably enough. Each cold start adds latency to a cache miss. The sweep against it keeps the same remote-RTT cost as today.
- INFERRED: (c) keeps Vercel's function and changes only `DATABASE_URL`, so it is the least work. It still depends on a free tier's rules, and those just bit you. A fair fallback if the Pi stays flaky.

### (d) Rust port of collector/API: not justified

- INFERRED from section 1: the Go side is about 15-30 MB per process against about 350-450 MB in total. Postgres and the OS dominate. Rust might save 10-20 MB.
- The sweep floor is about 180 requests × 1 s of politeness pacing (client.go:43-51), a deliberate rule (client.go:1-2). A faster language does not shorten it.
- The variable part is about 22,500 sequential SQL round trips (sweep.go:87-94,171-183) to a remote pooler. Moving Postgres onto the Pi takes them off the network. That is a bigger win than any language change, and it comes free with option (b). Batching them into one statement per page or batch would also help on any host, and it is a Go change of a few dozen lines, not a port.
- Throttling slows Go and Rust alike. The fix is the 2.5 A supply.
- About 1,800 lines (MEASURED `wc -l`: collector, nintendo client, cmd, serverless and migrations, tests included; the API package and sqlc-generated queries come on top) would need porting and re-verifying, for a saving the Pi does not need.

## 4. Recommendation

1. Fix power: an official 5.1 V 2.5 A micro-USB supply and a short, thick cable. Confirm `vcgencmd get_throttled` = `0x0` after a load test.
2. Go with option **(b1)**: Postgres 17 + `cmd/api` + `cloudflared` on the Pi under systemd. Keep Vercel only as static host + CDN with `/v1/*` rewritten to the Pi. No Supabase, no containers, no Rust.
3. Keep **(c) Neon Free** in mind as the fallback if the Pi cannot be made stable. It changes one env var.

## 5. Minimum steps for (b1)

0. **Find the newest data first.** Supabase is gone, and the Mac's local DB holds only run 1 (MEASURED: one row in `collection_runs`). The newest copy is the latest good dump in `/var/backups/ringgit-radar` on the Pi; `backup.sh` keeps 14 days (backend/deploy/pi/backup.sh:7-8,22-23). Copy those dumps off the Pi **before** touching anything. Also check the Supabase dashboard in case the project can be restored and dumped.
1. Power fix (above). Use Raspberry Pi OS 64-bit on trixie, or bookworm with PGDG, to get PostgreSQL 17.
2. `apt install postgresql-17`. In `postgresql.conf`: `listen_addresses = 'localhost'`, `shared_buffers = 64MB`, `max_connections = 20`. Create database `eshop_radar` and role `ringgit` (peer auth on the Unix socket, no password). Then `pg_restore --no-owner --no-privileges -d eshop_radar <newest.dump>` and check `select count(*) from price_history` against the dump.
3. Point `/etc/ringgit-radar/env` at `DATABASE_URL=postgres:///eshop_radar?host=/var/run/postgresql`. The collector and backup services need no other change (ringgit-collector.service, ringgit-backup.service). `ProtectSystem=strict` still allows the Unix socket (INFERRED; verify with one manual run).
4. Build `cmd/api` for linux/arm64 the same way as the collector (README.md:46). Add a systemd unit: `HOST=127.0.0.1 PORT=8088 PUBLIC=true`, `RATE_LIMIT_PER_MIN=0` until the Vercel trust mode exists, `GOMEMLIMIT=64MiB`, same hardening as the collector unit. (New files, not written by this note.)
5. Install `cloudflared` (arm64 `.deb`), create a named tunnel with public hostname `api.<your domain>` → `http://127.0.0.1:8088`, and run it as a service.
6. In `backend/vercel.json`, point the `/v1/:path*` and `/healthz` rewrites at `https://api.<your domain>/...` and remove the `functions` entry and `api/index.go`. Redeploy. Optional: a secret origin header checked by the API.
7. **Off-box backups.** The dump now sits on the same SD card as the database, so it is not a backup. Add a nightly copy of the newest dump to the Mac or a cloud bucket.
8. Watch one week: sweep phase timings in `journalctl`, `free -m`, `vcgencmd get_throttled`, and Vercel's cache hit rate. Only if cache-miss latency hurts: materialise the `catalog` view after the sweep.

## Open questions

- What did the owner mean by "Kiri"? Assumed libracoder/kiri.
- Is the domain on Cloudflare DNS, and when was the Vercel project created (it decides the rewrite caching default)?
- Is the Supabase project restorable, and are the Pi's backup dumps recent and valid?
- Real Linux arm64 RSS of `cmd/api` and `cloudflared` on the Pi: measure after step 5.
