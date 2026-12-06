# Toolchain image for format/analyze/test; not used in production.
FROM dart:stable
RUN apt-get update \
    && apt-get install -y --no-install-recommends opencc libsqlite3-dev \
    && rm -rf /var/lib/apt/lists/*
