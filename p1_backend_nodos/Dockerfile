# Step 1: Build binary using official Go image
FROM golang:1.26-alpine AS builder

WORKDIR /app

COPY . .
RUN go mod tidy

# Build static binary into a distinct filename (/app/nodos)
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-w -s" -o /app/nodos .

# Step 2: Create minimal final image
FROM alpine:3.19

WORKDIR /app

COPY --from=builder /app/nodos /app/nodos

EXPOSE 8080

ENTRYPOINT ["/app/nodos"]
