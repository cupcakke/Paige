FROM python:3.11-slim AS base

# Install system dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    libpq-dev \
    gcc \
    g++ \
    libmagic1 \
    libmagic-dev \
    tesseract-ocr \
    libtesseract-dev \
    poppler-utils \
    libxml2-dev \
    libxslt1-dev \
    curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Install Python dependencies first (cached layer)
COPY requirements.txt .
RUN pip install --no-cache-dir --upgrade pip && \
    pip install --no-cache-dir -r requirements.txt

# Install Playwright browsers for browser automation
RUN pip install --no-cache-dir playwright && \
    playwright install chromium --with-deps || true

# Copy application source
COPY . .

# Create sandbox directory
RUN mkdir -p /tmp/agentos_sandbox

# Non-root user for security
RUN useradd --create-home --shell /bin/bash agentos && \
    chown -R agentos:agentos /app /tmp/agentos_sandbox

USER agentos

# Healthcheck
HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
    CMD curl -f http://localhost:8000/health/ || exit 1

EXPOSE 8000

CMD ["uvicorn", "api.main:app", "--host", "0.0.0.0", "--port", "8000", \
     "--workers", "4", "--loop", "uvloop", "--http", "httptools"]
