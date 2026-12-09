"""Recompress PNG image data while preserving filtered pixels and metadata."""
import ctypes
import struct
import zlib


class StillPNGCompressor:
    """Use one libdeflate compressor for the sequential still-generation pass."""

    def __init__(self, library):
        self.lib = ctypes.CDLL(str(library))
        self.lib.libdeflate_alloc_compressor.argtypes = [ctypes.c_int]
        self.lib.libdeflate_alloc_compressor.restype = ctypes.c_void_p
        self.lib.libdeflate_free_compressor.argtypes = [ctypes.c_void_p]
        self.lib.libdeflate_free_compressor.restype = None
        self.lib.libdeflate_zlib_compress.argtypes = [ctypes.c_void_p, ctypes.c_char_p,
                                                     ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t]
        self.lib.libdeflate_zlib_compress.restype = ctypes.c_size_t

    def __enter__(self):
        self.compressor = self.lib.libdeflate_alloc_compressor(12)
        if not self.compressor:
            raise MemoryError("Could not allocate the still PNG compressor")
        return self

    def __exit__(self, *_):
        self.lib.libdeflate_free_compressor(self.compressor)

    def recompress(self, png):
        start = end = None
        idat = []
        offset = 8  # PNG signature
        while offset < len(png):
            size, kind = struct.unpack_from(">I4s", png, offset)
            next_offset = offset + 12 + size
            if kind == b"IDAT":
                if start is None:
                    start = offset
                if end is not None and offset != end:
                    raise ValueError("PNG image data chunks are not contiguous")
                end = next_offset
                idat.append(png[offset + 8:end - 4])
            offset = next_offset
        if not idat or offset != len(png):
            raise ValueError("Invalid PNG image data chunks")

        scanlines = zlib.decompress(b"".join(idat))
        # Only accept a smaller full IDAT region, including its chunk header and CRC.
        target = ctypes.create_string_buffer(end - start - 12)
        size = self.lib.libdeflate_zlib_compress(self.compressor, scanlines, len(scanlines), target, len(target))
        if not size or size == len(target):
            return png
        chunk = b"IDAT" + target.raw[:size]
        return png[:start] + struct.pack(">I", size) + chunk + struct.pack(">I", zlib.crc32(chunk)) + png[end:]
