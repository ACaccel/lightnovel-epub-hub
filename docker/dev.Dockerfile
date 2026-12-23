# Toolchain image for format/analyze/test; not used in production.
# Same dart image as the production Dockerfile: the analyzer and the Dart
# version must match what ships; move both together. The Windows CI job pins
# the same Dart version in ci.yml. scripts/check.sh fails when any of the
# three differ.
FROM dart:stable@sha256:5785392039a40391f13e9c437676e9801b2457e9345d62d262e00b4ac6c4b591
RUN apt-get update \
    && apt-get install -y --no-install-recommends opencc libsqlite3-dev \
    && rm -rf /var/lib/apt/lists/*
