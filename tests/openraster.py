import argparse
import io
from pathlib import Path
import struct
import subprocess
import xml.etree.ElementTree as ET
import zipfile
import zlib


def png(width, height, pixels):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    raw = b''.join(b'\0' + pixels[row * width * 4:(row + 1) * width * 4] for row in range(height))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


def read_png(data):
    assert data[:8] == b'\x89PNG\r\n\x1a\n'
    width, height, depth, color, _, _, interlace = struct.unpack('>IIBBBBB', data[16:29])
    assert (depth, color, interlace) == (8, 6, 0)
    offset = 8
    compressed = b''
    while offset < len(data):
        length = struct.unpack('>I', data[offset:offset + 4])[0]
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:offset + 8 + length]
        assert zlib.crc32(kind + payload) == struct.unpack('>I', data[offset + 8 + length:offset + 12 + length])[0]
        if kind == b'IDAT':
            compressed += payload
        offset += length + 12
    raw = zlib.decompress(compressed)
    stride = width * 4
    assert len(raw) == (stride + 1) * height
    rows = []
    previous = bytearray(stride)
    for row in range(height):
        start = row * (stride + 1)
        kind = raw[start]
        data = bytearray(raw[start + 1:start + 1 + stride])
        for index in range(stride):
            left = data[index - 4] if index >= 4 else 0
            up = previous[index]
            corner = previous[index - 4] if index >= 4 else 0
            if kind == 0:
                continue
            if kind == 1:
                data[index] = (data[index] + left) & 0xff
            elif kind == 2:
                data[index] = (data[index] + up) & 0xff
            elif kind == 3:
                data[index] = (data[index] + (left + up) // 2) & 0xff
            elif kind == 4:
                estimate = left + up - corner
                distances = (abs(estimate - left), abs(estimate - up), abs(estimate - corner))
                predictor = (left, up, corner)[distances.index(min(distances))]
                data[index] = (data[index] + predictor) & 0xff
            else:
                raise AssertionError(f'unknown PNG filter {kind}')
        rows.append(bytes(data))
        previous = data
    return width, height, b''.join(rows)


class StreamingBuffer(io.BytesIO):
    """A ZIP writer cannot seek back to patch local headers, so it sets flag bit 3 and data descriptors."""

    def seekable(self):
        return False

    def seek(self, *args):
        raise io.UnsupportedOperation('nonseekable ZIP fixture')


def make_archive(stack, compression, streaming):
    buffer = StreamingBuffer() if streaming else io.BytesIO()
    with zipfile.ZipFile(buffer, 'w') as archive:
        archive.writestr('mimetype', b'image/openraster', compress_type=zipfile.ZIP_STORED)
        archive.writestr('stack.xml', stack.encode(), compress_type=compression)
        archive.writestr('data/red.png', png(2, 2, bytes([255, 0, 0, 255]) * 4), compress_type=compression)
        archive.writestr('data/blue.png', png(2, 2, bytes([0, 0, 255, 255]) * 4), compress_type=compression)
    return buffer.getvalue()


def main():
    parser = argparse.ArgumentParser(description='Independent Python ZIP/XML/PNG interoperability and CLI checks')
    parser.add_argument('--cli', required=True)
    parser.add_argument('--workdir', required=True, help='Existing disposable directory; creates input.ora, roundtrip.ora, native.pzdoc, output.png')
    args = parser.parse_args()
    workspace = Path(args.workdir).resolve(strict=True)
    cli = str(Path(args.cli).resolve(strict=True))

    def run(*arguments, error=None):
        completed = subprocess.run([cli, *map(str, arguments)], capture_output=True, text=True, encoding='utf-8')
        if error:
            assert completed.returncode != 0 and error in completed.stderr, (arguments, completed.stdout, completed.stderr)
        else:
            assert completed.returncode == 0, (arguments, completed.stdout, completed.stderr)
        return completed.stdout

    stack = '''<?xml version="1.0" encoding="UTF-8"?>
<image version="0.0.6" w="512" h="256"><stack>
<layer name="隐藏" src="data/red.png" visibility="hidden"/>
<layer name="墨 &amp; &quot;色&quot;" src="data/red.png" x="1" y="0" opacity="0.5"/>
<layer name="纸" src="data/blue.png" selected="true"/>
</stack></image>'''
    source = workspace / 'input.ora'
    exported = workspace / 'roundtrip.ora'
    native = workspace / 'native.pzdoc'
    output = workspace / 'output.png'
    for compression in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
        for streaming in (False, True):
            source.write_bytes(make_archive(stack, compression, streaming))
            info = run('info', source)
            assert '512x256, 3 layer(s), active 0' in info
            run('convert', source, native)
            run('export', native, exported)
            with zipfile.ZipFile(exported) as archive:
                assert archive.testzip() is None
                mime = archive.infolist()[0]
                assert mime.filename == 'mimetype' and mime.header_offset == 0 and mime.compress_type == zipfile.ZIP_STORED
                assert not mime.extra and archive.read(mime) == b'image/openraster'
                image = ET.fromstring(archive.read('stack.xml'))
                assert image.attrib['w'] == '512' and image.attrib['h'] == '256'
                layers = list(image.find('stack'))
                assert [layer.attrib['name'] for layer in layers] == ['隐藏', '墨 & "色"', '纸']
                assert layers[0].attrib['visibility'] == 'hidden'
                assert abs(float(layers[1].attrib['opacity']) - 128 / 255) < 1e-7
                assert all(layer.attrib['composite-op'] == 'svg:src-over' for layer in layers)
                assert [layer.attrib['selected'] for layer in layers] == ['false', 'false', 'true']
                width, height, pixels = read_png(archive.read('mergedimage.png'))
                assert (width, height) == (512, 256)
                assert pixels[0:4] == bytes([0, 0, 255, 255])
                assert pixels[4:8] == bytes([128, 0, 127, 255])
                width, height, _ = read_png(archive.read('Thumbnails/thumbnail.png'))
                assert (width, height) == (256, 128)
            run('export', native, output)
            assert output.read_bytes()[:8] == b'\x89PNG\r\n\x1a\n'
    bad = workspace / 'bad.ora'
    bad.write_bytes(make_archive(stack.replace('data/blue.png', '../blue.png'), zipfile.ZIP_DEFLATED, False))
    run('info', bad, error='InvalidOraPath')
    print('PASS: Python ZIP/XML/PNG interoperability, stored and deflate entries, streaming data descriptors, layer order, offsets, opacity, hidden layers, active layer, merged image, thumbnail and CLI error path')


if __name__ == '__main__':
    main()
