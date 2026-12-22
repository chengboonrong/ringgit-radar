# Ringgit Radar

Unofficial price tracker for Malaysian Nintendo eShop prices, in MYR. A Go collector records prices into local Postgres, a read API serves them, and a Flutter web app shows them. Not affiliated with or endorsed by Nintendo.

**Try it:** [ringgitradar.snitco.com](https://ringgitradar.snitco.com)

<p align="center">
  <img src="docs/screenshots/preview.gif" width="260" alt="Phone walkthrough: Highlights, Sale, Ranking, then a game page with its price history chart">
</p>

| Highlights | Sale | Ranking | Game page |
| --- | --- | --- | --- |
| <img src="docs/screenshots/phone-highlights.png" width="180" alt="Highlights: biggest Switch 2 savings and sales ending soon"> | <img src="docs/screenshots/phone-sale.png" width="180" alt="Sale: 582 games sorted by biggest savings"> | <img src="docs/screenshots/phone-ranking.png" width="180" alt="Ranking: Switch 2 games ranked by ringgit saved"> | <img src="docs/screenshots/phone-game.png" width="180" alt="Game page: sale end date, lowest price seen and price history chart"> |

<img src="docs/screenshots/desktop-sale.png" alt="Sale page on a wide screen with a sidebar and a four-column grid">

Screenshots of the live site on 5 Nov 2026. Game art belongs to Nintendo and the games' publishers; the site loads it from Nintendo's image server.

Setup: `createdb eshop_radar && for f in backend/db/migrations/*.sql; do psql -d eshop_radar -f $f; done`
Collect one sweep (from `backend/`): `go run ./cmd/collector` (optional `USER_AGENT`)
Backups off the Pi (macOS): `cp backend/launchd/com.eshopradar.pull-backups.plist ~/Library/LaunchAgents/`, fill in the placeholders in that copy (your account, SSH key, the Pi's user and address), then `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.eshopradar.pull-backups.plist`. Every day at 09:30 (or on wake) it copies new dumps from the Pi to `~/ringgit-radar-backups` and keeps them all. Log: `~/Library/Logs/eshop-radar-pull-backups.log`.
API on 127.0.0.1:8088 (`PORT`, `DATABASE_URL`): `go run ./cmd/api`
App (from `apps/flutter_app/`): `flutter run -d chrome --dart-define=API_BASE=http://127.0.0.1:8088`
Web build (from `apps/flutter_app/`): `flutter build web --wasm --no-web-resources-cdn --dart-define=API_BASE= --output <dir>`. An empty `API_BASE` makes the app call the address it was loaded from; `--no-web-resources-cdn` keeps the engine on our own server, and the one fallback font the engine asks for at start-up is bundled (`assets/gfonts`), so the only other server the browser contacts is Nintendo's image server: cover art and screenshots load from `img-eshop.cdn.nintendo.net` directly (it sends no CORS header, so on the web they are plain `<img>` elements). The API keeps no art; `/v1/img/<hash>` only redirects there, for app builds from before 1.0.1. Build to a separate `--output` while something is serving from `build/web`. Without `--base-href` the build serves from `/`, which suits local use; the public build lives under `/app/` (below).
One process, app and API together (from `backend/`): `HOST=127.0.0.1 PORT=8088 PUBLIC=true WEB_DIR=<dir> go run ./cmd/api`. A non-loopback `HOST` needs `SITE_PASSWORD=<choose one>` (everything except `/healthz` asks for it, any username) or `PUBLIC=true` (no password); with neither, or both, it refuses to start. `TRUST_PROXY=true` believes `X-Forwarded-For` (right behind Vercel; `cloudflare` also believes `Cf-Connecting-Ip`), so the rate limit counts the visitor. `RATE_LIMIT_PER_MIN` (600 per address on `/v1`) tunes it; `0` turns the limit off.

Languages: the app is in English, Simplified Chinese and Malay. It follows the device language and can be set on About. Every string lives in `apps/flutter_app/lib/l10n/app_en.arb`, where each key's description says where the string shows and how much room it has. `app_zh.arb` and `app_ms.arb` hold the translations, and `flutter gen-l10n` regenerates the Dart files next to them, which are committed. `apps/flutter_app/l10n/glossary.md` rules every term, and `l10n/backtranslation-2026-11-21.md` and `l10n/backtranslation-2026-11-22.md` record how the translations were checked. "Ringgit Radar" is never translated, and money and Malaysia time look the same in every language. After editing `app_zh.arb`, regenerate the bundled Chinese font subset with `tool/subset_zh_font.sh <dir with ResourceHanRoundedCN-*.ttf>`; `test/zh_font_test.dart` fails until you do. `test/arb_test.dart` checks keys, placeholders and the honesty rules' wording, and `test/fit_test.dart` checks the main screens fit at phone width in all three languages.

## Public release: Vercel and a Raspberry Pi

The static web app runs on Vercel (a free Hobby account, region `sin1`). Postgres, the API, the nightly sweep and the backups run on a Raspberry Pi 3B at home (Debian 13, 1 GB RAM), which Vercel reaches through a Cloudflare Tunnel: Vercel rewrites `/v1/*` and `/healthz` to `https://ringgitradar-api.snitco.com`. Nothing here costs money. Until 2026-12 Postgres was Supabase Free; the move and why it fits on the Pi are in `docs/research/pi-self-host.md`.

1. **The Pi** (`backend/deploy/pi/`): from `backend/`, `for c in api collector; do CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o deploy/pi/$c-linux-arm64 ./cmd/$c; done` (a 32-bit OS needs `GOARCH=arm GOARM=7`), `scp -r deploy/pi <you>@<pi>:ringgit-pi`, then over SSH `sudo sh ringgit-pi/install.sh`. It installs Postgres 17 with settings for 1 GB (`postgresql-ringgit.conf`), a `ringgit` database the `ringgit` system user reaches over the socket with no password (`env.example`), the API on 127.0.0.1:8088, a timer for the sweep at 01:17 Malaysia time (`Persistent=true`) and one for a `pg_dump -Fc` backup at 03:17 that keeps 14 days and fails loudly. It is safe to run again to update, never overwrites `/etc/ringgit-radar/env` (it warns if that still points somewhere other than the Pi's Postgres) and restarts Postgres only for a changed config. A new database is empty and the API is left stopped: restore the latest dump, as postgres `psql -d ringgit -c 'drop schema public'`, then as ringgit `pg_restore --no-owner --no-privileges --exit-on-error -d ringgit <dump>`, then `sudo systemctl start ringgit-api`. Test with `sudo systemctl start ringgit-collector` and `journalctl -u ringgit-collector`.
   **A new migration** (`backend/db/migrations/`) is applied by hand, away from the 01:17 sweep and the 03:17 backup: `sudo systemctl start ringgit-backup`, then `sudo -u ringgit psql -d ringgit -v ON_ERROR_STOP=1 -1 < <file>.sql`. A migration that changes both a table and the `catalog` view drops the view first, or it deadlocks with the running API.
   **The tunnel:** in the Cloudflare dashboard (Zero Trust, Networks, Tunnels) create a tunnel, give it the public hostname `ringgitradar-api.snitco.com` with service `http://localhost:8088`, and run the install command it shows on the Pi (`cloudflared service install <token>`, after installing `cloudflared` from `pkg.cloudflare.com`). Keep the hostname one level under `snitco.com`, so the free certificate covers it. `curl https://ringgitradar-api.snitco.com/healthz` checks it. Behind Vercel the API sees a Vercel address as the visitor (`TRUST_PROXY=cloudflare`), so the rate limit of 600 a minute is shared by everyone coming through the same Vercel address; raise `RATE_LIMIT_PER_MIN` in `/etc/ringgit-radar/env` if real visitors get 429s.
   **The power supply:** a Pi 3B needs 5.1 V at 2.5 A; `vcgencmd get_throttled` should say `0x0`.
2. **Vercel.** The Vercel project root is `backend/` (that is where `go.mod` is). It serves the landing pages at `/`, `/zh/` and `/ms/`, the web app at `/app/`, and passes the API through to the Pi. From the repo root:
   ```
   rm -rf backend/public
   (cd apps/flutter_app && flutter build web --wasm --no-web-resources-cdn --dart-define=API_BASE= --base-href /app/ --output ../../backend/public/app)
   (cd backend && go run ./cmd/site -out public)
   cd backend
   npx vercel link                                  # once; creates .vercel/, gitignored
   npx vercel deploy --prod
   ```
   `cmd/site` reads today's numbers from the live API (`-api`, default the old address), fails if it cannot, and writes the three landing pages, `sitemap.xml`, `robots.txt` and their assets under `/site/` next to the app build. It refuses an app not built with `--base-href /app/`. Their templates and texts are in `backend/site` (`text/<lang>.json`, checked by `go test ./site/`); after editing `text/zh.json` run `site/tool/subset_fonts.sh <dir with ResourceHanRoundedCN-*.ttf>`, and `site/tool/shoot.js` retakes the screenshots and link previews. Before a deploy, `python3 site/tool/serve.py public 8099 https://ringgit-radar-mu.vercel.app` serves the build as Vercel would and `PLAYWRIGHT=<path to playwright> AXE=<axe.min.js> node site/tool/check.js http://127.0.0.1:8099` checks it in a browser (links, buttons by device, language, accessibility, the app); run it against the live address after.
   `public/` is the static site and `vercel.json` has the region, rewrites (the API ones go to the Pi), redirects and headers. `api/index.go` and `serverless/` are the old Vercel function for the API (the same router as `cmd/api`); it is still deployed and answers at `/api/index` (with errors, since its `DATABASE_URL` was Supabase), but nothing routes to it; pointing the two rewrites back at `/api/index?p=...` with a hosted Postgres in `DATABASE_URL` brings it back. `npx vercel build` shows a build failure locally without a deploy, but needs `npx vercel pull` first, which writes the project settings and env to `.vercel/`.

## Removing a product

When a rights holder asks for something to be taken down (the app gives `ringgitradar@snitco.com`), run on the Pi (`sudo -u ringgit psql -d ringgit`):

```
INSERT INTO removed_products (nsuid, note) VALUES ('<nsuid>', 'request from <who> on <date>');
```

The product leaves every list, search, highlight, the ranking, genre counts, Wish Lists, add-on lists and the product count at once, and its game page answers 404. Answers the CDN already holds can still show it for up to about 40 minutes. The nightly sweep keeps storing it; nothing is deleted. To undo: `DELETE FROM removed_products WHERE nsuid = '<nsuid>';`.

Web icons (from `apps/flutter_app/`) come from `python3 tool/make_icons.py`.

Tests: `TEST_DATABASE_URL=postgres:///eshop_radar_test go test ./...` in `backend/` (needs a migrated `eshop_radar_test`), `flutter analyze && flutter test` in the app.
