# LogLlama

**Because grep deserves a brain.**

AI-powered log analysis using local Ollama LLMs. Built for sysadmins who want actionable insights without sending logs to the cloud.

[![GitHub stars](https://img.shields.io/github/stars/ryslabprojects/logllama?style=social)](https://github.com/ryslabprojects/logllama)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

---

## Quick Start
```bash
# 1. Start Ollama
docker compose up -d

# 2. Install logllama
sudo curl -fsSL -o /usr/local/bin/logllama \
  https://raw.githubusercontent.com/ryslabprojects/logllama/main/logllama.sh
sudo chmod +x /usr/local/bin/logllama

# 3. Try it
journalctl --since "10 min ago" | tail -50 | logllama
```

That's it.

---

## Why LogLlama?

**Traditional log analysis:**
```bash
$ journalctl -u ssh | grep -i error | less
# Now spend 20 minutes reading cryptic error codes...
```

**With LogLlama:**
```bash
$ journalctl -u ssh | logllama
ERRORS: SSH failed - invalid user 'admin' from 10.10.10.24
ROOT CAUSE: Brute force attack
ACTIONS: 1. Block IP  2. Install fail2ban  3. Check auth.log
```

Privacy-first (runs locally), works offline, no API keys needed.

---

## Features

- **100% Local** - Your logs never leave your machine
- **Actionable** - Get specific commands and file paths, not vague suggestions
- **Fast** - Instant feedback with proper error handling
- **Terminal-Native** - Colors that auto-disable when piped
- **Flexible** - Works with any Ollama model (mistral, llama3, phi, etc.)
- **Zero Config** - Sensible defaults, customize via env vars
- **Universal** - Linux, macOS, WSL, BSD. If it has bash, it works

---

## Ollama Setup with Docker

The easiest way to run Ollama with GPU support:
```bash
# Clone repo (includes docker-compose.yml)
git clone https://github.com/ryslabprojects/logllama.git
cd logllama

# Start Ollama with GPU support
docker compose up -d

# Wait for models to download (first time only)
docker compose logs -f ollama-warmup

# Test it works
curl -s http://localhost:11434/api/tags | jq '.models[].name'
```
```

See [docker-compose.yml](docker-compose.yml) for configuration details.

---

## Installation

### Quick Install (Recommended)
```bash
# Download and install
sudo curl -fsSL -o /usr/local/bin/logllama \
  https://raw.githubusercontent.com/ryslabprojects/logllama/main/logllama.sh
sudo chmod +x /usr/local/bin/logllama

# Verify
logllama --help
```

### Install from Source
```bash
# Clone repository
git clone https://github.com/ryslabprojects/logllama.git
cd logllama

# Install dependencies
sudo apt install curl jq  # Debian/Ubuntu
# or: brew install curl jq  # macOS

# Install script
sudo make install

# Verify
logllama --help
```

---

## Requirements

- **Ollama** running locally or remotely (see Docker setup above)
- **Models** - at least one model pulled (default: `mistral`)
- **Dependencies:**
```bash
  # Debian/Ubuntu
  sudo apt install curl jq
  
  # macOS
  brew install curl jq
  
  # Arch Linux
  sudo pacman -S curl jq
```

---

## Usage Examples

Analyze the last 200 lines of a systemd service log:
```bash
journalctl -xeu ssh.service | tail -200 | logllama
```

Summarize kernel errors:
```bash
dmesg --level=err | logllama
```

Watch a live service log stream:
```bash
tail -f /var/log/nginx/error.log | logllama
```

Custom model and timeout:
```bash
MODEL=llama3 TIMEOUT=120 journalctl -xeu docker.service | logllama
```

---

## Configuration

You can customize behavior with environment variables:

| Variable | Default | Description |
|----------|---------|-------------|
| MODEL | mistral | Ollama model to use |
| OLLAMA_URL | http://localhost:11434 | Ollama API endpoint |
| MAX_BYTES | 131072 (128 KiB) | Max input size before truncation |
| TIMEOUT | 60 seconds | Request timeout |

Example:
```bash
MODEL=llama3 OLLAMA_URL=http://localhost:11434 logllama < /var/log/syslog
```

---

## Example Output
```bash
$ dmesg --level=err | logllama
```

Response:
```
ERRORS:
- SSHD repeatedly failed with "Invalid user" attempts from 10.10.10.24
- Failed password for invalid user admin (5 attempts)

ROOT CAUSE:
- Brute-force SSH login attempts from external IP

ACTIONS:
1. Block IP with: sudo ufw deny from 10.10.10.24
2. Install fail2ban: sudo apt install fail2ban
3. Review recent auth attempts: journalctl -u ssh | grep Failed
```

---

## Troubleshooting

**Ollama not reachable:**
```bash
# Check if Ollama is running
docker compose ps
curl http://localhost:11434/api/tags

# Check logs
docker compose logs ollama
```

**Model not found:**
```bash
# List available models
ollama list
docker exec ollama ollama list

# Pull a model
docker exec ollama ollama pull mistral
```

**Slow responses:**
- Try smaller models: `MODEL=phi logllama`
- Increase timeout: `TIMEOUT=120 logllama`

---

## Pro Tips

Integrate logllama into your daily troubleshooting:
```bash
alias jl="journalctl -xeu"
alias ai="logllama"

jl ssh.service | tail -100 | ai
```

---

## Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 64 | Usage error (no or empty input) |
| 65 | Invalid data / malformed JSON |
| 69 | Ollama unreachable or model not found |
| 127 | Missing dependency (curl or jq) |

---

## Contributing

Found a bug? Have an idea? [Open an issue](https://github.com/ryslabprojects/logllama/issues)!

Pull requests welcome for:
- New examples
- Documentation improvements
- Bug fixes

---

## Support

If you find LogLlama useful:
- Star the repo
- Report bugs
- Share your use cases

---

## License

MIT License © 2025 Ryan Nisly

Free to use, modify, and distribute. See [LICENSE](LICENSE) for details.
