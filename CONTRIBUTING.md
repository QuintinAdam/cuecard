# Contributing to Cuecard

Thank you for helping make local LLM testing in Ruby and Rails fast, deterministic, and token-free.

## Quick Setup

```bash
git clone https://github.com/QuintinAdam/cuecard.git
cd cuecard
bundle install
bundle exec rake   # runs Minitest + RSpec + RuboCop
```

## Requirements

- Ruby `>= 3.2` (CI tests `3.2`, `3.3`, `3.4`, and `4.0`).
- `rack >= 2.2, < 4.0` is the **only runtime dependency** in `cuecard.gemspec`. Please do not add runtime gems or Rails requirements to core.

## Running Checks

| Task | Command |
| --- | --- |
| Full suite (default) | `bundle exec rake` |
| Minitest only | `bundle exec rake test` |
| RSpec only | `bundle exec rake spec` |
| RuboCop only | `bundle exec rubocop` |
| In-process benchmark | `bundle exec ruby scripts/benchmark.rb` |
| Build gem | `gem build cuecard.gemspec` |

## Adding or Updating Provider Adapters

1. Check [`docs/PROVIDER_MATRIX.md`](docs/PROVIDER_MATRIX.md) for current wire contract details.
2. Subclass `Cuecard::Providers::Base` (or `Cuecard::Providers::OpenAICompatible` for OpenAI-compatible gateways).
3. Validate **every** non-streaming, streaming SSE, and error response with `Rack::Lint` in `test/providers/`.
4. Ensure all Rack response header keys are lowercase (Rack 2 & Rack 3 compatibility).
5. Ensure SSE responses return `content-type: text/event-stream` and end every frame with `\n\n`.

## Pull Request Guidelines

- Keep PRs focused and small with tests covering the behavior change.
- Follow the [Code of Conduct](CODE_OF_CONDUCT.md).
- Ensure `bundle exec rake` passes with zero failures and zero RuboCop offenses.
- Update `docs/` or `docs/wiki/` if you change public APIs, CLI flags, or provider contracts.
- Never commit API keys, real customer payloads, or proprietary fixtures.

## Good First Issues

See [`docs/ROADMAP.md`](docs/ROADMAP.md) for scoped ideas including AWS Bedrock, Google Vertex AI, VCR hybrid cassette mode, and a lightweight request inspector UI.
