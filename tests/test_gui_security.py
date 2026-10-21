"""Local backend boundary and preview lifecycle, without live Pinterest calls."""
import importlib.util
import json
import os
import queue
from pathlib import Path

import pytest


@pytest.fixture
def backend(tmp_path, monkeypatch):
    monkeypatch.setenv("PINTEREST_DL_APP_ROOT", str(tmp_path))
    monkeypatch.setenv("PINTEREST_DL_COOKIES_FILE", str(tmp_path / "cookies.json"))
    (tmp_path / "cookies.json").write_text("[]")
    (tmp_path / "cookies.json").chmod(0o644)
    (tmp_path / "settings.json").write_text(json.dumps({"saved_password": "legacy", "saved_email": "user"}))
    mask = os.umask(0o077)
    try:
        spec = importlib.util.spec_from_file_location("gui_under_test", Path(__file__).parents[1] / "gui_app.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        yield module
    finally:
        os.umask(mask)


def client(backend):
    c = backend.app.test_client()
    c.environ_base["HTTP_HOST"] = "127.0.0.1"
    return c


def auth(backend):
    return {"Authorization": f"Bearer {backend.BACKEND_TOKEN}"}


def test_all_api_routes_require_token(backend):
    c = client(backend)
    for rule in backend.app.url_map.iter_rules():
        if rule.rule.startswith("/api/"):
            path = rule.rule.replace("<job_id>", "unknown")
            method = "POST" if "POST" in rule.methods else "GET"
            assert c.open(path, method=method, base_url="http://127.0.0.1").status_code == 401, path
    assert c.get("/api/login/status", base_url="http://127.0.0.1", headers=auth(backend)).status_code == 200


def test_rebinding_and_cross_origin_rejected(backend):
    c = client(backend)
    assert c.get("/api/login/status", base_url="http://evil.test", headers=auth(backend)).status_code == 403
    headers = {**auth(backend), "Origin": "https://evil.test"}
    assert c.get("/api/login/status", base_url="http://127.0.0.1", headers=headers).status_code == 403


def test_browser_cookie_authenticates_sse_without_url_token(backend):
    c = client(backend)
    response = c.post("/auth", data={"token": backend.BACKEND_TOKEN}, base_url="http://127.0.0.1")
    assert response.status_code == 302
    assert "HttpOnly" in response.headers["Set-Cookie"]
    assert "SameSite=Strict" in response.headers["Set-Cookie"]
    assert c.get("/api/login/status", base_url="http://127.0.0.1").status_code == 200


def test_private_files_and_plaintext_migration(backend):
    for path in (backend.APP_ROOT, backend.TOKEN_FILE, Path(backend.COOKIES_FILE), backend.SETTINGS_FILE):
        assert path.stat().st_mode & 0o077 == 0
    assert "saved_password" not in json.loads(backend.SETTINGS_FILE.read_text())
    backend._write_cookies([{"name": "test", "value": "not-a-session"}])
    assert Path(backend.COOKIES_FILE).stat().st_mode & 0o777 == 0o600


def test_stop_terminates_preview_lifecycle(backend):
    backend._jobs["test"] = {"queue": queue.Queue(), "status": "running"}
    c = client(backend)
    assert c.post("/api/stop/test", base_url="http://127.0.0.1", headers=auth(backend)).status_code == 200
    assert backend._jobs["test"]["status"] == "stopped"
    assert c.get("/api/preview/result/test", base_url="http://127.0.0.1", headers=auth(backend)).status_code == 409


@pytest.mark.parametrize("dedup,expected", [(True, 1), (False, 2)])
def test_dedup_switch_runs_visual_dedup(backend, monkeypatch, dedup, expected):
    from pinterest_dl.domain.media import PinterestMedia
    items = [PinterestMedia(id=i, src=f"https://example.test/{i}.jpg", alt="", origin="", resolution=(100, 100)) for i in range(2)]
    class Scraper:
        def with_cookies_path(self, path):
            return self
        def search(self, *args, **kwargs):
            return items
    class ImmediateThread:
        def __init__(self, target, **kwargs):
            self.target = target
        def start(self):
            self.target()
    monkeypatch.setattr(backend.PinterestDL, "with_api", lambda: Scraper())
    monkeypatch.setattr(backend.threading, "Thread", ImmediateThread)
    monkeypatch.setattr(backend, "_phash_dedup", lambda medias, **kwargs: medias[:1])
    c = client(backend)
    response = c.post("/api/preview", base_url="http://127.0.0.1", headers=auth(backend),
                      json={"mode": "search", "query": "test", "dedup": dedup})
    job = response.json["job_id"]
    assert len(backend._preview_cache[job]) == expected


def test_phash_removes_identical_images_and_keeps_failed_downloads(backend, monkeypatch):
    import io
    from types import SimpleNamespace
    from PIL import Image
    from pinterest_dl.domain.media import PinterestMedia
    buffer = io.BytesIO()
    Image.new("RGB", (64, 64), "red").save(buffer, format="PNG")
    def get(url, **kwargs):
        if "failed" in url:
            raise OSError("offline")
        return SimpleNamespace(status_code=200, raw=SimpleNamespace(), content=buffer.getvalue())
    monkeypatch.setattr(backend.requests, "get", get)
    items = [PinterestMedia(id=i, src=f"https://example.test/{name}.jpg", alt="", origin="", resolution=(64, 64))
             for i, name in enumerate(["a", "b", "failed"])]
    assert [m.id for m in backend._phash_dedup(items, workers=2)] == [0, 2]


def test_private_cli_json_write_tightens_existing_file(tmp_path):
    from pinterest_dl.common.io import write_json
    path = tmp_path / "cookies.json"
    path.write_text("[]")
    path.chmod(0o644)
    write_json([], path, private=True)
    assert path.stat().st_mode & 0o777 == 0o600


def test_late_preview_result_is_not_published_after_stop(backend, monkeypatch):
    class Scraper:
        def with_cookies_path(self, path):
            return self
        def search(self, *args, **kwargs):
            job = next(iter(backend._jobs.values()))
            job["status"] = "stopped"
            return []
    class ImmediateThread:
        def __init__(self, target, **kwargs):
            self.target = target
        def start(self):
            self.target()
    monkeypatch.setattr(backend.PinterestDL, "with_api", lambda: Scraper())
    monkeypatch.setattr(backend.threading, "Thread", ImmediateThread)
    response = client(backend).post("/api/preview", base_url="http://127.0.0.1", headers=auth(backend),
                                    json={"mode": "search", "query": "test"})
    job = response.json["job_id"]
    assert job not in backend._preview_cache
    assert backend._jobs[job]["status"] == "stopped"


def test_thumbnail_survives_media_roundtrip():
    from pinterest_dl.domain.media import PinterestMedia
    item = PinterestMedia(id=1, src="https://example.test/original.jpg", alt="", origin="", resolution=(100, 100),
                          thumbnail="https://example.test/thumb.jpg")
    assert PinterestMedia.from_dict(item.to_dict()).thumbnail == item.thumbnail
