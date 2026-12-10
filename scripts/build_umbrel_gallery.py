"""Generate self-contained Umbrel gallery previews from the GitHub PNG masters."""
from base64 import b64encode
from pathlib import Path
from struct import unpack_from

GALLERY = Path(__file__).resolve().parents[1] / "deploy" / "umbrel" / "gallery"


def main():
    for path in sorted(GALLERY.glob("*.png")):
        data = path.read_bytes()
        if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
            raise ValueError(f"{path.name} is not a PNG image")
        width, height = unpack_from(">2I", data, 16)
        if width * 10 != height * 16:
            raise ValueError(f"{path.name} must have a 16:10 aspect ratio")

        # Older Safari carousels reserve the intrinsic image width for each slide.
        # Keep it within the smallest slot while embedding the full-size artwork.
        encoded = b64encode(data).decode("ascii")
        path.with_suffix(".svg").write_text(
            '<svg xmlns="http://www.w3.org/2000/svg" '
            'xmlns:xlink="http://www.w3.org/1999/xlink" width="256" height="160" '
            f'viewBox="0 0 {width} {height}">\n'
            f'  <image width="{width}" height="{height}" '
            f'xlink:href="data:image/png;base64,{encoded}"/>\n'
            '</svg>\n',
            encoding="ascii",
        )


if __name__ == "__main__":
    main()
