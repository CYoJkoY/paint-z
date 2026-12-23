import base64
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess

from pdn_host import build, checked, encode, rejected


def main():
    required = os.environ.get("PAINTZ_REQUIRE_PDN_SAMPLES") == "1"
    directory = os.environ.get("PAINTNET_DIR")
    if not directory:
        assert not required, "PAINTNET_DIR is required in CI"
        print("SKIP: set PAINTNET_DIR and use .NET 11 for real Paint.NET plugin tests")
        return
    directory = Path(directory).resolve()
    dotnet = os.environ.get("PAINTZ_DOTNET", "dotnet")
    output = Path(os.environ.get("PAINTZ_TEST_ARTIFACTS", "zig-out/pdn-real-tests")).resolve()
    host = build(dotnet, "PaintZ.RealPdnHost", output)
    filetype = build(dotnet, "PaintZ.FileTypeSample", output)
    environment = {**os.environ, "DOTNET_ReadyToRun": "0", "PAINTZ_DEBUG_STACK": "1"}

    def invoke(plugin, value):
        return subprocess.run([dotnet, str(host), str(directory), str(plugin)],
                              input=json.dumps(value), capture_output=True, text=True,
                              env=environment, timeout=60)

    def describe(plugin, name):
        return json.loads(checked(invoke(plugin, {
            "protocolVersion": 3, "action": "describe", "typeName": name,
        })).stdout)

    factory = "PaintZ.FileTypeSample.PaintZFileTypeFactory"
    type_name = "PaintZ FileType Sample"
    listing = json.loads(checked(invoke(filetype, {"protocolVersion": 3, "action": "filetype-list"})).stdout)
    assert listing == {"protocolVersion": 1, "fileTypes": [{
        "factoryTypeName": factory, "name": type_name,
        "loadExtensions": [".pzsample"], "saveExtensions": [".pzsample"],
    }]}

    def filetype_run(value):
        return invoke(filetype, {"protocolVersion": 3, "typeName": factory, "fileTypeName": type_name, **value})

    pixels = bytes([10, 20, 30, 255, 40, 50, 60, 128, 70, 80, 90, 64, 0, 0, 0, 0])
    layer = {"name": "Base", "visible": True, "opacity": 0.75, "blendMode": "Normal", "pixels": encode(pixels)}
    save_request = {"action": "filetype-save", "width": 2, "height": 2, "layers": [layer]}
    saved = checked(filetype_run(save_request)).stdout
    assert "\n" not in saved
    encoded = base64.b64decode(json.loads(saved)["data"])
    assert encoded[:4] == b"mine" and struct.unpack_from("<ii", encoded, 4) == (2, 2)
    assert len(encoded) == 44
    assert encoded[28:] == bytes([30, 20, 10, 255, 60, 50, 40, 128, 90, 80, 70, 64, 0, 0, 0, 0])
    loaded = json.loads(checked(filetype_run({"action": "filetype-load", "data": encode(encoded)})).stdout)
    assert (loaded["protocolVersion"], loaded["width"], loaded["height"], len(loaded["layers"])) == (1, 2, 2, 1)
    assert base64.b64decode(loaded["layers"][0]["pixels"]) == pixels
    corrupt = bytearray(encoded)
    corrupt[0] = 0
    oversized = bytearray(encoded)
    struct.pack_into("<ii", oversized, 4, 32768, 32768)
    for data in [encode(corrupt), encode(encoded[:-1]), encode(oversized), "!"]:
        rejected(filetype_run({"action": "filetype-load", "data": data}))
    rejected(filetype_run({"action": "filetype-load", "data": encode(encoded), "fileTypeName": "Missing"}))
    for change in [{"pixels": encode(pixels[:-4])}, {"opacity": 1.5}, {"blendMode": "Nope"}]:
        rejected(filetype_run({**save_request, "layers": [{**layer, **change}]}))
    rejected(filetype_run({**save_request, "layers": [layer, layer]}))

    plugin_directory = output / "real-plugin"
    plugin_directory.mkdir(parents=True, exist_ok=True)
    plugin = plugin_directory / "Flip.dll"
    shutil.copyfile(directory / "Effects/Flip.dll", plugin)
    for assembly in directory.glob("*.dll"):
        shutil.copyfile(assembly, plugin_directory / assembly.name)
    flip_type = "Flip.FlipHEffect"
    source = bytes([10, 20, 30, 255, 40, 50, 60, 128, 70, 80, 90, 64,
                    100, 110, 120, 255, 130, 140, 150, 128, 160, 170, 180, 64])
    request = {"protocolVersion": 3, "typeName": flip_type, "width": 3, "height": 2,
               "roi": {"x": 0, "y": 0, "width": 3, "height": 2}, "properties": {}, "pixels": encode(source)}
    response = json.loads(checked(invoke(plugin, request)).stdout)
    assert (response["protocolVersion"], response["width"], response["height"]) == (1, 3, 2)
    assert base64.b64decode(response["pixels"]) == b"".join(source[index:index + 4] for index in [8, 4, 0, 20, 16, 12])
    assert describe(plugin, flip_type)["properties"] == []
    for change in [{"pixels": encode([1, 2])}, {"roi": {"x": 2, "y": 0, "width": 2, "height": 2}},
                   {"properties": {"Radius": 1}}]:
        rejected(invoke(plugin, {**request, **change}))

    cli = os.environ.get("PAINTZ_CLI")
    assert cli or not required, "CI must build the Zig CLI"
    if cli:
        def run(*args):
            return subprocess.run([cli, *map(str, args)], capture_output=True, text=True,
                                  env=environment, timeout=60)

        fixture = output / "cli-filetype"
        fixture.mkdir(exist_ok=True)
        script = fixture / "source.txt"
        project = fixture / "source.pzdoc"
        plugin_file = fixture / "source.pzsample"
        loaded_project = fixture / "loaded.pzdoc"
        script.write_text("new 2 2\nfill #1e2832ff\n", encoding="utf-8")
        checked(run("script", script, project))
        checked(run("pdn-filetype-list", dotnet, host, directory, filetype))
        common = [dotnet, host, directory, filetype, factory, type_name]
        checked(run("pdn-filetype-save", project, plugin_file, *common))
        checked(run("pdn-filetype-load", plugin_file, loaded_project, *common))
        for document, name in [(project, "source.png"), (loaded_project, "loaded.png")]:
            checked(run("export", document, fixture / name))
        assert (fixture / "source.png").read_bytes() == (fixture / "loaded.png").read_bytes()

        def catalog(path):
            return json.loads(checked(run("pdn-list", dotnet, host, directory, path)).stdout)["effects"]

        assert flip_type in catalog(plugin)
        sample = build(dotnet, "PaintZ.ClassicSample", output)
        names = [f"PaintZ.ClassicSample.{name}" for name in
                 ["ConstructorProbe", "InvertRed", "SwapRedBlue", "TypedPropertyProbe", "VectorOffset"]]
        assert catalog(sample) == names
        assert catalog(sample.parent / "PaintZ.SampleChannels.dll") == []
        unrelated = invoke(sample, {"protocolVersion": 3, "action": "describe", "typeName": "PaintZ.ClassicSample.Unrelated"})
        rejected(unrelated)
        assert "public classic Paint.NET effect" in unrelated.stderr
        input_path, image = output / "channels.ppm", output / "processed.ppm"

        def ppm(data):
            return b"P6\n2 1\n255\n" + bytes(data)

        input_path.write_bytes(ppm([40, 60, 80, 120, 140, 160]))

        def apply(path, name, *properties):
            return run("pdn-effect", input_path, image, dotnet, host, directory, path, name, *properties)

        checked(apply(sample, names[2]))
        assert image.read_bytes() == ppm([80, 60, 40, 160, 140, 120])
        checked(apply(sample, names[1]))
        expected = ppm([215, 60, 80, 135, 140, 160])
        assert image.read_bytes() == expected
        isolated = output / sample.name
        shutil.copyfile(sample, isolated)
        assert apply(isolated, names[1]).returncode != 0
        assert apply(sample, names[0]).returncode != 0
        assert image.read_bytes() == expected
        properties = describe(sample, names[3])["properties"]
        assert next(prop for prop in properties if prop["name"] == "Tint")["choices"] == ["Red", "Green", "Blue"]
        keys = ["name", "kind", "defaultValue", "minimumValue", "maximumValue"]
        assert sorted([tuple(prop.get(key) for key in keys) for prop in properties]) == [
            ("Channel", "string", "Tint", None, None), ("Enabled", "boolean", "True", None, None),
            ("Steps", "number", "2", 0, 10), ("Tint", "enum", "Red", None, None)]
        typed = {**request, "typeName": names[3], "width": 1, "height": 1,
                 "roi": {"x": 0, "y": 0, "width": 1, "height": 1}, "pixels": encode([40, 60, 80, 255])}
        for enabled in [0, 1]:
            rendered = json.loads(checked(invoke(sample, {**typed, "properties": {"Steps": 3, "Enabled": enabled}})).stdout)
            assert base64.b64decode(rendered["pixels"]) == bytes([43 if enabled else 40, 60, 80, 255])
        checked(apply(sample, names[3], "Enabled=false", "Tint=Green"))
        assert image.read_bytes() == input_path.read_bytes()
        blue = ppm([40, 60, 83, 120, 140, 163])
        for value in ["Blue", "9"]:
            checked(apply(sample, names[3], "Steps=3", "Enabled=true", f"Tint={value}"))
            assert image.read_bytes() == blue
        checked(apply(sample, names[3], "Steps=3", "Channel=Blue"))
        assert image.read_bytes() == blue
        assert apply(sample, names[3], "Tint=2").returncode != 0
        assert image.read_bytes() == blue
        invalid = [("Channel", True), ("Tint", "Purple"), ("Tint", "9"), ("Tint", "Red,Blue"),
                   ("Tint", 3), ("Tint", 0.5), ("Tint", True), ("Steps", "three"),
                   ("Enabled", "yes"), ("Steps", 1.5), ("Steps", 1e100), ("Steps", -1),
                   ("Steps", 11), ("Enabled", 2)]
        for name, value in invalid:
            rejected(invoke(sample, {**typed, "properties": {name: value}}))
        vector = names[4]
        offset, = describe(sample, vector)["properties"]
        assert offset["kind"] == "vector2"
        assert [offset[key] for key in ["vectorDefault", "vectorMinimum", "vectorMaximum"]] == [[0, 0], [-1, -2], [1, 2]]
        checked(apply(sample, vector, "Offset:=[-0.5,0]"))
        shifted = ppm([120, 140, 160, 120, 140, 160])
        assert image.read_bytes() == shifted
        for value in ["[1.5,0]", "[0,-3]", "[0]", "[true,0]", "[[0],1]", "[1,2,3]", "false"]:
            assert apply(sample, vector, f"Offset:={value}").returncode != 0
            assert image.read_bytes() == shifted
        vertical = {**typed, "typeName": vector, "height": 2, "roi": {"x": 0, "y": 0, "width": 1, "height": 2},
                    "properties": {"Offset": [0, 2]}, "pixels": encode([1, 2, 3, 255, 4, 5, 6, 255])}
        assert base64.b64decode(json.loads(checked(invoke(sample, vertical)).stdout)["pixels"]) == bytes([1, 2, 3, 255] * 2)

        offset_script, offset_project, offset_image = [output / f"offset.{suffix}" for suffix in ["txt", "pzdoc", "ppm"]]
        for locked in [False, True]:
            offset_script.write_text("\n".join([
                "new 6 2", 'json {"op":"add_group"}',
                'json {"op":"layer","offset_x":2,"locked":' + str(locked).lower() + '}',
                "add-layer Child", "fill #00ff00", "rect #ff0000 1 0 2 2 filled",
                "rect #ffff00 3 0 4 2 filled", "rect #0000ff 4 0 5 2 filled",
                'json {"op":"layer","parent":2,"offset_x":-1}',
                "select-rect 2 0 6 2", "select-rect 3 0 4 2 subtract",
            ]), encoding="utf-8")
            checked(run("script", offset_script, offset_project))
            flipped = run("pdn-effect", offset_project, offset_image, dotnet, host, directory, plugin, flip_type)
            if locked:
                assert flipped.returncode != 0 and "LayerLocked" in flipped.stderr
            else:
                checked(flipped)
            assert offset_image.read_bytes() == b"P6\n6 2\n255\n" + bytes.fromhex("ffffff00ff000000ff00ff0000ff00ff0000") * 2

    blur = directory / "Effects/GaussianBlurPlus.dll"
    assert blur.exists() or not required, "GaussianBlurPlus.dll required in CI"
    if blur.exists():
        blur_type = "GaussianBlurPlusEffect.GaussianBlurPlusEffectPlugin"
        description = describe(blur, blur_type)
        assert description["protocolVersion"] == 1 and description["typeName"] == blur_type
        assert any(prop["name"] == "Amount1" and prop["kind"] == "number" for prop in description["properties"])
        for prop in description["properties"]:
            assert isinstance(prop["defaultValue"], str) and isinstance(prop["choices"], list)
            assert prop["kind"] in ["number", "boolean", "enum", "string", "unsupported"]
        split = bytes(channel for row in range(4) for column in range(4)
                      for channel in ([255, 0, 0, 255] if column < 2 else [0, 0, 255, 255]))
        blur_request = {**request, "typeName": blur_type, "width": 4, "height": 4,
                        "roi": {"x": 0, "y": 0, "width": 4, "height": 4},
                        "properties": {"Amount1": 4}, "pixels": encode(split)}
        result = base64.b64decode(json.loads(checked(invoke(blur, blur_request)).stdout)["pixels"])
        assert 0 < result[0] < 255 and 0 < result[2] < 255 and result[0] > result[12]
        rejected(invoke(blur, {**blur_request, "properties": {"Amount1": 1e300}}))
        checked(invoke(blur, {**blur_request, "properties": {}}))
    print("PASS: FileType, classic plugin discovery, typed properties, pixels, selection/offsets and failure atomicity")


if __name__ == "__main__":
    main()
