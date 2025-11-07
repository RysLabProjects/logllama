#!/usr/bin/env bash
# ==============================================================================
# logllama.sh — AI-powered log analysis and system diagnostics
# ==============================================================================
# Version: 0.1.2
#
# Purpose:
#   Analyze logs, configs, and system output using local Ollama LLM with
#   intelligent content detection and CompTIA troubleshooting methodology.
#
# Key Features:
#   - Smart content-type detection (logs, configs, scripts, tracebacks)
#   - CompTIA-based problem analysis (Identify → Theory → Test)
#   - Content-aware prompting for accurate diagnostics
#   - Multi-file support for correlation analysis
#   - Multi-source analysis (stdin + files) for comprehensive diagnostics
#   - Distro-aware package manager suggestions
#   - 100% local execution - no data leaves your machine
#
# Quick Examples:
#   journalctl -xeu ssh.service | logllama
#   dmesg --level=err | logllama --cap=200
#   cat docker-compose.yml | logllama --name=docker-compose.yml
#   python script.py 2>&1 | logllama --type=python-traceback
#   logllama /var/log/nginx/access.log /var/log/nginx/error.log
#   journalctl -xeu nginx | logllama /etc/nginx/nginx.conf  # Multi-source!
#
# Environment:
#   MODEL        Ollama model (default: mistral)
#   OLLAMA_URL   API endpoint (default: http://localhost:11434)
#   MAX_BYTES    Input size limit (default: 128 KiB)
#   TIMEOUT      Request timeout in seconds (default: 60)
#   WORD_CAP     Response length limit (default: 120)
#
# Flags:
#   --help, -h           Show this help message
#   --version, -v        Show version information
#   --cap=N              Set explicit word cap for responses
#   --brief              Concise output (~100 words)
#   --verbose            Detailed analysis (effectively unlimited)
#   --deep               Enhanced reasoning with causal analysis
#   --debug              Maximum detail with deep reasoning (500 words)
#   --model=NAME         Use different Ollama model
#   --url=URL            Use different Ollama endpoint
#   --query "text"       Add context to steer analysis
#   --name=FILENAME      Provide filename for better content detection
#   --type=TYPE          Force content type (compose, journald, python, etc.)
#   --dry-run            Show prompt without making API call
#   [FILE...]            Analyze files directly (with optional stdin)
#
# Exit Codes:
#   0  Success
#   64 Usage error (bad input/flags)
#   65 Data error (malformed API response)
#   69 Service unavailable (Ollama unreachable)
#   127 Missing dependency (curl/jq not found)
# ==============================================================================

set -euo pipefail
VERSION="0.1.2"

# ------------------------------------------------------------------------------
# Core Configuration
# ------------------------------------------------------------------------------
# Default values can be overridden by environment variables
# This allows users to set persistent preferences without command-line flags
MODEL="${MODEL:-mistral}"
OLLAMA_URL="${OLLAMA_URL:-http://ai.homelab.lan:11434}"
MAX_BYTES="${MAX_BYTES:-131072}"   # 128 KiB tail-keep (optimal for API limits)
TIMEOUT="${TIMEOUT:-60}"           # API call timeout (balance between responsiveness and reliability)
WORD_CAP="${WORD_CAP:-120}"        # Default summary length (enough for actionable advice)
USER_QUERY=""                      # User-provided context for focused analysis
INPUT_NAME=""                      # Filename hint for enhanced content detection
CONTENT_KIND="unknown"             # Detected content type for specialized prompting
FORCE_TYPE=""                      # User-overridden content type for edge cases
FILES=()                           # Array to hold file paths for multi-file analysis

# ==============================================================================
# Output Formatting & User Interface
# ==============================================================================
# Colorized stderr messages for terminals, auto-disabled for pipes/files
# This ensures clean output when script is used in pipelines or redirects
# while maintaining readability during interactive use

if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
  # ANSI color codes for terminal output - only used when stderr is a terminal
  COLOR_YELLOW='\033[33m'  # Warning messages
  COLOR_RED='\033[31m'     # Error messages  
  COLOR_RESET='\033[0m'    # Reset to default terminal colors
else
  # No colors when piped/redirected to prevent ANSI garbage in log files
  COLOR_YELLOW=''
  COLOR_RED=''
  COLOR_RESET=''
fi

# Consistent warning/error formatting to stderr 
# This preserves stdout exclusively for AI response, making script pipeline-friendly
warn()  { printf "${COLOR_YELLOW}WARNING:${COLOR_RESET} %s\n" "$*" >&2; }
error() { printf "${COLOR_RED}ERROR:${COLOR_RESET} %s\n" "$*" >&2; }

# ==============================================================================
# Early Flag Processing
# ==============================================================================
# Handle help and version flags before any heavy processing or dependency checks
# This provides instant feedback without requiring Ollama or other dependencies
# Also improves responsiveness for common information queries

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  cat <<EOF
logllama v$VERSION — Intelligent log analysis with local AI

Usage: <command-output> | ${0##*/} [OPTIONS]
       ${0##*/} [OPTIONS] [FILE...]

Examples:
  # Traditional log analysis
  journalctl -xeu sshd | ${0##*/}
  dmesg --level=err | ${0##*/} --cap=200
  
  # File-based analysis  
  ${0##*/} /var/log/nginx/access.log /var/log/nginx/error.log
  cat docker-compose.yml | ${0##*/} --name=docker-compose.yml
  
  # Multi-source analysis (stdin + files)
  journalctl -xeu nginx | ${0##*/} /etc/nginx/nginx.conf
  docker logs myapp | ${0##*/} docker-compose.yml --query "Startup issues"
  ps aux --sort=-%mem | head -10 | ${0##*/} /etc/systemd/system.conf

Environment:
  MODEL=$MODEL     OLLAMA_URL=$OLLAMA_URL
  MAX_BYTES=$MAX_BYTES  TIMEOUT=${TIMEOUT}s  WORD_CAP=$WORD_CAP

Flags:
  --cap=N            Set explicit word cap for response
  --brief            Concise output (~100 words)
  --verbose          Detailed analysis
  --deep             Enhanced reasoning with causal analysis
  --debug            Maximum detail with deep reasoning
  --query "…"        Add context to focus analysis
  --name=FILENAME    Provide filename for content detection
  --type=TYPE        Force content type detection
  --dry-run          Show prompt without API call

Exit codes: 0=Success, 64=Usage, 65=Data, 69=Service, 127=Missing dependency
EOF
  exit 0
fi

if [[ "${1:-}" == "--version" || "${1:-}" == "-v" ]]; then
  echo "logllama v$VERSION"
  exit 0
fi

# ==============================================================================
# Flag Parsing & Validation
# ==============================================================================
# Support combined short flags (-hv → -h -v) and equals syntax for flexibility
# Strict validation with clear error messages for malformed flags
# This prevents confusing behavior from incorrect user input

LOGL_DEEP=0
DRY_RUN=0

# Expand combined short flags for robust parsing
# This allows users to combine flags like -hv instead of -h -v
EXPANDED_ARGS=()
for a in "$@"; do
  if [[ "$a" =~ ^-[^-].+ ]]; then
    chars="${a#-}"
    for ((i=0; i<${#chars}; i++)); do EXPANDED_ARGS+=("-${chars:i:1}"); done
  else
    EXPANDED_ARGS+=("$a")
  fi
done
set -- "${EXPANDED_ARGS[@]}"

# Parse all supported flags with immediate validation
# Each flag handler includes validation to fail fast with helpful errors
while [[ $# -gt 0 ]]; do
  case "$1" in
    --brief)            WORD_CAP=100 ;;
    --verbose)          WORD_CAP=999999 ;;
    --deep)             LOGL_DEEP=1; [[ $WORD_CAP -lt 200 ]] && WORD_CAP=200 ;;
    --debug)            LOGL_DEEP=1; WORD_CAP=500 ;;
    --cap=*)
      WORD_CAP="${1#*=}"
      # Immediate validation for critical numeric parameters
      if ! [[ "$WORD_CAP" =~ ^[0-9]+$ ]] || [[ "$WORD_CAP" -lt 20 ]]; then
        error "--cap requires numeric value ≥20, got: $WORD_CAP"
        exit 64
      fi
      ;;
    --query)
      shift
      [[ -z "${1:-}" ]] && { error "--query requires text argument"; exit 64; }
      USER_QUERY="$1"
      ;;
    --query=*)          USER_QUERY="${1#*=}" ;;
    --name)
      shift
      [[ -z "${1:-}" ]] && { error "--name requires filename argument"; exit 64; }
      INPUT_NAME="$1"
      ;;
    --name=*)           INPUT_NAME="${1#*=}" ;;
    --type)
      shift
      [[ -z "${1:-}" ]] && { error "--type requires content type argument"; exit 64; }
      FORCE_TYPE="$1"
      ;;
    --type=*)
      FORCE_TYPE="${1#*=}"
      # Validate type is known/supported to prevent confusing AI behavior
      case "$FORCE_TYPE" in
        compose|journald|dmesg|python|shell|json|yaml|nginx-error|apache-error|systemctl-status) ;;
        *)
          warn "Unknown content type: $FORCE_TYPE. Using generic analysis."
          FORCE_TYPE="unknown"
          ;;
      esac
      ;;
    --dry-run)          DRY_RUN=1 ;;
    --help)             exec "$0" --help ;;
    --version)          echo "logllama v$VERSION"; exit 0 ;;
    -h)                 exec "$0" --help ;;
    -v)                 echo "logllama v$VERSION"; exit 0 ;;
    --)                 shift; break ;;
    --*)                error "Unknown flag: $1"; exit 64 ;;
    -*)                 error "Unknown short flag: $1"; exit 64 ;;
    *)                  FILES+=("$1") ;;  # Non-flag arguments are treated as files
  esac
  shift
done

# Final validation for word cap to catch any edge cases
# This ensures WORD_CAP is always reasonable before proceeding to API calls
if ! [[ "$WORD_CAP" =~ ^[0-9]+$ ]] || [ "$WORD_CAP" -lt 20 ]; then
  error "WORD_CAP must be numeric and ≥20"
  exit 64
fi

# ==============================================================================
# Dependency & Environment Checks
# ==============================================================================
# Fail fast with clear error messages if requirements aren't met
# Check dependencies, Ollama availability, and model presence before processing
# This prevents wasting time on operations that will ultimately fail

for bin in curl jq; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    error "Missing dependency: $bin"
    echo "Install with: sudo apt install $bin   # or: brew install $bin" >&2
    exit 127
  fi
done

# ==============================================================================
# Multi-Source Input Handling (Files + Stdin)
# ==============================================================================
# Support analyzing both files AND stdin for comprehensive correlation analysis
# This enables powerful workflows like: journalctl | logllama config.conf
# While maintaining backward compatibility with existing usage patterns

if [[ ${#FILES[@]} -gt 0 ]]; then
  # File-based analysis with optional stdin combination
  # Validate all files exist and are readable before processing any content
  for file in "${FILES[@]}"; do
    if [[ ! -r "$file" ]]; then
      error "Cannot read file: $file"
      exit 64
    fi
  done
  
  # Check if stdin also provided (non-terminal input)
  # This enables the powerful multi-source analysis pattern
  stdin_content=""
  if [[ ! -t 0 ]]; then
    stdin_content="$(cat)"
    [[ -n "$stdin_content" ]] && warn "Combining stdin with ${#FILES[@]} file(s) for analysis"
  fi
  
  if [[ ${#FILES[@]} -eq 1 ]] && [[ -z "$stdin_content" ]]; then
    # Single file only (original behavior - maintain backward compatibility)
    INPUT_NAME="${FILES[0]##*/}"  # Extract just the filename, not full path
    input="$(cat "${FILES[0]}")"
    echo "Analyzing file: ${FILES[0]}" >&2
  else
    # Multi-source: files + optional stdin
    # Structured concatenation with clear separators for AI context
    input=""
    file_names=()
    
    # Add stdin first if provided (often the most relevant/current data)
    # Stdin typically contains live command output, making it primary context
    if [[ -n "$stdin_content" ]]; then
      input+="=== stdin (live data) ===
$stdin_content

"
      file_names+=("stdin")
    fi
    
    # Add files with clear separation for correlation analysis
    # Files typically provide configuration or historical context
    for file in "${FILES[@]}"; do
      input+="=== File: $file ===
$(cat "$file")

"
      file_names+=("$(basename "$file")")
    done
    
    # Create descriptive context name for content detection and user feedback
    # Format: "stdin+nginx.conf" or "access.log+error.log" for clear identification
    if [[ ${#file_names[@]} -eq 1 ]]; then
      INPUT_NAME="${file_names[0]}"
    else
      INPUT_NAME="$(IFS='+'; echo "${file_names[*]}")"
    fi
    
    echo "Analyzing ${#file_names[@]} sources: ${INPUT_NAME}" >&2
  fi
else
  # Original stdin-only behavior (maintains full backward compatibility)
  # This path handles all existing pipe-based usage without changes
  if [ -t 0 ]; then
    error "No input provided. Pipe command output or specify files."
    cat >&2 <<EOF

Examples:
  # Traditional pipe usage
  journalctl -xeu ssh.service | ${0##*/}
  tail -n 500 /var/log/syslog | ${0##*/}
  dmesg --level=err | ${0##*/}
  
  # File-based analysis
  ${0##*/} /var/log/nginx/access.log /var/log/nginx/error.log
  cat docker-compose.yml | ${0##*/} --name=docker-compose.yml
  
  # Multi-source analysis (stdin + files)
  journalctl -xeu nginx | ${0##*/} /etc/nginx/nginx.conf
  docker logs myapp | ${0##*/} docker-compose.yml --query "Startup issues"

Current config:
  MODEL=$MODEL  OLLAMA_URL=$OLLAMA_URL
  MAX_BYTES=$MAX_BYTES  TIMEOUT=$TIMEOUT  WORD_CAP=$WORD_CAP
EOF
    exit 64
  fi
  
  # Read stdin content for traditional pipe usage
  input="$(cat)"
  # Use provided name or default to stdin for context
  [[ -z "$INPUT_NAME" ]] && INPUT_NAME="stdin"
fi

# Reject empty input to avoid wasted API calls
# This catches cases where files are empty or pipes provide no data
if [ -z "$input" ]; then
  error "Empty input. Nothing to analyze."
  exit 64
fi

# ==============================================================================
# Ollama Service Verification
# ==============================================================================
# Check Ollama service connectivity and model availability before processing
# This provides instant feedback if Ollama isn't running rather than timeout
# Also prevents waiting only to discover the model doesn't exist

# Check Ollama service connectivity with short timeout
# Using /api/tags endpoint as it's lightweight and fast
if ! curl --silent --show-error --max-time 5 "$OLLAMA_URL/api/tags" >/dev/null 2>&1; then
  error "Cannot reach Ollama API at $OLLAMA_URL"
  cat >&2 <<EOF

Troubleshooting:
  systemctl status ollama
  curl $OLLAMA_URL/api/tags
  export OLLAMA_URL=http://<host>:11434
EOF
  exit 69
fi

# Verify requested model is available to prevent timeout waste
# Ollama stores models with ":latest" tag by default, so check both forms
if ! curl --silent --max-time 5 "$OLLAMA_URL/api/tags" \
  | jq -e ".models[]? | select(.name == \"$MODEL\" or .name == \"$MODEL:latest\")" >/dev/null 2>&1; then
  error "Model '$MODEL' not found in Ollama."
  echo -e "Available models:" >&2
  curl --silent --max-time 5 "$OLLAMA_URL/api/tags" \
    | jq -r '.models[]?.name // empty' 2>/dev/null | sed 's/^/  - /' >&2 || true
  echo -e "\nInstall:  ollama pull $MODEL" >&2
  exit 69
fi

# Success confirmation - stderr to avoid polluting AI response
echo "Connected to Ollama at $OLLAMA_URL using model: $MODEL" >&2

# ==============================================================================
# Content Type Detection & Classification
# ==============================================================================
# Intelligent content classification using filename hints and content patterns
# Dual-layer approach: filename extension first, then content heuristics
# This enables specialized prompting for different content types

# Content type detection from filename extensions
# Provides strong hints when users specify filenames via --name or file arguments
infer_kind_from_name() {
  case "${INPUT_NAME,,}" in  # Case-insensitive matching
    *.yml|*.yaml) echo "yaml" ;;
    docker-compose.yml|compose.yml|compose.yaml) echo "yaml" ;;
    *.sh|*.bash|*.zsh) echo "shell" ;;
    *.py) echo "python" ;;
    *.json) echo "json" ;;
    *.log) echo "log" ;;
    *.service|*.socket|*.target|*.timer) echo "systemd-unit" ;;
    *) echo "unknown" ;;
  esac
}

# Content type detection from actual content patterns
# Uses heuristics to identify content type when filename isn't available or helpful
infer_kind_from_bytes() {
  local head_200="$(printf '%s\n' "$input" | head -200)"  # Sample for pattern matching
  local first_5="$(printf '%s\n' "$input" | head -5)"     # First lines for shebangs

  # Script detection via shebang patterns
  if grep -qE '^#!.+/(ba|z|)sh' <<<"$first_5"; then echo "shell"; return; fi
  if grep -qE '^#!/.*python' <<<"$first_5"; then echo "python"; return; fi

  # Python tracebacks have distinctive patterns
  if grep -qE '^Traceback \(most recent call last\):' <<<"$head_200"; then echo "python-traceback"; return; fi

  # System logs and status outputs have characteristic formats
# System logs and status outputs have characteristic formats
if grep -qE '^\w{3} [ 0-9]{2} [0-9:]{8} .* (kernel|systemd|sshd|NetworkManager|crond|sudo|polkitd|dbus)\[' <<<"$head_200" 2>/dev/null; then
    echo "journald"; return
     fi
  if grep -qE '^(?:●|○|■) .*\.service|^Loaded: |^Active: |^Main PID:' <<<"$head_200"; then
    echo "systemctl-status"; return
  fi

  # Kernel and hardware messages from dmesg have specific timestamp format
  # Using bash built-in regex to avoid grep entirely
  if [[ "$head_200" =~ \[[0-9]+\.[0-9]+\] ]]; then echo "dmesg"; return; fi

  # Web server errors have identifiable patterns and keywords
  if grep -qiE 'nginx/|nginx: \[error\]|emerg|crit|alert|error|warn' <<<"$head_200"; then echo "nginx-error"; return; fi
  if grep -qiE '\[rewrite:\]|AH[0-9]+' <<<"$head_200"; then echo "apache-error"; return; fi

  # Configuration files have specific structure markers
  if grep -qE '^(services:|version:|volumes:|networks:)' <<<"$head_200"; then echo "yaml"; return; fi
  if grep -qE '^(apiVersion:|kind:|metadata:)' <<<"$head_200"; then echo "k8s-yaml"; return; fi

  # JSON validation - check syntax and structure
  if grep -qE '^\s*\{' <<<"$first_5" && jq empty >/dev/null 2>&1 <<<"$head_200"; then echo "json"; return; fi

  # Minimal content rejection - single kernel versions lack diagnostic value
  if [[ $(wc -l <<<"$input") -le 2 ]] && grep -qE '^[0-9]+\.[0-9]+\.[0-9]+' <<<"$input"; then echo "kernel-version"; return; fi

  echo "unknown"  # Fallback for unidentifiable content
}

# Content classification pipeline with user override support
# 1. Start with filename hints (if available)
# 2. Refine with content analysis (unless user forced a type)
# 3. Apply specializations (like compose-yaml detection)
if [[ -n "$INPUT_NAME" ]]; then
  CONTENT_KIND="$(infer_kind_from_name)"
fi

if [[ -z "$FORCE_TYPE" ]]; then
  CONTENT_KIND="$(infer_kind_from_bytes)"
else
  CONTENT_KIND="$FORCE_TYPE"
  warn "Forcing content type: $CONTENT_KIND"
fi

# Specialize YAML types for better prompting
# Docker Compose files get specific analysis rules
if [[ "$CONTENT_KIND" == "yaml" ]]; then
  if grep -qE '^\s*services:\s*(#.*)?$' <<<"$input"; then
    CONTENT_KIND="compose-yaml"
  fi
fi

# ==============================================================================
# Input Size Management & Validation
# ==============================================================================
# Handle oversized inputs intelligently while preserving diagnostic value
# Truncate from the end (most recent content) which is usually most relevant
# Reject minimal inputs that lack meaningful diagnostic information

# Calculate input size using locale-independent byte counting
# LC_ALL=C ensures consistent behavior across different system locales
bytes=$(LC_ALL=C printf '%s' "$input" | wc -c)

# Reject minimal inputs that lack diagnostic value
# Kernel versions and other tiny inputs can't provide meaningful analysis
if [ "$bytes" -lt 10 ] && [[ ! "$CONTENT_KIND" =~ ^(kernel-version)$ ]]; then
  warn "Input is only ${bytes} bytes. No diagnostic evidence of a fault."
  cat >&2 <<'EOF'
Provide meaningful logs or configs, e.g.:
  journalctl -p err -b | tail -200 | logllama
  dmesg --level=err | logllama
  tail -n 500 /var/log/nginx/error.log | logllama
  cat docker-compose.yml | logllama --name=docker-compose.yml
  logllama /var/log/syslog /var/log/auth.log
  journalctl -xeu nginx | logllama /etc/nginx/nginx.conf
EOF
  exit 64
fi

# Progress indication for large inputs
# Provides user feedback during processing of substantial data volumes
if [[ "$bytes" -gt 10000 ]]; then
  echo "Analyzing ${bytes} bytes of input..." >&2
fi

# Truncate oversized inputs while preserving most recent (relevant) content
# For logs and diagnostics, the most recent entries are usually most important
if [ "$bytes" -gt "$MAX_BYTES" ]; then
  input="$(printf '%s' "$input" | tail -c "$MAX_BYTES")"
  truncated=$((bytes - MAX_BYTES))
  warn "Input was $bytes bytes; truncated $truncated bytes (kept last $MAX_BYTES)."
fi

# ==============================================================================
# System Information Detection
# ==============================================================================
# Gather actual system information for context-aware troubleshooting
# Dynamic detection works across Linux, macOS, BSD, and other Unix-like systems
# Distro-aware package manager hints enable OS-specific command suggestions

get_system_info() {
    local os kernel distro_id=""
    
    # Basic system information via uname
    if command -v uname >/dev/null 2>&1; then
        os="$(uname -s)"      # Operating system name
        kernel="$(uname -r)"  # Kernel release version
    else
        echo "Unknown System"
        return
    fi
    
    # Enhanced Linux distribution detection
    # This enables package-manager-specific advice in AI responses
    if [[ "$os" == "Linux" ]]; then
        if [[ -f /etc/os-release ]]; then
            # Modern Linux distributions using os-release standard
            distro_id="$(grep '^ID=' /etc/os-release | cut -d= -f2 | tr -d '"' | head -1)"
        elif [[ -f /etc/redhat-release ]]; then
            # Older Red Hat-based systems
            distro_id="rhel"
        elif [[ -f /etc/arch-release ]]; then
            # Arch Linux identification
            distro_id="arch"
        elif [[ -f /etc/debian_version ]]; then
            # Debian and derivatives
            distro_id="debian"
        fi
        
        # Map distribution IDs to package manager hints
        # This allows AI to suggest appropriate commands (apt vs pacman vs dnf)
        case "$distro_id" in
            ubuntu|debian)          distro_id="(apt)" ;;
            arch|manjaro)           distro_id="(pacman)" ;;
            fedora|rhel|centos)     distro_id="(dnf/yum)" ;;
            alpine)                 distro_id="(apk)" ;;
            opensuse*)              distro_id="(zypper)" ;;
            *)                      [[ -n "$distro_id" ]] && distro_id="($distro_id)" ;;
        esac
    elif [[ "$os" == "Darwin" ]]; then
        # macOS - Homebrew is the standard package manager
        distro_id="(brew)"
    elif [[ "$os" == "FreeBSD" ]]; then
        # FreeBSD - pkg is the standard package manager
        distro_id="(pkg)"
    fi
    
    # Format: OS (package-manager) kernel-version
    echo "$os${distro_id:+ $distro_id} $kernel"
}

SYSTEM_INFO="$(get_system_info)"

# ==============================================================================
# STRICT No-Hallucination Prompt Engineering
# ==============================================================================
# Aggressive prevention of false positives with explicit "working system" bias

# User context integration
qhint=""
if [[ -n "$USER_QUERY" ]]; then
  qhint="$(printf '\nAdditional context: %s' "$USER_QUERY")"
fi

# Reasoning depth enhancement
sysline=""
[[ ${LOGL_DEEP} -eq 1 ]] && sysline=$'Verify causal chains; eliminate contradictory evidence.'

# STRICT content-type rules with zero-tolerance for hallucinations
case "$CONTENT_KIND" in
  compose-yaml)
    kind_rules=$'🚫 COMMON HALLUCINATIONS TO AVOID:
- "Missing healthcheck" → OPTIONAL feature
- "No resource limits" → OPTIONAL optimization  
- "Basic configuration" → VALID minimal setup
- "External volumes" → STANDARD pattern
- "No logging config" → DEFAULTS ARE FINE
- "Missing labels" → OPTIONAL metadata
ONLY report: syntax errors, invalid YAML, missing required images, port conflicts, or network misconfigurations.'
    iterative_help=$'To validate actual operation:
docker-compose logs | logllama --query "Service operation status"
docker-compose config | logllama --query "Validated configuration"'
    ;;
    
journald|systemctl-status)
    kind_rules=$'🚫 DO NOT HALLUCINATE PROBLEMS. "active (running)", "loaded", "enabled" are HEALTHY states. "Started", "Reached", "Listening" indicate SUCCESS. 
    
    🚨 BUT MUST RECOGNIZE THESE CLEAR ERRORS AS GENUINE ISSUES:
    - "could not be found", "not found", "failed", "inactive (dead)" 
    - "not-found", "No such file or directory", "error"
    - Service dependency failures, crash reports
    - ANY message containing "could not", "failed", "error", "not found"
    
    When you see these exact phrases, they ARE objective evidence of problems.'
    iterative_help=$'For service diagnostics:
journalctl -u [service] --since "1 hour ago" | logllama
systemctl status [service] --lines=50 | logllama'
    ;;
  dmesg)
    kind_rules=$'🚫 DO NOT HALLUCINATE HARDWARE ISSUES. Many dmesg entries are normal driver loads and kernel events. Only report: driver failures, I/O errors, OOM kills, hardware fault messages, kernel panics, or filesystem corruption warnings.'
    iterative_help=$'For hardware issues:
dmesg --level=err | logllama
journalctl -k --since "today" | logllama'
    ;;
    
  kernel-version)
    kind_rules=$'🚫 THIS IS NORMAL SYSTEM INFORMATION, NOT AN ERROR. Kernel versions indicate a running system. Do not diagnose anything from version strings alone. Version numbers represent normal, healthy system state.'
    iterative_help=$'For actual system issues:
dmesg --level=err | logllama
journalctl -p 3 -b | logllama'
    ;;
    
  *)
    kind_rules=$'🚫 DO NOT HALLUCINATE PROBLEMS. Many system outputs represent normal operation. Configuration differences ≠ problems. Missing optional features ≠ errors. Only report clear, objective evidence of failures or errors.'
    iterative_help=$'For better analysis:
Use --query="[specific concern]" to focus analysis
Filter to errors: grep -i "error\\|failed\\|critical" | logllama'
    ;;
esac

# ULTRA-STRICT prompt with aggressive anti-hallucination measures
prompt="COMPTIA TROUBLESHOOTING ANALYSIS
Steps 1-3 only.$qhint

CONTEXT:
System: $SYSTEM_INFO | Content: $CONTENT_KIND | File: ${INPUT_NAME:-unknown}

🚫 ANTI-HALLUCINATION DIRECTIVES (CRITICAL):
- DEFAULT ASSUMPTION: ALL SYSTEMS ARE HEALTHY UNLESS OBJECTIVE EVIDENCE PROVES OTHERWISE
- BURDEN OF PROOF: REQUIRE CLEAR, UNEQUIVOCAL EVIDENCE BEFORE CLAIMING ANY PROBLEM
- WHEN IN DOUBT: SYSTEM IS HEALTHY
- CONFIGURATION DIFFERENCES ≠ PROBLEMS
- MISSING OPTIONAL FEATURES ≠ ERRORS  
- EXTERNAL CONFIGS ARE VALID PATTERNS
- ONLY REPORT WHAT YOU ACTUALLY SEE IN THE INPUT

🎯 SUCCESS CRITERIA:
- Correctly identify healthy systems as healthy
- Avoid false positives at all costs  
- Provide value even when systems are working correctly
- Educate users about normal system operation patterns

✅ ASSESSMENT CRITERIA:
- If input shows valid config/operation: \"✅ HEALTHY - No issues detected\"
- If uncertain but no clear errors: \"✅ LIKELY HEALTHY - No obvious issues\"
- Only if CLEAR evidence exists: Provide specific problem details
- NEVER invent problems based on missing optional features

📋 RESPONSE TEMPLATES (STRICT HIERARCHY):

A) ✅ HEALTHY (USE IF POSSIBLE)
[System/config appears operational. No objective evidence of failures.]

B) 🔍 INSUFFICIENT EVIDENCE (REQUIRES EXPLICIT JUSTIFICATION)  
[Limited visibility into...] | To gather evidence: [specific commands]

C) 🚨 GENUINE ISSUE (LAST RESORT - REQUIRES IRREFUTABLE EVIDENCE)
1) Problem: [specific, objective issue from input]
2) Theory: [evidence-based cause]
3) Test: [concrete verification]

RULES:
$kind_rules
${sysline}

INPUT ANALYSIS:
$input"

# Dry-run mode for prompt debugging and development
# Allows users to see exactly what will be sent to the AI without making API calls
if [[ "${DRY_RUN:-0}" -eq 1 ]]; then
  printf '%s\n' "$prompt"
  exit 0
fi

# ==============================================================================
# API Communication & Response Handling
# ==============================================================================
# Robust Ollama API integration with proper error handling and cleanup
# Secure JSON construction prevents injection attacks from malicious log content
# Comprehensive error handling with actionable troubleshooting advice

# Safe JSON payload construction using jq
# This prevents JSON injection attacks from log content containing special characters
# jq automatically handles quoting, escaping, and valid JSON structure
payload=$(jq -n \
  --arg model "$MODEL" \
  --arg prompt "$prompt" \
  --argjson stream false \
  '{model: $model, prompt: $prompt, stream: $stream}')

# Temporary file for reliable response handling
# Using temp files preserves curl exit codes and handles large responses safely
# Trap ensures cleanup even if script is interrupted (Ctrl+C, kill, etc.)
resp_file="$(mktemp "${TMPDIR:-/tmp}/logllama.XXXXXX")"
trap 'rc=$?; rm -f "$resp_file"; exit $rc' EXIT INT TERM

# Performance timing for user feedback
start_time=$(date +%s)

# API call with comprehensive error handling
# --fail ensures HTTP errors (4xx, 5xx) return non-zero exit codes
# --show-error displays error details even with --silent
# --max-time prevents infinite hangs from unresponsive servers
if ! curl --fail --show-error --silent \
      --max-time "$TIMEOUT" \
      -H "Content-Type: application/json" \
      -d "$payload" \
      "$OLLAMA_URL/api/generate" >"$resp_file"; then

  error "Failed to reach or use Ollama API"
  cat >&2 <<EOF

Configuration used:
  URL: $OLLAMA_URL
  Timeout: ${TIMEOUT}s
  Model: $MODEL

Troubleshooting steps:
  1. Verify Ollama is running: systemctl status ollama
  2. Confirm model is installed: ollama list
  3. Test API manually: curl $OLLAMA_URL/api/tags
  4. Check model loading: curl -s $OLLAMA_URL/api/tags | jq '.models[].name'
  5. Network check for remote Ollama

Common issues:
  - Model still downloading (check: ollama list)
  - Insufficient memory (most models need 4-8GB+)
  - Port 11434 blocked by firewall
  - Ollama service crashed (check: journalctl -u ollama)
EOF
  exit 69
fi

# Response timing feedback
end_time=$(date +%s)
duration=$((end_time - start_time))
echo "Analysis completed in ${duration}s" >&2

# Response validation before processing
# Critical: Do NOT use '.response?' - the '?' would bypass validation!
# Ollama API always returns 'response' field on success, so its absence indicates problems
if ! jq -e '.response' <"$resp_file" >/dev/null 2>&1; then
  error "Ollama returned unexpected JSON format"
  cat >&2 <<EOF

This usually means:
  - Model isn't loaded (check: ollama list)
  - API version mismatch (update Ollama)
  - Model ran out of memory during generation

Raw response from Ollama:
EOF
  # Show raw response to aid debugging, even if malformed
  cat "$resp_file" >&2
  exit 65
fi

# Clean output of AI response
# -r (raw-output) strips JSON encoding and converts \n to actual newlines
jq -r '.response' <"$resp_file"

# END
# ==============================================================================