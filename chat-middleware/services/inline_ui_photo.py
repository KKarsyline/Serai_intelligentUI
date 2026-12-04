"""Find attributed photographs and verify the bytes behind each display URL."""

from __future__ import annotations

import asyncio
from html.parser import HTMLParser
from urllib.parse import urlsplit

import httpx


_COMMONS = "https://commons.wikimedia.org/w/api.php"
_OPENVERSE = "https://api.openverse.org/v1/images/"
_MEDIA_HOSTS = {"thumb.wikimedia.org", "upload.wikimedia.org"}
_HEADERS = {"User-Agent": "SeraiInlinePhotos/1.0 (https://chat.example.org; photo search)"}
_TYPES = {"image/jpeg", "image/png", "image/webp"}
_FILTER = "Artist|Attribution|LicenseShortName|LicenseUrl|ImageDescription"


class _Plain(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts = []

    def handle_data(self, data):
        self.parts.append(data)


def _text(value, limit):
    reader = _Plain()
    reader.feed(str(value or ""))
    reader.close()
    return " ".join(" ".join(reader.parts).split())[:limit]


def _https(url, hosts=None):
    if not isinstance(url, str) or not url or len(url) > 4096:
        return ""
    try:
        parsed = urlsplit(url)
        valid = (parsed.scheme == "https" and bool(parsed.hostname)
                 and not parsed.username and not parsed.password
                 and parsed.port in (None, 443))
    except ValueError:
        return ""
    return url if valid and (hosts is None or parsed.hostname in hosts) else ""


def _license_url(url):
    # Some older Commons records use Creative Commons' original HTTP link.
    if url.startswith("http://creativecommons.org/"):
        url = "https://" + url.removeprefix("http://")
    return _https(url)


def _looks_drawn(title):
    return any(term in title.casefold() for term in (
        "illustration", "drawing", "cartoon", "sketch", "diagram", "ai-generated",
        "ai generated", "painting", "clipart", "插画", "绘画", "卡通",
    ))


async def _commons(client, query):
    response = await client.get(_COMMONS, params={
        "action": "query", "format": "json", "formatversion": 2,
        "generator": "search", "gsrnamespace": 6, "gsrlimit": 6,
        "gsrsearch": query + " filetype:bitmap", "prop": "imageinfo",
        "iiprop": "url|size|mime|extmetadata", "iiurlwidth": 500,
        "iiextmetadatafilter": _FILTER,
    })
    response.raise_for_status()
    data = response.json()
    if data.get("error"):
        raise ValueError("Commons search error")
    photos = []
    pages = sorted(data.get("query", {}).get("pages", []), key=lambda p: p.get("index", 999))
    for page in pages:
        title = str(page.get("title", "")).removeprefix("File:")
        info = next(iter(page.get("imageinfo") or []), {})
        if info.get("mime") not in _TYPES or _looks_drawn(title):
            continue
        meta = info.get("extmetadata") or {}
        def value(key, length):
            return _text((meta.get(key) or {}).get("value"), length)

        # For small originals the API can omit thumburl; verify that original itself.
        original = _https(info.get("url"), _MEDIA_HOSTS)
        preview = _https(info.get("thumburl") or original, _MEDIA_HOSTS)
        source = _https(info.get("descriptionurl"), {"commons.wikimedia.org"})
        author = value("Attribution", 300) or value("Artist", 300)
        license_name = value("LicenseShortName", 100)
        if preview and source and author and license_name:
            photos.append({
                "title": title, "thumburl": preview, "url": original or preview,
                "source_url": source, "author": author, "license": license_name,
                "license_url": _license_url(value("LicenseUrl", 500)),
                "description": value("ImageDescription", 240) or title,
                "width": info.get("width"), "height": info.get("height"),
                "thumbnail_width": info.get("thumbwidth"), "thumbnail_height": info.get("thumbheight"),
            })
    return photos


async def _openverse(client, query):
    # Openverse supplies original Flickr attribution and a fixed HTTPS preview service.
    response = await client.get(_OPENVERSE, params={
        "q": query, "page_size": 6, "source": "flickr", "category": "photograph",
        "license": "by,by-sa,cc0,pdm", "mature": "false",
    })
    response.raise_for_status()
    photos = []
    for item in response.json().get("results", []):
        title = _text(item.get("title"), 160)
        if item.get("mature") or item.get("source") != "flickr" or _looks_drawn(title):
            continue
        source = _https(item.get("foreign_landing_url"), {"flickr.com", "www.flickr.com"})
        preview = _https(item.get("thumbnail"), {"api.openverse.org"})
        author = _text(item.get("creator"), 300)
        license_code = item.get("license")
        if not (source and preview and author) or license_code not in {"by", "by-sa", "cc0", "pdm"}:
            continue
        label = {"by":"CC BY", "by-sa":"CC BY-SA", "cc0":"CC0", "pdm":"Public Domain Mark"}[license_code]
        photos.append({
            "title": title, "thumburl": preview, "url": _https(item.get("url")) or preview,
            "source_url": source, "author": author,
            "license": (label + " " + str(item.get("license_version") or "")).strip(),
            "license_url": _license_url(str(item.get("license_url") or "")),
            "description": title, "width": item.get("width"), "height": item.get("height"),
        })
    return photos


async def _verified(client, photo):
    # Only preview URLs from the two providers reach this request. Do not follow redirects.
    try:
        async with client.stream("GET", photo["thumburl"], headers={"Range": "bytes=0-31"}) as response:
            if response.status_code not in (200, 206):
                return None
            mime = response.headers.get("content-type", "").split(";", 1)[0].strip().lower()
            if mime not in _TYPES:
                return None
            head = await anext(response.aiter_bytes(chunk_size=12), b"")
    except httpx.HTTPError:
        return None
    signatures = {
        "image/jpeg": head.startswith(b"\xff\xd8\xff"),
        "image/png": head.startswith(b"\x89PNG\r\n\x1a\n"),
        "image/webp": head.startswith(b"RIFF") and head[8:12] == b"WEBP",
    }
    return {**photo, "thumbnail_mime": mime} if signatures[mime] else None


async def _search(client, query):
    failed = []
    for provider, search in (("Wikimedia Commons", _commons), ("Openverse", _openverse)):
        try:
            async with asyncio.timeout(3.5):
                candidates = await search(client, query)
                # Probe only a small ranked batch; try later hits if all three previews failed.
                for offset in range(0, len(candidates), 3):
                    batch = candidates[offset:offset + 3]
                    probes = await asyncio.gather(*(_verified(client, p) for p in batch))
                    photos = [photo for photo in probes if photo]
                    if photos:
                        return {"query": query, "provider": provider, "photos": photos}
        except (httpx.HTTPError, TimeoutError, ValueError):
            failed.append(provider)
    reason = "Search providers unavailable" if len(failed) == 2 else "No matching photograph with a verified preview and attribution"
    return {"query": query, "provider": None, "photos": [], "reason": reason}


async def find_photo(query: str) -> dict:
    """Return up to three display-ready HTTPS previews, sources and license credits."""
    query = " ".join(query.split())[:220] if isinstance(query, str) else ""
    if not query:
        return {"query": "", "provider": None, "photos": [], "reason": "Enter a photo subject"}
    async with httpx.AsyncClient(headers=_HEADERS, timeout=httpx.Timeout(2.8, connect=1.5),
                                 follow_redirects=False) as client:
        return await _search(client, query)
