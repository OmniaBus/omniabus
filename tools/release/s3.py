"""One object in an S3 bucket (Cloudflare R2), signed with AWS Signature V4, standard library only:
no foreign code runs next to the credentials (ADR 0021 §3)."""

from __future__ import annotations

import datetime
import hashlib
import hmac
import http.client
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable


def retry(f: Callable, waits: tuple[int, ...] = (2, 10, 30), final: tuple[int, ...] = (400, 401, 403, 404)):
    """f() again after network trouble or a server error; HTTP codes in `final` are an answer."""
    for wait in (*waits, None):
        try:
            return f()
        except (OSError, http.client.HTTPException) as e:  # URLError, HTTPError, timeouts; cut in the middle
            if wait is None or getattr(e, "code", None) in final:
                raise
            time.sleep(wait)
    raise AssertionError


def signed_headers(method: str, url: str, body: bytes, access: str, secret: str, headers: dict[str, str],
                   now: datetime.datetime, region: str = "auto") -> dict[str, str]:
    u = urllib.parse.urlsplit(url)
    stamp = now.strftime("%Y%m%dT%H%M%SZ")
    digest = hashlib.sha256(body).hexdigest()
    h = {k.lower(): v for k, v in headers.items()} | {"host": u.netloc, "x-amz-date": stamp, "x-amz-content-sha256": digest}
    names = ";".join(sorted(h))
    canonical = "\n".join([method, urllib.parse.quote(u.path), u.query, *(f"{k}:{h[k].strip()}" for k in sorted(h)), "", names, digest])
    scope = f"{stamp[:8]}/{region}/s3/aws4_request"
    text = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = ("AWS4" + secret).encode()
    for part in (stamp[:8], region, "s3", "aws4_request"):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    sig = hmac.new(key, text.encode(), hashlib.sha256).hexdigest()
    h["authorization"] = f"AWS4-HMAC-SHA256 Credential={access}/{scope},SignedHeaders={names},Signature={sig}"
    return h


class Bucket:
    def __init__(self, endpoint: str, bucket: str, access: str, secret: str):
        self._base = f"{endpoint.rstrip('/')}/{bucket}/"
        self._access = access
        self._secret = secret

    def _request(self, method: str, key: str, body: bytes = b"", headers: dict[str, str] | None = None) -> bytes:
        url = self._base + key
        h = signed_headers(method, url, body, self._access, self._secret, headers or {}, datetime.datetime.now(datetime.timezone.utc))
        request = urllib.request.Request(url, data=body if method == "PUT" else None, headers=h, method=method)
        with urllib.request.urlopen(request, timeout=60) as r:
            return r.read()

    def get(self, key: str) -> bytes | None:
        """None if there is no such object."""
        try:
            return retry(lambda: self._request("GET", key))
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            raise

    def put(self, key: str, body: bytes, max_age: int) -> None:
        headers = {"content-type": "application/json", "cache-control": f"public, max-age={max_age}, no-transform"}
        retry(lambda: self._request("PUT", key, body, headers))
