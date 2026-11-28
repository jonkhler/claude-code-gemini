# claude-code-gemini

Run Claude Code with Google Gemini 4 Neon through a local LiteLLM proxy.

```
Claude Code -> LiteLLM proxy (127.0.0.1:4100, /v1/messages) -> Google Gemini API -> gemini-4-neon
```

- LiteLLM = an open-source proxy that translates one LLM API format to another.
- Anthropic does not support non-Claude models in Claude Code. Use this at your own risk.

## Setup

1. Install `uv` (https://docs.astral.sh/uv/) and Claude Code.
2. Copy `.env.example` to `.env`.
3. Set `GEMINI_API_KEY` in `.env`. The Google project needs billing.
4. Optional: link the script into your path: `ln -s "$PWD/bin/claude-gemini" ~/.local/bin/claude-gemini`.

## Use

| Command | Effect |
|---|---|
| `bin/claude-gemini` | Start the proxy if necessary, then start Claude Code |
| `bin/claude-gemini -p "..."` | One headless call. All `claude` arguments work. |
| `bin/claude-gemini status` | Show the proxy state |
| `bin/claude-gemini stop` | Stop the proxy |
| `bin/claude-gemini logs` | Follow the proxy log |

The proxy stays up after Claude Code exits. Stop it with `stop`.

## What the script sets

| Setting | Value | Reason |
|---|---|---|
| `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN` | Local proxy, local password | Send all calls to the proxy |
| `ANTHROPIC_MODEL`, `ANTHROPIC_DEFAULT_*_MODEL`, `CLAUDE_CODE_SUBAGENT_MODEL` | `gemini-4-neon` | Main, background and subagent calls use one model |
| `DISABLE_PROMPT_CACHING` | `1` | Gemini 4 Neon rejects cache markers. Google still caches repeated prefixes automatically. |
| `CLAUDE_CODE_EFFORT_LEVEL` | `high` | Gemini rejects the effort levels `xhigh` and `max` |
| `CLAUDE_CODE_MAX_CONTEXT_TOKENS` | `1000000` | Context window of the model |
| `CLAUDE_CODE_AUTO_MODE_SERVER` | `0` | Gemini does not return Anthropic `safeguard_results`; suppresses the auto-mode notice |

Options (environment variables): `CLAUDE_GEMINI_PORT` (default 4100), `CLAUDE_GEMINI_MODEL`,
`CLAUDE_GEMINI_EFFORT` (`minimal`, `low`, `medium`, `high`), `CLAUDE_GEMINI_LITELLM_VERSION`.

## Known limits

- The claude.ai connectors (Gmail, Slack and others) are off, because the session uses a gateway login.
- Claude Code server tools (example: web search) are not tested.
- The cost that Claude Code shows is not correct. It does not know the Gemini price.
- The proxy listens on 127.0.0.1 only and uses a random local key in `.proxy.key` (mode `0600`).
- Changing `CLAUDE_GEMINI_MODEL` requires stopping the running proxy first (`bin/claude-gemini stop`).
- Auto mode server checks cannot work on Gemini. Once Anthropic removes the client fallback, use another permission mode (`Shift+Tab`).

## Tests

Run `bash tests/test_claude_gemini.sh` to verify the wrapper script offline.

## License

MIT. See `LICENSE`.

## Tested

2026-11-28, Claude Code 2.1.332, LiteLLM 1.111.0, macOS: text reply, `Read`, `Write`, `Edit`, `Bash`
(1 run each, headless).
