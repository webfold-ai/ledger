# syntax=docker/dockerfile:1
# Build context = the fork source AT THE RELEASE COMMIT (deploy/build.sh arranges that with `git archive`); this Dockerfile lives under
# deploy/ and is passed with -f. Base images are pinned by registry index digest.
FROM docker.io/library/golang:1.25-alpine@sha256:1ae0735f00daffa3aaf1363a5184c0d2dc55c78e3db4ec70241cdac97bf84b59 AS build
ARG LEDGER_VERSION
ARG LEDGER_COMMIT
ARG GIT_PATH=github.com/formancehq/ledger
RUN test -n "$LEDGER_VERSION" && test -n "$LEDGER_COMMIT"
WORKDIR /src
COPY . .
# Same ldflags as the upstream Earthfile (Version, BuildDate, Commit), static binary, trimmed paths.
RUN CGO_ENABLED=0 go build -trimpath -o /out/ledger \
      -ldflags="-s -w -X ${GIT_PATH}/cmd.Version=${LEDGER_VERSION} -X ${GIT_PATH}/cmd.BuildDate=0 -X ${GIT_PATH}/cmd.Commit=${LEDGER_COMMIT}" .

FROM docker.io/library/alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f
ARG LEDGER_VERSION
ARG LEDGER_COMMIT
LABEL org.opencontainers.image.title="webfold ledger (Formance Ledger built from the webfold-ai/ledger fork)" \
      org.opencontainers.image.version="${LEDGER_VERSION}" \
      org.opencontainers.image.revision="${LEDGER_COMMIT}" \
      org.opencontainers.image.source="https://github.com/webfold-ai/ledger"
RUN adduser -D -u 10001 ledger
COPY --from=build /out/ledger /usr/bin/ledger
USER 10001
ENV OTEL_SERVICE_NAME=ledger
ENTRYPOINT ["/usr/bin/ledger"]
CMD ["serve"]
