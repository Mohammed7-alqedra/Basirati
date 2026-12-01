import os
import re
import secrets
import time
from contextlib import asynccontextmanager

import httpx
from fastapi import FastAPI, Header, HTTPException, Request, Response
from pydantic import BaseModel

TOKEN = os.environ.get("GATEWAY_TOKEN", "")
UPSTREAM_PATTERN = re.compile(r"https://[a-z0-9-]+\.trycloudflare\.com")
LEASE_SECONDS = 180
MAX_BODY = 4 * 1024 * 1024
upstream = None
expires_at = 0.0


@asynccontextmanager
async def lifespan(app):
    if not TOKEN:
        raise RuntimeError("Set GATEWAY_TOKEN in Render environment variables")
    async with httpx.AsyncClient(timeout=httpx.Timeout(45.0, connect=10.0),
                                 follow_redirects=False) as client:
        app.state.client = client
        yield


app = FastAPI(lifespan=lifespan)


class Registration(BaseModel):
    url: str


@app.get("/")
async def root():
    return {"service": "Basirati gateway", "colab_registered": bool(
        upstream and time.monotonic() < expires_at)}


@app.post("/register")
async def register(data: Registration, authorization: str = Header(default="")):
    global upstream, expires_at
    if not secrets.compare_digest(authorization.encode(), ("Bearer " + TOKEN).encode()):
        raise HTTPException(401, "Invalid registration token")
    url = data.url.rstrip("/")
    if not UPSTREAM_PATTERN.fullmatch(url):
        raise HTTPException(400, "Expected HTTPS trycloudflare.com tunnel URL")
    upstream = url
    expires_at = time.monotonic() + LEASE_SECONDS
    return {"registered": True, "lease_seconds": LEASE_SECONDS}


async def forward(request: Request, path: str):
    target = upstream
    if not target or time.monotonic() >= expires_at:
        raise HTTPException(503, "Colab session unavailable; run the notebook")
    headers = {}
    body = None
    if request.method == "POST":
        content_type = request.headers.get("content-type", "")
        if not content_type.startswith("multipart/form-data;"):
            raise HTTPException(415, "Expected multipart/form-data")
        headers["Content-Type"] = content_type
        chunks = bytearray()
        async for chunk in request.stream():
            if len(chunks) + len(chunk) > MAX_BODY:
                raise HTTPException(413, "Frame request too large")
            chunks.extend(chunk)
        body = bytes(chunks)
    try:
        result = await request.app.state.client.request(
            request.method, target + path, headers=headers, content=body)
    except httpx.TimeoutException:
        raise HTTPException(504, "Colab request timed out")
    except httpx.RequestError:
        raise HTTPException(502, "Cannot reach Colab")
    return Response(content=result.content, status_code=result.status_code,
                    headers={"Content-Type": result.headers.get(
                        "content-type", "application/json")})


@app.get("/health")
async def health(request: Request):
    return await forward(request, "/health")


@app.post("/estimate-depth")
async def estimate_depth(request: Request):
    return await forward(request, "/estimate-depth")
