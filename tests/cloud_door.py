"""For tests: gives the code of a running job service to a phone or emulator that has no other way to read the server's
screen.  python tests/cloud_door.py PORT"""
import http.server
import os
import subprocess
import sys


class Door(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        out = subprocess.run([sys.executable, "-m", "cloud.job_service", self.path.strip("/")], env=os.environ, capture_output=True, text=True)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(out.stdout.encode())

    def log_message(self, *_):
        pass


http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Door).serve_forever()
