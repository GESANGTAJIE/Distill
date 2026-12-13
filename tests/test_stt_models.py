import io
import tarfile

import httpx
import pytest

from distill.stt import SttUnavailable, make_transcriber, models
from distill.stt.models import ModelDownloadError


def make_tar(files: dict[str, bytes], extra=None) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:bz2") as tar:
        for name, data in files.items():
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            tar.addfile(ti, io.BytesIO(data))
        if extra:
            extra(tar)
    return buf.getvalue()


@pytest.fixture
def serve(monkeypatch):
    """把 httpx.stream 指向内存里的响应。"""
    state = {"body": b"", "status": 200, "urls": []}
    real_client = httpx.Client

    def handler(request):
        state["urls"].append(str(request.url))
        return httpx.Response(state["status"], content=state["body"])

    def fake_stream(method, url, **kw):
        c = real_client(transport=httpx.MockTransport(handler))
        return c.stream(method, url, **{k: v for k, v in kw.items() if k in ("headers",)})

    monkeypatch.setattr(httpx, "stream", fake_stream)
    return state


def test_manifest():
    assert {"sensevoice", "silero_vad"} <= set(models.MODELS)
    for spec in models.MODELS.values():
        assert spec.url.startswith("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/")
        assert spec.size > 0
    assert "model.int8.onnx" in models.MODELS["sensevoice"].required


def test_paths_and_unknown(tmp_path):
    assert models.model_path("silero_vad", tmp_path) == tmp_path / "silero_vad.onnx"
    assert not models.is_installed("sensevoice", tmp_path)
    with pytest.raises(KeyError):
        models.model_path("nope", tmp_path)


def test_download_tar_ok(tmp_path, serve):
    serve["body"] = make_tar(
        {
            "pkg/model.int8.onnx": b"m",
            "pkg/model.onnx": b"fp32",
            "pkg/tokens.txt": b"t",
            "pkg/test_wavs/zh.wav": b"w",
        }
    )
    calls = []
    p = models.download("sensevoice", tmp_path, progress=lambda d, t: calls.append((d, t)))
    assert p == tmp_path / "sensevoice"
    assert models.is_installed("sensevoice", tmp_path)
    assert (p / "test_wavs" / "zh.wav").exists()
    assert not (p / "model.onnx").exists()
    assert calls and calls[-1][0] == len(serve["body"])
    assert [x.name for x in tmp_path.iterdir()] == ["sensevoice"]  # 无残留临时目录
    assert models.download("sensevoice", tmp_path) == p  # 已安装，不再下载
    assert len(serve["urls"]) == 1


def test_download_proxy_prefix(tmp_path, serve, monkeypatch):
    serve["body"] = b"onnx"
    models.download("silero_vad", tmp_path, proxy="https://mirror.example/")
    assert serve["urls"][0].startswith("https://mirror.example/https://github.com/")
    (tmp_path / "silero_vad.onnx").unlink()
    monkeypatch.setenv("DISTILL_GITHUB_PROXY", "https://env.example/")
    models.download("silero_vad", tmp_path)
    assert serve["urls"][1].startswith("https://env.example/")


def test_download_http_error_cleans_up(tmp_path, serve):
    serve["status"] = 404
    with pytest.raises(ModelDownloadError):
        models.download("silero_vad", tmp_path)
    assert list(tmp_path.iterdir()) == []


def test_download_corrupt_archive_cleans_up(tmp_path, serve):
    serve["body"] = b"not a bz2"
    with pytest.raises(ModelDownloadError):
        models.download("sensevoice", tmp_path)
    assert list(tmp_path.iterdir()) == []


def test_download_missing_required(tmp_path, serve):
    serve["body"] = make_tar({"pkg/tokens.txt": b"t"})
    with pytest.raises(ModelDownloadError, match="缺少"):
        models.download("sensevoice", tmp_path)
    assert list(tmp_path.iterdir()) == []


def test_path_traversal_rejected(tmp_path, serve):
    serve["body"] = make_tar({"../evil.txt": b"x", "pkg/model.int8.onnx": b"m", "pkg/tokens.txt": b"t"})
    with pytest.raises(ModelDownloadError, match="非法"):
        models.download("sensevoice", tmp_path / "root")
    assert not (tmp_path / "evil.txt").exists()


def test_symlink_member_skipped(tmp_path, serve):
    def add_link(tar):
        ti = tarfile.TarInfo("pkg/link")
        ti.type = tarfile.SYMTYPE
        ti.linkname = "/etc/passwd"
        tar.addfile(ti)

    serve["body"] = make_tar({"pkg/model.int8.onnx": b"m", "pkg/tokens.txt": b"t"}, extra=add_link)
    p = models.download("sensevoice", tmp_path)
    assert not (p / "link").exists() and not (p / "link").is_symlink()


def test_make_transcriber_missing(tmp_path):
    from types import SimpleNamespace

    cfg = SimpleNamespace(engine="sensevoice", language="auto", num_threads=2, whisper_model="x")
    with pytest.raises(SttUnavailable, match="distill setup"):
        make_transcriber(cfg, tmp_path)


def test_make_transcriber_sensevoice_and_whisper(tmp_path):
    from types import SimpleNamespace

    sv = tmp_path / "sensevoice"
    sv.mkdir()
    (sv / "model.int8.onnx").write_bytes(b"m")
    (sv / "tokens.txt").write_bytes(b"t")
    cfg = SimpleNamespace(engine="sensevoice", language="zh", num_threads=2, whisper_model="w")
    t = make_transcriber(cfg, tmp_path)
    assert t.name == "sensevoice" and t.vad_model is None and t.num_threads == 2
    (tmp_path / "silero_vad.onnx").write_bytes(b"v")
    assert make_transcriber(cfg, tmp_path).vad_model == tmp_path / "silero_vad.onnx"
    cfg.engine = "whisper"
    w = make_transcriber(cfg, tmp_path)
    assert w.name == "whisper" and w.model == "w"
    cfg.engine = "bogus"
    with pytest.raises(SttUnavailable):
        make_transcriber(cfg, tmp_path)
