"""The server for paired phones. It is not the local API: it has its own port, always uses TLS, and knows only
the few requests below. It runs only while the user has switched it on."""
import ipaddress
import json
import logging
import socket
import ssl
import threading
import time

import psutil
import uvicorn
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, Response
from pydantic import BaseModel, Field, ValidationError
from starlette.concurrency import run_in_threadpool
from starlette.requests import ClientDisconnect

from ai_engine.core.errors import JobError, explain

from .transfers import CHUNK, PlanIn, UploadIn

log = logging.getLogger("restoreai.bridge")
PORT = 47653  # the port for finding the PC, and the first choice for the connection
QUESTION = b"RESTOREAI-FIND-1"
STATUS = {"NOT_PAIRED": 403, "NOT_FOUND": 404, "BUSY": 409, "FILE_TOO_LARGE": 413, "PAIRING_CLOSED": 403, "PAIRING_FAILED": 403,
          "UNSUPPORTED_FILE": 415, "INSUFFICIENT_STORAGE": 507, "QUOTA_EXCEEDED": 429, "INVALID_INPUT": 422}


class PairIn(BaseModel):
    id: str = Field(pattern="^[0-9a-f]{32}$")
    name: str = Field(min_length=1, max_length=60, pattern=r"^[^\x00-\x1f]+$")
    nonce: str = Field(pattern="^[0-9a-f]{32}$")


class ProofIn(BaseModel):
    proof: str = Field(pattern="^[0-9a-f]{64}$")


def local(address):
    """A home network, or a VPN. Requests that come from the internet are refused."""
    try:
        return not ipaddress.ip_address(address).is_global
    except ValueError:
        return False


def addresses():
    """The addresses a phone can use, the one of the main connection first."""
    first = None
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        try:
            s.connect(("192.0.2.1", 9))  # sends nothing; only asks which connection would be used
            first = s.getsockname()[0]
        except OSError:
            pass
    up = {name for name, state in psutil.net_if_stats().items() if state.isup}
    found = {a.address for name, all_ in psutil.net_if_addrs().items() if name in up for a in all_ if a.family == socket.AF_INET}
    found = {a for a in found if not a.startswith(("127.", "169.254.")) and local(a)}
    return sorted(found, key=lambda a: (a != first, a))[:6]


def create_bridge(pairing, transfers, identity, version, service=None):
    """service: the limits and rules of a cloud server; None on a PC at home."""
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)

    def said(text):
        """The same rules speak of the cloud there."""
        return text if not service else (text.replace("Press 'Pair a phone' on the PC", "Give the command 'pair' on the server")
                                         .replace("new code on the PC", "new code on the server").replace(" for a phone", "").replace("on the PC", "in the cloud").replace("he PC", "he cloud")
                                         .replace("This phone", "This device").replace("he phone", "he device"))

    async def read(request, limit):
        data = bytearray()
        async for piece in request.stream():
            data += piece
            if len(data) > limit:
                raise JobError("This request is too large.", "FILE_TOO_LARGE")
        return bytes(data)

    async def parsed(request, model, limit=4096):
        return model.model_validate_json(await read(request, limit))

    async def phone(request):
        scheme, _, token = request.headers.get("authorization", "").partition(" ")
        device = await run_in_threadpool(pairing.device, token if scheme == "Bearer" else "")
        if not device:
            raise JobError("This phone is not paired with the PC.", "NOT_PAIRED")
        return device

    @app.middleware("http")
    async def only_local(request: Request, call_next):
        if not request.client or not service and not local(request.client.host):
            return Response(status_code=403)
        return await call_next(request)

    @app.exception_handler(JobError)
    async def job_error(_, e):
        return JSONResponse({"detail": said(str(e)), **explain(e.code)}, STATUS.get(e.code, 400))

    @app.exception_handler(ValidationError)
    async def invalid(_, e):
        first = e.errors(include_url=False, include_input=False, include_context=False)[0]
        return JSONResponse({"detail": f"{'.'.join(map(str, first['loc']))}: {first['msg']}", **explain("INVALID_INPUT")}, 422)

    @app.exception_handler(ClientDisconnect)
    async def gone(_, __):
        return Response(status_code=400)  # the connection was lost in the middle of a piece; nobody reads this

    @app.exception_handler(Exception)
    async def unexpected(request, e):
        log.error("%s %s", request.method, request.scope["route"].path if "route" in request.scope else "?", exc_info=e)
        return JSONResponse({"detail": said(f"Unexpected error on the PC ({type(e).__name__})."), **explain("PROCESSING_FAILED")}, 500)

    @app.post("/v1/pair")
    async def pair(request: Request):
        body = await parsed(request, PairIn)
        return {**await run_in_threadpool(pairing.start, body.id, body.name, body.nonce), "cloud": bool(service)}

    @app.post("/v1/pair/{session}")
    async def finish_pairing(session: str, request: Request):
        body = await parsed(request, ProofIn)
        return await run_in_threadpool(pairing.finish, session, body.proof)

    @app.get("/v1/pc")
    async def about(request: Request):
        await phone(request)
        me = identity()
        return {"id": me["id"], "name": me["name"], "version": version,
                "functions": await run_in_threadpool(transfers.functions), "free_bytes": transfers.free(),
                "cloud": await run_in_threadpool(service.account) if service else None}

    @app.delete("/v1/pc")
    async def leave(request: Request):
        """The phone removes this PC."""
        device = await phone(request)
        await run_in_threadpool(pairing.remove, device["id"])
        await run_in_threadpool(service.forget if service else transfers.forget_device, device["id"])
        return {}

    if service:
        @app.delete("/v1/data")
        async def delete_all(request: Request):
            """Everything of this device: files, results, jobs and their names."""
            await run_in_threadpool(service.forget, (await phone(request))["id"])
            return {}

    @app.post("/v1/plan")
    async def plan(request: Request):
        await phone(request)
        out = await run_in_threadpool(transfers.plan, await parsed(request, PlanIn, 4 << 20))
        return {**out, "problem": out["problem"] and said(out["problem"])}

    @app.post("/v1/jobs")
    async def create(request: Request):
        device = await phone(request)
        return await run_in_threadpool(transfers.create, device, await parsed(request, UploadIn, 4 << 20))

    @app.get("/v1/jobs/{key}")
    async def state(key: str, request: Request):
        out = await run_in_threadpool(transfers.state, await phone(request), key)
        return {**out, "error": out["error"] and said(out["error"])}

    @app.put("/v1/jobs/{key}/data")
    async def data(key: str, offset: int, request: Request):
        device = await phone(request)
        return await run_in_threadpool(transfers.receive, device, key, offset, await read(request, CHUNK))

    @app.get("/v1/jobs/{key}/result")
    async def result(key: str, offset: int, request: Request):
        device = await phone(request)
        if offset < 0:
            raise JobError("offset must not be negative", "INVALID_INPUT")
        return Response(await run_in_threadpool(transfers.result_piece, device, key, offset), media_type="application/octet-stream")

    @app.post("/v1/jobs/{key}/{action}")
    async def act(key: str, action: str, request: Request):
        device = await phone(request)
        actions = {"pause": transfers.pause, "cancel": transfers.cancel, "received": transfers.received}
        if action not in actions:
            raise JobError("Unknown request.", "NOT_FOUND")
        return await run_in_threadpool(actions[action], device, key) or {}

    return app


class BridgeServer:
    """Starts and stops the server and the answer to phones that look for this PC."""

    def __init__(self, app, cert, key, answer):
        self.app, self.cert, self.key, self.answer = app, cert, key, answer
        self.port, self.server, self.thread, self.finder = None, None, None, None

    def start(self, host="0.0.0.0", port=PORT):
        sock = socket.socket()
        if hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)  # Windows: nobody else can share the port
        else:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.bind((host, port))
        except OSError:
            sock.bind((host, 0))  # in use by another program; phones find the new port by themselves
        config = uvicorn.Config(self.app, log_level="warning", access_log=False, ssl_certfile=str(self.cert), ssl_keyfile=str(self.key),
                                limit_concurrency=64, timeout_keep_alive=30, timeout_graceful_shutdown=2, lifespan="off",
                                server_header=False)
        config.load()
        config.ssl.minimum_version = ssl.TLSVersion.TLSv1_2
        self.server, self.port = uvicorn.Server(config), sock.getsockname()[1]
        sock.listen()
        self.thread = threading.Thread(target=self.server.run, kwargs={"sockets": [sock]}, daemon=True)
        self.thread.start()
        ends = time.monotonic() + 10
        while not self.server.started and self.thread.is_alive() and time.monotonic() < ends:
            time.sleep(0.02)
        if not self.server.started:
            self.stop()
            raise JobError("The Device Bridge could not start. The log file has the details.", "PROCESSING_FAILED")
        if self.answer:
            self._answer_searches(host)

    def _answer_searches(self, host):
        udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            udp.bind((host, PORT))
        except OSError as e:
            log.warning("phones cannot find this PC by themselves: %s", e)
            udp.close()
            return
        self.finder = udp

        def loop():
            while True:
                try:
                    question, sender = udp.recvfrom(64)
                    if question == QUESTION and local(sender[0]):
                        udp.sendto(json.dumps({**self.answer(), "port": self.port}).encode(), sender)
                except ConnectionResetError:
                    continue  # Windows: an earlier answer did not arrive
                except OSError:
                    return  # closed

        threading.Thread(target=loop, daemon=True).start()

    def stop(self):
        if self.finder:
            try:
                self.finder.shutdown(socket.SHUT_RDWR)  # Linux: ends the waiting recvfrom
            except OSError:
                pass
            self.finder.close()
        if self.server:
            self.server.should_exit = True
            self.thread.join(5)
            if self.thread.is_alive():
                self.server.force_exit = True
                self.thread.join(5)
        self.port = self.server = self.thread = self.finder = None
