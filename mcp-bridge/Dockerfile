# syntax=docker/dockerfile:1
FROM golang:1.24-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd ./cmd
COPY internal ./internal
ARG VERSION=0.1.0
RUN CGO_ENABLED=0 GOFLAGS=-trimpath go build -ldflags="-s -w -X github.com/EnigmaCurry/d.rymcg.tech/mcp-bridge/internal/version.Version=${VERSION}" \
      -o /out/mcp-bridge ./cmd/mcp-bridge

FROM scratch
COPY --from=build /out/mcp-bridge /mcp-bridge
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/mcp-bridge"]
