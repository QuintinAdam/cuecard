# Live Dev Fault Injection & Parallel Worktrees

Run the exact same Rack app over localhost so Rails, Sidekiq, Playwright/Capybara, or non-Ruby clients (`curl`, Node, Python) share one deterministic mock LLM server.

## Starting the Server

```bash
bundle exec cuecard --port 4700 --delay 1.5 --state-dir tmp/cuecard --config config/cuecard.rb
```

Server selection (`--server auto|puma|webrick|simple`) automatically picks **Puma** if installed, falls back to **WEBrick**, and falls back to Cuecard's built-in zero-gem stdlib HTTP/1.1 streaming server.

## Live Fault-Injection Flags (No Restart Required)

| Command | Effect |
| --- | --- |
| `touch tmp/cuecard/fail` | Every call returns HTTP `400` until the file is deleted (file content becomes error message) |
| `echo 2 > tmp/cuecard/busy` | Next 2 calls return overload (`529` Anthropic / `503` OpenAI & Gemini), auto-decrements and deletes itself |
| `echo 1:5 > tmp/cuecard/rate_limit` | Next call returns HTTP `429` with `Retry-After: 5`, auto-decrements and deletes itself |
| `echo 8 > tmp/cuecard/delay` | Live-adjusts simulated latency to `8` seconds without restarting |

Flag countdowns are synchronized with both an in-process `Monitor` and `File::LOCK_EX` with inode verification for safety under multi-threaded Puma/Sidekiq and multi-process setups.

## Introspection Endpoints

- `GET /health` — Server status, version, loaded providers, and recorded count
- `GET /_cuecard/requests` — JSON log of recorded requests (great for Playwright assertions!)
- `DELETE /_cuecard/requests` — Clears recorded requests

## Parallel Git Worktrees

`exe/cuecard` honors `CUECARD_PORT` (and legacy `FAKE_LLM_PORT`), `CUECARD_HOST`, `CUECARD_DELAY`, and `CUECARD_STATE_DIR`. Give each git worktree its own port and point `ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL` (with `/v1`), and `GEMINI_API_BASE` (with `/v1beta`) at it. See `templates/worktree.env.example` and `templates/Procfile.dev.tt`.
