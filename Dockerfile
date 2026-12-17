# ── Stage 1: MakeHuman runtime data ──────────────────────────────────────────
# The MakeHuman data is deliberately excluded from Git because it contains
# large binary assets. Fetch the source targets and compile the binary archive
# while building the deploy image, instead of relying on a local bind mount.
ARG MAKEHUMAN_REPOSITORY=https://github.com/makehumancommunity/makehuman.git
ARG MAKEHUMAN_REF=a8bc2d54ff0ac92e78ff71431b1023eda42bf482

FROM python:3.11-slim AS makehuman-data

ARG MAKEHUMAN_REPOSITORY
ARG MAKEHUMAN_REF

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        git \
    && rm -rf /var/lib/apt/lists/* \
    && python -m pip install --no-cache-dir numpy==1.26.4

RUN set -eux; \
    git clone \
        --depth=1 \
        --filter=blob:none \
        --sparse \
        "${MAKEHUMAN_REPOSITORY}" /tmp/makehuman; \
    cd /tmp/makehuman; \
    git fetch --depth=1 origin "${MAKEHUMAN_REF}"; \
    git checkout --detach "${MAKEHUMAN_REF}"; \
    git sparse-checkout set --no-cone \
        /makehuman/compile_targets.py \
        /makehuman/makehuman.py \
        /makehuman/core/algos3d.py \
        /makehuman/lib/getpath.py \
        /makehuman/lib/log.py \
        /makehuman/lib/core.py \
        /makehuman/lib/xdg_parser.py \
        /makehuman/data/targets \
        /makehuman/data/3dobjs/base.obj \
        /makehuman/data/modifiers/modeling_modifiers.json \
        /makehuman/data/modifiers/measurement_modifiers.json; \
    cd /tmp/makehuman/makehuman; \
    PYTHONPATH=.:./core:./lib python compile_targets.py; \
    mkdir -p \
        /makehuman-data/targets \
        /makehuman-data/3dobjs \
        /makehuman-data/modifiers; \
    cp data/targets.npz /makehuman-data/targets/targets.npz; \
    cp data/3dobjs/base.obj /makehuman-data/3dobjs/base.obj; \
    cp data/modifiers/modeling_modifiers.json /makehuman-data/modifiers/; \
    cp data/modifiers/measurement_modifiers.json /makehuman-data/modifiers/; \
    test -s /makehuman-data/targets/targets.npz; \
    test -s /makehuman-data/3dobjs/base.obj; \
    test -s /makehuman-data/modifiers/modeling_modifiers.json; \
    test -s /makehuman-data/modifiers/measurement_modifiers.json

# ── Stage 2: dependencies ────────────────────────────────────────────────────
# Use a full image to compile scipy and other C-extension packages,
# then copy only the installed site-packages into the slim runtime image.
FROM python:3.11-slim AS builder

WORKDIR /build

# Install build tools needed to compile scipy, numpy, and trimesh extensions
RUN apt-get update && apt-get install -y --no-install-recommends \
        gcc \
        g++ \
        gfortran \
        libopenblas-dev \
        pkg-config \
    && rm -rf /var/lib/apt/lists/*

# Copy and install dependencies — excluding dev tools (pytest, ruff, pyright)
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install \
    $(grep -v '^\s*#' requirements.txt | grep -v 'pytest' | grep -v 'ruff' | grep -v 'pyright')


# ── Stage 3: runtime ──────────────────────────────────────────────────────────
FROM python:3.11-slim AS runtime

WORKDIR /app

# Copy installed packages from builder
COPY --from=builder /install /usr/local

# Copy application source
COPY anchor_map.py     .
COPY config.py         .
COPY errors.py         .
COPY health.py         .
COPY main.py           .
COPY models.py         .
COPY worker.py         .
COPY pipeline/         pipeline/
COPY storage/          storage/
COPY vendor/makehuman/ vendor/makehuman/

# Restore the data fetched in the first stage. The repository copy contains
# the MakeHuman Python stubs; this stage supplies the ignored binary assets.
COPY --from=makehuman-data /makehuman-data/ vendor/makehuman/data/

# MakeHuman data directory — the large binary assets are baked into the image
# by the makehuman-data stage above. The path is also used by the vendored
# getpath.py stub via MAKEHUMAN_DATA_PATH.
ENV MAKEHUMAN_DATA_PATH=/app/vendor/makehuman/data

# Health check port
EXPOSE 8081

# Run as non-root for security
RUN useradd --no-create-home --shell /bin/false seam
USER seam

CMD ["python", "main.py"]
