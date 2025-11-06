# Ollama Docker Setup

Ollama can be installed in multiple ways, but this guide uses **Docker** for its Infrastructure as Code benefits:
- **Reproducible** — Same setup works on any machine
- **Isolated** — Won't conflict with system packages
- **Declarative** — Configuration is version-controlled
- **GPU-ready** — Built-in NVIDIA support

---

## Prerequisites

1. **Docker & Docker Compose**
```bash
   # Verify installation
   docker --version
   docker compose version
```

2. **NVIDIA Container Toolkit** (for GPU support)
```bash
   # Install on Ubuntu/Debian
   sudo apt update
   sudo apt install -y nvidia-container-toolkit
   sudo systemctl restart docker
   
   # Verify GPU access
   docker run --rm --gpus all nvidia/cuda:12.0.0-base-ubuntu22.04 nvidia-smi
```

3. **Create directory structure**
```bash
   sudo mkdir -p /opt/docker/ollama/ollama_data
   cd /opt/docker/ollama
```

---

## Configuration

Create `docker-compose.yml`:
```yaml
services:
  ollama:
    image: ollama/ollama:latest
    container_name: ollama
    ports:
      - "11434:11434"
    environment:
      # Keep models in memory for 15 minutes after last use
      - OLLAMA_KEEP_ALIVE=15m
      # Process one request at a time (prevents memory issues)
      - OLLAMA_NUM_PARALLEL=1
      # Enable GPU access
      - NVIDIA_VISIBLE_DEVICES=all
      - NVIDIA_DRIVER_CAPABILITIES=compute,utility
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: all
              capabilities: [gpu]
    volumes:
      # Persist downloaded models
      - ./ollama_data:/root/.ollama
    healthcheck:
      # Verify Ollama is responding
      test: ["CMD", "ollama", "list"]
      interval: 30s
      timeout: 10s
      start_period: 60s
      retries: 5
    restart: unless-stopped

  ollama-warmup:
    image: curlimages/curl:8.10.1
    container_name: ollama-warmup
    depends_on:
      ollama:
        condition: service_healthy
    environment:
      - O_URL=http://ollama:11434
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        set -e
        echo "[$(date -Iseconds)] Starting warmup..."
        
        # Pull models if not already present (idempotent)
        for model in mistral:latest llama3.2:latest; do
          echo "Pulling $$model..."
          curl -fsS -H "Content-Type: application/json" \
            -d "{\"name\":\"$$model\",\"stream\":false}" \
            "$${O_URL}/api/pull" >/dev/null
        done
        
        # Warm models (loads into VRAM for fast first response)
        for model in mistral:latest llama3.2:latest; do
          echo "Warming $$model..."
          curl -fsS -H "Content-Type: application/json" \
            -d "{\"model\":\"$$model\",\"prompt\":\"hi\",\"stream\":false,\"options\":{\"num_predict\":8}}" \
            "$${O_URL}/api/generate" >/dev/null
        done
        
        echo "[$(date -Iseconds)] Warmup complete!"
    restart: "no"  # Run once and exit
```

---

## Deployment
```bash
cd /opt/docker/ollama

# Start services
docker compose up -d

# Watch warmup progress
docker logs -f ollama-warmup

# Verify both containers are running
docker ps
```

Expected output:
```
CONTAINER ID   IMAGE                     STATUS
abc123def456   ollama/ollama:latest      Up 2 minutes (healthy)
xyz789ghi012   curlimages/curl:8.10.1    Exited (0) 30 seconds ago
```

---

## Usage

### Test the API
```bash
# List available models
curl http://localhost:11434/api/tags | jq '.models[].name'

# Generate text
curl -X POST http://localhost:11434/api/generate \
  -H "Content-Type: application/json" \
  -d '{"model":"mistral","prompt":"Why is the sky blue?","stream":false}' \
  | jq -r '.response'
```

### Use with logllama
```bash
# Analyze logs
journalctl -n 100 | logllama.sh

# With custom model
MODEL=llama3.2 dmesg | logllama.sh
```

---

## Management

### Add/Remove Models

Edit the `ollama-warmup` service in `docker-compose.yml`:
```yaml
# Change this line:
for model in mistral:latest llama3.2:latest; do

# To include more models:
for model in mistral:latest llama3.2:latest codellama:latest phi3:latest; do
```

Then restart:
```bash
docker compose up -d --force-recreate ollama-warmup
```

### View Logs
```bash
# Ollama logs
docker logs ollama

# Last 50 lines
docker logs ollama --tail 50

# Follow live
docker logs -f ollama
```

### Check Resource Usage
```bash
# GPU utilization
docker exec ollama nvidia-smi

# Container stats
docker stats ollama
```

### Restart Services
```bash
# Restart everything
docker compose restart

# Restart only Ollama (models will auto-reload)
docker restart ollama
```

---

## Troubleshooting

### Warmup Failed
```bash
# Check warmup logs
docker logs ollama-warmup

# Manually re-run warmup
docker compose up ollama-warmup --force-recreate
```

### Models Not Loading
```bash
# Check available disk space
df -h /opt/docker/ollama/ollama_data

# Check VRAM (need 4-8GB+ for most models)
docker exec ollama nvidia-smi

# List downloaded models
docker exec ollama ollama list
```

### Port Already in Use
```bash
# Check what's using port 11434
sudo lsof -i :11434

# Change port in docker-compose.yml
ports:
  - "11435:11434"  # Use 11435 instead

# Update logllama.sh
export OLLAMA_URL=http://localhost:11435
```

### GPU Not Detected
```bash
# Verify nvidia-container-toolkit
docker run --rm --gpus all nvidia/cuda:12.0.0-base-ubuntu22.04 nvidia-smi

# If error, reinstall toolkit
sudo apt install --reinstall nvidia-container-toolkit
sudo systemctl restart docker
```

---

## Customization

### Environment Variables

Common adjustments in `docker-compose.yml`:
```yaml
environment:
  # Keep models loaded longer (reduces reload frequency)
  - OLLAMA_KEEP_ALIVE=30m
  
  # Allow multiple concurrent requests (needs more VRAM)
  - OLLAMA_NUM_PARALLEL=2
  
  # Debug logging
  - OLLAMA_DEBUG=1
```

### Resource Limits

Prevent Ollama from consuming all system resources:
```yaml
deploy:
  resources:
    limits:
      memory: 16G  # Maximum RAM
    reservations:
      memory: 8G   # Minimum RAM
      devices:
        - driver: nvidia
          count: all
          capabilities: [gpu]
```

---

## Backup & Restore

### Backup Models
```bash
# Create tarball of all downloaded models
sudo tar -czf ollama-models-backup.tar.gz /opt/docker/ollama/ollama_data

# Copy to another machine
scp ollama-models-backup.tar.gz user@newhost:/tmp/
```

### Restore Models
```bash
# Extract on new machine
sudo tar -xzf ollama-models-backup.tar.gz -C /

# Start Ollama
cd /opt/docker/ollama
docker compose up -d
```

---

## Monitoring

### Health Checks
```bash
# Manual health check
curl -f http://localhost:11434/api/tags >/dev/null && echo "Healthy" || echo "Unhealthy"

# Docker health status
docker inspect ollama --format='{{.State.Health.Status}}'
```

### Prometheus Metrics (Optional)

Ollama doesn't expose Prometheus metrics natively, but you can add a sidecar:
```yaml
  ollama-exporter:
    image: prom/blackbox-exporter:latest
    container_name: ollama-exporter
    ports:
      - "9115:9115"
    volumes:
      - ./blackbox.yml:/config/blackbox.yml
    command:
      - '--config.file=/config/blackbox.yml'
```

---

## Uninstall
```bash
# Stop and remove containers
docker compose down

# Remove images
docker rmi ollama/ollama:latest curlimages/curl:8.10.1

# Remove data (WARNING: Deletes all models!)
sudo rm -rf /opt/docker/ollama
```

---

## References

- [Ollama Documentation](https://github.com/ollama/ollama/blob/main/docs/README.md)
- [Ollama Docker Hub](https://hub.docker.com/r/ollama/ollama)
- [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/install-guide.html)
- [logllama.sh](./logllama.sh) — Log analysis tool using Ollama
