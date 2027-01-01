## Summary

<!-- What does this PR change and why? -->

## Type of Change

- [ ] Bug fix
- [ ] New feature or provider adapter
- [ ] Documentation / Wiki / Guide update
- [ ] Refactor / Performance improvement
- [ ] CI / Tooling / Maintenance

## Verification Checklist

- [ ] `bundle exec rake` passes locally (Minitest + RSpec + RuboCop)
- [ ] New/updated provider responses are verified with `Rack::Lint`
- [ ] No new runtime dependencies added to `cuecard.gemspec` (only `rack`)
- [ ] Documentation / `CHANGELOG.md` updated if public behavior changed
- [ ] No API keys, real customer payloads, or proprietary fixtures included
