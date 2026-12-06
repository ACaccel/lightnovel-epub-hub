# syntax=docker/dockerfile:1
FROM dart:stable@sha256:5785392039a40391f13e9c437676e9801b2457e9345d62d262e00b4ac6c4b591 AS build
WORKDIR /src
COPY pubspec.yaml pubspec.lock ./
RUN dart pub get
COPY bin bin
COPY lib lib
RUN dart pub get --offline \
    && for t in server job smoke; do \
         dart build cli --verbosity=error -t bin/$t.dart -o /tmp/build-$t \
         && mkdir -p /out/bin /out/lib \
         && cp /tmp/build-$t/bundle/bin/* /out/bin/ \
         && cp /tmp/build-$t/bundle/lib/* /out/lib/; \
       done \
    && sed -n '/^  bili_novel_packer:/,/^  [a-z]/s/^ *ref: "\(.*\)"/\1/p' pubspec.lock \
       | head -1 > /out/UPSTREAM_VERSION \
    && test -s /out/UPSTREAM_VERSION

# Each launcher in bin/ loads its AOT snapshot from ../lib/.
# Same Debian release as the dart image so the AOT binaries' glibc matches.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates opencc libsqlite3-dev \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /out/ /app/
COPY web /app/web
ENV HOST=0.0.0.0 \
    PORT=8445 \
    DATA_DIR=/data \
    WEB_DIR=/app/web \
    JOB_BIN=/app/bin/job \
    UPSTREAM_VERSION_FILE=/app/UPSTREAM_VERSION
USER 1000:1000
EXPOSE 8445
CMD ["/app/bin/server"]
