# Cuecard Brand Guide

## 1. Brand Story & Name

In broadcast television, a **cue card** sits just off-camera and feeds the exact right lines on cue. It never improvises off-script, never stalls the shoot, and never bills by the word.

**Cuecard** brings that same quiet reliability to AI feature development in Ruby and Rails: exact schema-valid replies on cue, in-process or over localhost, with zero token spend and zero network flakiness.

## 2. Color Palette

| Role | Name | Hex | Usage |
| --- | --- | --- | --- |
| Primary Surface (Light) | **Card Stock Cream** | `#FAF6EE` | Hero cards, README light accents, diagram nodes |
| Primary Surface (Dark) | **Broadcast Charcoal** | `#171A21` | Terminal frames, dark banners, OG card canvas |
| Primary Accent | **Cue Tally Red** | `#E63946` | Top rule bar on cue cards, `LIVE` / `ON AIR` tally dot, fault highlights |
| Secondary Accent | **Ledger Rule Blue** | `#2563EB` | Faint ruled index-card lines, schema links, Ruby/Rails callouts |
| Success / Pass | **Studio Mint** | `#10B981` | Passing test badges, `200 OK`, `$0.00` token spend |
| Warning / Fault Flag | **Warm Amber** | `#F59E0B` | `429 Retry-After`, `busy` countdown flag, streaming latency |
| Body Ink | **Ink Slate** | `#334155` | Copy and annotations on light Card Stock surfaces |
| Muted Ink | **Pencil Gray** | `#64748B` | Secondary captions, timing readouts |

## 3. Typography

- **Display / Wordmark:** Bold geometric grotesque (`Inter Bold` / `Space Grotesk Bold` / system UI bold), tight tracking (`-0.02em`).
- **Code / Terminal / Schemas:** `JetBrains Mono` (fallback: `IBM Plex Mono`, `SF Mono`, `ui-monospace`).
- **Studio Stamp / Badge:** Condensed uppercase monospace with wide tracking (`0.12em`), e.g.:
  - `CUE #01 • ZERO TOKENS`
  - `PURE RACK • ZERO RAILS`
  - `ON AIR • 127.0.0.1:4700`

## 4. Logo & Visual Motif

The **Cuecard** mark combines three instantly recognizable cues:
1. A classic **rounded index card** silhouette in Card Stock Cream (`#FAF6EE`) on Broadcast Charcoal (`#171A21`).
2. A **Cue Tally Red top margin rule** (`#E63946`) and subtle **Ledger Rule Blue lines** (`#2563EB` at 18% opacity).
3. Crisp centered **`{ }`** JSON braces in Broadcast Charcoal with a small glowing **red tally dot** in the top-right corner.

Avoid generic robot heads, brain icons, neon purple AI gradients, or sparkles. Cuecard feels tactile, studio-crafted, and engineered for Rubyists.

## 5. Phase 3 Media Deliverables *(Delivered)*

| Asset | Path | Dimensions / Spec |
| --- | --- | --- |
| Hero Banner | `docs/hero-banner.png` | `1600×720` PNG — tactile cue card + dual-mode tagline |
| Social / OG Card | `docs/og-card.png` | `1280×640` PNG — GitHub social preview |
| Architecture Diagram | `docs/architecture.svg` | Crisp vector diagram matching `docs/ARCHITECTURE.md` |
| Launch Video | `docs/promo/cuecard-demo.mp4` | `1920×1080`, ~30s, H.264 — Minitest/RSpec `<0.5s`, `busy` flag recovery, live SSE stream |
| README Preview GIF | `docs/promo/cuecard-preview.gif` | Optimized looping GIF (`<= 5 MB`) for README above-the-fold |

## 6. Voice & Tone

- **Direct and practical:** Lead with working Ruby code in the first screen.
- **Concrete numbers over adjectives:** Say `~0.27 ms/call`, `$0.00 API spend`, `1 runtime dependency (rack)` instead of "blazingly fast" or "next-gen."
- **Honest scope:** Clearly label what Cuecard mocks (HTTP wire contracts, schemas, tools, streaming, faults) and what it does not replace (real prompt-quality evals against live models).
