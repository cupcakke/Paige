FROM vlang:latest AS builder

WORKDIR /app
COPY . .
RUN v -o /tmp/agentos_server .

FROM debian:bookworm-slim AS runtime

RUN apt-get update && apt-get install -y --no-install-recommends \
    libpq5 \
    ca-certificates \
    curl \
    tesseract-ocr \
    poppler-utils \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=builder /tmp/agentos_server /usr/local/bin/agentos_server
COPY . .

RUN mkdir -p /tmp/agentos_sandbox

RUN useradd --create-home --shell /bin/bash agentos && \
    chown -R agentos:agentos /app /tmp/agentos_sandbox

USER agentos

HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
    CMD curl -f http://localhost:8000/health/ || exit 1

EXPOSE 8000

CMD ["agentos_server"]
