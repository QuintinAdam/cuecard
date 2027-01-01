# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `0.1.x` | Yes |

## Security Model

Cuecard is designed strictly for **local development, CI, and automated testing**:

- Bind `exe/cuecard` to `127.0.0.1` (the default). Do **not** expose Cuecard to the public internet.
- Never load untrusted `config/cuecard.rb` files — they execute local Ruby code by design.
- Flag files (`fail`, `busy`, `rate_limit`, `delay`) are parsed strictly as plain text / integers / floats with zero code evaluation.
- `Cuecard::Guard` helps prevent accidental outbound calls to real LLM provider hosts (`api.anthropic.com`, `api.openai.com`, `generativelanguage.googleapis.com`) in test suites unless explicitly bypassed via `REAL_LLM=1` or per-provider flags.

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report suspected vulnerabilities privately via **GitHub Private Vulnerability Reporting** (`Security` tab → `Report a vulnerability`) at:

https://github.com/QuintinAdam/cuecard/security/advisories/new

Include:
- Affected version of `cuecard` and Ruby/Rack version
- Minimal reproduction steps
- Potential impact

We aim to acknowledge reports within 48 hours and coordinate a fix before public disclosure.
