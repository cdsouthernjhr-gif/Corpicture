"""A RestoreAI server for the internet:  python -m cloud.job_service run

It offers only the encrypted connection for paired devices. The local API of the app is not opened here. The other
commands talk to the running server through a socket file that only its own user can open:
status, pair, devices, remove ID, models, install MODEL."""
import asyncio
import json
import os
import secrets
import signal
import sys
from urllib.parse import urlencode

from ai_engine.core.paths import data_dir

from .service import load

HELP = __doc__.split("\n\n", 1)[1]


def answer(app, config, words):
    """Runs one command and returns the text for the owner."""
    bridge, models = app.state.bridge, app.state.models
    match words:
        case ["status"]:
            a = bridge.service.account()
            limit = "no limit" if a["minutes_per_month"] is None else f"{a['minutes_per_month']} minutes"
            missing = sorted({m for f in bridge.transfers.functions().values() for m in f["missing"]})
            return (f"{config.name}, port {bridge.server.port}\nUsed this month: {a['used_seconds'] / 60:.1f} minutes in {a['jobs']} jobs ({limit})\n"
                    f"Devices: {len(bridge.status()['devices'])}\nMissing AI models: {', '.join(missing) or 'none'}")
        case ["pair"]:
            code = bridge.pairing.open()["code"]
            text = f"Address: {config.address or '(set address in cloud.json)'}:{bridge.server.port}\nCode:    {code}\nIt works once, for 5 minutes."
            if config.address:
                import io

                import segno
                link = "restoreai://pair?" + urlencode({"a": config.address, "p": bridge.server.port, "f": bridge.fingerprint, "c": code})
                out = io.StringIO()
                segno.make(link, error="l").terminal(out, compact=True)
                text += f"\n\nFor a phone:\n{out.getvalue()}"
            return text
        case ["devices"]:
            return "\n".join(f"{d['id']}  {d['name']}  last seen {d['last_seen_at']}" for d in bridge.status()["devices"]) or "No device is paired."
        case ["remove", device]:
            bridge.pairing.remove(device)
            bridge.service.forget(device)
            return "Removed. Its files are deleted."
        case ["models"]:
            return "\n".join(f"{m['id']:<22} {'installed' if m['installed'] else m['install_error'] or ('%d%%' % (m['progress'] * 100) if m['progress'] is not None else 'not installed'):<14} "
                             f"{m['file_size_bytes'] / 1e6:.0f} MB  {m['license']}" for m in models.listing())
        case ["install", model] if model in models.items:
            models.install(model)
            return "The download has begun. See its progress with: models"
    return HELP


async def serve(data):
    from windows_engine.api.app import create_app
    from windows_engine.storage import settings

    config = load(data)
    app = create_app(data, secrets.token_urlsafe(32), bridge_at={"host": "0.0.0.0", "port": config.port}, cloud=config)
    db = app.state.db
    settings.save(db, settings.load(db).model_copy(update={"ram_limit_gb": config.ram_limit_gb}))
    over = asyncio.Event()
    loop = asyncio.get_running_loop()
    for s in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(s, over.set)

    async def command(reader, writer):
        try:
            words = json.loads(await reader.readline())
            text = await asyncio.to_thread(answer, app, config, words)
        except Exception as e:
            text = f"This did not work: {e}"
        writer.write(text.encode())
        await writer.drain()
        writer.close()

    async with app.router.lifespan_context(app):  # starts the queue and the encrypted port, not the local API
        bridge = app.state.bridge
        if bridge.server.port != config.port:
            print(bridge.error or f"Port {config.port} is in use by another program.", file=sys.stderr)
            return 1
        socket = data / "control"
        socket.unlink(missing_ok=True)
        old = os.umask(0o177)
        try:
            control = await asyncio.start_unix_server(command, socket)
        finally:
            os.umask(old)
        print(f"{config.name} is ready on port {config.port}.", flush=True)
        async with control:
            await over.wait()
        socket.unlink(missing_ok=True)
    return 0


async def ask(data, words):
    try:
        reader, writer = await asyncio.open_unix_connection(data / "control")
    except OSError:
        print("The server is not running.", file=sys.stderr)
        return 1
    writer.write(json.dumps(words).encode() + b"\n")
    print((await reader.read()).decode())
    return 0


def main():
    words, data = sys.argv[1:], data_dir()
    if words == ["run"]:
        from windows_engine.api.server import lock_data
        lock = lock_data(data)
        if not lock:
            print("A server already uses this data folder.", file=sys.stderr)
            return 5
        return asyncio.run(serve(data))
    if not words:
        print(HELP)
        return 2
    return asyncio.run(ask(data, words))


if __name__ == "__main__":
    sys.exit(main())
