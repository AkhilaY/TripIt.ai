import asyncio
import base64
import binascii
import hashlib
import hmac
import html
import logging
import mimetypes
import re
import secrets
import shutil
import time
from contextlib import asynccontextmanager
from datetime import date, datetime, timedelta, timezone
from functools import lru_cache
from pathlib import Path
from typing import Annotated, Literal, Optional
from urllib.parse import quote

import httpx
from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, Response
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from .concierge import Curator, profile_text
from .config import Settings, get_settings
from .auth import Accounts, AuthError, User
from .db import CURRENT_USER, Database
from .discover import DiscoverService
from .calendar import CalendarService
from .events import EventsService, Ticketmaster
from .lounges import LoungeService
from . import tripcheck
from .schedule import day_times
from .exports import ExportError, ics, kml, schedule
from . import cityphotos, mail, sample, tripdoc
from .cityphotos import CityPhotos
from .geocode import GooglePlacesGeocoder, NoGeocoder, clean_website, make_geocoder
from .jobs import JobStore
from .library import Library
from .llm import ClaudeError, ClaudeService
from .maplinks import NotAMapLink, is_map_link
from .maplinks import parse as parse_map_link
from .maplinks import resolve as resolve_map_link
from .media import UnsupportedURLError, find_url, platform_for
from .models import (
    TripStopsRequest,
    WeatherDay,
    AddFromLinkRequest,
    AddToDayRequest,
    Booking,
    BookingDraft,
    BookingInput,
    BookingListItem,
    CalendarFeed,
    CalendarResult,
    AddPlaceRequest,
    AddPlaceResult,
    BriefingRequest,
    ConciergeReply,
    ConciergeRequest,
    CreateJobRequest,
    DayBriefing,
    DayLegs,
    RoutesFromRequest,
    RoutesFromResponse,
    Job,
    JobStatus,
    DiscoverArea,
    DiscoverKind,
    DiscoverResult,
    HomeRequest,
    Folder,
    FolderInput,
    FolderRename,
    ListExport,
    NewTripRequest,
    PlaceIds,
    PlaceDetail,
    LoungeResult,
    HomeSetting,
    LocateRequest,
    MenuRequest,
    MenuUploadRequest,
    PlaceMenu,
    MoveRequest,
    AIConsentBody,
    PackingCategories,
    PackingItemInput,
    PackingList,
    PackingRequest,
    PackingStart,
    Place,
    PlaceUpdate,
    PlanRequest,
    PlanResult,
    PlaceCandidate,
    PlanTripRequest,
    PushSubscriptionRequest,
    Reel,
    ReadBookingsRequest,
    ReadTripRequest,
    TripDates,
    TripDraft,
    ReorderRequest,
    ScreenshotJobRequest,
    SearchPlacesRequest,
    TidyRequest,
    TripEvents,
    InviteLink,
    JoinPreview,
    ShareLink,
    TripMember,
    Trip,
    TasteProfile,
    TripDetail,
    TripEdits,
    TripUpdate,
)
from .menu_browser import BrowserRenderer, browser_available
from .menus import MENU_CATEGORIES, MenuService, SafeFetcher
from .needs import NeedsService
from .packing import PackingService
from .photos import PhotoStore, fetch_bytes as fetch_photo_bytes
from . import modelcheck
from .appstore import AppStoreError, account_token, plus_until, verify_jws
from .plans import PLANS, PlanOut, out_of_saves, plan_for, upgrade_message
from .packing import parse_lines
from .apple import AppleError, AppleSignIn
from .reserve import find_reserve_link
from .pipeline import Pipeline
from .monitoring import RateLimit, init_monitoring, report_client_error, report_feedback, set_user
from .push import ApnsConfig, Push
from .routing import Router
from .usage import BudgetExceeded, Usage
from .weather import Weather

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
log = logging.getLogger("tripit")
mimetypes.add_type("application/manifest+json", ".webmanifest")

STATIC_DIR = Path(__file__).parent / "static"


def build_services(app: FastAPI, settings: Settings) -> None:
    db = Database(settings.database_path)
    photos = PhotoStore(Path(settings.photos_dir or Path(settings.database_path).parent / "photos"), settings.app_api_key)
    db.photo_url = photos.url
    app.state.db = db
    app.state.accounts = Accounts(db, settings.app_api_key, open_signup=settings.open_signup)
    app.state.apple = AppleSignIn([c.strip() for c in (settings.apple_client_ids or settings.apns_topic).split(",")],
                                  team_id=settings.apple_team_id or settings.apns_team_id, key_id=settings.apple_signin_key_id,
                                  private_key=settings.apple_signin_key)
    app.state.photos = photos
    app.state.city_photos = CityPhotos(db, settings.unsplash_access_key)
    app.state.store = JobStore(db)
    app.state.claude = ClaudeService(settings)
    app.state.claude.usage = usage = Usage(db, settings)
    app.state.library = Library(db, make_geocoder(settings), photos=photos)
    app.state.pipeline = Pipeline(settings, app.state.store, app.state.claude, app.state.library)
    app.state.router = Router(db, settings)
    app.state.router.meter = usage.record_google
    if hasattr(app.state.library.geocoder, "meter"):
        app.state.library.geocoder.meter = usage.record_google
    app.state.push = Push(db, Path(settings.database_path).parent / "vapid_private.pem", settings.push_contact,
                          apns=ApnsConfig.from_settings(settings))
    app.state.curator = Curator(db, app.state.claude)
    app.state.discover = DiscoverService(db, app.state.claude, app.state.library.geocoder, photos)
    app.state.lounges = LoungeService(db, app.state.claude)
    cur = app.state.curator
    cur.geocoder, cur.photo_url = app.state.library.geocoder, app.state.discover.photo_url
    cur.fetch_photo = lambda ref: fetch_photo_bytes(ref, photos, settings.google_maps_api_key, count_google=usage.record_google)
    cur.web, cur.web_searches = settings.edits_web, settings.edits_web_searches
    app.state.calendar = CalendarService(db, photos)
    app.state.needs = NeedsService(db, app.state.claude)
    app.state.events = EventsService(db, app.state.claude, Ticketmaster(settings), app.state.library)
    app.state.packing = PackingService(db, app.state.claude, Weather(settings), app.state.library)
    fetcher = SafeFetcher()
    renderer = BrowserRenderer(fetcher, settings.menu_browser_path) if settings.menu_browser and browser_available() else None
    app.state.menus = MenuService(db, app.state.claude, fetcher, app.state.library.geocoder, settings, renderer)
    app.state.pipeline.on_finished = lambda job: notify_import(app, job)


async def notify_import(app: FastAPI, job: Optional[Job]) -> None:
    """Push notification when an import finishes, since sharing from TikTok happens in the background."""
    if job is None or not getattr(app.state, "push", None):
        return
    places = [p for p in app.state.db.list_places(saved_only=True) if job.reel_id and job.reel_id in p.reel_ids]
    cities = [p.city for p in places if p.city]
    city = max(set(cities), key=cities.count) if cities else None
    if job.status == JobStatus.done:
        n = job.added_places
        where = f" in {city}" if city else ""
        if n:
            title = f"{n} new place{'s' if n != 1 else ''} saved{where}"
        elif places:
            title = f"Already in your saved places{where}"
        else:
            title = "No places found in that reel"
        body = (job.result.title if job.result and job.result.title else job.message) or ""
        if job.reel and job.reel.uploader:
            body = f"{body} · @{job.reel.uploader}" if body else f"@{job.reel.uploader}"
        url = f"/#/saved?reel={job.reel_id}" if places else "/#/imports"
    else:
        title, body, url = "Couldn't import a reel", job.message or "Tap to see what happened", "/#/imports"
    await app.state.push.send_all({"title": title, "body": body, "url": url, "tag": job.id})

def _warm_whisper(settings: Settings) -> None:
    from .transcribe import _get_model
    try:
        _get_model(settings)
    except Exception:  # noqa: BLE001 - logged inside; imports still work without speech
        pass


def _prune_disk(settings: Settings, photo_days: int = 90, upload_days: int = 7) -> None:
    """Keeps the disk from filling: cached Google photos not fetched again in 90 days, and screenshots left behind
    by imports that never finished after a week. Both come back on their own if needed."""
    root = Path(settings.database_path).parent
    photos = Path(settings.photos_dir) if settings.photos_dir else root / "photos"
    now = time.time()
    for folder, days in ((photos / "google-cache", photo_days), (root / "uploads", upload_days)):
        if not folder.is_dir():
            continue
        for item in folder.iterdir():
            try:
                if now - item.stat().st_mtime > days * 86400:
                    shutil.rmtree(item, ignore_errors=True) if item.is_dir() else item.unlink(missing_ok=True)
            except OSError:
                pass


@asynccontextmanager
async def lifespan(app: FastAPI):
    if not hasattr(app.state, "pipeline"):  # tests inject their own services
        build_services(app, get_settings())
        # Load Whisper in the background now, so the first import doesn't wait and a problem shows in the logs.
        asyncio.get_running_loop().run_in_executor(None, _warm_whisper, get_settings())
    app.state.tasks = set()
    asyncio.get_running_loop().run_in_executor(None, _prune_disk, get_settings())
    # Pick up imports that were interrupted by a restart, each as the person who started it.
    for job in app.state.db.unfinished_jobs():
        reset = CURRENT_USER.set(job.user_id)
        try:
            start_job(app, job.id, job.url, app.state.db.job_shared_text(job.id))
        finally:
            CURRENT_USER.reset(reset)
    yield


init_monitoring(get_settings())
app = FastAPI(title="TripIt.ai", lifespan=lifespan)

MAX_BODY = 40 * 1024 * 1024  # ten screenshots as base64 fit easily; anything bigger is refused before it's read
SECURITY_HEADERS = {
    "Strict-Transport-Security": "max-age=31536000; includeSubDomains",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "strict-origin-when-cross-origin",
    "Permissions-Policy": "camera=(), microphone=(), geolocation=(self)",
}


@app.middleware("http")
async def guard(request: Request, call_next):
    """Refuses oversized bodies before reading them, and adds the standard security headers to every response."""
    try:
        size = int(request.headers.get("content-length") or 0)
    except ValueError:
        size = 0
    if size > MAX_BODY:
        return JSONResponse({"detail": "That's too large to send. Try fewer or smaller images."}, status_code=413)
    response = await call_next(request)
    for name, value in SECURITY_HEADERS.items():
        response.headers.setdefault(name, value)
    return response


_AUTH_HITS: dict[str, list[float]] = {}


def _throttle_auth(request: Request, limit: int = 20, window: int = 600) -> None:
    """Sign-in and sign-up attempts from one address: 20 in 10 minutes, then a pause. Stops scripted sign-ups and
    password guessing across many emails (each email also has its own limit)."""
    ip = request.headers.get("fly-client-ip") or (request.client.host if request.client else "unknown")
    now = time.time()
    hits = [t for t in _AUTH_HITS.get(ip, []) if now - t < window]
    if len(hits) >= limit:
        raise HTTPException(status_code=429, detail="Too many attempts. Wait a few minutes and try again.")
    _AUTH_HITS[ip] = hits + [now]
    if len(_AUTH_HITS) > 50_000:  # keep memory bounded
        for key in [k for k, v in _AUTH_HITS.items() if not v or now - v[-1] > window]:
            _AUTH_HITS.pop(key, None)


def start_job(app: FastAPI, job_id: str, url: str, shared_text: Optional[str]) -> None:
    task = asyncio.create_task(app.state.pipeline.run(job_id, url, shared_text))
    app.state.tasks.add(task)
    task.add_done_callback(app.state.tasks.discard)


SESSION_COOKIE = "tripit_session"
IMPORT_PATHS = {"/v1/jobs", "/v1/jobs/screenshots"}


def _accounts(request: Request) -> Accounts:
    return request.app.state.accounts


async def authenticate(
    request: Request,
    settings: Annotated[Settings, Depends(get_settings)],
    x_api_key: Annotated[Optional[str], Header()] = None,
    authorization: Annotated[Optional[str], Header()] = None,
    x_tripit: Annotated[Optional[str], Header()] = None,
) -> Optional[User]:
    """Works out who is asking and limits the request to their data (see db.CURRENT_USER).

    - A session: the web app's cookie, or "Authorization: Bearer <token>" from the iOS app.
    - X-API-Key: the server key (the owner, or everyone's shared data before accounts existed), or someone's
      personal Shortcut key, which may only send links and screenshots to import.
    Async on purpose: it must run in the request's own task so the user it sets carries into the endpoint."""
    accounts = _accounts(request)
    user: Optional[User] = None
    if authorization and authorization.lower().startswith("bearer "):
        user = accounts.session_user(authorization[7:].strip())
        if user is None:
            raise HTTPException(status_code=401, detail="Your session has ended. Sign in again.")
    elif request.cookies.get(SESSION_COOKIE):
        user = accounts.session_user(request.cookies[SESSION_COOKIE])
        if user is not None and request.method not in ("GET", "HEAD", "OPTIONS") and x_tripit != "1":
            raise HTTPException(status_code=403, detail="This request didn't come from the app")
        if user is None and not x_api_key:
            raise HTTPException(status_code=401, detail="Your session has ended. Sign in again.")
    if user is None and x_api_key:
        if settings.app_api_key and secrets.compare_digest(x_api_key, settings.app_api_key):
            user = accounts.owner()  # None until the first account exists: the old single-user setup
        else:
            found = accounts.key_user(x_api_key)
            if found is None:
                raise HTTPException(status_code=401, detail="Invalid API key")
            user, scope = found
            if scope == "import" and not (request.method == "POST" and request.url.path in IMPORT_PATHS):
                raise HTTPException(status_code=403, detail="This key can only send links to The Travel Edit")
    elif user is None:
        if settings.app_api_key:
            raise HTTPException(status_code=401, detail="Sign in to The Travel Edit")
        user = accounts.owner()  # local development without a key
    CURRENT_USER.set(user.id if user else None)
    request.state.user = user
    set_user(user.id if user else None)
    return user


Auth = Depends(authenticate)


AI_CONSENT_KEY = "ai_consent"


def _require_ai_consent(request: Request) -> None:
    """Features that send your posts, screenshots or plans to Anthropic need your OK first (App Store 5.1.2).
    The app asks once and retries; the server key (the owner's) is always allowed."""
    user = getattr(request.state, "user", None)
    if user is not None and not _db(request).get_setting(AI_CONSENT_KEY):
        raise HTTPException(status_code=428, detail="ai_consent_required")


AIConsent = Depends(_require_ai_consent)


def _me(request: Request) -> User:
    user = getattr(request.state, "user", None)
    if user is None:
        raise HTTPException(status_code=403, detail="Create your account first")
    return user


def _claude_http(e: ClaudeError) -> HTTPException:
    """429 when a budget or today's limit stopped the call (the message says when it resets), else 502."""
    return HTTPException(status_code=429 if isinstance(e, BudgetExceeded) else 502, detail=str(e))


def _allow(request: Request, feature: str) -> None:
    """Turns work away up front (before downloading a reel, say) when its AI call wouldn't be allowed."""
    usage = getattr(request.app.state.claude, "usage", None)
    if usage is not None:
        try:
            usage.check(feature)
        except BudgetExceeded as e:
            raise _claude_http(e)


def _count_google(request: Request, kind: str) -> None:
    usage = getattr(request.app.state.claude, "usage", None)
    if usage is not None:
        usage.record_google(kind)


def _feature(name: str) -> None:
    """Endpoints of a feature switched off (FEATURES_OFF) answer 404, so nothing spends money on it."""
    from .config import features_off
    if name in features_off(get_settings()):
        raise HTTPException(status_code=404, detail="That isn't available in The Travel Edit right now")


def _admin(request: Request) -> User:
    user = _me(request)
    if not user.is_admin:
        raise HTTPException(status_code=403, detail="Only the owner can do that")
    return user


def _db(request: Request) -> Database:
    return request.app.state.db


def _library(request: Request) -> Library:
    return request.app.state.library


def _trip_or_404(request: Request, trip_id: str) -> TripDetail:
    trip = _db(request).get_trip_detail(trip_id)
    if trip is None:
        raise HTTPException(status_code=404, detail="Trip not found")
    trip.closures = tripcheck.closures(trip)
    trip.schedule = [t for d in range(1, trip.day_count + 1) for t in day_times(trip.day_places(d))]
    if trip.member_count or trip.role == "editor":
        me = getattr(request.state, "user", None)
        trip.members = [TripMember(user_id=m["id"], name=m["name"] or m["email"].split("@")[0], role=m["role"],
                                   you=bool(me and me.id == m["id"])) for m in _db(request).members(trip_id)]
    return trip


def _place_or_404(request: Request, place_id: str) -> Place:
    place = _db(request).get_place(place_id)
    if place is None:
        raise HTTPException(status_code=404, detail="Place not found")
    return place


# ---------- Accounts ----------


class SignUpRequest(BaseModel):
    email: str = Field(max_length=200)
    password: str = Field(max_length=200)
    invite: str = Field(max_length=200)
    name: str = Field(default="", max_length=80)


class SignInRequest(BaseModel):
    email: str = Field(max_length=200)
    password: str = Field(max_length=200)


class PasswordChange(BaseModel):
    current: str = Field(max_length=200)
    new: str = Field(max_length=200)


class PasswordCheck(BaseModel):
    password: str = Field(default="", max_length=200)
    confirm: str = Field(default="", max_length=20)  # "delete", for accounts without a password (Sign in with Apple)


class InviteRequest(BaseModel):
    note: str = Field(default="", max_length=80)


class MeOut(BaseModel):
    id: str
    email: str
    name: str
    is_admin: bool
    has_import_key: bool = False
    has_password: bool = True  # False for accounts made with Sign in with Apple


class SessionOut(BaseModel):
    user: MeOut
    token: str  # for the iOS app's "Authorization: Bearer"; the web app uses the cookie


def _me_out(request: Request, user: User) -> MeOut:
    accounts = _accounts(request)
    return MeOut(id=user.id, email="" if user.email.endswith("@users.traveledit.invalid") else user.email, name=user.name,
                 is_admin=user.is_admin, has_import_key=accounts.has_import_key(user), has_password=accounts.has_password(user))


def _start_session(request: Request, response: Response, user: User) -> SessionOut:
    token = _accounts(request).new_session(user, request.headers.get("user-agent", ""))
    https = request.url.scheme == "https" or request.headers.get("x-forwarded-proto") == "https"
    response.set_cookie(SESSION_COOKIE, token, max_age=90 * 86400, httponly=True, secure=https, samesite="lax", path="/")
    return SessionOut(user=_me_out(request, user), token=token)


@app.get("/v1/auth/status")
async def auth_status(request: Request) -> dict:
    """Whether accounts exist yet (if not, the first one is made with the server key) and whether you're signed in."""
    accounts = _accounts(request)
    signed_in = accounts.session_user(request.cookies.get(SESSION_COOKIE, "")) is not None
    return {"accounts": accounts.owner() is not None, "signed_in": signed_in, "open_signup": accounts.open_signup,
            "apple": _apple(request).enabled}


class AppleSignInRequest(BaseModel):
    identity_token: str = Field(max_length=5000)
    authorization_code: Optional[str] = Field(default=None, max_length=1000)
    nonce: Optional[str] = Field(default=None, max_length=200)  # the raw nonce whose SHA-256 the app gave Apple
    name: str = Field(default="", max_length=80)  # Apple only shares it the first time


def _apple(request: Request) -> AppleSignIn:
    return getattr(request.app.state, "apple", None) or AppleSignIn([])


@app.post("/v1/auth/apple", response_model=SessionOut)
async def sign_in_with_apple(body: AppleSignInRequest, request: Request, response: Response) -> SessionOut:
    """Signs in (or up) with the identity token from Sign in with Apple on the iPhone."""
    _throttle_auth(request)
    apple = _apple(request)
    try:
        claims = await apple.verify(body.identity_token, body.nonce)
    except AppleError as e:
        raise HTTPException(status_code=401, detail=str(e))
    accounts = _accounts(request)
    verified = claims.get("email_verified") in (True, "true")
    try:
        user, _ = accounts.apple_user(claims["sub"], claims.get("email"), verified, body.name)
    except AuthError as e:
        raise HTTPException(status_code=403, detail=str(e))
    if body.authorization_code and apple.can_revoke:
        token = await apple.refresh_token(body.authorization_code, claims["aud"])
        if token:
            accounts.set_apple_token(user, token)
    return _start_session(request, response, user)


@app.post("/v1/auth/signup", response_model=SessionOut, status_code=201)
async def sign_up(body: SignUpRequest, request: Request, response: Response) -> SessionOut:
    _throttle_auth(request)
    try:
        user = _accounts(request).sign_up(body.email, body.password, body.invite, body.name)
    except AuthError as e:
        raise HTTPException(status_code=422, detail=str(e))
    return _start_session(request, response, user)


@app.post("/v1/auth/login", response_model=SessionOut)
async def sign_in(body: SignInRequest, request: Request, response: Response) -> SessionOut:
    _throttle_auth(request)
    try:
        user = _accounts(request).sign_in(body.email, body.password)
    except AuthError as e:
        raise HTTPException(status_code=401, detail=str(e))
    return _start_session(request, response, user)


class ForgotRequest(BaseModel):
    email: str = Field(max_length=200)


class ResetRequest(BaseModel):
    email: str = Field(max_length=200)
    code: str = Field(max_length=12)
    password: str = Field(max_length=200)


@app.post("/v1/auth/forgot", status_code=202)
async def forgot_password(body: ForgotRequest, request: Request,
                          settings: Annotated[Settings, Depends(get_settings)]) -> dict:
    """Emails a 6-digit code for setting a new password. Says the same whether or not there's an account, so it
    can't be used to find out who has one."""
    _throttle_auth(request)
    if not settings.resend_api_key:
        raise HTTPException(status_code=503, detail="Password reset by email isn't set up yet. Contact support to reset it.")
    code = _accounts(request).start_reset(body.email)
    if code:
        await mail.send(settings.resend_api_key, settings.email_from, body.email.strip().lower(),
                        "Your Travel Edit code",
                        f"Your code to set a new password is {code}\n\nIt works for 30 minutes. If you didn't ask for it, "
                        "you can ignore this email; your password hasn't changed.\n\nThe Travel Edit")
    return {"sent": True}


@app.post("/v1/auth/reset", response_model=SessionOut)
async def reset_password(body: ResetRequest, request: Request, response: Response) -> SessionOut:
    """Sets a new password with the emailed code, signs out everywhere else, and signs in here."""
    _throttle_auth(request)
    try:
        user = _accounts(request).finish_reset(body.email, body.code, body.password)
    except AuthError as e:
        raise HTTPException(status_code=422, detail=str(e))
    return _start_session(request, response, user)


@app.post("/v1/auth/logout", status_code=204)
async def sign_out(request: Request, response: Response, authorization: Annotated[Optional[str], Header()] = None) -> Response:
    token = request.cookies.get(SESSION_COOKIE) or (authorization[7:].strip() if authorization and authorization.lower().startswith("bearer ") else "")
    if token:
        _accounts(request).end_session(token)
    out = Response(status_code=204)
    out.delete_cookie(SESSION_COOKIE, path="/")
    return out


@app.get("/v1/me", response_model=Optional[MeOut], dependencies=[Auth])
async def me(request: Request) -> Optional[MeOut]:
    """You, or null in the single-user setup from before accounts."""
    user = getattr(request.state, "user", None)
    return _me_out(request, user) if user else None


class NameChange(BaseModel):
    name: str = Field(max_length=80)


@app.get("/v1/me/plan", response_model=PlanOut, dependencies=[Auth])
async def my_plan(request: Request) -> PlanOut:
    """Your plan and how many of this month's free video saves you've used."""
    return _plan(request, _me(request))


class AppStorePurchase(BaseModel):
    signed_transaction: str = Field(max_length=20000)


def _bundle_ids() -> list[str]:
    settings = get_settings()
    return [c.strip() for c in (settings.apple_client_ids or settings.apns_topic).split(",") if c.strip()]


def _paid_period(tx: dict) -> tuple[int, bool]:
    """When a transaction's paid period began, and whether it was refunded."""
    return int(tx.get("purchaseDate") or 0), bool(tx.get("revocationDate"))


@app.post("/v1/me/plan/appstore", response_model=PlanOut, dependencies=[Auth])
async def appstore_purchase(body: AppStorePurchase, request: Request) -> PlanOut:
    """A Plus purchase or restore from the app: the signed transaction StoreKit gave it. Apple's signature is
    checked, and the subscription must have been bought by this account."""
    user = _me(request)
    try:
        tx = verify_jws(body.signed_transaction)
        until = plus_until(tx, _bundle_ids())
    except AppStoreError as e:
        log.warning("App Store purchase from %s not confirmed: %s", user.id, e)
        raise HTTPException(status_code=422, detail=f"Couldn't confirm this purchase with the App Store ({e}).")
    token = account_token(user.id)
    db = _db(request)
    # Bought by another account that still exists (one that was deleted no longer holds its subscription).
    bought_with, original = (tx.get("appAccountToken") or "").lower(), str(tx.get("originalTransactionId") or "") or None
    if bought_with != token and db.user_for_appstore(bought_with or None, original) not in (None, user.id):
        raise HTTPException(status_code=409, detail="This subscription belongs to another Travel Edit account. "
                                                    "Sign in to that account to use it.")
    db.set_appstore_subscription(user.id, token, original, until, *_paid_period(tx))
    log.info("App Store %s for %s: Plus until %s", tx.get("productId"), user.id, until)
    return _plan(request, user)


class AppStoreNotification(BaseModel):
    signedPayload: str = Field(max_length=100000)


@app.post("/v1/appstore/notifications", status_code=200)
async def appstore_notification(body: AppStoreNotification, request: Request) -> dict:
    """App Store Server Notifications (version 2): renewals, expiries, refunds and so on. Set this URL in App
    Store Connect (App Information > App Store Server Notifications) for both production and sandbox."""
    try:
        note = verify_jws(body.signedPayload)
        signed = (note.get("data") or {}).get("signedTransactionInfo")
        if not signed:
            return {"ok": True}  # e.g. a TEST notification
        tx = verify_jws(signed)
        until = plus_until(tx, _bundle_ids())
    except AppStoreError as e:
        log.warning("Ignored an App Store notification: %s", e)
        raise HTTPException(status_code=400, detail=str(e))
    db = _db(request)
    original = str(tx.get("originalTransactionId") or "") or None
    user_id = db.user_for_appstore((tx.get("appAccountToken") or "").lower() or None, original)
    if user_id is None:
        log.warning("App Store %s for an unknown account", note.get("notificationType"))
        return {"ok": True}
    db.set_appstore_subscription(user_id, account_token(user_id), original, until, *_paid_period(tx))
    log.info("App Store %s/%s for %s: Plus until %s", note.get("notificationType"), note.get("subtype"), user_id, until)
    return {"ok": True}


@app.patch("/v1/me", response_model=MeOut, dependencies=[Auth])
async def update_me(body: NameChange, request: Request) -> MeOut:
    """Your name, as the greeting and shared trips show it."""
    return _me_out(request, _accounts(request).set_name(_me(request), body.name))


@app.post("/v1/me/password", status_code=204, dependencies=[Auth])
async def change_password(body: PasswordChange, request: Request) -> Response:
    try:
        _accounts(request).change_password(_me(request), body.current, body.new)
    except AuthError as e:
        raise HTTPException(status_code=422, detail=str(e))
    return Response(status_code=204)


@app.post("/v1/me/import-key", dependencies=[Auth])
async def new_import_key(request: Request) -> dict:
    """A personal key for the iPhone share Shortcut. It can only send links and screenshots; a new one replaces the old."""
    return {"key": _accounts(request).new_import_key(_me(request))}


@app.delete("/v1/me", status_code=204, dependencies=[Auth])
async def delete_account(body: PasswordCheck, request: Request) -> Response:
    """Deletes your account and everything in it: places, folders, trips, bookings and photos."""
    accounts, user = _accounts(request), _me(request)
    if accounts.has_password(user):
        try:
            accounts.sign_in(user.email, body.password)
        except AuthError:
            raise HTTPException(status_code=422, detail="Your password isn't right")
    elif body.confirm.strip().lower() != "delete":
        raise HTTPException(status_code=422, detail="Type DELETE to confirm")
    apple = _apple(request)
    token = accounts.apple_token(user)
    if token and apple.client_ids:
        await apple.revoke(token, apple.client_ids[0])  # Apple asks apps to end the Apple sign-in too
    library = _library(request)
    if library.photos:
        for place in _db(request).list_places():
            library.photos.delete(_db(request).photo_refs(place.id))
    accounts.delete_user(user)
    out = Response(status_code=204)
    out.delete_cookie(SESSION_COOKIE, path="/")
    return out


@app.get("/v1/admin/users", dependencies=[Auth])
async def admin_users(request: Request) -> list[dict]:
    _admin(request)
    return [{"id": u.id, "email": u.email, "name": u.name, "is_admin": u.is_admin, "created_at": u.created_at,
             "plan": (plan := _db(request).user_plan(u.id)),
             "plus_given": plan == "plus" and _db(request).plus_expires_at(u.id) is None}  # by you, not bought
            for u in _accounts(request).list_users()]


class PlanChange(BaseModel):
    plan: str


@app.put("/v1/admin/users/{user_id}/plan", dependencies=[Auth])
async def admin_set_plan(user_id: str, body: PlanChange, request: Request) -> dict:
    """Puts someone on Free or Plus by hand (testers, refunds) until purchases are in the app."""
    _admin(request)
    if body.plan not in PLANS:
        raise HTTPException(status_code=422, detail="Plan must be free or plus")
    if _accounts(request).get_user(user_id) is None:
        raise HTTPException(status_code=404, detail="No such account")
    _db(request).set_user_plan(user_id, body.plan)
    return {"id": user_id, "plan": body.plan}


@app.post("/v1/admin/users/{user_id}/reset-password", dependencies=[Auth])
async def admin_reset_password(user_id: str, request: Request) -> dict:
    """A temporary password to give the person; it signs them out everywhere."""
    _admin(request)
    if _accounts(request).get_user(user_id) is None:
        raise HTTPException(status_code=404, detail="No such account")
    return {"password": _accounts(request).reset_password(user_id)}


@app.get("/v1/admin/invites", dependencies=[Auth])
async def admin_invites(request: Request) -> list[dict]:
    _admin(request)
    return _accounts(request).list_invites()


@app.post("/v1/admin/invites", status_code=201, dependencies=[Auth])
async def admin_new_invite(body: InviteRequest, request: Request) -> dict:
    """A one-time invite code. It's shown once; only a hash is kept."""
    return {"code": _accounts(request).create_invite(_admin(request), body.note)}


@app.delete("/v1/admin/invites/{invite_id}", status_code=204, dependencies=[Auth])
async def admin_delete_invite(invite_id: str, request: Request) -> Response:
    _admin(request)
    _accounts(request).delete_invite(invite_id)
    return Response(status_code=204)


# ---------- Error reports and feedback ----------


class ClientError(BaseModel):
    source: Literal["web", "ios", "ios-web"] = "web"
    message: str = Field(max_length=2000)
    stack: str = Field(default="", max_length=10000)
    url: str = Field(default="", max_length=500)
    version: str = Field(default="", max_length=40)


class FeedbackIn(BaseModel):
    message: str = Field(min_length=1, max_length=4000)
    screen: str = Field(default="", max_length=200)
    version: str = Field(default="", max_length=40)
    platform: str = Field(default="", max_length=40)


_client_errors = RateLimit(limit=20)


def _signed_in(request: Request, authorization: Optional[str]) -> Optional[User]:
    """Who sent a report, if they're signed in (reports are accepted either way)."""
    token = authorization[7:].strip() if authorization and authorization.lower().startswith("bearer ") else request.cookies.get(SESSION_COOKIE, "")
    return _accounts(request).session_user(token) if token else None


@app.post("/v1/client-errors", status_code=204)
async def client_error(body: ClientError, request: Request, authorization: Annotated[Optional[str], Header()] = None) -> Response:
    """JavaScript errors from the web app (and the iOS app's web screens) and errors the iOS app catches, passed on
    to error reporting. No sign-in needed, so errors on the sign-in screen are seen too; limited per address."""
    ip = request.headers.get("fly-client-ip") or (request.client.host if request.client else "unknown")
    if _client_errors.allow(ip):
        user = _signed_in(request, authorization)
        report_client_error(body.source, body.message, stack=body.stack, url=body.url, version=body.version,
                            user_id=user.id if user else None)
    return Response(status_code=204)


@app.post("/v1/feedback", status_code=201, dependencies=[Auth])
async def send_feedback(body: FeedbackIn, request: Request) -> dict:
    """Feedback from Profile → Send feedback: kept on the server and forwarded to error reporting, with the
    sender's email so you can reply."""
    user = getattr(request.state, "user", None)
    message = body.message.strip()
    if not message:
        raise HTTPException(status_code=422, detail="Write a few words first")
    context = {"screen": body.screen, "version": body.version, "platform": body.platform}
    feedback_id = _db(request).add_feedback(user.id if user else None, message, context)
    report_feedback(message, user_id=user.id if user else None, email=user.email if user else "", context=context)
    return {"id": feedback_id}


def _usage(request: Request) -> Usage:
    usage = getattr(request.app.state.claude, "usage", None)
    if usage is None:
        raise HTTPException(status_code=404, detail="Usage tracking isn't set up")
    return usage


@app.get("/v1/admin/usage", dependencies=[Auth])
async def admin_usage(request: Request, days: int = 30) -> dict:
    """AI spend by day, feature and person, Google Maps calls, and the budgets and limits in force."""
    _admin(request)
    return _usage(request).report(min(max(days, 1), 120))


class ModelCheckRequest(BaseModel):
    count: int = Field(default=20, ge=1, le=60)
    skip: int = Field(default=0, ge=0, le=200)  # leave out the most recent posts (to redo part of an earlier run)
    arms: str = Field(default="", max_length=300)  # "model:frames[:effort] ...", the first is the baseline; "hybrid" too


@app.post("/v1/admin/model-check", status_code=202, dependencies=[Auth])
async def start_model_check(body: ModelCheckRequest, request: Request) -> dict:
    """Starts comparing models for reading posts on recent saves (owner only; costs real money). Follow it with GET."""
    _admin(request)
    state = request.app.state
    current = getattr(state, "model_check", None)
    if current and current["running"]:
        raise HTTPException(status_code=409, detail="A comparison is already running")
    lines: list[str] = []
    state.model_check = check = {"running": True, "lines": lines}

    async def run() -> None:
        try:
            await modelcheck.compare(get_settings(), _db(request), body.count, modelcheck.parse_arms(body.arms), lines.append, skip=body.skip)
        except Exception as e:
            log.exception("Model comparison failed")
            lines.append(f"Stopped: {type(e).__name__}")
        finally:
            check["running"] = False

    check["task"] = asyncio.create_task(run())
    return {"started": True}


@app.get("/v1/admin/model-check", dependencies=[Auth])
async def model_check_progress(request: Request, since: int = 0) -> dict:
    _admin(request)
    check = getattr(request.app.state, "model_check", None) or {"running": False, "lines": []}
    return {"running": check["running"], "lines": check["lines"][max(0, since):], "total": len(check["lines"])}


@app.put("/v1/admin/usage/limits", dependencies=[Auth])
async def admin_usage_limits(body: dict[str, Optional[float]], request: Request) -> dict:
    """Changes budgets and daily limits (keys as in "config"); null puts one back to the server setting."""
    _admin(request)
    return _usage(request).set_config(body)


@app.get("/v1/admin/feedback", dependencies=[Auth])
async def admin_feedback(request: Request, limit: int = 100) -> list[dict]:
    _admin(request)
    users = {u.id: u.email for u in _accounts(request).list_users()}
    items = _db(request).list_feedback(min(max(limit, 1), 500))
    for item in items:
        item["email"] = users.get(item["user_id"] or "", "")
    return items


@app.get("/v1/features")
async def features() -> dict:
    """Which features are switched off, so the apps can hide them."""
    from .config import features_off
    return {"off": sorted(features_off(get_settings()))}


@app.post("/v1/home/collection", response_model=TripDetail, dependencies=[Auth])
async def home_collection(request: Request) -> TripDetail:
    """Your home city's collection ("Around <city>"), made the first time it's needed: for places and bookings
    near home that aren't part of a trip, such as a pop-up's tickets or a dinner reservation."""
    from .tripcheck import city_key
    home = _library(request).home()
    if not home:
        raise HTTPException(status_code=422, detail="Set your home city in your profile first")
    key = city_key(home["city"])
    trip = next((t for t in _db(request).list_trips() if t.kind == "local" and city_key(t.city) == key and t.role != "editor"), None)
    if trip is None:
        trip = _db(request).create_trip(name=f"Around {home['city']}", city=home["city"], country=home.get("country") or "", kind="local")
    return _trip_or_404(request, trip.id)


@app.get("/health")
async def health() -> dict:
    return {"ok": True}


@app.get("/v1/config", dependencies=[Auth])
async def config(request: Request, settings: Annotated[Settings, Depends(get_settings)]) -> dict:
    """Also used by the web app to check the API key."""
    geocoder = request.app.state.library.geocoder
    name = "google" if isinstance(geocoder, GooglePlacesGeocoder) else "none" if isinstance(geocoder, NoGeocoder) else "openstreetmap"
    return {
        "ok": True,
        "geocoder": name,
        "routing": request.app.state.router.provider,
        "google_maps_key": settings.google_maps_browser_key or None,
        "push_public_key": request.app.state.push.public_key if getattr(request.app.state, "push", None) else None,
    }


# ---------- Imports (jobs) ----------


@app.post("/v1/jobs", response_model=Job, status_code=202, dependencies=[Auth, AIConsent])
async def create_job(body: CreateJobRequest, request: Request) -> Job:
    # The iOS Shortcut may send the link in either field, wrapped in caption text.
    url = find_url(body.url) or find_url(body.shared_text or "") or body.url.strip()
    try:
        platform_for(url)
    except UnsupportedURLError as e:
        raise HTTPException(status_code=422, detail=str(e))

    shared_text = body.shared_text if body.shared_text and body.shared_text.strip() != url else None
    if _db(request).reusable_job(url) is None:
        _check_video_saves(request)
    _allow(request, "import")
    job, created = await request.app.state.store.create(url, shared_text)
    if created:
        start_job(request.app, job.id, url, shared_text)
    return job


def _plan(request: Request, user: User) -> PlanOut:
    return plan_for(_db(request), user.id, user.is_admin, get_settings().free_video_saves_per_month)


def _check_video_saves(request: Request) -> None:
    """402 once the free plan's video saves for the month are used up (the app and share sheet offer Plus)."""
    user = getattr(request.state, "user", None)
    if user is None:
        return
    plan = _plan(request, user)
    if out_of_saves(plan):
        raise HTTPException(status_code=402, detail=upgrade_message(plan))


def _decode_images(items: list[str]) -> list[bytes]:
    images = []
    for item in items:
        data = item.split(",", 1)[1] if item.startswith("data:") else item
        try:
            raw = base64.b64decode(data, validate=True)
        except (binascii.Error, ValueError):
            raise HTTPException(status_code=422, detail="One of the images couldn't be read")
        if len(raw) > 6 * 1024 * 1024:
            raise HTTPException(status_code=422, detail="Each image must be under 6 MB")
        if not raw.startswith(b"\xff\xd8\xff"):
            raise HTTPException(status_code=422, detail="Images must be JPEGs")
        images.append(raw)
    return images


@app.post("/v1/jobs/screenshots", response_model=Job, status_code=202, dependencies=[Auth, AIConsent])
async def create_screenshot_job(body: ScreenshotJobRequest, request: Request) -> Job:
    """Finds places in screenshots (of a post, map or article) instead of a reel link."""
    images = _decode_images(body.images)
    _allow(request, "import")
    url = request.app.state.pipeline.save_upload(images)
    note = (body.note or "").strip() or None
    job, _ = await request.app.state.store.create(url, note)
    start_job(request.app, job.id, url, note)
    return job


@app.get("/v1/jobs", response_model=list[Job], dependencies=[Auth])
async def list_jobs(request: Request, limit: int = 30) -> list[Job]:
    jobs = request.app.state.store.list(min(max(limit, 1), 100))
    for job in jobs:
        job.result = None  # keep the list light; GET /v1/jobs/{id} has the full result
    return jobs


@app.get("/v1/jobs/{job_id}", response_model=Job, dependencies=[Auth])
async def get_job(job_id: str, request: Request) -> Job:
    job = request.app.state.store.get(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="Job not found")
    return job


@app.post("/v1/jobs/{job_id}/retry", response_model=Job, dependencies=[Auth, AIConsent])
async def retry_job(job_id: str, request: Request) -> Job:
    store = request.app.state.store
    job = store.get(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="Job not found")
    if job.status != JobStatus.failed:
        raise HTTPException(status_code=409, detail="Only failed imports can be retried")
    if not job.url.startswith("upload:"):
        _check_video_saves(request)  # failed saves don't count, so trying again does
    _allow(request, "import")
    store.update(job_id, status=JobStatus.queued, message="Retrying", warnings=[])
    start_job(request.app, job_id, job.url, _db(request).job_shared_text(job_id))
    return store.get(job_id)


# ---------- Trips ----------


@app.get("/v1/trips", response_model=list[Trip], dependencies=[Auth])
async def list_trips(request: Request) -> list[Trip]:
    return _db(request).list_trips()


@app.post("/v1/trips", response_model=TripDetail, status_code=201, dependencies=[Auth])
async def create_trip(body: NewTripRequest, request: Request) -> TripDetail:
    """Makes a trip: a city, how many days, the saved places to include, and whether AI plans it
    (optionally adding suggestions for quiet days) or you build the days yourself."""
    unknown = [pid for pid in body.place_ids if _db(request).get_place(pid) is None]
    if unknown:
        raise HTTPException(status_code=422, detail="Some of those places are no longer saved")
    if any(not b.kind or not b.title for b in body.bookings):
        raise HTTPException(status_code=422, detail="A booking needs a type and a name")
    trip = await _library(request).create_trip(body, request.app.state.claude, _taste(request))
    for b in body.bookings:
        _library(request).add_booking(trip.id, {k: getattr(b, k) for k in b.model_fields_set if k != "place_id"})
    return _trip_or_404(request, trip.id) if body.bookings else trip


@app.post("/v1/trips/read", response_model=TripDraft, dependencies=[Auth, AIConsent])
async def read_trip(body: ReadTripRequest, request: Request) -> TripDraft:
    """Reads a whole trip (cities, dates, bookings) from screenshots or pasted text. Part of Plus. Nothing is saved:
    the app shows it to check, then makes it with POST /v1/trips."""
    _require_plus(request, "Importing a trip is part of Plus.")
    text = (body.text or "").strip() or None
    if not text and not body.images:
        raise HTTPException(status_code=422, detail="Paste the confirmation or add a screenshot")
    images = _decode_images(body.images)
    if request.app.state.claude is None:
        raise HTTPException(status_code=503, detail="This isn't available right now")
    try:
        result = await request.app.state.claude.extract_trip(text, images, date.today().isoformat())
    except ClaudeError as e:
        raise _claude_http(e)
    return _library(request).clean_trip(result)


def _taste(request: Request) -> Optional[str]:
    try:
        return profile_text(request.app.state.curator.profile()) or None
    except Exception:  # the taste profile is a nice-to-have here
        return None


@app.post("/v1/trips/{trip_id}/places", response_model=TripDetail, dependencies=[Auth])
async def add_trip_places(trip_id: str, body: PlaceIds, request: Request) -> TripDetail:
    """Adds saved places to a trip (unscheduled until you put them on a day)."""
    _trip_or_404(request, trip_id)
    db = _db(request)
    for pid in dict.fromkeys(body.place_ids):
        if db.get_place(pid) is None:
            raise HTTPException(status_code=422, detail="Some of those places are no longer saved")
        db.add_to_trip(trip_id, pid)
    return _trip_or_404(request, trip_id)


@app.delete("/v1/trips/{trip_id}/places/{place_id}", response_model=TripDetail, dependencies=[Auth])
async def remove_trip_place(trip_id: str, place_id: str, request: Request) -> TripDetail:
    """Takes a place off the trip. It stays in your saved places (a suggestion you never kept is dropped)."""
    _trip_or_404(request, trip_id)
    _library(request).remove_from_trip(trip_id, place_id)
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/places/{place_id}/keep", response_model=TripDetail, dependencies=[Auth])
async def keep_suggestion(trip_id: str, place_id: str, request: Request) -> TripDetail:
    """Keeps a place the planner suggested: it joins your saved places and loses its "Suggested" label."""
    _trip_or_404(request, trip_id)
    if _library(request).keep_suggestion(trip_id, place_id) is None:
        raise HTTPException(status_code=404, detail="Place not found in this trip")
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/suggest", response_model=TripDetail, dependencies=[Auth, AIConsent])
async def suggest_for_trip(trip_id: str, request: Request) -> TripDetail:
    """Adds a few suggestions to the trip's quiet days (days with fewer than three stops)."""
    trip = _trip_or_404(request, trip_id)
    if not trip.day_count:
        raise HTTPException(status_code=422, detail="Set up the trip's days first")
    if request.app.state.claude is None:
        raise HTTPException(status_code=503, detail="Suggestions aren't available right now")
    await _library(request).fill_gaps(trip_id, request.app.state.claude, _taste(request))
    return _trip_or_404(request, trip_id)


# ---------- Folders ----------


@app.get("/v1/folders", response_model=list[Folder], dependencies=[Auth])
async def list_folders(request: Request) -> list[Folder]:
    return _db(request).list_folders()


def _folder_or_404(request: Request, folder_id: str) -> Folder:
    folder = _db(request).get_folder(folder_id)
    if folder is None:
        raise HTTPException(status_code=404, detail="Folder not found")
    return folder


@app.post("/v1/folders", response_model=Folder, status_code=201, dependencies=[Auth])
async def create_folder(body: FolderInput, request: Request) -> Folder:
    db = _db(request)
    folder = db.create_folder(" ".join(body.name.split()))
    for pid in dict.fromkeys(body.place_ids):
        if db.get_place(pid):
            db.add_to_folder(folder.id, pid)
    return db.get_folder(folder.id)


@app.patch("/v1/folders/{folder_id}", response_model=Folder, dependencies=[Auth])
async def rename_folder(folder_id: str, body: FolderRename, request: Request) -> Folder:
    _folder_or_404(request, folder_id)
    _db(request).rename_folder(folder_id, " ".join(body.name.split()))
    return _folder_or_404(request, folder_id)


@app.delete("/v1/folders/{folder_id}", status_code=204, dependencies=[Auth])
async def delete_folder(folder_id: str, request: Request) -> Response:
    """Deletes the folder; its places stay saved."""
    _folder_or_404(request, folder_id)
    _db(request).delete_folder(folder_id)
    return Response(status_code=204)


@app.post("/v1/folders/{folder_id}/places", response_model=Folder, dependencies=[Auth])
async def add_folder_places(folder_id: str, body: PlaceIds, request: Request) -> Folder:
    _folder_or_404(request, folder_id)
    db = _db(request)
    for pid in dict.fromkeys(body.place_ids):
        if db.get_place(pid):
            db.add_to_folder(folder_id, pid)
    return _folder_or_404(request, folder_id)


@app.delete("/v1/folders/{folder_id}/places/{place_id}", response_model=Folder, dependencies=[Auth])
async def remove_folder_place(folder_id: str, place_id: str, request: Request) -> Folder:
    _folder_or_404(request, folder_id)
    _db(request).remove_from_folder(folder_id, place_id)
    return _folder_or_404(request, folder_id)


@app.get("/v1/trips/{trip_id}", response_model=TripDetail, dependencies=[Auth])
async def get_trip(trip_id: str, request: Request) -> TripDetail:
    return _trip_or_404(request, trip_id)


@app.patch("/v1/trips/{trip_id}", response_model=TripDetail, dependencies=[Auth])
async def update_trip(trip_id: str, body: TripUpdate, request: Request) -> TripDetail:
    _trip_or_404(request, trip_id)
    changes = {k: getattr(body, k) for k in body.model_fields_set}
    for key in ("name", "kind"):
        if changes.get(key) is None:
            changes.pop(key, None)
    _db(request).update_trip(trip_id, **changes)
    return _trip_or_404(request, trip_id)


_WEATHER_CACHE: dict[tuple, tuple[float, Optional[WeatherDay]]] = {}


@app.get("/v1/weather/today", response_model=Optional[WeatherDay], dependencies=[Auth])
async def weather_today(request: Request, lat: float = Query(ge=-90, le=90), lon: float = Query(ge=-180, le=180),
                        on: Optional[date] = None) -> Optional[WeatherDay]:
    """The day's weather where you are (for Home during a trip); null when it isn't available. Kept for an hour."""
    day = on or date.today()
    key = (round(lat, 1), round(lon, 1), day.isoformat())
    hit = _WEATHER_CACHE.get(key)
    if hit and time.monotonic() - hit[0] < 3600:
        return hit[1]
    weather = request.app.state.packing.weather
    found = await weather.days(lat, lon, day, 1)
    result = found[0] if found else None
    if len(_WEATHER_CACHE) > 500:
        _WEATHER_CACHE.clear()
    _WEATHER_CACHE[key] = (time.monotonic(), result)
    return result


@app.post("/v1/trips/{trip_id}/sort-by-city", response_model=TripDetail, dependencies=[Auth])
async def sort_trip_by_city(trip_id: str, request: Request) -> TripDetail:
    """Puts each place on one of its own city's days, following the route (no AI)."""
    _trip_or_404(request, trip_id)
    _library(request).sort_by_city(trip_id)
    return _trip_or_404(request, trip_id)


@app.put("/v1/trips/{trip_id}/dates", response_model=TripDetail, dependencies=[Auth])
async def set_trip_dates(trip_id: str, body: TripDates, request: Request) -> TripDetail:
    """Moves the trip or makes it longer (it never gets shorter here, so no planned day is lost)."""
    if _trip_or_404(request, trip_id).kind == "local":
        raise HTTPException(status_code=422, detail="Your home city doesn't have dates")
    _db(request).set_trip_dates(trip_id, body.start_date, body.days)
    return _trip_or_404(request, trip_id)


@app.put("/v1/trips/{trip_id}/stops", response_model=TripDetail, dependencies=[Auth])
async def set_trip_stops(trip_id: str, body: TripStopsRequest, request: Request) -> TripDetail:
    """Sets the trip's route: its cities in order, how many days in each and how you travel between them.
    The trip grows to fit; if it's longer, the last stop keeps the extra days (nothing on the plan moves)."""
    trip = _trip_or_404(request, trip_id)
    if trip.kind == "local":
        raise HTTPException(status_code=422, detail="Your home city doesn't have a route")
    total = sum(s.days for s in body.stops)
    if total > 21:
        raise HTTPException(status_code=422, detail="A trip can be up to 21 days")
    stops = [{"city": s.city.strip(), "country": (s.country or "").strip(), "days": s.days,
              **({"travel_mode": s.travel_mode} if s.travel_mode and i else {}),
              **({"travel_minutes": s.travel_minutes} if s.travel_minutes is not None and i else {}),
              **({"travel_note": s.travel_note.strip()} if s.travel_note and s.travel_note.strip() and i else {})}
             for i, s in enumerate(body.stops)]
    first = stops[0]
    _db(request).update_trip(trip_id, stops=stops, city=first["city"], country=first["country"] or trip.country,
                             day_count=max(trip.day_count, total))
    return _trip_or_404(request, trip_id)


@app.delete("/v1/trips/{trip_id}", status_code=204, dependencies=[Auth])
async def delete_trip(trip_id: str, request: Request) -> Response:
    if _trip_or_404(request, trip_id).role != "owner":
        raise HTTPException(status_code=403, detail="Only the person who made this trip can delete it. You can leave it instead.")
    _library(request).delete_trip(trip_id)
    return Response(status_code=204)


@app.post("/v1/trips/{trip_id}/plan", response_model=TripDetail, dependencies=[Auth, AIConsent])
async def plan_trip(trip_id: str, body: PlanTripRequest, request: Request) -> TripDetail:
    trip = _trip_or_404(request, trip_id)
    if not trip.places:
        raise HTTPException(status_code=422, detail="Save some places to this trip first")
    return await _library(request).plan_trip(
        trip_id, body.days, body.start_date, body.preferences, request.app.state.claude
    )


@app.delete("/v1/trips/{trip_id}/plan", response_model=TripDetail, dependencies=[Auth])
async def clear_plan(trip_id: str, request: Request) -> TripDetail:
    _trip_or_404(request, trip_id)
    _library(request).clear_plan(trip_id)
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/days/{day}/order", response_model=TripDetail, dependencies=[Auth])
async def reorder_day(trip_id: str, day: int, body: ReorderRequest, request: Request) -> TripDetail:
    _trip_or_404(request, trip_id)
    _library(request).reorder_day(trip_id, day, body.place_ids)
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/move", response_model=TripDetail, dependencies=[Auth])
async def move_in_itinerary(trip_id: str, body: MoveRequest, request: Request) -> TripDetail:
    """Drag and drop: puts a place at a position in a day (day 0 = not scheduled)."""
    _trip_or_404(request, trip_id)
    place = _db(request).get_place(body.place_id, trip_id)
    if place is None:
        raise HTTPException(status_code=404, detail="Place not found in this trip")
    _library(request).move_to(place, body.day or None, body.index)
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/add-to-day", response_model=TripDetail, dependencies=[Auth])
async def add_to_day(trip_id: str, body: AddToDayRequest, request: Request) -> TripDetail:
    """Builds the itinerary by hand: puts the chosen places at the end of a day (a new day when none is given)."""
    trip = _trip_or_404(request, trip_id)
    known = {p.id for p in trip.places}
    if any(pid not in known for pid in body.place_ids):
        raise HTTPException(status_code=422, detail="Pick places from one trip")
    try:
        _library(request).add_to_day(trip_id, body.place_ids, body.day)
    except ValueError as e:
        raise HTTPException(status_code=422, detail=str(e))
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/fit", response_model=TripDetail, dependencies=[Auth])
async def fit_unplanned(trip_id: str, request: Request) -> TripDetail:
    """Puts every place that isn't on a day yet onto a day in its own city's stop: the lightest day it's open."""
    trip = _trip_or_404(request, trip_id)
    if not trip.day_count:
        raise HTTPException(status_code=422, detail="Set up the trip's days first")
    library = _library(request)
    for place_id, day in tripcheck.fit_plan(trip):
        library.add_to_day(trip_id, [place_id], day)
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/tidy", response_model=TripDetail, dependencies=[Auth, AIConsent])
async def tidy_trip(trip_id: str, body: TidyRequest, request: Request) -> TripDetail:
    """Optional AI pass over a hand-built itinerary: orders stops, suggests times, follows an instruction."""
    _trip_or_404(request, trip_id)
    try:
        await _library(request).tidy_trip(trip_id, body.instruction, request.app.state.claude)
    except ValueError as e:
        raise HTTPException(status_code=422, detail=str(e))
    return _trip_or_404(request, trip_id)


@app.get("/v1/home", response_model=Optional[HomeSetting], dependencies=[Auth])
async def get_home(request: Request) -> Optional[HomeSetting]:
    home = _library(request).home()
    return HomeSetting(**home) if home else None


@app.put("/v1/home", response_model=HomeSetting, dependencies=[Auth])
async def set_home(body: HomeRequest, request: Request) -> HomeSetting:
    """Sets the city whose places are kept as a local collection instead of a trip."""
    library = _library(request)
    found = await library.geocoder.search(body.city.strip(), limit=1)
    if not found:
        raise HTTPException(status_code=422, detail="Couldn't find that city. Try adding the country.")
    match = found[0]
    detail = await library.geocoder.details(match.place_id) if match.place_id else None
    home = HomeSetting(city=(detail.city if detail and detail.city else body.city.strip()),
                       country=(detail.country if detail and detail.country else match.country or ""),
                       latitude=match.latitude, longitude=match.longitude)
    _db(request).set_setting("home", home.model_dump())
    return home


@app.delete("/v1/home", status_code=204, dependencies=[Auth])
async def clear_home(request: Request) -> Response:
    _db(request).set_setting("home", None)
    return Response(status_code=204)


@app.get("/v1/discover", response_model=DiscoverResult, dependencies=[Auth])
async def discover(
    request: Request, kind: DiscoverKind = "restaurants", area: str = "home", trip_id: Optional[str] = None,
    lat: Optional[float] = Query(default=None, ge=-90, le=90), lon: Optional[float] = Query(default=None, ge=-180, le=180),
    radius: int = Query(default=4000, ge=500, le=20000), refresh: bool = False,
) -> DiscoverResult:
    """Well-rated places near home, near a trip's stops, or near the given point, picked for the person's taste."""
    _feature("discover")
    library = _library(request)
    where: Optional[DiscoverArea] = None
    if area == "home":
        home = library.home()
        where = DiscoverArea(name=home["city"], latitude=home["latitude"], longitude=home["longitude"]) if home else None
    elif area == "trip" and trip_id:
        trip = _db(request).get_trip(trip_id)
        center = library.trip_center(trip_id) if trip else None
        where = DiscoverArea(name=trip.city, latitude=center[0], longitude=center[1]) if trip and center else None
    elif area == "here" and lat is not None and lon is not None:
        where = DiscoverArea(name="Near you", latitude=lat, longitude=lon)
    if where is None:
        return DiscoverResult(status="no_area", kind=kind)
    return await request.app.state.discover.discover(kind, where, radius, request.app.state.curator.profile(), refresh)


@app.get("/v1/discover/photo", include_in_schema=False)
async def discover_photo(request: Request, settings: Annotated[Settings, Depends(get_settings)], ref: str = "", sig: str = "", w: int = 800):
    """A photo for a recommendation (not saved yet). Authorized by the signature in the link."""
    if not ref.startswith("places/") or not request.app.state.photos.check("discover", 0, ref, sig):
        raise HTTPException(status_code=403, detail="Bad photo link")
    store = request.app.state.photos
    width = store.cache_width(w)
    cached = store.cached_path(ref, width)
    if cached.is_file():  # kept from the first time: Google's photo links stop working after a while
        return FileResponse(cached, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=2592000, immutable"})
    if not settings.google_maps_api_key:
        raise HTTPException(status_code=404, detail="Photo not available")
    _count_google(request, "photo")
    try:
        async with httpx.AsyncClient(timeout=15, follow_redirects=True) as client:
            r = await client.get(f"https://places.googleapis.com/v1/{ref}/media",
                                 params={"maxWidthPx": width, "key": settings.google_maps_api_key})
    except httpx.HTTPError:
        raise HTTPException(status_code=502, detail="Couldn't load photo")
    if r.status_code != 200 or not r.headers.get("content-type", "").startswith("image/"):
        raise HTTPException(status_code=404, detail="Photo no longer available")
    try:
        tmp = cached.with_suffix(".part")
        tmp.write_bytes(r.content)
        tmp.replace(cached)
    except OSError:
        pass
    return Response(r.content, media_type=r.headers.get("content-type", "image/jpeg"), headers={"Cache-Control": "private, max-age=86400"})


@app.post("/v1/trips/{trip_id}/booking-needs", response_model=TripDetail, dependencies=[Auth, AIConsent])
async def check_booking_needs(trip_id: str, request: Request) -> TripDetail:
    """Marks which places need a reservation or tickets (once per place; Claude's best judgement)."""
    trip = _trip_or_404(request, trip_id)
    from .config import features_off
    if "booking_needs" in features_off(get_settings()):
        return trip  # switched off: nothing is checked, so nothing is spent
    try:
        await request.app.state.needs.check(trip)
    except ClaudeError as e:
        raise _claude_http(e)
    return _trip_or_404(request, trip_id)


# ---------- What's on ----------


@app.get("/v1/trips/{trip_id}/events", response_model=TripEvents, dependencies=[Auth])
async def trip_events(trip_id: str, request: Request) -> TripEvents:
    """Events near the trip during its dates, matched to the person's taste (Ticketmaster)."""
    _feature("events")
    trip = _trip_or_404(request, trip_id)
    return await request.app.state.events.get(trip, request.app.state.curator.profile())


@app.post("/v1/trips/{trip_id}/events/refresh", response_model=TripEvents, dependencies=[Auth])
async def refresh_trip_events(trip_id: str, request: Request) -> TripEvents:
    trip = _trip_or_404(request, trip_id)
    return await request.app.state.events.get(trip, request.app.state.curator.profile(), refresh=True)


@app.post("/v1/trips/{trip_id}/events/{event_id}/add", response_model=TripDetail, dependencies=[Auth])
async def add_event_to_trip(trip_id: str, event_id: str, request: Request) -> TripDetail:
    """Saves an event as a stop on the trip, on its day with its start time."""
    trip = _trip_or_404(request, trip_id)
    place, _created = await request.app.state.events.add_to_trip(trip, event_id)
    if place is None:
        raise HTTPException(status_code=404, detail="That event isn't in the list any more. Refresh it.")
    return _trip_or_404(request, trip_id)


# ---------- Packing ----------


@app.get("/v1/trips/{trip_id}/packing", response_model=Optional[PackingList], dependencies=[Auth])
async def get_packing(trip_id: str, request: Request) -> Optional[PackingList]:
    """The trip's packing list, or null when none has been made yet."""
    _trip_or_404(request, trip_id)
    return request.app.state.packing.get(trip_id)


@app.post("/v1/trips/{trip_id}/packing", response_model=PackingList, dependencies=[Auth, AIConsent])
async def make_packing(trip_id: str, request: Request, body: Optional[PackingRequest] = None) -> PackingList:
    """Writes (or rewrites) the list from the trip's days, stops, weather and the person's taste. Items they
    added stay, and ticked items stay ticked."""
    trip = _trip_or_404(request, trip_id)
    body = body or PackingRequest()
    return await request.app.state.packing.generate(trip, request.app.state.curator.profile(), body.carry_on_only, body.keep_packed)


@app.post("/v1/trips/{trip_id}/packing/start", response_model=PackingList, dependencies=[Auth])
async def start_packing(trip_id: str, body: PackingStart, request: Request) -> PackingList:
    """Your own list, without AI: empty, pasted (one item per line), or copied from another trip's list."""
    _trip_or_404(request, trip_id)
    source = None
    if body.copy_from:
        _trip_or_404(request, body.copy_from)
        source = request.app.state.packing.get(body.copy_from)
        if source is None:
            raise HTTPException(status_code=404, detail="That trip doesn't have a packing list yet")
    return request.app.state.packing.start(trip_id, parse_lines(body.text or ""), source)


@app.post("/v1/trips/{trip_id}/packing/items", response_model=PackingList, status_code=201, dependencies=[Auth])
async def add_packing_item(trip_id: str, body: PackingItemInput, request: Request) -> PackingList:
    _trip_or_404(request, trip_id)
    if not body.text:
        raise HTTPException(status_code=422, detail="What should be on the list?")
    return request.app.state.packing.add_item(trip_id, body.text, body.group or "other", body.cities)


@app.put("/v1/trips/{trip_id}/packing/categories", response_model=PackingList, dependencies=[Auth])
async def set_packing_categories(trip_id: str, body: PackingCategories, request: Request) -> PackingList:
    """The list's categories in your order: renamed, added or removed (their things move to Other)."""
    _trip_or_404(request, trip_id)
    return request.app.state.packing.set_categories(trip_id, body.categories, body.renames)


@app.patch("/v1/trips/{trip_id}/packing/items/{item_id}", response_model=PackingList, dependencies=[Auth])
async def update_packing_item(trip_id: str, item_id: str, body: PackingItemInput, request: Request) -> PackingList:
    _trip_or_404(request, trip_id)
    result = request.app.state.packing.update_item(trip_id, item_id, body.model_dump(exclude_none=True))
    if result is None:
        raise HTTPException(status_code=404, detail="Item not found")
    return result


@app.delete("/v1/trips/{trip_id}/packing/items/{item_id}", response_model=PackingList, dependencies=[Auth])
async def delete_packing_item(trip_id: str, item_id: str, request: Request) -> PackingList:
    _trip_or_404(request, trip_id)
    result = request.app.state.packing.delete_item(trip_id, item_id)
    if result is None:
        raise HTTPException(status_code=404, detail="Item not found")
    return result


# ---------- Bookings ----------


def _booking_or_404(request: Request, trip_id: str, booking_id: str) -> Booking:
    booking = _db(request).get_booking(booking_id)
    if booking is None or booking.trip_id != trip_id:
        raise HTTPException(status_code=404, detail="Booking not found")
    return booking


def _check_booking_place(request: Request, trip_id: str, place_id: Optional[str]) -> None:
    if place_id:
        if _db(request).get_place(place_id, trip_id) is None:
            raise HTTPException(status_code=422, detail="That place isn't in this trip")


def _public_base(request: Request) -> str:
    """The app's own address as the phone sees it (Fly terminates TLS, so trust its forwarded scheme)."""
    proto = request.headers.get("x-forwarded-proto") or request.url.scheme
    return f"{proto}://{request.headers.get('host') or request.url.netloc}"


@app.get("/v1/calendar", response_model=CalendarResult, dependencies=[Auth])
async def calendar(request: Request) -> CalendarResult:
    """Everything dated: saved events, bookings, planned stops and trips, soonest first, plus events with no date yet."""
    return request.app.state.calendar.result(_public_base(request))


@app.post("/v1/calendar/feed", response_model=CalendarFeed, dependencies=[Auth])
async def start_calendar_feed(request: Request) -> CalendarFeed:
    """A private link Google or Apple Calendar can subscribe to. Making a new one turns the old one off."""
    _feature("calendar")
    return request.app.state.calendar.start_feed(_public_base(request))


@app.delete("/v1/calendar/feed", status_code=204, dependencies=[Auth])
async def stop_calendar_feed(request: Request) -> Response:
    request.app.state.calendar.stop_feed()
    return Response(status_code=204)


@app.get("/v1/calendar/item.ics", include_in_schema=False)
async def calendar_item_ics(request: Request, id: str = "", sig: str = "", u: str = "") -> Response:
    """One item as an .ics file, for Apple Calendar's "Add" prompt. Authorized by the signature in the link."""
    cal = request.app.state.calendar
    if not id or not cal.check_ics(id, sig, u):
        raise HTTPException(status_code=403, detail="Bad calendar link")
    CURRENT_USER.set(u or None)
    item = next((i for i in cal.items()[0] if i.id == id), None)
    if item is None:
        raise HTTPException(status_code=404, detail="That's no longer on your calendar")
    return Response(cal.ics([item], name=item.title), media_type="text/calendar; charset=utf-8",
                    headers={"Content-Disposition": 'inline; filename="event.ics"', "Cache-Control": "no-store"})


@app.get("/cal/{token}.ics", include_in_schema=False)
async def calendar_feed(token: str, request: Request) -> Response:
    """The subscribed calendar. The token in the address is the only key, so it can be turned off or replaced."""
    cal = request.app.state.calendar
    owner = cal.feed_owner(token)
    if owner is None:
        raise HTTPException(status_code=404, detail="Not found")
    CURRENT_USER.set(owner or None)
    return Response(cal.ics(cal.items()[0]), media_type="text/calendar; charset=utf-8", headers={"Cache-Control": "no-store"})


@app.get("/v1/bookings", response_model=list[BookingListItem], dependencies=[Auth])
async def list_all_bookings(request: Request) -> list[BookingListItem]:
    """Every booking across trips, soonest first (undated ones last), for the Bookings tab."""
    return _db(request).list_all_bookings()


@app.get("/v1/trips/{trip_id}/bookings/{booking_id}/lounges", response_model=LoungeResult, dependencies=[Auth])
async def booking_lounges(trip_id: str, booking_id: str, request: Request, refresh: bool = False) -> LoungeResult:
    """Lounges at the airport a flight departs from: name, terminal, and how to get in. From Claude's knowledge, so to be checked."""
    _feature("lounges")
    booking = _booking_or_404(request, trip_id, booking_id)
    if booking.kind != "flight":
        raise HTTPException(status_code=422, detail="Lounges are for flights")
    return await request.app.state.lounges.lookup(booking.origin, refresh)


@app.post("/v1/trips/{trip_id}/bookings/read", response_model=list[BookingDraft], dependencies=[Auth, AIConsent])
async def read_bookings(trip_id: str, body: ReadBookingsRequest, request: Request) -> list[BookingDraft]:
    """Reads flights, stays and reservations from pasted text or screenshots. Nothing is saved: the app shows
    the result for the person to check, then saves each booking with POST /v1/trips/{id}/bookings."""
    trip = _trip_or_404(request, trip_id)
    text = (body.text or "").strip() or None
    if not text and not body.images:
        raise HTTPException(status_code=422, detail="Paste the confirmation or add a screenshot")
    images = _decode_images(body.images)
    try:
        result = await request.app.state.claude.extract_bookings(
            text, images, date.today().isoformat(), trip.name, trip.start_date.isoformat() if trip.start_date else None)
    except ClaudeError as e:
        raise _claude_http(e)
    return _library(request).clean_drafts(result.bookings)


@app.post("/v1/trips/{trip_id}/bookings", response_model=TripDetail, status_code=201, dependencies=[Auth])
async def add_booking(trip_id: str, body: BookingInput, request: Request) -> TripDetail:
    _trip_or_404(request, trip_id)
    if not body.kind or not body.title:
        raise HTTPException(status_code=422, detail="A booking needs a type and a name")
    _check_booking_place(request, trip_id, body.place_id)
    fields = {k: getattr(body, k) for k in body.model_fields_set if k != "place_id" or body.kind == "reservation"}
    _library(request).add_booking(trip_id, fields)
    return _trip_or_404(request, trip_id)


@app.patch("/v1/trips/{trip_id}/bookings/{booking_id}", response_model=TripDetail, dependencies=[Auth])
async def update_booking(trip_id: str, booking_id: str, body: BookingInput, request: Request) -> TripDetail:
    booking = _booking_or_404(request, trip_id, booking_id)
    changes = {k: getattr(body, k) for k in body.model_fields_set}
    if "kind" in changes and changes["kind"] is None or "title" in changes and changes["title"] is None:
        raise HTTPException(status_code=422, detail="A booking needs a type and a name")
    if changes.get("place_id"):
        _check_booking_place(request, trip_id, changes["place_id"])
    _library(request).update_booking(booking, changes)
    return _trip_or_404(request, trip_id)


@app.delete("/v1/trips/{trip_id}/bookings/{booking_id}", response_model=TripDetail, dependencies=[Auth])
async def delete_booking(trip_id: str, booking_id: str, request: Request) -> TripDetail:
    booking = _booking_or_404(request, trip_id, booking_id)
    _library(request).delete_booking(booking)
    return _trip_or_404(request, trip_id)


@app.post("/v1/trips/{trip_id}/refresh-details", response_model=TripDetail, dependencies=[Auth])
async def refresh_details(trip_id: str, request: Request) -> TripDetail:
    """Looks up opening hours (and missing pins) for places that haven't been checked yet."""
    _trip_or_404(request, trip_id)
    await _library(request).refresh_details(trip_id)
    return _trip_or_404(request, trip_id)


@app.get("/v1/trips/{trip_id}/days/{day}/legs", response_model=DayLegs, dependencies=[Auth])
async def day_legs(trip_id: str, day: int, request: Request) -> DayLegs:
    trip = _trip_or_404(request, trip_id)
    stops = sorted((p for p in trip.places if p.day_number == day), key=lambda p: p.day_order)
    router: Router = request.app.state.router
    legs = await router.day_legs(stops)
    return DayLegs(day=day, provider=router.provider, legs=legs)


@app.post("/v1/routes/from", response_model=RoutesFromResponse, dependencies=[Auth])
async def routes_from(body: RoutesFromRequest, request: Request) -> RoutesFromResponse:
    """Travel times from a point (your current location) to the given places."""
    db = _db(request)
    places = [p for p in (db.get_place(pid) for pid in body.place_ids) if p is not None]
    router: Router = request.app.state.router
    legs = await router.from_point((body.latitude, body.longitude), places)
    return RoutesFromResponse(provider=router.provider, legs=legs)


# ---------- Sharing & exports ----------


def _origin(request: Request) -> str:
    proto = request.headers.get("x-forwarded-proto", request.url.scheme).split(",")[0].strip()
    host = request.headers.get("x-forwarded-host") or request.headers.get("host") or request.url.netloc
    return f"{proto}://{host}"


@app.post("/v1/trips/{trip_id}/share", response_model=ShareLink, dependencies=[Auth])
async def share_trip(trip_id: str, request: Request) -> ShareLink:
    """Creates (or returns) a public read-only link to the trip."""
    trip = _trip_or_404(request, trip_id)
    token = trip.share_token or secrets.token_urlsafe(16)
    if not trip.share_token:
        _db(request).update_trip(trip_id, share_token=token)
    return ShareLink(token=token, path=f"/s/{token}")


@app.delete("/v1/trips/{trip_id}/share", status_code=204, dependencies=[Auth])
async def unshare_trip(trip_id: str, request: Request) -> Response:
    _trip_or_404(request, trip_id)
    _db(request).update_trip(trip_id, share_token=None)
    return Response(status_code=204)


# ---------- Planning together ----------


@app.post("/v1/trips/{trip_id}/invite", response_model=InviteLink, dependencies=[Auth])
async def invite_to_trip(trip_id: str, request: Request) -> InviteLink:
    """A link that lets people join the trip and plan it with you (everyone on the trip can share it)."""
    trip = _trip_or_404(request, trip_id)
    if trip.kind == "local":
        raise HTTPException(status_code=422, detail="Your home city isn't a trip to share")
    db = _db(request)
    token = db.invite_token(trip_id)
    if not token:
        token = secrets.token_urlsafe(18)
        db.set_invite_token(trip_id, token)
    return InviteLink(token=token, path=f"/join/{token}")


@app.delete("/v1/trips/{trip_id}/invite", status_code=204, dependencies=[Auth])
async def reset_trip_invite(trip_id: str, request: Request) -> Response:
    """Turns the invite link off (people already on the trip stay)."""
    if _trip_or_404(request, trip_id).role != "owner":
        raise HTTPException(status_code=403, detail="Only the trip's owner can turn the invite link off")
    _db(request).set_invite_token(trip_id, None)
    return Response(status_code=204)


def _invite_or_404(request: Request, token: str):
    row = _db(request).trip_by_invite(token)
    if row is None:
        raise HTTPException(status_code=404, detail="This invite link isn't working any more. Ask for a new one.")
    return row


async def _join_preview(request: Request, row) -> JoinPreview:
    owner = _accounts(request).get_user(row["user_id"]) if row["user_id"] else None
    reset = CURRENT_USER.set(row["user_id"])  # read as its owner: the person invited isn't on it yet
    try:
        trip = _db(request).get_trip(row["id"])
    finally:
        CURRENT_USER.reset(reset)
    stop = next((x for x in (trip.stops if trip else None) or [] if x.city), None)
    city, country = (stop.city, stop.country) if stop else (row["city"] or "", row["country"] or "")
    return JoinPreview(trip_name=row["name"], city=city, country=country, start_date=row["start_date"], day_count=row["day_count"] or 0,
                       owner_name=(owner.name or owner.email.split("@")[0]).split(" ")[0] if owner else "A friend",
                       people=1 + (row["member_count"] or 0), place_count=trip.place_count if trip else 0,
                       photo=await request.app.state.city_photos.get(city, country) if city else None)


@app.get("/v1/join/{token}", response_model=JoinPreview)
async def join_preview(token: str, request: Request) -> JoinPreview:
    """Whose trip an invite is for, before you sign in. Just the name, city, dates and how many places."""
    return await _join_preview(request, _invite_or_404(request, token))


@app.post("/v1/join/{token}", response_model=Trip, dependencies=[Auth])
async def join_trip(token: str, request: Request) -> Trip:
    """Joins the trip an invite is for: it shows up in your Trips and you can plan it together."""
    row = _invite_or_404(request, token)
    me = _me(request)
    db = _db(request)
    if row["user_id"] != me.id and db.add_member(row["id"], me.id):
        await _tell_owner(request, row, f"{(me.name or me.email.split('@')[0]).split(' ')[0]} joined {row['name']}",
                          "You're planning it together now.", f"/#/trip/{row['id']}")
    trip = db.get_trip(row["id"])
    if trip is None:
        raise HTTPException(status_code=404, detail="Trip not found")
    return trip


async def _tell_owner(request: Request, row, title: str, body: str, url: str) -> None:
    """A notification on the trip owner's devices (best effort)."""
    if not row["user_id"]:
        return
    reset = CURRENT_USER.set(row["user_id"])
    try:
        await request.app.state.push.send_all({"title": title, "body": body, "url": url, "tag": f"join-{row['id']}"})
    except Exception as e:  # noqa: BLE001 - a notification must never break joining
        log.warning("Couldn't notify the trip owner: %s", e)
    finally:
        CURRENT_USER.reset(reset)


@app.delete("/v1/trips/{trip_id}/members/{user_id}", status_code=204, dependencies=[Auth])
async def remove_trip_member(trip_id: str, user_id: str, request: Request) -> Response:
    """The owner removes someone, or you leave a trip you were invited to."""
    trip = _trip_or_404(request, trip_id)
    me = _me(request)
    if user_id != me.id and trip.role != "owner":
        raise HTTPException(status_code=403, detail="Only the trip's owner can remove people")
    if user_id == _db(request).trip_owner(trip_id):
        raise HTTPException(status_code=422, detail="The owner can't leave their own trip")
    _db(request).remove_member(trip_id, user_id)
    return Response(status_code=204)


def _trip_dates(start: Optional[date], days: int) -> str:
    """"Jan 14–18 · 4 nights", or as much of it as the trip has."""
    parts = []
    if start:
        end = start + timedelta(days=max(0, days - 1))
        first = f"{start:%b} {start.day}"
        parts.append(first if end == start else f"{first}–{end.day}" if end.month == start.month else f"{first} – {end:%b} {end.day}")
    if days > 1:
        parts.append(f"{days - 1} night{'s' if days > 2 else ''}")
    return " · ".join(parts)


@app.get("/.well-known/apple-app-site-association", include_in_schema=False)
async def app_links(settings: Annotated[Settings, Depends(get_settings)]) -> JSONResponse:
    """Tells iPhones that invite links open in the app, when it's installed."""
    team = (settings.apns_team_id or settings.apple_team_id).strip()
    bundles = [b.strip() for b in (settings.apple_client_ids or settings.apns_topic).split(",") if b.strip()]
    if not team or not bundles:
        raise HTTPException(status_code=404, detail="Not set up")
    details = [{"appIDs": [f"{team}.{b}" for b in bundles], "components": [{"/": "/join/*", "comment": "Trip invites"}]}]
    return JSONResponse({"applinks": {"details": details}}, headers={"Cache-Control": "public, max-age=3600"})


@app.get("/join/{token}", include_in_schema=False)
async def join_page(token: str, request: Request, settings: Annotated[Settings, Depends(get_settings)]) -> HTMLResponse:
    """An invite opened in a browser (with the app installed, iPhones open the app instead): who it's from, and the app."""
    esc = lambda x: html.escape(str(x), quote=True)  # noqa: E731
    origin = _origin(request)
    row = _db(request).trip_by_invite(token)
    headers = {"Cache-Control": "no-cache", "X-Robots-Tag": "noindex", "Referrer-Policy": "no-referrer"}
    values = {"title": "The Travel Edit", "when": "", "image": f"{origin}/icons/icon-512.png", "url": f"{origin}/join/{quote(token)}", "banner": ""}
    store = settings.app_store_id.strip()
    store = store if store.isdigit() else ""
    if row is None:
        body = "<h1>This invite has expired</h1><p class=\"note\">Ask whoever sent it for a new link.</p>"
    else:
        trip = await _join_preview(request, row)
        link = f"traveledit://join?token={quote(token)}"
        when = _trip_dates(trip.start_date, trip.day_count)
        top = '<div class="top">'
        if trip.photo:
            picture = cityphotos.image_url(trip.photo["photo"], 1200, 630)
            values["image"] = picture
            top = (f'<div class="top photo" style="background-image:linear-gradient(rgba(10,8,6,.5),rgba(10,8,6,.2) 45%,rgba(10,8,6,.62)),'
                   f'url({esc(picture)})">')
        places = f"{trip.place_count} place{'' if trip.place_count == 1 else 's'} saved" if trip.place_count else "Just getting started"
        get = f'<a class="btn" href="https://apps.apple.com/app/id{store}">Get the app</a>' if store else ""
        note = (f"New here? Get the app first, then open this link again. {trip.trip_name} will be waiting." if store
                else f"Don’t have the app yet? Ask {trip.owner_name} how to get it.")
        values |= {"title": f"{trip.owner_name} invited you to plan {trip.trip_name}", "when": when or places}
        if store:
            values["banner"] = f'<meta name="apple-itunes-app" content="app-id={store}, app-argument={esc(link)}">'
        body = (f'<h1>{esc(trip.owner_name)} invited you to plan {esc(trip.trip_name)}</h1><div class="pass">{top}'
                f'<div><div class="name">{esc(trip.trip_name)}</div><div class="small">{esc(when)}</div></div>'
                f'<div><div class="label">DESTINATION</div><div class="city">{esc(trip.city or trip.trip_name)}</div></div></div>'
                f'<div class="stub"><div><span class="label">PLACES</span><strong>{esc(places)}</strong></div><div class="bars"></div></div></div>'
                f'<div class="actions"><a class="btn" href="{esc(link)}">Open in the app</a>{get.replace("btn", "btn quiet", 1)}</div>'
                f'<p class="note">{esc(note)}</p>'
                + (f'<p class="note" style="font-size:12px">Photo: {esc(trip.photo["name"])} / Unsplash</p>' if trip.photo else ""))
    page = (STATIC_DIR / "invite.html").read_text()
    # One pass over the template, so a trip named like a placeholder can't pull another value in.
    values = {k: v if k == "banner" else esc(v) for k, v in values.items()} | {"body": body}
    page = re.sub(r"\{\{(\w+)\}\}", lambda m: values[m.group(1)], page)
    return HTMLResponse(page, status_code=200 if row is not None else 404, headers=headers)


def _shared_or_404(request: Request, token: str) -> TripDetail:
    trip = _db(request).trip_by_share_token(token)
    if trip is None:
        raise HTTPException(status_code=404, detail="This trip link isn't available")
    return trip


def _public_trip(trip: TripDetail, settings: Settings) -> dict:
    """What a shared link shows: everything but your notes and who saved what."""
    data = trip.model_dump(mode="json", exclude={"share_token", "bookings"})
    for p in data["places"]:
        for key in ("user_notes", "notes", "saved_by", "hours_checked_at", "photos_checked_at", "rating_checked_at", "contact_checked_at", "reserve_checked_at", "booking_checked_at"):
            p.pop(key, None)
    data["reels"] = [
        {k: r[k] for k in ("id", "url", "platform", "title", "creator")}
        for r in data["reels"] if r["url"].startswith("http")
    ]
    data["google_maps_key"] = settings.google_maps_browser_key or None
    return data


@app.get("/v1/shared/{token}", include_in_schema=False)
async def shared_trip(token: str, request: Request, settings: Annotated[Settings, Depends(get_settings)]) -> dict:
    trip = _shared_or_404(request, token)
    found = await _trip_photo(request, trip)
    return _public_trip(trip, settings) | {
        "city_photo": cityphotos.image_url(found["photo"], 1200, 1000) if found else None, "photo_credit": found["name"] if found else None}


async def _trip_photo(request: Request, trip: TripDetail) -> Optional[dict]:
    """The photo of the trip's (first) city, as on its boarding pass."""
    stop = next((x for x in trip.stops or [] if x.city), None)
    city, country = (stop.city, stop.country) if stop else (trip.city, trip.country)
    return await request.app.state.city_photos.get(city, country) if city else None


@app.get("/s/{token}", include_in_schema=False)
async def shared_page(token: str, request: Request) -> HTMLResponse:
    trip = _db(request).trip_by_share_token(token)
    if trip is None:
        return HTMLResponse(NOT_SHARED_PAGE, status_code=404)
    origin = _origin(request)
    days = f" · {trip.day_count}-day plan" if trip.day_count else ""
    found = await _trip_photo(request, trip)
    values = {
        "title": f"{trip.name} · The Travel Edit",
        "description": f"{len(trip.places)} saved place{'s' if len(trip.places) != 1 else ''}{days}. Open for the map and itinerary.",
        "image": cityphotos.image_url(found["photo"], 1200, 630) if found
        else f"{origin}{trip.cover_photo.url}&w=1200" if trip.cover_photo else f"{origin}/icons/icon-512.png",
        "url": f"{origin}/s/{token}",
    }
    page = (STATIC_DIR / "shared.html").read_text()
    for key, value in values.items():
        page = page.replace("{{" + key + "}}", html.escape(value, quote=True))
    return HTMLResponse(page, headers={"Cache-Control": "no-cache", "X-Robots-Tag": "noindex"})


NOT_SHARED_PAGE = """<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>The Travel Edit</title><style>body{font:16px -apple-system,system-ui,sans-serif;display:grid;place-items:center;min-height:90vh;margin:0;
text-align:center;color:#6F6A66;background:#fff}h1{font-size:22px;color:#19110B}</style>
<div><h1>This trip link isn't available</h1><p>It may have been turned off by the person who shared it.</p></div>"""


def _export_response(trip: TripDetail, fmt: str) -> Response:
    ascii_name = re.sub(r"[^A-Za-z0-9 _-]", "", trip.name).strip() or "trip"
    disposition = "inline" if fmt == "ics" else "attachment"
    headers = {"Content-Disposition": f'{disposition}; filename="{ascii_name}.{fmt}"; filename*=UTF-8\'\'{quote(trip.name)}.{fmt}'}
    if fmt == "ics":
        try:
            return Response(ics(trip), media_type="text/calendar; charset=utf-8", headers=headers)
        except ExportError as e:
            raise HTTPException(status_code=422, detail=str(e))
    return Response(kml(trip), media_type="application/vnd.google-earth.kml+xml", headers=headers)


def _export_sig(settings: Settings, trip_id: str, fmt: str, exp: int) -> str:
    return hmac.new(settings.app_api_key.encode(), f"export:{trip_id}:{fmt}:{exp}".encode(), hashlib.sha256).hexdigest()[:32]


@app.post("/v1/trips/{trip_id}/export-link", dependencies=[Auth])
async def export_link(
    trip_id: str, request: Request, settings: Annotated[Settings, Depends(get_settings)],
    format: str = Query(pattern="^(ics|kml)$"),
) -> dict:
    """A short-lived download link (the browser opens it directly, so it can't send the API key)."""
    trip = _trip_or_404(request, trip_id)
    if format == "ics":
        try:
            schedule(trip)
        except ExportError as e:
            if not trip.bookings:  # flights, stays and tables still go in without a planned itinerary
                raise HTTPException(status_code=422, detail=str(e))
    elif not any(p.latitude is not None for p in trip.places):
        raise HTTPException(status_code=422, detail="None of this trip's places are on the map yet")
    exp = int(time.time()) + 3600
    return {"url": f"/v1/trips/{trip_id}/export.{format}?exp={exp}&sig={_export_sig(settings, trip_id, format, exp)}"}


@app.get("/v1/trips/{trip_id}/export.{fmt}", include_in_schema=False)
async def export_file(
    trip_id: str, fmt: str, request: Request, settings: Annotated[Settings, Depends(get_settings)], exp: int = 0, sig: str = "",
) -> Response:
    if fmt not in ("ics", "kml"):
        raise HTTPException(status_code=404, detail="Not found")
    if exp < time.time() or not hmac.compare_digest(_export_sig(settings, trip_id, fmt, exp), sig):
        raise HTTPException(status_code=403, detail="This export link expired. Export again from the app.")
    return _export_response(_trip_or_404(request, trip_id), fmt)


@app.get("/s/{token}/trip.{fmt}", include_in_schema=False)
async def shared_export(token: str, fmt: str, request: Request) -> Response:
    if fmt not in ("ics", "kml"):
        raise HTTPException(status_code=404, detail="Not found")
    return _export_response(_shared_or_404(request, token), fmt)


# ---------- Trip documents and city photos ----------




@app.get("/v1/me/ai-consent", dependencies=[Auth])
async def get_ai_consent(request: Request) -> dict:
    user = getattr(request.state, "user", None)
    return {"granted": user is None or bool(_db(request).get_setting(AI_CONSENT_KEY))}


@app.put("/v1/me/ai-consent", dependencies=[Auth])
async def set_ai_consent(body: AIConsentBody, request: Request) -> dict:
    _db(request).set_setting(AI_CONSENT_KEY, body.granted)
    return {"granted": body.granted}


@app.get("/v1/sample", dependencies=[Auth])
async def get_sample(request: Request) -> Optional[dict]:
    """The sample trip a new account can start with, if it has one."""
    return sample.get(_db(request))


@app.post("/v1/sample", dependencies=[Auth])
async def make_sample(request: Request) -> dict:
    return sample.create(_db(request))


@app.delete("/v1/sample", status_code=204, dependencies=[Auth])
async def remove_sample(request: Request) -> Response:
    sample.remove(_db(request))
    return Response(status_code=204)


def _require_plus(request: Request, message: str = "Exporting is part of Plus.") -> None:
    user = getattr(request.state, "user", None)  # None: the server key, which is the owner's
    if user is not None and _plan(request, user).plan != "plus":
        raise HTTPException(status_code=402, detail=message)


async def _image_data(url: str) -> Optional[str]:
    """A picture as a data: address, so the PDF never waits on the network while it's laid out."""
    try:
        async with httpx.AsyncClient(timeout=12, follow_redirects=True) as client:
            r = await client.get(url)
    except httpx.HTTPError:
        return None
    if r.status_code != 200 or not r.headers.get("content-type", "").startswith("image/"):
        return None
    return f"data:{r.headers['content-type'].split(';')[0]};base64,{base64.b64encode(r.content).decode()}"


async def _first_photos(request: Request, ids: list[str], limit: int = 40) -> dict[str, str]:
    """The first photo of each place, small, as data: addresses. Kept photos are free; at most `limit` are fetched."""
    settings, store, db = get_settings(), request.app.state.photos, _db(request)
    width = store.cache_width(400)
    gate = asyncio.Semaphore(6)
    left = limit

    async def one(place_id: str) -> tuple[str, Optional[bytes]]:
        nonlocal left
        refs = db.photo_refs(place_id)
        if not refs:
            return place_id, None
        photo = refs[0]
        if photo["source"] == "reel":
            path = store.path(photo["ref"])
            return place_id, path.read_bytes() if path else None
        if photo["source"] == "google":
            cached = store.cached_path(photo["ref"], width)
            if cached.is_file():
                return place_id, cached.read_bytes()
        if left <= 0:
            return place_id, None
        left -= 1
        async with gate:
            data = await fetch_photo_bytes(photo, store, settings.google_maps_api_key, width=width,
                                           count_google=lambda kind: _count_google(request, kind))
        if data and photo["source"] == "google":
            try:
                store.cached_path(photo["ref"], width).write_bytes(data)
            except OSError:
                pass
        return place_id, data

    found = await asyncio.gather(*(one(i) for i in ids))
    return {i: f"data:image/jpeg;base64,{base64.b64encode(b).decode()}" for i, b in found if b}


async def _trip_doc(request: Request, trip: TripDetail, size: str, with_photos: bool) -> tripdoc.Doc:
    cover = credit = None
    photos: dict[str, str] = {}
    if with_photos:
        found = await request.app.state.city_photos.get(trip.city, trip.country)
        if found and (cover := await _image_data(cityphotos.image_url(found["photo"], 1700, 1500))):
            credit = f"{found['name']} / Unsplash"
        photos = await _first_photos(request, [p.id for d in range(1, trip.day_count + 1) for p in trip.day_places(d)][:40])
    doc = tripdoc.from_trip(trip, photo=lambda p: photos.get(p.id), cover=cover, cover_credit=credit, size=size)
    groups: dict[str, list[str]] = {}
    for item in (_db(request).get_packing(trip.id) or {}).get("items", []):
        group = {"daybag": "Day bag"}.get(item.get("group"), (item.get("group") or "other").capitalize())
        groups.setdefault(group, []).append(item.get("text", ""))
    doc.packing = [(g, items) for g, items in groups.items() if items]
    return doc


def _pdf_response(data: bytes, name: str) -> Response:
    ascii_name = re.sub(r"[^A-Za-z0-9 _-]", "", name).strip() or "export"
    return Response(data, media_type="application/pdf", headers={
        "Content-Disposition": f'attachment; filename="{ascii_name}.pdf"; filename*=UTF-8\'\'{quote(name, safe="")}.pdf'})


@app.get("/v1/trips/{trip_id}/document", dependencies=[Auth])
async def trip_document(
    trip_id: str, request: Request,
    style: str = Query(default="designed", pattern="^(designed|printable)$"),
    size: str = Query(default="Letter", pattern="^(Letter|A4)$"),
) -> Response:
    """The whole trip as a PDF (Plus): designed (a cover, the bookings, a page per day with photos and notes) or
    printable (two or three dense, ink-friendly pages)."""
    _require_plus(request)
    trip = _trip_or_404(request, trip_id)
    doc = await _trip_doc(request, trip, size, with_photos=style == "designed")
    data = await asyncio.to_thread(tripdoc.pdf, doc, style)
    return _pdf_response(data, trip.name)


@app.get("/v1/trips/{trip_id}/text", dependencies=[Auth])
async def trip_text(trip_id: str, request: Request) -> dict:
    """The whole trip as text (Plus): rich text that pastes into Apple Notes, and Markdown that Notion turns into
    headings and to-dos."""
    _require_plus(request)
    doc = await _trip_doc(request, _trip_or_404(request, trip_id), "Letter", with_photos=False)
    return {"markdown": tripdoc.markdown(doc), "html": tripdoc.clip_html(doc)}


async def _list_doc(request: Request, body: ListExport, with_photos: bool) -> tripdoc.ListDoc:
    mine = {p.id: p for p in _db(request).list_places()}
    places = [mine[i] for i in dict.fromkeys(body.place_ids) if i in mine]
    if not places:
        raise HTTPException(status_code=404, detail="There are no places here to export.")
    name = " ".join(body.name.split()) or "Saved places"
    doc = tripdoc.from_places(name, places, body.group, size=body.size)
    if with_photos:
        photos = await _first_photos(request, [p.id for p in places][:200])
        cover = credit = None
        if doc.cities:
            country = next((p.country for p in places if p.city.strip() == doc.cities[0] and p.country), "")
            found = await request.app.state.city_photos.get(doc.cities[0], country)
            if found and (cover := await _image_data(cityphotos.image_url(found["photo"], 1700, 1500))):
                credit = f"{found['name']} / Unsplash"
        doc = tripdoc.from_places(name, places, body.group, lambda p: photos.get(p.id), cover, credit, body.size)
    return doc


@app.post("/v1/export/document", dependencies=[Auth])
async def list_document(body: ListExport, request: Request) -> Response:
    """A list of saved places as a PDF (Plus): designed (a cover, photos and notes) or printable (boxes to tick)."""
    _require_plus(request)
    doc = await _list_doc(request, body, with_photos=body.style == "designed")
    return _pdf_response(await asyncio.to_thread(tripdoc.pdf, doc, body.style), doc.name)


@app.post("/v1/export/text", dependencies=[Auth])
async def list_text(body: ListExport, request: Request) -> dict:
    """A list of saved places as text (Plus): rich text for Apple Notes, and Markdown for Notion."""
    _require_plus(request)
    doc = await _list_doc(request, body, with_photos=False)
    return {"markdown": tripdoc.list_markdown(doc), "html": tripdoc.list_html(doc)}


@app.get("/v1/city-photo", dependencies=[Auth])
async def city_photo(
    request: Request, city: str = Query(min_length=1, max_length=80), country: str = Query(default="", max_length=60),
) -> Optional[dict]:
    """A photo for a city's card and the Home header: hand-picked, or found on Unsplash the first time and kept."""
    return await request.app.state.city_photos.get(city, country)


# ---------- Taste profile, edits, concierge, briefings ----------


def _curator(request: Request) -> Curator:
    return request.app.state.curator


@app.get("/v1/profile", response_model=TasteProfile, dependencies=[Auth])
async def get_profile(request: Request) -> TasteProfile:
    return _curator(request).profile()


@app.put("/v1/profile", response_model=TasteProfile, dependencies=[Auth])
async def put_profile(body: TasteProfile, request: Request) -> TasteProfile:
    body.food = [f.strip()[:40] for f in body.food if f.strip()]
    body.interests = [i.strip()[:40] for i in body.interests if i.strip()]
    return _curator(request).save_profile(body)


@app.get("/v1/edits", response_model=list[TripEdits], dependencies=[Auth])
async def all_edits(request: Request) -> list[TripEdits]:
    """Curated edits across trips, for the home screen."""
    out = []
    for trip in _db(request).list_trips():
        detail = _db(request).get_trip_detail(trip.id)
        edits = _curator(request).edits(detail)
        if edits.edits:
            out.append(await _with_scene_photos(request, edits))
    return out


@app.get("/v1/trips/{trip_id}/edits", response_model=TripEdits, dependencies=[Auth])
async def trip_edits(trip_id: str, request: Request) -> TripEdits:
    return await _with_scene_photos(request, _curator(request).edits(_trip_or_404(request, trip_id)))


async def _with_scene_photos(request: Request, edits: TripEdits) -> TripEdits:
    """Each edit gets a photo of its best-known place, for when its own photos (Google's links for places you haven't
    saved expire) don't load."""
    for edit in edits.edits:
        if edit.entries:
            top = max(edit.entries, key=lambda e: e.rating_count or 0)
            edit.scene_photo = await request.app.state.city_photos.place(top.name, top.city or "")
    return edits


@app.post("/v1/trips/{trip_id}/edits", response_model=TripEdits, dependencies=[Auth, AIConsent])
async def curate_trip(trip_id: str, request: Request, wait: bool = False) -> TripEdits:
    """(Re)curates the trip's edits: your saved places in its city mixed with places travel and food publications
    recommend. Researching takes a minute, so this starts it in the background and returns the current edits with
    refreshing=true; poll GET until it's false (or pass wait=true to block)."""
    trip = _trip_or_404(request, trip_id)
    curator = _curator(request)
    if len(curator._pool(trip)) < 3:
        raise HTTPException(status_code=422, detail="Save at least three places to curate edits")
    if wait:
        return await _with_scene_photos(request, await curator.curate(trip))
    if trip_id not in curator.refreshing:
        curator.refreshing.add(trip_id)
        task = asyncio.create_task(curator.curate(trip))
        request.app.state.tasks.add(task)
        task.add_done_callback(request.app.state.tasks.discard)
    return await _with_scene_photos(request, curator.edits(trip))


@app.post("/v1/trips/{trip_id}/edits/{edit_id}/entries/{entry_id}/save", response_model=Place, dependencies=[Auth])
async def save_edit_entry(trip_id: str, edit_id: str, entry_id: str, request: Request) -> Place:
    """Saves one place from an edit to your saved places."""
    place = await _curator(request).save_entry(_trip_or_404(request, trip_id), edit_id, entry_id, _library(request))
    if place is None:
        raise HTTPException(status_code=404, detail="This edit was refreshed. Open it again to see the latest.")
    return place


@app.post("/v1/trips/{trip_id}/edits/{edit_id}/bookmark", response_model=Folder, dependencies=[Auth])
async def bookmark_edit(trip_id: str, edit_id: str, request: Request) -> Folder:
    """Saves a whole edit to the Library as a folder, so it stays after the edits refresh."""
    folder_id = await _curator(request).bookmark(_trip_or_404(request, trip_id), edit_id, _library(request))
    if folder_id is None:
        raise HTTPException(status_code=404, detail="This edit was refreshed. Open it again to see the latest.")
    return _db(request).get_folder(folder_id)


@app.post("/v1/concierge", response_model=ConciergeReply, dependencies=[Auth, AIConsent])
async def concierge(body: ConciergeRequest, request: Request) -> ConciergeReply:
    _feature("concierge")
    if body.trip_id:
        _trip_or_404(request, body.trip_id)
    try:
        return await _curator(request).chat(body)
    except ClaudeError as e:
        raise _claude_http(e)


@app.post("/v1/trips/{trip_id}/days/{day}/briefing", response_model=DayBriefing, dependencies=[Auth, AIConsent])
async def day_briefing(trip_id: str, day: int, body: BriefingRequest, request: Request) -> DayBriefing:
    trip = _trip_or_404(request, trip_id)
    try:
        return await _curator(request).briefing(trip, day, body.local_date, body.refresh)
    except ValueError as e:
        raise HTTPException(status_code=404, detail=str(e))


# ---------- Notifications ----------


def _push(request: Request) -> Push:
    return request.app.state.push


@app.get("/v1/push/key", dependencies=[Auth])
async def push_key(request: Request) -> dict:
    return {"public_key": _push(request).public_key}


@app.post("/v1/push/subscriptions", status_code=204, dependencies=[Auth])
async def push_subscribe(body: PushSubscriptionRequest, request: Request) -> Response:
    try:
        _push(request).subscribe(body.endpoint, body.keys.get("p256dh", ""), body.keys.get("auth", ""), _origin(request))
    except ValueError as e:
        raise HTTPException(status_code=422, detail=str(e))
    return Response(status_code=204)


@app.delete("/v1/push/subscriptions", status_code=204, dependencies=[Auth])
async def push_unsubscribe(body: PushSubscriptionRequest, request: Request) -> Response:
    _db(request).delete_push_subscription(body.endpoint)
    return Response(status_code=204)


class ApnsRegistration(BaseModel):
    token: str = Field(max_length=200)  # the device token, as hex
    environment: Literal["production", "sandbox"] = "production"  # sandbox for builds run from Xcode


@app.post("/v1/push/apns", status_code=204, dependencies=[Auth])
async def apns_register(body: ApnsRegistration, request: Request) -> Response:
    """The iOS app's device token, so it gets notifications through Apple's push service."""
    try:
        _push(request).subscribe_apns(body.token, body.environment)
    except ValueError as e:
        raise HTTPException(status_code=422, detail=str(e))
    return Response(status_code=204)


@app.delete("/v1/push/apns/{token}", status_code=204, dependencies=[Auth])
async def apns_unregister(token: str, request: Request) -> Response:
    _push(request).unsubscribe_apns(token)
    return Response(status_code=204)


@app.post("/v1/push/test", dependencies=[Auth])
async def push_test(request: Request) -> dict:
    sent = await _push(request).send_all({"title": "Notifications are on", "body": "The Travel Edit will tell you when a reel's places are saved.",
                                          "url": "/#/settings", "tag": "test"})
    return {"sent": sent}


# ---------- Places & reels ----------


@app.get("/v1/places", response_model=list[Place], dependencies=[Auth])
async def list_places(request: Request) -> list[Place]:
    """Everything you've saved, from reels, screenshots, searches and Discover (with the trips and folders it's in)."""
    return _db(request).list_places(saved_only=True)


@app.post("/v1/places/search", response_model=list[PlaceCandidate], dependencies=[Auth])
async def search_places(body: SearchPlacesRequest, request: Request) -> list[PlaceCandidate]:
    library = _library(request)
    query = body.query.strip()
    near = library.trip_center(body.trip_id)
    # On a city page, look in that city unless the search already names a place.
    if near is None and body.city and body.city.strip().lower() not in query.lower():
        query = f"{query}, {body.city.strip()}"
    matches = await library.geocoder.search(query, near=near, limit=6)
    return [
        PlaceCandidate(candidate_id=m.place_id, name=m.name, address=m.address, category=m.category or "other",
                       latitude=m.latitude, longitude=m.longitude)
        for m in matches if m.place_id
    ]


@app.post("/v1/places", response_model=AddPlaceResult, status_code=201, dependencies=[Auth])
async def add_place(body: AddPlaceRequest, request: Request, response: Response) -> AddPlaceResult:
    """Adds a place without a reel: a search result, or just a name."""
    library = _library(request)
    if body.trip_id and not _db(request).get_trip(body.trip_id):
        raise HTTPException(status_code=404, detail="Trip not found")
    if body.folder_id:
        _folder_or_404(request, body.folder_id)
    if body.reel_id and _db(request).get_reel(body.reel_id) is None:
        raise HTTPException(status_code=404, detail="Post not found")
    if body.candidate_id:
        match = await library.geocoder.details(body.candidate_id)
        if match is None:
            raise HTTPException(status_code=422, detail="Couldn't load that place. Try searching again.")
        place, created = await library.add_match(match, body.trip_id, body.folder_id)
    elif body.name:
        place, created = await library.add_by_name(body.name.strip(), body.trip_id, city=body.city, category=body.category.value,
                                                   folder_id=body.folder_id)
    else:
        raise HTTPException(status_code=422, detail="Search for a place or enter its name")
    if body.reel_id:
        _db(request).add_mention(place.id, body.reel_id)
        place = _db(request).get_place(place.id) or place
        _usage(request).record_missed()  # a place reading the post missed: shown on the Usage page
    if not created:
        response.status_code = 200
    return AddPlaceResult(place=place, created=created)


@app.post("/v1/places/from-link", response_model=AddPlaceResult, status_code=201, dependencies=[Auth, AIConsent])
async def add_place_from_link(body: AddFromLinkRequest, request: Request, response: Response) -> AddPlaceResult:
    """Adds the place from a Google Maps or Apple Maps link."""
    if body.trip_id and not _db(request).get_trip(body.trip_id):
        raise HTTPException(status_code=404, detail="Trip not found")
    if body.folder_id:
        _folder_or_404(request, body.folder_id)
    url = find_url(body.url) or body.url.strip()
    if not is_map_link(url):
        raise HTTPException(status_code=422, detail="Paste a Google Maps or Apple Maps link")
    try:
        link = parse_map_link(await resolve_map_link(url))
    except NotAMapLink as e:
        raise HTTPException(status_code=422, detail=str(e))
    place, created = await _library(request).add_from_link(link, body.trip_id, body.folder_id)
    if not created:
        response.status_code = 200
    return AddPlaceResult(place=place, created=created)


@app.get("/v1/places/{place_id}", response_model=PlaceDetail, dependencies=[Auth])
async def get_place(place_id: str, request: Request) -> PlaceDetail:
    """One saved place with the posts that recommended it (its trips and folders are in trip_ids / folder_ids)."""
    place = _place_or_404(request, place_id)
    return PlaceDetail(place=place, reels=_db(request).place_reels(place_id))


@app.patch("/v1/places/{place_id}", response_model=Place, dependencies=[Auth])
async def update_place(place_id: str, body: PlaceUpdate, request: Request) -> Place:
    place = _place_or_404(request, place_id)
    db, library = _db(request), _library(request)
    fields = body.model_fields_set
    # Day, time slot and exact time belong to one trip. An event's own start time doesn't.
    event_time = place.category.value == "event" and not body.trip_id
    trip_scoped = ({"day_number", "time_of_day"} & fields or body.clear_time_of_day
                   or (({"start_time"} & fields or body.clear_start_time) and not event_time))
    trip_id = body.trip_id or (place.trip_ids[0] if len(place.trip_ids) == 1 else None)
    if trip_scoped:
        if not trip_id:
            raise HTTPException(status_code=422, detail="Say which trip this is for")
        if db.get_place(place_id, trip_id) is None:
            raise HTTPException(status_code=404, detail="Place not found in this trip")
    scope = None if event_time else trip_id
    simple = {k: getattr(body, k) for k in ("name", "category", "visited", "user_notes", "must_do")
              if k in fields and getattr(body, k) is not None}
    if "start_time" in fields and body.start_time is not None:
        db.update_place(place_id, trip_id=scope, start_time=body.start_time)
    if "website" in fields and body.website is not None:
        site = clean_website(body.website) if body.website.strip() else None
        if body.website.strip() and not site:
            raise HTTPException(status_code=422, detail="That doesn't look like a website address")
        # A new website means the old menu and booking link were for something else: look again.
        db.update_place(place_id, website=site, contact_checked_at=datetime.now(timezone.utc), reserve_url=None,
                        reserve_provider=None, reserve_checked_at=None)
        db.delete_menu(place_id)
    if simple:
        db.update_place(place_id, **simple)
    if "day_number" in fields and body.day_number is not None:
        library.move_place(db.get_place(place_id, trip_id), body.day_number or None)
    if body.clear_event_date:
        db.update_place(place_id, event_date=None, event_end_date=None)
    elif "event_date" in fields and body.event_date is not None:
        # Moving the first day keeps the last one, unless that was sent too.
        end = body.event_end_date if "event_end_date" in fields else place.event_end_date
        end = end if end and end > body.event_date else None
        db.update_place(place_id, event_date=body.event_date, event_end_date=end)
    if body.clear_start_time:
        db.update_place(place_id, trip_id=scope, start_time=None)
    if body.clear_time_of_day:
        db.update_place(place_id, trip_id=trip_id, time_of_day=None)
    elif body.time_of_day is not None:
        db.update_place(place_id, trip_id=trip_id, time_of_day=body.time_of_day)
    return (db.get_place(place_id, scope) if scope else None) or db.get_place(place_id)


@app.delete("/v1/places/{place_id}", status_code=204, dependencies=[Auth])
async def delete_place(place_id: str, request: Request) -> Response:
    _place_or_404(request, place_id)
    _library(request).delete_place(place_id)
    return Response(status_code=204)


@app.post("/v1/places/{place_id}/locate", response_model=Place, dependencies=[Auth])
async def locate_place(place_id: str, body: LocateRequest, request: Request) -> Place:
    place = _place_or_404(request, place_id)
    if not await _library(request).locate(place, query=body.query):
        raise HTTPException(status_code=422, detail="Couldn't find that on the map. Try adding the street or neighborhood.")
    return _db(request).get_place(place_id)


@app.post("/v1/places/{place_id}/reserve-link", response_model=Place, dependencies=[Auth])
async def find_reservation_link(place_id: str, request: Request) -> Place:
    """Looks on the restaurant's website for its Resy, OpenTable, Tock or SevenRooms page. Checked once."""
    place = _place_or_404(request, place_id)
    if place.category.value not in MENU_CATEGORIES or not place.website or place.reserve_checked_at is not None:
        return place
    found = await find_reserve_link(request.app.state.menus.fetcher, place.website)
    _db(request).update_place(
        place_id, reserve_provider=found[0] if found else None, reserve_url=found[1] if found else None,
        reserve_checked_at=datetime.now(timezone.utc),
    )
    return _db(request).get_place(place_id)


@app.post("/v1/places/{place_id}/menu/upload", response_model=PlaceMenu, dependencies=[Auth, AIConsent])
async def upload_menu(place_id: str, body: MenuUploadRequest, request: Request) -> PlaceMenu:
    """Reads a menu from photos or PDFs the person adds, for places whose website the server can't read."""
    place = _place_or_404(request, place_id)
    if place.category.value not in MENU_CATEGORIES:
        raise HTTPException(status_code=422, detail="Menus are for restaurants, cafés, bars and sweet shops")
    if not body.images and not body.pdfs:
        raise HTTPException(status_code=422, detail="Add a photo or a PDF of the menu")
    images = _decode_images(body.images)
    pdfs = []
    for item in body.pdfs:
        data = item.split(",", 1)[1] if item.startswith("data:") else item
        try:
            raw = base64.b64decode(data, validate=True)
        except (binascii.Error, ValueError):
            raise HTTPException(status_code=422, detail="One of the PDFs couldn't be read")
        if len(raw) > 6 * 1024 * 1024 or not raw.startswith(b"%PDF"):
            raise HTTPException(status_code=422, detail="PDFs must be real PDF files under 6 MB")
        pdfs.append(raw)
    try:
        menu = await request.app.state.menus.read_upload(place, images, pdfs)
    except ClaudeError as e:
        raise _claude_http(e)
    if menu is None:
        raise HTTPException(status_code=422, detail="Couldn't find a menu in that. Try a clearer photo of the menu itself.")
    return menu


@app.get("/v1/places/{place_id}/menu", response_model=PlaceMenu, dependencies=[Auth])
async def get_menu(place_id: str, request: Request) -> PlaceMenu:
    """The menu saved for a place (status "unknown" when nobody has looked for one yet)."""
    _place_or_404(request, place_id)
    return request.app.state.menus.stored(place_id)


@app.post("/v1/places/{place_id}/menu", response_model=PlaceMenu, dependencies=[Auth, AIConsent])
async def find_menu(place_id: str, request: Request, body: Optional[MenuRequest] = None) -> PlaceMenu:
    """Looks for the menu on the place's website (then, if allowed, in its Google photos) and saves it."""
    _feature("menus")
    place = _place_or_404(request, place_id)
    if place.category.value not in MENU_CATEGORIES:
        raise HTTPException(status_code=422, detail="Menus are for restaurants, cafés, bars and sweet shops")
    try:
        return await request.app.state.menus.find(place, refresh=bool(body and body.refresh))
    except ClaudeError as e:
        raise _claude_http(e)


def _photo_client(request: Request) -> httpx.AsyncClient:
    """One shared connection to Google for photos (a new one per photo added a TLS handshake to every image)."""
    client = getattr(request.app.state, "photo_client", None)
    if client is None or client.is_closed:
        client = httpx.AsyncClient(timeout=httpx.Timeout(8, connect=4), follow_redirects=True)
        request.app.state.photo_client = client
    return client


@app.get("/v1/places/{place_id}/photos/{index}", include_in_schema=False)
async def place_photo(
    place_id: str, index: int, request: Request, settings: Annotated[Settings, Depends(get_settings)],
    sig: str = "", w: int = 1000,
):
    """Serves a place photo. Authorized by the signature in the URL, since <img> tags can't send headers."""
    refs = _db(request).photo_refs(place_id)
    if index < 0 or index >= len(refs):
        raise HTTPException(status_code=404, detail="Photo not found")
    photo = refs[index]
    if not request.app.state.photos.check(place_id, index, photo["ref"], sig):
        raise HTTPException(status_code=403, detail="Bad photo link")
    if photo["source"] == "reel":
        path = request.app.state.photos.path(photo["ref"])
        if not path:
            raise HTTPException(status_code=404, detail="Photo file missing")
        return FileResponse(path, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=2592000, immutable"})
    if photo["source"] == "wikimedia":
        return RedirectResponse(photo["ref"], status_code=302, headers={"Cache-Control": "private, max-age=86400"})
    if photo["source"] == "google":
        store = request.app.state.photos
        width = store.cache_width(w)
        cached = store.cached_path(photo["ref"], width)
        if cached.is_file():  # fetched before: served straight from the disk
            return FileResponse(cached, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=2592000, immutable"})
        if not settings.google_maps_api_key:
            raise HTTPException(status_code=404, detail="Photo not available")
        _count_google(request, "photo")
        try:
            r = await _photo_client(request).get(f"https://places.googleapis.com/v1/{photo['ref']}/media",
                                                 params={"maxWidthPx": width, "key": settings.google_maps_api_key})
        except httpx.HTTPError:
            raise HTTPException(status_code=502, detail="Couldn't load photo")
        if r.status_code != 200 or not r.headers.get("content-type", "").startswith("image/"):
            raise HTTPException(status_code=404, detail="Photo no longer available")
        try:
            tmp = cached.with_suffix(".part")
            tmp.write_bytes(r.content)
            tmp.replace(cached)
        except OSError:
            pass  # still served, just not kept
        return Response(r.content, media_type=r.headers.get("content-type", "image/jpeg"),
                        headers={"Cache-Control": "private, max-age=2592000, immutable"})
    raise HTTPException(status_code=404, detail="Photo not available")


@app.get("/v1/reels", response_model=list[Reel], dependencies=[Auth])
async def list_reels(request: Request) -> list[Reel]:
    return _db(request).list_reels()


# Stateless planner kept for the native iOS app.
@app.post("/v1/itineraries", response_model=PlanResult, dependencies=[Auth, AIConsent])
async def plan_itinerary(body: PlanRequest, request: Request) -> PlanResult:
    try:
        return await request.app.state.claude.plan_itinerary(body)
    except ClaudeError as e:
        raise _claude_http(e)


# ---------- Web app ----------


@lru_cache
def _static_version() -> str:
    """Changes whenever any web app file changes, so the service worker refreshes its cached copy."""
    digest = hashlib.sha256()
    for path in sorted(STATIC_DIR.rglob("*")):
        if path.is_file():
            digest.update(str(path.relative_to(STATIC_DIR)).encode())
            digest.update(path.read_bytes())
    return digest.hexdigest()[:12]


@app.get("/sw.js", include_in_schema=False)
async def service_worker() -> Response:
    body = (STATIC_DIR / "sw.js").read_text().replace("__VERSION__", _static_version())
    return Response(body, media_type="application/javascript", headers={"Cache-Control": "no-cache"})


@app.get("/", response_class=HTMLResponse, include_in_schema=False)
async def home_page(request: Request, settings: Annotated[Settings, Depends(get_settings)]) -> HTMLResponse:
    """What the app is, with a link to it once it's on the App Store."""
    store = settings.app_store_id.strip()
    store = store if store.isdigit() else ""
    get = (f'<a class="btn" href="https://apps.apple.com/app/id{store}">Get it on the App Store</a>' if store
           else '<span class="btn soon">Coming soon to iPhone</span>')
    page = (STATIC_DIR / "home.html").read_text()
    page = page.replace("{{banner}}", f'<meta name="apple-itunes-app" content="app-id={store}">' if store else "")
    page = page.replace("{{get}}", get).replace("{{origin}}", html.escape(_origin(request), quote=True))
    return HTMLResponse(page, headers={"Cache-Control": "no-cache"})


@app.get("/app", include_in_schema=False)
async def web_app() -> FileResponse:
    """The app in a browser (it used to be the home page)."""
    return FileResponse(STATIC_DIR / "index.html", headers={"Cache-Control": "no-cache"})


@app.get("/share", include_in_schema=False)
async def share_target() -> FileResponse:
    """Android's share sheet opens /share?url=…&text=… (Web Share Target); the web app handles it."""
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/privacy", response_class=HTMLResponse, include_in_schema=False)
@app.get("/terms", response_class=HTMLResponse, include_in_schema=False)
@app.get("/support", response_class=HTMLResponse, include_in_schema=False)
async def legal_page(request: Request) -> HTMLResponse:
    """The privacy policy, terms of use and support page (linked from the app and from the App Store listing)."""
    settings = get_settings()
    name = request.url.path.strip("/")
    page = (STATIC_DIR / "legal" / f"{name}.html").read_text()
    email = html.escape(settings.support_email.strip())
    contact = (f'Email us at <a href="mailto:{email}">{email}</a>, or use Send feedback in the app (Profile).' if email
               else "Use Send feedback in the app (Profile).")
    page = page.replace("{{contact}}", contact).replace("{{updated}}", html.escape(settings.legal_updated))
    return HTMLResponse(page, headers={"Cache-Control": "public, max-age=3600"})


app.mount("/", StaticFiles(directory=STATIC_DIR, html=True), name="web")
