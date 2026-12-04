import json
import subprocess
import sys

binary = sys.argv[1]
for command in ["devices", "--list-endpoint-json"]:
    devices = subprocess.check_output([binary, command], timeout=5)
    assert json.loads(devices) == [{"id": "test-endpoint", "name": "Test speaker", "isDefault": True}]

for args, expected in [
    (["--events", "--bind=127.0.0.1:0"], "listening"),
    (["start", "--bind", "127.0.0.1:0", "--endpoint", "default", "--events-json"], "ready"),
]:
    with subprocess.Popen([binary, *args, "--stop-on-stdin-close"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as sender:
        try:
            status = sender.wait(timeout=5)
        finally:
            if sender.poll() is None:
                sender.kill()
        logs = sender.stderr.read().decode()
        assert status != 0, logs
        assert "capture endpoint removed" in logs, logs
        event = json.loads(sender.stdout.read())
        assert event["event"] == expected, event
        if expected == "ready":
            host, port = event["address"].rsplit(":", 1)
            assert host == "127.0.0.1" and int(port) > 0, event
