"""Web image search backend (Google / DuckDuckGo).

Hybrid strategy (selected at runtime):

1. If ``GOOGLE_CSE_API_KEY`` and ``GOOGLE_CSE_CX`` env vars are set, use the
   official Google Custom Search JSON API (true Google, reliable, returns real
   dimensions). Free tier: 100 queries/day, <=10 results per request.
2. Otherwise try a best-effort free Google Images HTML scrape. Google does not
   expose original URLs reliably without a key, so this path is opportunistic.
3. As the dependable no-key fallback use DuckDuckGo (via the ``ddgs`` package),
   which indexes Bing images and returns the real image URL + dimensions.

All engines return :class:`PinterestMedia` objects so they can be merged with
Pinterest results downstream. ``source`` is tagged as ``"google"`` / ``"duckduckgo"``
for transparency in the UI.
"""
from __future__ import annotations

import json
import logging
import os
import re
import urllib.parse
from typing import Any, Dict, List, Optional, Tuple

import requests

from pinterest_dl.domain.media import PinterestMedia

logger = logging.getLogger(__name__)

_DESKTOP_UA = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/124.0 Safari/537.36"
)
_HEADERS = {
    "User-Agent": _DESKTOP_UA,
    "Accept-Language": "en-US,en;q=0.9",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
}


def search_web_images(
    query: str,
    num: int,
    min_resolution: Tuple[int, int] = (0, 0),
    min_megapixels: float = 0.0,
    *,
    google_api_key: Optional[str] = None,
    google_cx: Optional[str] = None,
    timeout: float = 20.0,
) -> Tuple[List[PinterestMedia], str]:
    """Search the web for images matching ``query``.

    Returns a tuple of (results, engine_label) so the caller can report which
    backend produced the results.
    """
    api_key = google_api_key or os.getenv("GOOGLE_CSE_API_KEY", "").strip()
    cx = google_cx or os.getenv("GOOGLE_CSE_CX", "").strip()
    serpapi_key = os.getenv("SERPAPI_API_KEY", "").strip()

    if serpapi_key:
        pages = max(1, int(os.getenv("SERPAPI_PAGES", "2") or 2))
        try:
            results = _search_serpapi(query, num, serpapi_key, min_resolution, timeout, pages=pages)
            if results:
                return results, f"Google (SerpAPI, {pages}× strana)"
            logger.info("SerpAPI returned no results, falling back.")
        except Exception as exc:  # pragma: no cover - network
            logger.warning("SerpAPI failed: %s", exc)

    if api_key and cx:
        try:
            results = _search_google_cse(query, num, api_key, cx, min_resolution, timeout)
            if results:
                return results, "Google (Custom Search API)"
            logger.info("Google CSE returned no results, falling back.")
        except Exception as exc:  # pragma: no cover - network
            logger.warning("Google CSE failed: %s", exc)

    # Dependable no-key fallback (Bing index via ddgs) — runs before the
    # opportunistic HTML scrape so the common path returns fast.
    results = _search_ddg(query, num, min_resolution, timeout)
    if results:
        return results, "DuckDuckGo"

    # Best-effort free Google scrape (last resort; Google usually blocks this)
    try:
        results = _search_google_html(query, num, min_resolution, timeout)
        if results:
            return results, "Google (HTML scrape)"
        logger.info("Google HTML scrape returned no originals.")
    except Exception as exc:  # pragma: no cover - network
        logger.warning("Google HTML scrape failed: %s", exc)

    return results, "DuckDuckGo (prázdné)"


def _passes_size(width: int, height: int, min_resolution: Tuple[int, int], min_megapixels: float) -> bool:
    min_w, min_h = min_resolution
    if width and min_w and width < min_w:
        return False
    if height and min_h and height < min_h:
        return False
    if min_megapixels and width and height and (width * height) / 1_000_000 < min_megapixels:
        return False
    return True


def _search_serpapi(
    query: str,
    num: int,
    api_key: str,
    min_resolution: Tuple[int, int],
    timeout: float,
    pages: int = 1,
) -> List[PinterestMedia]:
    """Google Images via SerpAPI (reliable, returns originals + dimensions).

    Uses the public REST endpoint; no extra package required. ``pages`` controls
    how many result pages (≈100 each) to fetch — each page is one SerpAPI call.
    """
    results: List[PinterestMedia] = []
    seen: set = set()
    base_params = {
        "engine": "google",
        "tbm": "isch",
        "q": query,
        "api_key": api_key,
    }
    # Request large images when the caller wants a size floor.
    if min_resolution and (min_resolution[0] or min_resolution[1]):
        base_params["tbs"] = "isz:l"

    next_url: Optional[str] = None
    for page in range(max(1, pages)):
        try:
            if next_url:
                # Follow SerpAPI's pagination link (engine=google_images, ...).
                resp = requests.get(next_url, params={"api_key": api_key}, timeout=timeout)
            else:
                resp = requests.get("https://serpapi.com/search.json", params=base_params, timeout=timeout)
            resp.raise_for_status()
            data = resp.json()
        except Exception as exc:  # pragma: no cover - network
            logger.warning("SerpAPI page %d failed: %s", page, exc)
            break

        items = data.get("images_results", [])
        if not items:
            break
        for item in items:
            src = item.get("original") or item.get("thumbnail")
            if not src or src in seen:
                continue
            seen.add(src)
            width = int(item.get("original_width") or 0)
            height = int(item.get("original_height") or 0)
            results.append(
                PinterestMedia(
                    id=abs(hash(src)) % (10**12),
                    src=src,
                    thumbnail=item.get("thumbnail"),
                    alt=item.get("title"),
                    origin=item.get("link") or src,
                    resolution=(width, height),
                    title=item.get("title"),
                    description=item.get("title"),
                    link=item.get("source") or item.get("link"),
                    source="google",
                )
            )
            if len(results) >= num:
                return results[:num]
        next_url = data.get("serpapi_pagination", {}).get("next")
        if not next_url:
            break
    return results[:num]


def _search_google_cse(
    query: str,
    num: int,
    api_key: str,
    cx: str,
    min_resolution: Tuple[int, int],
    timeout: float,
) -> List[PinterestMedia]:
    """Google Custom Search JSON API (searchType=image)."""
    results: List[PinterestMedia] = []
    seen: set = set()
    start = 1
    while len(results) < num and start <= 100:
        params = {
            "key": api_key,
            "cx": cx,
            "q": query,
            "searchType": "image",
            "num": str(min(10, num - len(results))),
            "start": str(start),
            "safe": "off",
        }
        resp = requests.get(
            "https://www.googleapis.com/customsearch/v1",
            params=params,
            timeout=timeout,
        )
        resp.raise_for_status()
        data = resp.json()
        items = data.get("items", [])
        if not items:
            break
        for item in items:
            image = item.get("image", {})
            src = item.get("link") or image.get("thumbnailLink")
            if not src or src in seen:
                continue
            seen.add(src)
            width = int(image.get("width") or 0)
            height = int(image.get("height") or 0)
            results.append(
                PinterestMedia(
                    id=abs(hash(src)) % (10**12),
                    src=src,
                    thumbnail=image.get("thumbnailLink"),
                    alt=item.get("title") or item.get("snippet"),
                    origin=image.get("contextLink") or item.get("link"),
                    resolution=(width, height),
                    title=item.get("title"),
                    description=item.get("snippet"),
                    link=image.get("contextLink"),
                    source="google",
                )
            )
        if len(items) < 10:
            break
        start += 10
    return results[:num]


def _search_ddg(
    query: str,
    num: int,
    min_resolution: Tuple[int, int],
    timeout: float,
) -> List[PinterestMedia]:
    """DuckDuckGo image search via the ``ddgs`` package."""
    try:
        from ddgs import DDGS
    except ImportError:
        logger.warning("ddgs package not installed; DuckDuckGo fallback unavailable.")
        return []

    results: List[PinterestMedia] = []
    seen: set = set()
    try:
        with DDGS() as ddgs:
            for item in ddgs.images(query, max_results=num * 3):
                src = item.get("image")
                if not src or src in seen:
                    continue
                seen.add(src)
                width = int(item.get("width") or 0)
                height = int(item.get("height") or 0)
                results.append(
                    PinterestMedia(
                        id=abs(hash(src)) % (10**12),
                        src=src,
                        thumbnail=item.get("thumbnail"),
                        alt=item.get("title"),
                        origin=item.get("url") or src,
                        resolution=(width, height),
                        title=item.get("title"),
                        description=item.get("title"),
                        link=item.get("source") or item.get("url"),
                        source="duckduckgo",
                    )
                )
                if len(results) >= num:
                    break
    except Exception as exc:  # pragma: no cover - network
        logger.warning("DuckDuckGo search failed: %s", exc)
    return results[:num]


def _search_google_html(
    query: str,
    num: int,
    min_resolution: Tuple[int, int],
    timeout: float,
) -> List[PinterestMedia]:
    """Best-effort Google Images HTML scrape.

    Tries to recover original image URLs from Google's inline JSON first; if
    that fails, falls back to gstatic thumbnails (low-res, often filtered out
    by the size filter).
    """
    results: List[PinterestMedia] = []
    seen: set = set()

    url = (
        "https://www.google.com/search?"
        + urllib.parse.urlencode(
            {
                "q": query,
                "tbm": "isch",
                "tbs": "isz:l",  # large images
                "ijn": "0",
            }
        )
    )
    try:
        resp = requests.get(url, headers=_HEADERS, timeout=timeout)
        html = resp.text
    except Exception as exc:  # pragma: no cover - network
        logger.warning("Google HTML fetch failed: %s", exc)
        return []

    # 1) Try to recover originals + dims from inline JSON blobs like
    #    ..."ou":"<url>","ow":1234,"oh":567...
    for m in re.finditer(
        r'"ou":"(https?:[^"]+)".*?"ow":(\d+).*?"oh":(\d+)',
        html,
    ):
        src = m.group(1).replace("\\u003d", "=").replace("\\/", "/")
        if src in seen:
            continue
        width = int(m.group(2))
        height = int(m.group(3))
        seen.add(src)
        results.append(
            PinterestMedia(
                id=abs(hash(src)) % (10**12),
                src=src,
                alt=query,
                origin=src,
                resolution=(width, height),
                title=query,
                description=query,
                link=src,
                source="google",
            )
        )
        if len(results) >= num:
            return results[:num]

    # 2) Fallback: gstatic thumbnails (low-res). Useful for preview recall
    #    when originals are unavailable; size filter will likely drop them.
    for m in re.finditer(r"https://encrypted-tbn\d\.gstatic\.com/images\?[^\"'\\]+", html):
        src = m.group(0)
        if src in seen:
            continue
        seen.add(src)
        results.append(
            PinterestMedia(
                id=abs(hash(src)) % (10**12),
                src=src,
                alt=query,
                origin="https://www.google.com/search?tbm=isch&q=" + urllib.parse.quote(query),
                resolution=(0, 0),
                title=query,
                description=query,
                link=src,
                source="google-thumb",
            )
        )
        if len(results) >= num:
            break

    return results[:num]
