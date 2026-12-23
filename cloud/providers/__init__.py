from .restoreai_server import RestoreAiServer

PROVIDERS = {p.id: p for p in (RestoreAiServer,)}
