import ctypes
from pathlib import Path
import sys
import time


frame_type = ctypes.c_int16 * 480


def load_library(path):
    library = ctypes.CDLL(str(Path(path).resolve()))
    library.lyaec_open.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t]
    library.lyaec_open.restype = ctypes.c_void_p
    library.lyaec_process.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_int16)]
    library.lyaec_process.restype = ctypes.c_int
    library.lyaec_reset.argtypes = [ctypes.c_void_p]
    library.lyaec_reset.restype = None
    library.lyaec_close.argtypes = [ctypes.c_void_p]
    library.lyaec_close.restype = None
    return library


def main():
    library = load_library(sys.argv[1])
    error = ctypes.create_string_buffer(128)
    assert not library.lyaec_open(b"\xff", error, len(error))
    assert error.value
    assert library.lyaec_process(None, frame_type()) == -1
    library.lyaec_reset(None)
    library.lyaec_close(None)

    handle = library.lyaec_open(b"LyAudio test: unavailable render endpoint", error, len(error))
    assert handle and not error.value
    try:
        frame = frame_type(*(i - 240 for i in range(480)))
        original = bytes(frame)
        for _ in range(15):
            assert library.lyaec_process(handle, frame) == -1
            assert bytes(frame) == original
            time.sleep(0.05)
        library.lyaec_reset(handle)
        assert library.lyaec_process(handle, frame) == -1
        assert bytes(frame) == original
    finally:
        library.lyaec_close(handle)


if __name__ == "__main__":
    main()
