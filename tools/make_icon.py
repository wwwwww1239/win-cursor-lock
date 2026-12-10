"""Generate multi-size .ico + .png from a source image using GDI+ via ctypes.
No third-party packages required (no Pillow, no Add-Type, no COM).
"""
import ctypes
import ctypes.wintypes as wt
import os
import struct
import sys

gdiplus = ctypes.WinDLL("gdiplus")


class GdiplusStartupInput(ctypes.Structure):
    _fields_ = [
        ("GdiplusVersion", ctypes.c_uint32),
        ("DebugEventCallback", ctypes.c_void_p),
        ("SuppressBackgroundThread", ctypes.c_int),
        ("SuppressExternalCodecs", ctypes.c_int),
    ]


class GUID(ctypes.Structure):
    _fields_ = [
        ("Data1", ctypes.c_uint32),
        ("Data2", ctypes.c_uint16),
        ("Data3", ctypes.c_uint16),
        ("Data4", ctypes.c_ubyte * 8),
    ]


def guid(text):
    a, b, c, d, e = text.strip("{}").split("-")
    g = GUID()
    g.Data1 = int(a, 16)
    g.Data2 = int(b, 16)
    g.Data3 = int(c, 16)
    raw = bytes.fromhex(d + e)
    for i in range(8):
        g.Data4[i] = raw[i]
    return g


P = ctypes.POINTER
gdiplus.GdiplusStartup.argtypes = [P(ctypes.c_ulong), P(GdiplusStartupInput), ctypes.c_void_p]
gdiplus.GdiplusShutdown.argtypes = [ctypes.c_ulong]
gdiplus.GdipCreateBitmapFromFile.argtypes = [wt.LPCWSTR, P(ctypes.c_void_p)]
gdiplus.GdipGetImageWidth.argtypes = [ctypes.c_void_p, P(ctypes.c_uint)]
gdiplus.GdipGetImageHeight.argtypes = [ctypes.c_void_p, P(ctypes.c_uint)]
gdiplus.GdipCreateBitmapFromScan0.argtypes = [
    ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_void_p, P(ctypes.c_void_p)]
gdiplus.GdipGetImageGraphicsContext.argtypes = [ctypes.c_void_p, P(ctypes.c_void_p)]
gdiplus.GdipSetInterpolationMode.argtypes = [ctypes.c_void_p, ctypes.c_int]
gdiplus.GdipSetPixelOffsetMode.argtypes = [ctypes.c_void_p, ctypes.c_int]
gdiplus.GdipSetCompositingQuality.argtypes = [ctypes.c_void_p, ctypes.c_int]
gdiplus.GdipCreatePath.argtypes = [ctypes.c_int, P(ctypes.c_void_p)]
gdiplus.GdipAddPathArc.argtypes = [
    ctypes.c_void_p, ctypes.c_float, ctypes.c_float, ctypes.c_float,
    ctypes.c_float, ctypes.c_float, ctypes.c_float]
gdiplus.GdipClosePathFigure.argtypes = [ctypes.c_void_p]
gdiplus.GdipSetClipPath.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int]
gdiplus.GdipDeletePath.argtypes = [ctypes.c_void_p]
gdiplus.GdipDrawImageRectI.argtypes = [
    ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int]
gdiplus.GdipSaveImageToFile.argtypes = [ctypes.c_void_p, wt.LPCWSTR, P(GUID), ctypes.c_void_p]
gdiplus.GdipDeleteGraphics.argtypes = [ctypes.c_void_p]
gdiplus.GdipDisposeImage.argtypes = [ctypes.c_void_p]

PNG_CLSID = guid("557CF406-1A04-11D3-9A73-0000F81EF32E")
PIXEL_FORMAT_32BPP_ARGB = 0x26200A
INTERP_HIGH_QUALITY_BICUBIC = 7
SIZES = [16, 24, 32, 48, 64, 128, 256]


def check(status, what):
    if status != 0:
        raise RuntimeError("%s failed, GDI+ status=%d" % (what, status))


def render(src_image, size, corner_ratio, out_png):
    dst = ctypes.c_void_p()
    check(gdiplus.GdipCreateBitmapFromScan0(size, size, 0, PIXEL_FORMAT_32BPP_ARGB, None,
                                            ctypes.byref(dst)), "CreateBitmapFromScan0")
    g = ctypes.c_void_p()
    check(gdiplus.GdipGetImageGraphicsContext(dst, ctypes.byref(g)), "GetImageGraphicsContext")
    gdiplus.GdipSetInterpolationMode(g, INTERP_HIGH_QUALITY_BICUBIC)
    gdiplus.GdipSetPixelOffsetMode(g, 2)
    gdiplus.GdipSetCompositingQuality(g, 2)

    if corner_ratio > 0:
        r = size * corner_ratio
        d = r * 2.0
        path = ctypes.c_void_p()
        check(gdiplus.GdipCreatePath(0, ctypes.byref(path)), "CreatePath")
        gdiplus.GdipAddPathArc(path, 0.0, 0.0, d, d, 180.0, 90.0)
        gdiplus.GdipAddPathArc(path, size - d, 0.0, d, d, 270.0, 90.0)
        gdiplus.GdipAddPathArc(path, size - d, size - d, d, d, 0.0, 90.0)
        gdiplus.GdipAddPathArc(path, 0.0, size - d, d, d, 90.0, 90.0)
        gdiplus.GdipClosePathFigure(path)
        gdiplus.GdipSetClipPath(g, path, 1)
        gdiplus.GdipDeletePath(path)

    check(gdiplus.GdipDrawImageRectI(g, src_image, 0, 0, size, size), "DrawImageRect")
    check(gdiplus.GdipSaveImageToFile(dst, out_png, ctypes.byref(PNG_CLSID), None), "SaveImageToFile")
    gdiplus.GdipDeleteGraphics(g)
    gdiplus.GdipDisposeImage(dst)


def build_ico(png_blobs, out_ico):
    count = len(png_blobs)
    header = struct.pack("<HHH", 0, 1, count)
    entries = b""
    offset = 6 + 16 * count
    for size, blob in png_blobs:
        dim = 0 if size >= 256 else size
        entries += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(blob), offset)
        offset += len(blob)
    with open(out_ico, "wb") as f:
        f.write(header + entries)
        for _, blob in png_blobs:
            f.write(blob)


def main():
    src_path = sys.argv[1]
    out_dir = sys.argv[2]
    token = ctypes.c_ulong()
    startup = GdiplusStartupInput(1, None, 0, 0)
    check(gdiplus.GdiplusStartup(ctypes.byref(token), ctypes.byref(startup), None), "GdiplusStartup")

    src = ctypes.c_void_p()
    check(gdiplus.GdipCreateBitmapFromFile(src_path, ctypes.byref(src)), "CreateBitmapFromFile")
    w, h = ctypes.c_uint(), ctypes.c_uint()
    gdiplus.GdipGetImageWidth(src, ctypes.byref(w))
    gdiplus.GdipGetImageHeight(src, ctypes.byref(h))
    print("source: %dx%d" % (w.value, h.value))

    tmp = os.path.join(out_dir, "_tmp_icons")
    os.makedirs(tmp, exist_ok=True)
    blobs = []
    for size in SIZES:
        corner = 0.0 if size <= 24 else 0.18
        png = os.path.join(tmp, "%d.png" % size)
        render(src, size, corner, png)
        with open(png, "rb") as f:
            blobs.append((size, f.read()))
        print("  rendered %d: %d bytes" % (size, len(blobs[-1][1])))

    ico_path = os.path.join(out_dir, "icon.ico")
    build_ico(blobs, ico_path)
    print("ico: %s (%d bytes, %d sizes)" % (ico_path, os.path.getsize(ico_path), len(blobs)))

    logo = os.path.join(out_dir, "icon.png")
    render(src, 256, 0.18, logo)
    print("png: %s (%d bytes)" % (logo, os.path.getsize(logo)))

    import shutil
    shutil.rmtree(tmp, ignore_errors=True)
    gdiplus.GdipDisposeImage(src)
    gdiplus.GdiplusShutdown(token)


if __name__ == "__main__":
    main()
