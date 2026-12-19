# Build/test environment for the 802.1X stack.
# Ubuntu 24.04 matches the target cloud VM. Works on Apple Silicon (arm64)
# and Intel Macs without changes.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
        freeradius freeradius-ldap freeradius-utils \
        slapd ldap-utils \
        eapoltest \
        hostapd wpasupplicant iw rfkill kmod \
        openssl ca-certificates procps iproute2 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/wifi-auth
COPY . /opt/wifi-auth

ENTRYPOINT ["/opt/wifi-auth/scripts/entrypoint.sh"]
CMD ["test"]
