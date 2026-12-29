FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

# The base contains Debian's archive signing keys. Keep signature and package
# hash verification enabled for the fixed snapshot after its expiry date.
RUN set -eu; \
    printf '%s\n' 'deb [check-valid-until=no signed-by=/usr/share/keyrings/debian-archive-keyring.pgp] http://snapshot.debian.org/archive/debian/20261220T000000Z/ trixie main' 'deb [check-valid-until=no signed-by=/usr/share/keyrings/debian-archive-keyring.pgp] http://snapshot.debian.org/archive/debian-security/20261220T000000Z/ trixie-security main' > /etc/apt/sources.list; \
    rm /etc/apt/sources.list.d/debian.sources; \
    apt-get -o Acquire::Retries=3 update; \
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
        ca-certificates curl g++ make patch pkg-config python3 unzip xz-utils; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

WORKDIR /quill
ENV PATH="/quill/.tools:${PATH}"

# Lock the resolved package set including transitive development headers.
RUN dpkg-query -W > /tmp/packages && LC_ALL=C sort /tmp/packages > /usr/local/share/quill-packages && \
    echo '505a8bb1978aebdcc7d0ecd9b7fa1ee01b93d60526c63b936ce8dc86fff60a0e  /usr/local/share/quill-packages' | sha256sum -c - && rm /tmp/packages
