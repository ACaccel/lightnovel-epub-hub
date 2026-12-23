# syntax=docker/dockerfile:1
# docker/dev.Dockerfile pins the same dart image; move both together.
FROM dart:stable@sha256:5785392039a40391f13e9c437676e9801b2457e9345d62d262e00b4ac6c4b591 AS build
WORKDIR /src
COPY pubspec.yaml pubspec.lock ./
RUN dart pub get --enforce-lockfile
COPY bin bin
COPY lib lib
COPY engines/bilinovel /out/engines/bilinovel
RUN dart pub get --offline --enforce-lockfile \
    && for t in server job smoke; do \
         dart build cli --verbosity=error -t bin/$t.dart -o /tmp/build-$t \
         && mkdir -p /out/bin /out/lib \
         && cp /tmp/build-$t/bundle/bin/* /out/bin/ \
         && cp /tmp/build-$t/bundle/lib/* /out/lib/; \
       done \
    && dart build cli --verbosity=error -t bin/engine_bilinovel.dart -o /tmp/build-engine \
    && mkdir -p /out/engines/bilinovel \
    && cp -r /tmp/build-engine/bundle/bin /tmp/build-engine/bundle/lib /out/engines/bilinovel/ \
    && sed -n '/^  bili_novel_packer:/,/^  [a-z]/s/^ *ref: "\(.*\)"/\1/p' pubspec.lock \
       | head -1 > /out/UPSTREAM_VERSION \
    && test -s /out/UPSTREAM_VERSION

# Builds every engine whose manifest says runtime "python": its own venv
# from requirements.txt and the upstream checkout at the pinned ref (see
# docs/engines.md). Same base as the runtime stage so the venv's interpreter
# path and Python version match once python3 is installed there.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS engines-python
RUN apt-get update \
    && apt-get install -y --no-install-recommends python3 python3-venv git ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY engines /src/engines
RUN set -e; mkdir -p /app/engines; \
    for dir in /src/engines/*/; do \
      id=$(basename "$dir"); \
      field() { python3 -c 'import functools,json,sys; print(functools.reduce(lambda v, k: v[k], sys.argv[2:], json.load(open(sys.argv[1]))))' "$dir/engine.json" "$@"; }; \
      [ "$(field runtime)" = python ] || continue; \
      out=/app/engines/$id; cp -r "$dir" "$out"; \
      git init -q "$out/upstream"; \
      git -C "$out/upstream" fetch -q --depth 1 "$(field upstream repo)" "$(field upstream ref)"; \
      git -C "$out/upstream" checkout -q FETCH_HEAD; \
      rm -rf "$out/upstream/.git"; \
      python3 -m venv "$out/venv"; \
      "$out/venv/bin/pip" install --no-cache-dir --disable-pip-version-check -q --require-hashes --only-binary=:all: -r "$out/requirements.txt"; \
    done

# Each launcher in bin/ loads its AOT snapshot from ../lib/.
# Same Debian release as the dart image so the AOT binaries' glibc matches.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
# The dart sqlite3 package opens the unversioned libsqlite3.so, which only
# the -dev package ships; the symlink replaces it.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates opencc libsqlite3-0 python3 \
    && ln -s "$(ls /usr/lib/*/libsqlite3.so.0)" "$(dirname "$(ls /usr/lib/*/libsqlite3.so.0)")/libsqlite3.so" \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /out/ /app/
COPY --from=engines-python /app/engines/ /app/engines/
COPY web /app/web
COPY seed /app/seed
COPY LICENSE THIRD_PARTY_NOTICES /app/
ENV HOST=0.0.0.0 \
    PORT=8445 \
    DATA_DIR=/data \
    WEB_DIR=/app/web \
    JOB_BIN=/app/bin/job \
    ENGINES_DIR=/app/engines \
    CATALOG_SEED=/app/seed/catalog.json.gz \
    PYTHONDONTWRITEBYTECODE=1 \
    UPSTREAM_VERSION_FILE=/app/UPSTREAM_VERSION
USER 1000:1000
EXPOSE 8445
CMD ["/app/bin/server"]
