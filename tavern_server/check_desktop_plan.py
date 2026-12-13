"""Offline smoke test for the packaged Windows worker."""
import json
import os
import subprocess
import sys
import tempfile
from urllib.request import Request, urlopen


def check(executable):
    with tempfile.TemporaryDirectory() as folder:
        child = subprocess.Popen([executable, "--self-test"], stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, text=True,
                                 env={**os.environ, "LOCALAPPDATA": folder})
        try:
            assert json.loads(child.stdout.readline())["models"] == ["offline"]
            print(0, file=child.stdin, flush=True)
            ready = json.loads(child.stdout.readline())
            assert ready["model"] == "offline"
            for path, field in [("/api/auth/me", "user"), ("/api/characters", "characters")]:
                request = Request(f"http://127.0.0.1:{ready['port']}{path}",
                                  headers={"Authorization": "Bearer " + ready["ticket"]})
                with urlopen(request, timeout=10) as response:
                    assert json.load(response)[field]
                print(path, "OK")
            child.stdin.close()
            assert child.wait(timeout=15) == 0
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()


if __name__ == "__main__":
    check(sys.argv[1])
