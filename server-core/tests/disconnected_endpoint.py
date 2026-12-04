import json
import subprocess
import sys

binary = sys.argv[1]
devices = subprocess.check_output([binary, "devices"], timeout=5)
assert json.loads(devices) == [{"id": "test-endpoint", "name": "Test speaker", "isDefault": True}]

args = ["start", "--bind", "127.0.0.1:0", "--endpoint", "default", "--events-json", "--stop-on-stdin-close"]
with subprocess.Popen([binary, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as sender:
    try:
        status = sender.wait(timeout=5)
    finally:
        if sender.poll() is None:
            sender.kill()
    logs = sender.stderr.read().decode()
    assert status != 0 and "capture endpoint removed" in logs, logs
    event = json.loads(sender.stdout.read())
    assert event["event"] == "ready", event
    host, port = event["address"].rsplit(":", 1)
    assert host == "127.0.0.1" and int(port) > 0, event
