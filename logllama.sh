#!/usr/bin/env bash
# ==============================================================================
# logllama.sh — Summarize logs via local Ollama LLM
# ==============================================================================
# Purpose:
#   Pipe system logs (journalctl, syslog, etc.) to a local Ollama instance
#   for AI-powered summarization, highlighting errors and actionable insights.
#
# Usage:
#   journalctl -xeu ssh.service | tail -200 | logllama.sh
#   dmesg | logllama.sh
#   tail -f /var/log/nginx/error.log | logllama.sh
#
# Environment Variables:
#   MODEL        - Ollama model to use (default: mistral)
#   OLLAMA_URL   - Ollama API endpoint (default: http://localhost:11434)
#   MAX_BYTES    - Maximum input size in bytes (default: 131072 = 128 KiB)
#   TIMEOUT      - Curl timeout in seconds (default: 60)
#
# Examples:
#   MODEL=llama3.2 logllama.sh < app.log
#   TIMEOUT=120 journalctl -xeu docker.service | logllama.sh
#
# Requirements:
#   - curl (for API requests)
#   - jq (for JSON handling)
#   - Ollama running locally with at least one model pulled
# ==============================================================================
# Exit Codes (from sysexits.h):
#   0  Success
#   64 EX_USAGE       - Incorrect usage / no stdin / empty input
#   65 EX_DATAERR     - Bad data or unexpected JSON
#   69 EX_UNAVAILABLE - Ollama API unreachable or model not found
#   127 EX_NOTFOUND   - Missing dependency
# ==============================================================================

set -euo pipefail  # Exit on error, undefined vars, pipe failures

VERSION="0.1.0"
#  Current version of logllama
#  Can be called using logllama --version or logllama -v


# ==============================================================================
# CONFIGURATION
# ==============================================================================

MODEL="${MODEL:-mistral}"
OLLAMA_URL="${OLLAMA_URL:-http://localhost:11434}"
MAX_BYTES="${MAX_BYTES:-131072}"
TIMEOUT="${TIMEOUT:-60}"

# ==============================================================================
# OUTPUT HELPERS
# ==============================================================================
# Provide consistent, colorized stderr messages when output is to a terminal.
# Colors automatically disable when redirected to files or piped to non-TTY.
#
# Why check [ -t 2 ]?
#   File descriptor 2 is stderr. If it's a terminal, colors work.
#   If redirected to a file or pipe, we skip colors to avoid ANSI garbage.
#
# Example behaviors:
#   ./script.sh                    → colors (stderr is terminal)
#   ./script.sh 2> errors.log      → no colors (stderr is file)
#   ./script.sh 2>&1 | grep ERROR  → no colors (stderr is pipe)

if [ -t 2 ]; then
  # ANSI color codes for terminal output
  COLOR_YELLOW='\033[33m'
  COLOR_RED='\033[31m'
  COLOR_RESET='\033[0m'
else
  # No colors when piped/redirected (prevents ANSI garbage in log files)
  COLOR_YELLOW=''
  COLOR_RED=''
  COLOR_RESET=''
fi

# Helper functions for consistent error/warning formatting
# Both write to stderr (>&2) to keep stdout clean for the AI response
warn()  { printf "${COLOR_YELLOW}WARNING:${COLOR_RESET} %s\n" "$*" >&2; }
error() { printf "${COLOR_RED}ERROR:${COLOR_RESET} %s\n" "$*" >&2; }

# ==============================================================================
# HELP FLAG HANDLING
# ==============================================================================

# Check if user explicitly requested help before doing any other work
# This allows: logllama.sh --help (even without piped input)
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  cat <<EOF
logllama.sh v$VERSION — Summarize logs via local Ollama LLM

Usage: <log stream> | ${0##*/}

Examples:
  journalctl -xeu ssh.service | tail -200 | ${0##*/}
  dmesg | ${0##*/}
  docker logs myapp 2>&1 | ${0##*/}
  MODEL=llama3.2 TIMEOUT=120 tail -f /var/log/nginx/error.log | ${0##*/}

Environment Variables:
  MODEL      = $MODEL
  OLLAMA_URL = $OLLAMA_URL
  MAX_BYTES  = $MAX_BYTES bytes
  TIMEOUT    = ${TIMEOUT}s

Requirements:
  - curl and jq must be installed
  - Ollama must be running: systemctl status ollama
  - Model must be pulled: ollama pull $MODEL

Exit Codes:
  0   = Success
  64  = Usage error (no input, empty input)
  65  = Data error (bad JSON response)
  69  = Service unavailable (Ollama unreachable or model missing)
  127 = Dependency not found (curl or jq)
EOF
  exit 0
fi

# ==============================================================================
# VERSION CHECK
# ==============================================================================

# Prints VERSION
# Call with logllama -v or --version
if [[ "${1:-}" == "--version" || "${1:-}" == "-v" ]]; then
  echo "logllama.sh v$VERSION"
  exit 0
fi

# ==============================================================================
# DEPENDENCY CHECKS
# ==============================================================================

# Ensure required tools are installed before proceeding
# We check early to fail fast with clear error messages
for bin in curl jq; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    error "Missing dependency: $bin"
    echo "Install with: sudo apt install $bin  # or brew install $bin" >&2
    exit 127  # EX_NOTFOUND - command not found
  fi
done

# ==============================================================================
# INPUT VALIDATION
# ==============================================================================

# Verify stdin is piped, not a terminal (prevent user confusion)
# -t 0 returns true if file descriptor 0 (stdin) is a terminal
if [ -t 0 ]; then
  error "No input provided. This script requires piped input."
  cat >&2 <<EOF

Usage: <log stream> | ${0##*/}

Examples:
  journalctl -xeu ssh.service --since '15 min ago' | tail -200 | ${0##*/}
  tail -f /var/log/syslog | ${0##*/}
  dmesg --level=err | ${0##*/}

Current configuration:
  MODEL=$MODEL  OLLAMA_URL=$OLLAMA_URL
  MAX_BYTES=$MAX_BYTES  TIMEOUT=$TIMEOUT

Run ${0##*/} --help for detailed information.
EOF
  exit 64  # EX_USAGE - command line usage error
fi

# ==============================================================================
# OLLAMA READINESS CHECK
# ==============================================================================

# Check if Ollama service is reachable before processing input
# This provides instant feedback if Ollama isn't running, rather than
# waiting for the full TIMEOUT period later during the actual API call
#
# Using a short 5-second timeout here since this is just a connectivity check
# The /api/tags endpoint is lightweight and returns quickly
if ! curl --silent --show-error --max-time 5 "$OLLAMA_URL/api/tags" >/dev/null 2>&1; then
  error "Cannot reach Ollama API at $OLLAMA_URL"
  cat >&2 <<EOF

Troubleshooting:
  1. Check if Ollama is running:
     systemctl status ollama
     # or: ps aux | grep ollama

  2. Test API manually:
     curl $OLLAMA_URL/api/tags

  3. If using non-default URL, verify OLLAMA_URL:
     export OLLAMA_URL=http://your-server:11434

  4. Check firewall if using remote Ollama:
     sudo ufw status
EOF
  exit 69  # EX_UNAVAILABLE - service unavailable
fi

# Verify the requested model is actually available
# This prevents waiting TIMEOUT seconds only to discover the model doesn't exist
#
# Note: Ollama stores models with ":latest" tag by default, but the API
# returns both "modelname" and "modelname:latest" in listings, so we check both
#
# The jq expression checks if ANY model in the list matches our MODEL name
# (with or without the :latest suffix)
if ! curl --silent --max-time 5 "$OLLAMA_URL/api/tags" | \
     jq -e ".models[]? | select(.name == \"$MODEL:latest\" or .name == \"$MODEL\")" \
     >/dev/null 2>&1; then
  error "Model '$MODEL' not found in Ollama"
  cat >&2 <<EOF

Available models:
$(curl --silent --max-time 5 "$OLLAMA_URL/api/tags" | jq -r '.models[]?.name // empty' 2>/dev/null | sed 's/^/  - /' || echo "  (unable to list models)")

To install the model:
  ollama pull $MODEL

To use a different model:
  MODEL=llama3.2 ${0##*/} < logs.txt
EOF
  exit 69  # EX_UNAVAILABLE - model not available
fi

# ==============================================================================
# INPUT PROCESSING
# ==============================================================================

# Read all stdin into memory
# Note: For truly massive logs (GB+), consider streaming approaches, but Ollama's
# /api/generate endpoint requires the full prompt upfront (no streaming input)
#
# We use $(cat) instead of read to handle multi-line input correctly
input="$(cat)"

# Check for empty input AFTER reading stdin
# This catches cases like: echo "" | logllama.sh
# Empty logs aren't useful to analyze and would waste API time
if [ -z "$input" ]; then
  error "No input received (stdin was empty)"
  echo "Nothing to analyze. Pipe some logs to this script." >&2
  exit 64  # EX_USAGE - no data to process
fi

# Calculate byte size using locale-independent byte counting
# LC_ALL=C ensures consistent behavior regardless of system locale settings
# This is important because multibyte UTF-8 characters could be counted differently
# in different locales, but we need raw byte count for the API limit
bytes=$(LC_ALL=C printf '%s' "$input" | wc -c)

# Truncation handling: keep the *tail* of logs (most recent = most relevant)
# For troubleshooting, the most recent log entries are usually most important
#
# Why tail instead of head?
#   - Recent errors are more likely to be the current problem
#   - Historical logs provide context but may not be relevant
#   - Most log analysis tools (journalctl, etc.) show recent-first
#
# We inform the user via stderr so they know truncation occurred,
# but we do NOT include this message in the prompt to avoid confusing the model
if [ "$bytes" -gt "$MAX_BYTES" ]; then
  # tail -c keeps the last N bytes (works correctly with multibyte chars)
  input="$(printf '%s' "$input" | tail -c "$MAX_BYTES")"

  # Calculate how much was truncated for user information
  truncated=$((bytes - MAX_BYTES))
  warn "Input was $bytes bytes, truncated $truncated bytes (kept last $MAX_BYTES)"
fi

# ==============================================================================
# PROMPT ENGINEERING
# ==============================================================================

# Craft a clear, constrained prompt for consistent, actionable output
#
# Key design decisions:
#   1. Structured output format forces the model to organize its response
#   2. ALL CAPS headers (ERRORS:, ROOT CAUSE:, ACTIONS:) make parsing easier
#   3. Word limit (120 words) prevents rambling
#   4. "Be specific" encourages file paths, error codes, command names
#   5. Numbered actions provide clear next steps
#
# Why this format?
#   - Consistent structure makes output predictable
#   - Easy to parse programmatically if needed later
#   - Forces model to prioritize (can't ramble if word-limited)
#   - Actionable output (not just "there's an error")
#
# IMPORTANT: We build the prompt using simple variable substitution, NOT printf
# This avoids issues with % characters in logs (common in "CPU: 95%", etc.)
# which would be interpreted as printf format specifiers and cause errors
prompt="Analyze these logs and provide:

ERRORS: [list critical errors/warnings with specifics]
ROOT CAUSE: [most likely explanation based on errors]
ACTIONS:
1. [specific action - include commands/files when relevant]
2. [specific action]
3. [specific action if needed]

Response must be under 120 words. Be specific (include service names, file paths, error codes).

Logs:
$input"

# ==============================================================================
# API REQUEST PREPARATION
# ==============================================================================

# Build JSON payload using jq to ensure proper escaping
#
# Why use jq instead of string concatenation?
#   1. Handles quotes, newlines, special chars automatically
#   2. Prevents JSON injection attacks (e.g., logs containing "} malicious code")
#   3. Validates JSON structure at build time
#   4. More maintainable than manual escaping
#
# The jq -n flag starts with null input (we provide all data via --arg)
# --arg automatically escapes string values for JSON
# --argjson is used for the boolean 'stream' parameter
payload=$(jq -n \
  --arg model "$MODEL" \
  --arg prompt "$prompt" \
  --argjson stream false \
  '{model: $model, prompt: $prompt, stream: $stream}')

# ==============================================================================
# API CALL WITH ERROR HANDLING
# ==============================================================================

# Create a temporary file to store the response
# Why use a temp file instead of a variable or pipe?
#   1. Preserves curl's exit code (pipes mask failures)
#   2. Allows response inspection on error
#   3. Handles large responses without shell variable limits
#   4. Can be examined if debugging is needed
#
# mktemp with TMPDIR fallback respects user's temp directory preference
# The XXXXXX pattern is replaced with random characters for uniqueness
resp_file="$(mktemp "${TMPDIR:-/tmp}/logllama.XXXXXX")"

# Ensure cleanup happens even if script is interrupted (Ctrl+C, kill, etc.)
# The trap runs on EXIT signal, which covers normal exit, errors, and signals
trap 'rm -f "$resp_file"' EXIT

# Execute curl with strict error checking
#
# Flags explained:
#   --fail          = Return error (exit 22) on HTTP errors (4xx, 5xx)
#                     Without this, curl succeeds even for 404/500 responses
#   --show-error    = Display error message even when --silent is used
#                     Provides useful error context if the request fails
#   --silent        = Suppress progress meter and other noise
#                     Keeps output clean (only the response matters)
#   --max-time      = Hard timeout in seconds (prevents infinite hangs)
#                     Important for production use - won't wait forever
#   -H              = Set Content-Type header (required by Ollama API)
#   -d              = Send data as POST body (the JSON payload)
#
# We redirect output to our temp file to preserve curl's exit code
# If curl fails, the 'if !' condition triggers our error handler
if ! curl --fail --show-error --silent \
      --max-time "$TIMEOUT" \
      -H "Content-Type: application/json" \
      -d "$payload" \
      "$OLLAMA_URL/api/generate" >"$resp_file"; then

  # Provide actionable error message with troubleshooting steps
  # We show the configuration that was used so user can verify settings
  error "Failed to reach Ollama API"
  cat >&2 <<EOF

Configuration used:
  URL: $OLLAMA_URL
  Timeout: ${TIMEOUT}s
  Model: $MODEL

Troubleshooting steps:
  1. Verify Ollama is running:
     systemctl status ollama

  2. Confirm model is installed:
     ollama list
     # If missing: ollama pull $MODEL

  3. Test API manually:
     curl $OLLAMA_URL/api/tags

  4. Check if model is loaded:
     curl -s $OLLAMA_URL/api/tags | jq '.models[].name'

  5. If using remote Ollama, check network:
     ping <ollama-host>
     telnet <ollama-host> 11434

Common issues:
  - Model still downloading (check: ollama list)
  - Insufficient memory (most models need 4-8GB+)
  - Port 11434 blocked by firewall
  - Ollama service crashed (check: journalctl -u ollama)
EOF
  exit 69  # EX_UNAVAILABLE - service unavailable
fi

# ==============================================================================
# RESPONSE VALIDATION & OUTPUT
# ==============================================================================

# Verify response contains expected 'response' field
#
# CRITICAL: Do NOT use '.response?' here - the '?' operator makes jq return
# null instead of erroring when the field is missing, which would bypass our
# validation entirely!
#
# Why this check?
#   Ollama's API always returns a 'response' field on success, even if empty
#   If this field is missing, something went wrong:
#     - API version mismatch
#     - Ollama returned an error in different format
#     - Network corruption (partial response)
#     - Model failed to load
#
# We use jq -e (exit with error if result is false/null) to test existence
# The 2>&1 redirects jq's stderr to avoid cluttering output
if ! jq -e '.response' <"$resp_file" >/dev/null 2>&1; then
  error "Ollama returned unexpected JSON format"
  cat >&2 <<EOF

This usually means:
  - Model isn't loaded (check: ollama list)
  - API version mismatch (update Ollama)
  - Model ran out of memory during generation

Raw response from Ollama:
EOF
  # Show the actual response to help debugging
  # Use cat instead of jq to show even malformed JSON
  cat "$resp_file" >&2
  exit 65  # EX_DATAERR - data format error
fi

# Extract and print the model's response text
#
# jq flags:
#   -r (--raw-output) = Output raw strings, not JSON-encoded strings
#                       This strips surrounding quotes and unescapes newlines
#                       so "Hello\nWorld" becomes actual two lines, not literal \n
#
# The .response field contains the model's generated text
# Everything else in the JSON (model name, timing stats, etc.) is metadata
jq -r '.response' <"$resp_file"

# Script ends here with implicit exit 0 (success)
# The trap ensures our temp file is cleaned up
