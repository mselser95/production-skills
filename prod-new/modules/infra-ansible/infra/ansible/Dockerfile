# Control-node image: the pinned toolchain, installed from the lock only.
# Base is the multi-arch INDEX digest (see image.lock); never a bare tag.
FROM python:3.13-slim-bookworm@sha256:f0fa218d5b06f9b9235024fa061cde2cb141f726de52134471053d2d9b5324a3
ENV PIP_DISABLE_PIP_VERSION_CHECK=1 UV_LOCKED=1 UV_PROJECT_ENVIRONMENT=/opt/venv \
    PATH=/opt/venv/bin:$PATH ANSIBLE_FORCE_COLOR=0 HOME=/tmp ANSIBLE_HOME=/tmp/.ansible
WORKDIR /opt/ansible
COPY ci/uv-requirements.txt ./ci/uv-requirements.txt
RUN pip install --no-cache-dir --require-hashes --only-binary=:all: -r ci/uv-requirements.txt
COPY pyproject.toml uv.lock ./
RUN uv sync --locked --no-install-project --no-cache
# Playbooks are mounted at /work at run time; the image carries tools only.
WORKDIR /work
USER 1000:1000
