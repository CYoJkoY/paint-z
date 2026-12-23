import base64
import json
import os
import sys
import time


mode = sys.argv[2]
if mode == "no-input":
    while True:
        time.sleep(1)

request = json.load(sys.stdin)
if request.get("protocolVersion") != 3:
    sys.exit(2)
if request.get("action") == "describe":
    description = {
        "protocolVersion": 1,
        "typeName": request["typeName"],
        "properties": [{"name": "Amount1", "kind": "number", "defaultValue": "2", "choices": []}],
    }
    if mode == "describe-bad-type":
        description["typeName"] = "Other.Effect"
    if mode == "describe-bad-kind":
        description["properties"][0]["kind"] = "mystery"
    sys.stdout.write(json.dumps(description))
    sys.exit(0)
if not request.get("roi") or not isinstance(request.get("properties"), dict):
    sys.exit(2)
if mode == "closed-output":
    os.close(1)
    os.close(2)
    while True:
        time.sleep(1)
elif mode == "failure":
    sys.stderr.write("fixture failed")
    sys.exit(1)
elif mode == "malformed":
    sys.stdout.write("{not-json")
elif mode == "oversized":
    sys.stdout.write("x" * (128 * 1024))
else:
    if mode == "invert-selection":
        if request["roi"] != {"x": 0, "y": 0, "width": 4, "height": 1}:
            sys.exit(2)
        pixels = bytearray(base64.b64decode(request["pixels"]))
        for index in range(len(pixels)):
            if index % 4 != 3:
                pixels[index] = 255 - pixels[index]
        request["pixels"] = base64.b64encode(pixels).decode("ascii")
    sys.stdout.write(json.dumps({**request, "protocolVersion": 1}))
