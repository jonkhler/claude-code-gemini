#!/usr/bin/env bash
# Offline tests for bin/claude-gemini. Does not touch port 4100 or the repo .env.
set -euo pipefail

unset LITELLM_MASTER_KEY CLAUDE_GEMINI_MODEL CLAUDE_GEMINI_PORT CLAUDE_GEMINI_EFFORT CLAUDE_CODE_AUTO_MODE_SERVER

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
BG_PIDS=()
PASS=0
FAIL=0

cleanup() {
  for pid in "${BG_PIDS[@]:-}"; do
    kill "$pid" 2>/dev/null || true
  done
  if [ -f "$TMP_DIR/repo/.proxy.pid" ]; then
    kill "$(cat "$TMP_DIR/repo/.proxy.pid")" 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $1" >&2
  FAIL=$((FAIL + 1))
}

pass() {
  echo "PASS: $1"
  PASS=$((PASS + 1))
}

pick_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

start_http_server() {
  local port="$1"
  local code="$2"
  python3 -c "
import http.server, socketserver
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response($code)
        self.end_headers()
        self.wfile.write(b'ok')
    def log_message(self, *args):
        pass
socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(('127.0.0.1', $port), H) as httpd:
    httpd.serve_forever()
" >/dev/null 2>&1 &
  SERVER_PID=$!
  BG_PIDS+=("$SERVER_PID")
  for _ in $(seq 1 30); do
    if python3 -c "import socket; s=socket.create_connection(('127.0.0.1',$port),0.2); s.close()" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
  done
}

setup_sandbox() {
  rm -rf "$TMP_DIR/repo" "$TMP_DIR/fakebin"
  mkdir -p "$TMP_DIR/repo/bin" "$TMP_DIR/fakebin"
  cp "$REPO_ROOT/bin/claude-gemini" "$TMP_DIR/repo/bin/claude-gemini"
  cp "$REPO_ROOT/litellm_config.yaml" "$TMP_DIR/repo/litellm_config.yaml"
  chmod +x "$TMP_DIR/repo/bin/claude-gemini"

  cat >"$TMP_DIR/fakebin/claude" <<'EOF'
#!/usr/bin/env bash
printf 'ANTHROPIC_MODEL=%s\n' "${ANTHROPIC_MODEL:-}"
printf 'ANTHROPIC_AUTH_TOKEN=%s\n' "${ANTHROPIC_AUTH_TOKEN:-}"
printf 'ANTHROPIC_API_KEY=%s\n' "${ANTHROPIC_API_KEY:-}"
printf 'CLAUDE_CODE_AUTO_MODE_SERVER=%s\n' "${CLAUDE_CODE_AUTO_MODE_SERVER:-}"
EOF
  chmod +x "$TMP_DIR/fakebin/claude"

  cat >"$TMP_DIR/fakebin/uvx" <<'EOF'
#!/usr/bin/env bash
# Parse --port and --config, record env, then serve HTTP 200 on /health/liveliness.
PORT=4100
CONFIG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --port) PORT="$2"; shift 2 ;;
    --config) CONFIG="$2"; shift 2 ;;
    *) shift ;;
  esac
done
printf 'GEMINI_API_KEY=%s\n' "${GEMINI_API_KEY:-}" >"${TMP_STATE_FILE}"
printf 'LITELLM_MASTER_KEY=%s\n' "${LITELLM_MASTER_KEY:-}" >>"${TMP_STATE_FILE}"
printf 'CONFIG=%s\n' "$CONFIG" >>"${TMP_STATE_FILE}"
exec python3 -c "
import http.server, socketserver
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'alive')
    def log_message(self, *args):
        pass
socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(('127.0.0.1', int('$PORT')), H) as httpd:
    httpd.serve_forever()
"
EOF
  chmod +x "$TMP_DIR/fakebin/uvx"
}

# 1. Syntax check
if bash -n "$REPO_ROOT/bin/claude-gemini"; then
  pass "script syntax is valid"
else
  fail "script syntax failed"
fi

# 2. Status when proxy is down
setup_sandbox
PORT="$(pick_port)"
out="$(CLAUDE_GEMINI_PORT="$PORT" "$TMP_DIR/repo/bin/claude-gemini" status)"
if [ "$out" = "proxy is down" ]; then
  pass "status reports down on unused port"
else
  fail "status on unused port returned: $out"
fi

# 3. Health check rejects HTTP 500
PORT="$(pick_port)"
start_http_server "$PORT" 500
out="$(CLAUDE_GEMINI_PORT="$PORT" "$TMP_DIR/repo/bin/claude-gemini" status)"
kill "$SERVER_PID" 2>/dev/null || true
if [ "$out" = "proxy is down" ]; then
  pass "health check rejects HTTP 500"
else
  fail "health check accepted HTTP 500: $out"
fi

# 4. Health check accepts HTTP 200
PORT="$(pick_port)"
start_http_server "$PORT" 200
out="$(CLAUDE_GEMINI_PORT="$PORT" "$TMP_DIR/repo/bin/claude-gemini" status)"
kill "$SERVER_PID" 2>/dev/null || true
if [ "$out" = "proxy is up on http://127.0.0.1:${PORT}" ]; then
  pass "health check accepts HTTP 200"
else
  fail "health check failed on HTTP 200: $out"
fi

# 5. Missing GEMINI_API_KEY line prints error message
setup_sandbox
PORT="$(pick_port)"
printf '# GEMINI_API_KEY=commented\n' >"$TMP_DIR/repo/.env"
err="$(CLAUDE_GEMINI_PORT="$PORT" "$TMP_DIR/repo/bin/claude-gemini" 2>&1 || true)"
if printf '%s' "$err" | grep -q "GEMINI_API_KEY is empty"; then
  pass "missing key line prints clear error"
else
  fail "missing key line output: $err"
fi

# 6. Invalid CLAUDE_GEMINI_MODEL fails fast
setup_sandbox
PORT="$(pick_port)"
err="$(CLAUDE_GEMINI_PORT="$PORT" CLAUDE_GEMINI_MODEL='bad model!' "$TMP_DIR/repo/bin/claude-gemini" 2>&1 || true)"
if printf '%s' "$err" | grep -q "invalid CLAUDE_GEMINI_MODEL"; then
  pass "invalid model name fails fast"
else
  fail "invalid model output: $err"
fi

# 7. CRLF quoted key, random .proxy.key (0600), custom model config, mismatch guard, stop
setup_sandbox
PORT="$(pick_port)"
STATE_FILE="$TMP_DIR/proxy_state.txt"
printf 'export GEMINI_API_KEY="abc-123"\r\n' >"$TMP_DIR/repo/.env"
out="$(PATH="$TMP_DIR/fakebin:$PATH" TMP_STATE_FILE="$STATE_FILE" \
  ANTHROPIC_API_KEY="real-key-must-drop" \
  CLAUDE_GEMINI_PORT="$PORT" \
  CLAUDE_GEMINI_MODEL="gemini-2.5-pro" \
  "$TMP_DIR/repo/bin/claude-gemini" 2>/dev/null)"

key_val="$(cat "$TMP_DIR/repo/.proxy.key")"
key_mode="$(python3 -c "import os,stat; print(oct(stat.S_IMODE(os.stat('$TMP_DIR/repo/.proxy.key').st_mode)))")"
if [ "$key_val" != "sk-local-claude-gemini" ] && printf '%s' "$key_val" | grep -q '^sk-[0-9a-f]\{48\}$' && [ "$key_mode" = "0o600" ]; then
  pass "random proxy key created with mode 0600"
else
  fail "unexpected proxy key or mode: key=$key_val mode=$key_mode"
fi

if grep -q '^GEMINI_API_KEY=abc-123$' "$STATE_FILE"; then
  pass "CRLF quoted GEMINI_API_KEY parsed cleanly"
else
  fail "unexpected GEMINI_API_KEY in state: $(cat "$STATE_FILE")"
fi

if grep -q "^LITELLM_MASTER_KEY=${key_val}$" "$STATE_FILE" \
  && printf '%s\n' "$out" | grep -q "^ANTHROPIC_AUTH_TOKEN=${key_val}$" \
  && printf '%s\n' "$out" | grep -q "^ANTHROPIC_API_KEY=$"; then
  pass "proxy and claude share random key and drop ANTHROPIC_API_KEY"
else
  fail "auth env mismatch: out=$out state=$(cat "$STATE_FILE")"
fi

if printf '%s\n' "$out" | grep -q '^CLAUDE_CODE_AUTO_MODE_SERVER=0$'; then
  pass "CLAUDE_CODE_AUTO_MODE_SERVER defaults to 0"
else
  fail "unexpected CLAUDE_CODE_AUTO_MODE_SERVER: $out"
fi

if grep -q 'model_name: gemini-2.5-pro' "$TMP_DIR/repo/.proxy.config.yaml" \
  && grep -q 'model: gemini/gemini-2.5-pro' "$TMP_DIR/repo/.proxy.config.yaml" \
  && printf '%s\n' "$out" | grep -q '^ANTHROPIC_MODEL=gemini-2.5-pro$'; then
  pass "custom CLAUDE_GEMINI_MODEL generates matching proxy config"
else
  fail "custom model config mismatch"
fi

# 8. Running proxy rejects different CLAUDE_GEMINI_MODEL
err="$(PATH="$TMP_DIR/fakebin:$PATH" CLAUDE_GEMINI_PORT="$PORT" CLAUDE_GEMINI_MODEL="gemini-4-neon" \
  "$TMP_DIR/repo/bin/claude-gemini" 2>&1 || true)"
if printf '%s' "$err" | grep -q "runs gemini-2.5-pro, not gemini-4-neon"; then
  pass "mismatched model rejected while proxy runs"
else
  fail "mismatched model output: $err"
fi

# 9. Stop cleans up pid, model, and runtime config
stop_out="$(CLAUDE_GEMINI_PORT="$PORT" "$TMP_DIR/repo/bin/claude-gemini" stop)"
if [ "$stop_out" = "proxy stopped" ] \
  && [ ! -f "$TMP_DIR/repo/.proxy.pid" ] \
  && [ ! -f "$TMP_DIR/repo/.proxy.model" ] \
  && [ ! -f "$TMP_DIR/repo/.proxy.config.yaml" ]; then
  pass "stop terminates proxy and removes runtime files"
else
  fail "stop cleanup incomplete: $stop_out"
fi

echo "---"
echo "Passed: $PASS, Failed: $FAIL"
[ "$FAIL" -eq 0 ]
