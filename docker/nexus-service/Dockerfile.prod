# ── Build stage ──────────────────────────────────────────────────────────────
FROM golang:1.24-alpine AS builder

RUN apk --no-cache add gcc musl-dev

WORKDIR /app

COPY go.mod go.sum ./
RUN go mod download

COPY . .

RUN CGO_ENABLED=1 GOOS=linux go build -o /nexus-service ./cmd/nexus-service/main.go
RUN CGO_ENABLED=1 GOOS=linux go build -o /nexus-migrate ./cmd/migrate/main.go

# ── Runtime stage ─────────────────────────────────────────────────────────────
FROM alpine:3.20

RUN apk --no-cache add ca-certificates tzdata musl

WORKDIR /app

COPY --from=builder /nexus-service .
COPY --from=builder /nexus-migrate .

EXPOSE 8100

ENTRYPOINT ["/app/nexus-service"]
