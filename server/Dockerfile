# The helper, the phones' front door and port-sync, for the Docker install on Linux. The image is only what they run
# on: Python, Docker's CLI with its compose plugin (the helper and port-sync restart containers, and the helper starts
# the VPN's again), ffmpeg (a book's files joined into one for the phones) and qrencode (setup's pairing code). Setup
# runs compose from this image too, as another version reckons every container changed and would make them again, so
# the computer needs only Docker Engine. setup.py builds it with `docker build`, as compose.yml has no build. Their
# code is in the state folder, mounted at its own path, so running setup again updates it without a new image.
FROM docker:29-cli@sha256:f65e9c50deb9606383e317aabf6ea5336a5e81721ff038de7ec988b998a6336c AS docker

FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg qrencode && rm -rf /var/lib/apt/lists/*
COPY --from=docker /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker /usr/local/libexec/docker/cli-plugins/docker-compose /usr/local/libexec/docker/cli-plugins/docker-compose
# The host's /run is mounted at /run/host: the Tailscale CLI finds tailscaled's socket at its usual path through this.
RUN ln -s /run/host/tailscale /run/tailscale
