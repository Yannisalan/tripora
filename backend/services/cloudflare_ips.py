"""Cloudflare's published edge IP ranges (data only).

Source: https://www.cloudflare.com/ips-v4 and https://www.cloudflare.com/ips-v6
(list as published; Cloudflare changes it rarely). Copied 2026-12-16 —
verify against the source before relying on it for any trust decision.

Currently used ONLY by the client-IP *observation* (services/proxy_observation.py)
to label forwarded-header entries. A stale list can only mislabel an entry
in the statistics; it does not change which IP the application uses.
"""

import ipaddress

CLOUDFLARE_IPV4 = (
    "173.245.48.0/20",
    "103.21.244.0/22",
    "103.22.200.0/22",
    "103.31.4.0/22",
    "141.101.64.0/18",
    "108.162.192.0/18",
    "190.93.240.0/20",
    "188.114.96.0/20",
    "197.234.240.0/22",
    "198.41.128.0/17",
    "162.158.0.0/15",
    "104.16.0.0/13",
    "104.24.0.0/14",
    "172.64.0.0/13",
    "131.0.72.0/22",
)

CLOUDFLARE_IPV6 = (
    "2400:cb00::/32",
    "2606:4700::/32",
    "2803:f800::/32",
    "2405:b500::/32",
    "2405:8100::/32",
    "2a06:98c0::/29",
    "2c0f:f248::/32",
)

CLOUDFLARE_NETWORKS = tuple(
    ipaddress.ip_network(cidr) for cidr in CLOUDFLARE_IPV4 + CLOUDFLARE_IPV6
)


def is_cloudflare(address):
    """True when ``address`` (an ipaddress object) is in a Cloudflare range."""
    return any(
        address.version == net.version and address in net
        for net in CLOUDFLARE_NETWORKS
    )
