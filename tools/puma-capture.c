/* Capture the Puma main display framebuffer to a PPM (test helper). */
#include <stdio.h>
#include <ApplicationServices/ApplicationServices.h>

int main(int argc, char **argv)
{
    CGDirectDisplayID displays[8];
    CGDisplayCount count = 0;
    CGDirectDisplayID d;
    size_t w, h, bpr, bpp, x, y;
    unsigned char *base, *p;
    FILE *f;
    unsigned char rgb[3];
    CGError err = CGGetActiveDisplayList(8, displays, &count);
    if (err != kCGErrorSuccess || count == 0) {
        fprintf(stderr, "no displays (err=%d count=%d)\n", (int)err, (int)count);
        return 1;
    }
    d = displays[0];
    w = CGDisplayPixelsWide(d);
    h = CGDisplayPixelsHigh(d);
    bpr = CGDisplayBytesPerRow(d);
    bpp = CGDisplayBitsPerPixel(d);
    base = (unsigned char *)CGDisplayBaseAddress(d);
    fprintf(stderr, "display %ux%u bpr=%u bpp=%u\n", (unsigned)w, (unsigned)h,
            (unsigned)bpr, (unsigned)bpp);
    if (!base || bpp != 32) return 1;
    f = fopen(argc > 1 ? argv[1] : "/tmp/puma-screen.ppm", "wb");
    if (!f) { perror("fopen"); return 1; }
    fprintf(f, "P6\n%u %u\n255\n", (unsigned)w, (unsigned)h);
    for (y = 0; y < h; y++) {
        p = base + y * bpr;
        for (x = 0; x < w; x++, p += 4) {
            rgb[0] = p[1];
            rgb[1] = p[2];
            rgb[2] = p[3];
            fwrite(rgb, 1, 3, f);
        }
    }
    fclose(f);
    return 0;
}
