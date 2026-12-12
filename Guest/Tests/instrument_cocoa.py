"""Generate a separate, opt-in diagnostic build input for the supported QEMU fork."""

import argparse
from pathlib import Path


def instrument(source: str) -> str:
    headers = "\n".join(Path(__file__).with_name(name).read_text(encoding="utf-8")
                        for name in ("FrameCode.h", "CocoaProbe.h"))
    additions = {
        "#ifndef MAC_OS_VERSION_14_0": headers,
        "    CGImageRelease (imageRef);": "    wb_draw_probe(surface);",
        "        [blit endEncoding];": "        wb_metal_probe(drawable, blit);",
        "                eglSwapBuffers(qemu_egl_display, egl_surface);": "                wb_egl_probe();",
    }
    if "wb_probe_enabled(" in source:
        raise ValueError("Already instrumented")
    for anchor, extra in additions.items():
        if source.count(anchor) != 1:
            raise ValueError(f"Unsupported QEMU Cocoa source near {anchor.strip()}")
        source = source.replace(anchor, extra + "\n" + anchor)
    return source


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    result = instrument(args.source.read_text(encoding="utf-8"))
    with args.output.open("x", encoding="utf-8") as out:
        out.write(result)


if __name__ == "__main__":
    main()
