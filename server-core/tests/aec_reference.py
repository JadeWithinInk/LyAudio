"""Exercise the synchronous C filter that receives reference PCM from Rust."""
import ctypes
from pathlib import Path
import sys


def main():
    library = ctypes.CDLL(str(Path(sys.argv[1]).resolve()))
    pcm = ctypes.POINTER(ctypes.c_int16)
    library.lyaec_filter_create.argtypes = []
    library.lyaec_filter_create.restype = ctypes.c_void_p
    for name, arguments, result in [
        ("push", [pcm, ctypes.c_size_t], None),
        ("process", [pcm], ctypes.c_int),
        ("reset", [], None),
        ("destroy", [], None),
    ]:
        func = getattr(library, f"lyaec_filter_{name}")
        func.argtypes = [ctypes.c_void_p, *arguments]
        func.restype = result

    handle = library.lyaec_filter_create()
    assert handle
    try:
        frame = (ctypes.c_int16 * 480)(*(i - 240 for i in range(480)))
        original = bytes(frame)
        library.lyaec_filter_push(handle, frame, len(frame))
        assert library.lyaec_filter_process(handle, frame) == 0
        library.lyaec_filter_reset(handle)
        assert library.lyaec_filter_process(handle, frame) == 0
        assert bytes(frame) == original
    finally:
        library.lyaec_filter_destroy(handle)


if __name__ == "__main__":
    main()
