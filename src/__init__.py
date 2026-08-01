"""Package init — runs before any submodule, which is the point.

uv's standalone Python ships without a system CA bundle, so TLS to discord.com
fails with CERTIFICATE_VERIFY_FAILED. OpenSSL reads SSL_CERT_FILE, so pointing it
at certifi fixes every client in the process.

This must happen before `import aiohttp`: recent aiohttp builds its default SSL
context at module import time, so setting the variable afterwards has no effect.
Importing this package first is what guarantees the ordering.
"""

import os

import certifi

os.environ.setdefault("SSL_CERT_FILE", certifi.where())
