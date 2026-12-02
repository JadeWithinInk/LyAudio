import json
import subprocess
import sys

args = [sys.argv[1], "--events", "--bind=127.0.0.1:0", "--stop-on-stdin-close"]
with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as sender:
    try:
        status = sender.wait(timeout=5)
    finally:
        if sender.poll() is None:
            sender.kill()
    logs = sender.stderr.read().decode()
    assert status != 0, logs
    assert "capture endpoint removed" in logs, logs
    assert json.loads(sender.stdout.read())["event"] == "listening"
