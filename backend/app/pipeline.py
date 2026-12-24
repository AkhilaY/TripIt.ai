import asyncio
import logging
import re
import shutil
import tempfile
import uuid
from pathlib import Path
from typing import Optional

from .config import Settings
from .jobs import JobStore
from .usage import CURRENT_JOB
from .library import Library
from .llm import ClaudeError, ClaudeService
from .tiktok import fetch_cover
from .media import (
    DownloadedReel,
    DownloadFailed,
    clean_error,
    download_reel,
    extract_audio,
    extract_frames,
    fetch_oembed,
    platform_for,
)
from .models import ExtractionResult, JobStatus, ReelMetadata
from .transcribe import transcribe

log = logging.getLogger(__name__)

UPLOAD_PREFIX = "upload:"


def post_key(url: str) -> Optional[str]:
    """The same post however its link was shared: "tiktok:7312…", "instagram:C9x…", "youtube:dQw…"; else the
    address without its query and tracking. None for uploads. Short links (vm.tiktok.com) differ from the full
    link, so a post's reading is kept under both once it's been opened."""
    from urllib.parse import parse_qs, urlparse
    if not url or url.startswith(UPLOAD_PREFIX):
        return None
    u = urlparse(url.strip())
    host = (u.netloc or "").lower().removeprefix("www.").removeprefix("m.")
    path = u.path.rstrip("/")
    for pattern, platform in ((r"/video/(\d+)", "tiktok"), (r"/photo/(\d+)", "tiktok")):
        if "tiktok.com" in host and (m := re.search(pattern, path)):
            return f"{platform}:{m.group(1)}"
    if "instagram.com" in host and (m := re.search(r"/(?:reel|reels|p|tv)/([A-Za-z0-9_-]+)", path)):
        return f"instagram:{m.group(1)}"
    if host == "youtu.be" and path:
        return f"youtube:{path.strip('/')}"
    if "youtube.com" in host:
        if (m := re.search(r"/shorts/([A-Za-z0-9_-]+)", path)):
            return f"youtube:{m.group(1)}"
        if (v := parse_qs(u.query).get("v")):
            return f"youtube:{v[0]}"
    return f"{host}{path}" if host else None


class JobFailed(Exception):
    """A failure with a message meant for the person who shared the reel."""


class Pipeline:
    def __init__(self, settings: Settings, store: JobStore, claude: ClaudeService, library: Library,
                 uploads_dir: Optional[Path] = None):
        self.settings = settings
        self.store = store
        self.claude = claude
        self.library = library
        # Screenshots wait here until their import succeeds (so a failed one can be retried).
        self.uploads = uploads_dir or Path(settings.database_path).parent / "uploads"
        self._semaphore = asyncio.Semaphore(settings.max_concurrent_jobs)
        # One extra slot kept for someone's very first save, so a new person never waits behind a queue.
        self._first = asyncio.Semaphore(1)
        self.on_finished = None  # optional callback(job) after an import finishes or fails

    def save_upload(self, images: list[bytes]) -> str:
        """Stores screenshots for an import; returns the job's URL ("upload:<token>")."""
        token = uuid.uuid4().hex
        folder = self.uploads / token
        folder.mkdir(parents=True, exist_ok=True)
        for i, data in enumerate(images, start=1):
            (folder / f"{i:02d}.jpg").write_bytes(data)
        return UPLOAD_PREFIX + token

    def _upload_folder(self, url: str) -> Optional[Path]:
        token = url[len(UPLOAD_PREFIX):]
        return self.uploads / token if re.fullmatch(r"[0-9a-f]{32}", token) else None

    async def run(self, job_id: str, url: str, shared_text: Optional[str]) -> None:
        first = self.store.db.finished_jobs() == 0
        slot = self._first if first and self._semaphore.locked() else self._semaphore
        async with slot:
            token = CURRENT_JOB.set(job_id)
            try:
                await self._run(job_id, url, shared_text)
            except (ClaudeError, JobFailed) as e:
                self.store.update(job_id, status=JobStatus.failed, message=str(e))
            except Exception:
                log.exception("Job %s failed", job_id)
                self.store.update(job_id, status=JobStatus.failed, message="Something went wrong processing this reel")
            finally:
                CURRENT_JOB.reset(token)
        if self.on_finished:
            try:
                await self.on_finished(self.store.get(job_id))
            except Exception:
                log.exception("Finished-import callback failed for %s", job_id)

    def _download_error(self, url: str, reason: str) -> str:
        """What to tell the person when a post can't be opened: what happened and what to do, in plain words.
        The technical reason goes to the logs."""
        low = reason.lower()
        if "private" in low or "login" in low or "log in" in low:
            return "This post is private or needs you to be signed in to see it. Save a screenshot of it instead."
        platform = platform_for(url)
        if platform == "instagram":
            return "Instagram didn't let us open this reel. Try again later, or save screenshots of it instead."
        if platform == "tiktok":
            return "TikTok didn't let us open this post. Try again, or save a screenshot of it instead."
        return "We couldn't open this post. Try again, or save a screenshot of it instead."

    async def _run(self, job_id: str, url: str, shared_text: Optional[str]) -> None:
        if url.startswith(UPLOAD_PREFIX):
            await self._run_upload(job_id, url, shared_text)
            return
        # Someone has saved this post before: use that reading (no download, no AI), and save its places for you.
        key = post_key(url)
        cached = self.library.db.post_reading(key) if key else None
        if cached:
            metadata = ReelMetadata.model_validate_json(cached[0])
            result = ExtractionResult.model_validate_json(cached[1])
            self.store.update(job_id, reel=metadata, status=JobStatus.analyzing, result=result, message="Pinning places on the map")
            trip_id, reel_id, added = await self.library.save_extraction(
                metadata, result, progress=lambda msg: self.store.update(job_id, message=msg))
            self._finish(job_id, len(result.places), added, [], trip_id, reel_id)
            return
        warnings: list[str] = []
        with tempfile.TemporaryDirectory(prefix="tripit-") as tmp:
            workdir = Path(tmp)

            self.store.update(job_id, status=JobStatus.downloading, message="Downloading reel")
            try:
                reel = await asyncio.to_thread(download_reel, url, workdir, self.settings)
            except Exception as e:
                reason = e.reason if isinstance(e, DownloadFailed) else clean_error(str(e))
                log.warning("Download failed for %s: %s", url, reason)
                # Fall back to the caption from the platform's embed API, or text shared with the link.
                metadata = await asyncio.to_thread(fetch_oembed, url)
                if metadata is None and not shared_text:
                    raise JobFailed(self._download_error(url, reason)) from e
                reel = DownloadedReel(metadata=metadata or ReelMetadata(platform=platform_for(url), url=url))
                # TikTok's embed API gives the post's cover (its first slide or frame): better than no picture at all.
                cover = await asyncio.to_thread(fetch_cover, metadata.thumbnail_url, workdir, self.settings.frame_width) \
                    if metadata and metadata.thumbnail_url else None
                if cover:
                    reel.image_paths = [cover]
                warnings.append(f"We could only read the caption{' and cover' if cover else ''}, so places shown only in "
                                "the video or other slides may be missing.")
            self.store.update(job_id, reel=reel.metadata)

            transcript = None
            frames: list[tuple[str, Path]] = [
                (f"Slide {i}", p) for i, p in enumerate(reel.image_paths[: self.settings.max_frames], start=1)
            ]
            if reel.video_path:
                video = reel.video_path
                self.store.update(job_id, status=JobStatus.transcribing, message="Listening to the audio")
                audio = await asyncio.to_thread(extract_audio, video, workdir)
                if audio:
                    try:
                        transcript = await asyncio.to_thread(transcribe, audio, self.settings)
                    except Exception:
                        log.exception("Transcription failed")
                        warnings.append("We couldn't hear the audio, so places only mentioned out loud may be missing.")
                video_frames = await asyncio.to_thread(extract_frames, video, workdir, self.settings)
                frames = (frames + [(f"Frame at {s:.0f}s", p) for s, p in video_frames])[: self.settings.max_frames]
            elif not reel.image_paths:
                warnings.append("We only had the caption to go on, so places shown in the video may be missing.")

            self.store.update(job_id, status=JobStatus.analyzing, message="Finding places")
            result = await self.claude.extract_places(reel.metadata, shared_text, transcript, frames)

            # Status stays "analyzing" while pinning so older clients that only know the original statuses work.
            # Saved inside the temp dir block so frames Claude picked as place photos can be kept.
            self.store.update(job_id, result=result, message="Pinning places on the map")
            trip_id, reel_id, added = await self.library.save_extraction(
                reel.metadata, result, progress=lambda msg: self.store.update(job_id, message=msg),
                images=dict(frames),
            )

        # A full reading of a public post is kept for everyone who saves it next. Partial ones (caption only,
        # no audio) aren't, so a later save gets a better try.
        if not warnings and result.places:
            self.library.db.save_post_reading([key, post_key(reel.metadata.url)],
                                              reel.metadata.model_dump_json(), result.model_dump_json())
        self._finish(job_id, len(result.places), added, warnings, trip_id, reel_id)

    async def _run_upload(self, job_id: str, url: str, note: Optional[str]) -> None:
        folder = self._upload_folder(url)
        files = sorted(folder.glob("*.jpg")) if folder and folder.is_dir() else []
        if not files:
            raise JobFailed("These screenshots expired. Add them again.")
        frames = [(f"Screenshot {i}", p) for i, p in enumerate(files[: self.settings.max_frames], start=1)]
        metadata = ReelMetadata(platform="screenshot", url=url, caption=note)
        self.store.update(job_id, reel=metadata, status=JobStatus.analyzing, message="Reading your screenshots")
        result = await self.claude.extract_places(metadata, None, None, frames)
        self.store.update(job_id, result=result, message="Pinning places on the map")
        trip_id, reel_id, added = await self.library.save_extraction(
            metadata, result, progress=lambda msg: self.store.update(job_id, message=msg),
            images=dict(frames), photo_attribution="From your screenshot",
        )
        shutil.rmtree(folder, ignore_errors=True)
        self._finish(job_id, len(result.places), added, [], trip_id, reel_id)

    def _finish(self, job_id: str, found: int, added: int, warnings: list[str], trip_id, reel_id) -> None:
        message = f"Found {found} place{'s' if found != 1 else ''}"
        if found and added < found:
            message += f" ({found - added} already saved)"
        self.store.update(
            job_id, status=JobStatus.done, message=message, warnings=warnings,
            trip_id=trip_id, reel_id=reel_id, added_places=added,
        )
