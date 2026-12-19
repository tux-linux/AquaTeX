/*
 * cgpdf-render.c — headless Puma test: render page 1 of a PDF with
 * Quartz's CGContextDrawPDFDocument (available since Mac OS X 10.0)
 * into a CGBitmapContext and write a PPM.
 *
 * Build on Puma with the stock Apple GCC 2.95 (C89):
 *   /usr/bin/cc -O2 -Wall -o cgpdf-render cgpdf-render.c \
 *       -framework ApplicationServices -framework CoreFoundation
 *
 * Usage: cgpdf-render input.pdf output.ppm [page] [zoom]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ApplicationServices/ApplicationServices.h>

int main(int argc, char **argv)
{
  int page;
  float zoom;
  CFURLRef url;
  CGPDFDocumentRef doc;
  int pages;
  CGRect box;
  int w, h, i, n;
  CGColorSpaceRef cs;
  CGContextRef ctx;
  unsigned char *data;
  FILE *out;
  unsigned char rgb[3];

  if (argc < 3) {
    fprintf(stderr, "usage: %s input.pdf output.ppm [page] [zoom]\n", argv[0]);
    return 2;
  }

  page = argc > 3 ? atoi(argv[3]) : 1;
  zoom = argc > 4 ? (float)atof(argv[4]) : 1.5f;

  url = CFURLCreateFromFileSystemRepresentation(
      NULL, (const UInt8 *)argv[1], strlen(argv[1]), 0);
  if (!url) { fprintf(stderr, "bad path\n"); return 1; }

  doc = CGPDFDocumentCreateWithURL(url);
  CFRelease(url);
  if (!doc) { fprintf(stderr, "cannot open pdf\n"); return 1; }

  pages = CGPDFDocumentGetNumberOfPages(doc);
  box = CGPDFDocumentGetMediaBox(doc, page);
  fprintf(stderr, "pages=%d page=%d box=(%.1f,%.1f %.1fx%.1f) rot=%d\n",
          pages, page, box.origin.x, box.origin.y, box.size.width,
          box.size.height, CGPDFDocumentGetRotationAngle(doc, page));

  w = (int)(box.size.width * zoom + 0.5f);
  h = (int)(box.size.height * zoom + 0.5f);
  if (w <= 0 || h <= 0) { fprintf(stderr, "bad size\n"); return 1; }

  cs = CGColorSpaceCreateDeviceRGB();
  data = (unsigned char *)malloc((size_t)w * h * 4);
  if (!data) { fprintf(stderr, "out of memory\n"); return 1; }
  ctx = CGBitmapContextCreate(data, w, h, 8, w * 4, cs,
                              kCGImageAlphaNoneSkipLast);
  if (!ctx) { fprintf(stderr, "no bitmap context\n"); return 1; }

  CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
  CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
  CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
  CGContextDrawPDFDocument(ctx, CGRectMake(0, 0, w, h), doc, page);

  out = fopen(argv[2], "wb");
  if (!out) { perror("fopen"); return 1; }
  fprintf(out, "P6\n%d %d\n255\n", w, h);
  n = w * h;
  for (i = 0; i < n; i++) {
    rgb[0] = data[i * 4 + 0];
    rgb[1] = data[i * 4 + 1];
    rgb[2] = data[i * 4 + 2];
    fwrite(rgb, 1, 3, out);
  }
  fclose(out);
  fprintf(stderr, "wrote %s %dx%d\n", argv[2], w, h);

  CGContextRelease(ctx);
  free(data);
  CGColorSpaceRelease(cs);
  CGPDFDocumentRelease(doc);
  return 0;
}
