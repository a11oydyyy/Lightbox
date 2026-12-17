# /// script
# requires-python = ">=3.10"
# dependencies = ["Pillow>=10"]
# ///
"""Build the macOS iconset from the approved transparent Blender render."""

import sys
from pathlib import Path

from PIL import Image


def build(master: Path, output: Path) -> None:
    with Image.open(master) as image:
        if image.size != (1024, 1024) or image.mode != "RGBA":
            raise ValueError("Expected a 1024 × 1024 RGBA master")
        output.mkdir(parents=True, exist_ok=True)
        for points in (16, 32, 128, 256, 512):
            for scale, suffix in ((1, ""), (2, "@2x")):
                size = points * scale
                path = output / f"icon_{points}x{points}{suffix}.png"
                if size == image.width:
                    path.write_bytes(master.read_bytes())
                else:
                    # Match the approved proofs: area average in premultiplied alpha.
                    image.resize((size, size), Image.Resampling.BOX).save(path)


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
