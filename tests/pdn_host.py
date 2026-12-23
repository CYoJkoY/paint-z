import base64
import json
import os
from pathlib import Path
import subprocess


def encode(data):
    return base64.b64encode(bytes(data)).decode("ascii")


def checked(result):
    if result.returncode != 0:
        raise AssertionError(f"{result.args}\n{result.stdout}\n{result.stderr}")
    return result


def rejected(result):
    assert result.returncode != 0, result.stdout
    assert result.stdout == "", result.stdout


def build(dotnet, project, output):
    checked(subprocess.run(
        [dotnet, "build", f"pdn-host/{project}/{project}.csproj", "--artifacts-path", str(output), "--nologo"],
        capture_output=True, text=True, timeout=180,
    ))
    return output / "bin" / project / "debug" / f"{project}.dll"


def main():
    dotnet = os.environ.get("DOTNET", "dotnet")
    output = Path(os.environ.get("PAINTZ_TEST_ARTIFACTS", "zig-out/pdn-tests")).resolve()
    host = build(dotnet, "PaintZ.PdnHost", output)
    plugin = build(dotnet, "PaintZ.SamplePlugin", output)

    def run(value):
        return subprocess.run([dotnet, str(host), str(plugin)], input=json.dumps(value),
                              capture_output=True, text=True, timeout=60)

    request = {"protocolVersion": 1, "effectId": "paintz.sample.invert", "width": 2, "height": 1,
               "pixels": encode([12, 34, 56, 255, 200, 150, 100, 128]), "properties": {}}
    response = json.loads(checked(run(request)).stdout)
    assert response["protocolVersion"] == 1 and response["width"] == 2 and response["height"] == 1
    assert base64.b64decode(response["pixels"]) == bytes([243, 221, 199, 255, 55, 105, 155, 128])
    rejected(run({**request, "pixels": encode([1, 2])}))
    quarter = json.loads(checked(run({**request, "properties": {"Amount": 0.25}})).stdout)
    assert base64.b64decode(quarter["pixels"]) == bytes([70, 81, 92, 255, 164, 139, 114, 128])
    rejected(run({**request, "properties": {"Amount": 2}}))
    description = json.loads(checked(run({"protocolVersion": 1, "action": "describe",
                                         "effectId": request["effectId"]})).stdout)
    assert description == {"protocolVersion": 1, "effectId": request["effectId"],
                           "properties": [{"name": "Amount", "kind": "number", "defaultValue": "1"}]}
    rejected(run({**request, "action": "erase"}))
    print("PASS: separate-process .NET effect protocol, properties, RGBA validation and failure atomicity")


if __name__ == "__main__":
    main()
