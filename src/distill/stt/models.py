"""模型清单、下载与安全解压。"""

from __future__ import annotations

import os
import shutil
import tarfile
import tempfile
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

_BASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"

ProgressCb = Callable[[int, int], None]


@dataclass(frozen=True)
class ModelSpec:
    name: str
    url: str
    size: int  # 下载字节数（Content-Length 实测）
    kind: str  # "tar.bz2" | "file"
    target: str  # 相对 models 根目录
    required: tuple[str, ...]  # 相对 target 的必需文件（file 类型为空）
    description: str


MODELS: dict[str, ModelSpec] = {
    "sensevoice": ModelSpec(
        name="sensevoice",
        url=_BASE + "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
        size=163_002_883,
        kind="tar.bz2",
        target="sensevoice",
        required=("model.int8.onnx", "tokens.txt"),
        description="SenseVoice-Small int8（中/英/日/韩/粤）",
    ),
    "silero_vad": ModelSpec(
        name="silero_vad",
        url=_BASE + "silero_vad.onnx",
        size=643_854,
        kind="file",
        target="silero_vad.onnx",
        required=(),
        description="Silero VAD（长音频切段）",
    ),
}


class ModelDownloadError(Exception):
    pass


def _spec(name: str) -> ModelSpec:
    try:
        return MODELS[name]
    except KeyError:
        raise KeyError(f"未知模型：{name}") from None


def model_path(name: str, root: str | Path) -> Path:
    return Path(root) / _spec(name).target


def is_installed(name: str, root: str | Path) -> bool:
    spec = _spec(name)
    p = model_path(name, root)
    if spec.kind == "file":
        return p.is_file() and p.stat().st_size > 0
    return p.is_dir() and all((p / f).is_file() for f in spec.required)


def _safe_extract(tar: tarfile.TarFile, dest: Path) -> None:
    dest_real = os.path.realpath(dest)
    members = []
    for m in tar.getmembers():
        target = os.path.realpath(os.path.join(dest_real, m.name))
        if target != dest_real and not target.startswith(dest_real + os.sep):
            raise ModelDownloadError(f"压缩包含非法路径：{m.name}")
        if m.issym() or m.islnk() or m.isdev():
            continue  # 模型包不需要链接/设备文件
        members.append(m)
    try:
        tar.extractall(dest, members=members, filter="data")
    except TypeError:  # Python < 3.12 无 filter 参数
        tar.extractall(dest, members=members)


def _download_file(url: str, dest: Path, progress: ProgressCb | None, expected: int) -> None:
    import httpx

    try:
        with httpx.stream("GET", url, follow_redirects=True, timeout=httpx.Timeout(30, read=60)) as r:
            r.raise_for_status()
            total = int(r.headers.get("content-length") or expected or 0)
            done = 0
            with open(dest, "wb") as f:
                for chunk in r.iter_bytes(1 << 20):
                    f.write(chunk)
                    done += len(chunk)
                    if progress:
                        progress(done, total)
    except httpx.HTTPError as e:
        raise ModelDownloadError(f"下载失败：{e}") from e


def download(
    name: str,
    root: str | Path,
    progress: ProgressCb | None = None,
    proxy: str | None = None,
) -> Path:
    """下载并安装模型，返回安装路径。已安装则直接返回。"""
    spec = _spec(name)
    root = Path(root)
    final = model_path(name, root)
    if is_installed(name, root):
        return final
    root.mkdir(parents=True, exist_ok=True)
    prefix = proxy if proxy is not None else os.environ.get("DISTILL_GITHUB_PROXY", "")
    url = prefix + spec.url if prefix else spec.url

    tmp_dir = Path(tempfile.mkdtemp(prefix=f".dl-{name}-", dir=root))
    try:
        dl = tmp_dir / "download.part"
        _download_file(url, dl, progress, spec.size)
        if spec.kind == "file":
            if dl.stat().st_size == 0:
                raise ModelDownloadError("下载的文件为空")
            os.replace(dl, final)
            return final
        ext = tmp_dir / "extract"
        ext.mkdir()
        try:
            with tarfile.open(dl, "r:bz2") as tar:
                _safe_extract(tar, ext)
        except (tarfile.TarError, EOFError, OSError) as e:
            raise ModelDownloadError(f"解压失败：{e}") from e
        dl.unlink()
        dirs = [p for p in ext.iterdir() if p.is_dir()]
        src = dirs[0] if len(dirs) == 1 and not any(p.is_file() for p in ext.iterdir()) else ext
        for f in spec.required:
            if not (src / f).is_file():
                raise ModelDownloadError(f"模型包缺少文件：{f}")
        fp32 = src / "model.onnx"
        if fp32.exists() and (src / "model.int8.onnx").exists():
            fp32.unlink()
        if final.exists():
            shutil.rmtree(final)
        os.replace(src, final)
        return final
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)
