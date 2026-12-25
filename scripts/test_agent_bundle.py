"""Smoke test the signed macOS bundle without creating audio or updating preferences."""
import http.client
import importlib.util
import json
from pathlib import Path
import os
import secrets
import subprocess
import sys
import tempfile
import threading

resources = Path(sys.argv[1]).resolve() / "Contents/Resources"
cli = resources / "bin/spp"
assert (resources / "agent/spp-audio-studio/SKILL.md").is_file()
assert (resources / "AGENTS.md").is_file()
with tempfile.TemporaryDirectory() as home:
    env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home)
    def run(*args):
        return subprocess.check_output([str(cli), *args], env=env, text=True, timeout=60)
    caps = json.loads(run("capabilities"))
    assert caps["resolve"]["bundled"] and "capture" in run("resolve", "--help")
    assert caps["commands"]["convert"]["ready"] and not caps["commands"]["clone"]["ready"]
    assert json.loads(run("settings"))["download_source"] == "auto"
    assert json.loads(run("voice-list"))["templates"] == []
    assert "qwen_model" in json.loads(run("doctor"))["suggestions"]
    print("PASS clean home", caps["version"], caps["build"], len(caps["commands"]), "commands")

spec = importlib.util.spec_from_file_location("local_api", resources / "worker/local_api.py")
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
token = secrets.token_hex()
with api.ThreadingHTTPServer(("127.0.0.1", 0), api.handler_factory(token)) as server:
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        for name in ("status", "capabilities", "settings", "doctor"):
            for authorized in (False, True):
                client = http.client.HTTPConnection(*server.server_address, timeout=90)
                headers = {"Authorization": "Bearer " + token} if authorized else {}
                client.request("GET", "/v1/" + name, headers=headers)
                response = client.getresponse()
                result = json.load(response)
                client.close()
                assert response.status == (200 if authorized else 401) and result["ok"] == authorized
    finally:
        server.shutdown()
        thread.join()
print("PASS authenticated API and rejection without token")
