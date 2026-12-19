/*
 * Minimal PDF declarations for dvi_special.c.  Page embedding is stubbed
 * (returns NULL) until a native PDF importer is added.
 */
#ifndef AQX_MUPDF_PDF_H
#define AQX_MUPDF_PDF_H

#include <mupdf/fitz.h>
#include <mupdf/fitz/context.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct pdf_document pdf_document;
typedef struct pdf_obj pdf_obj;
typedef struct pdf_page
{
  pdf_obj *obj;
} pdf_page;

#define PDF_NAME(x) 0

pdf_document *pdf_open_document_with_stream(fz_context *ctx, fz_stream *stm);
void pdf_drop_document(fz_context *ctx, pdf_document *doc);
pdf_page *pdf_load_page(fz_context *ctx, pdf_document *doc, int number);
void pdf_run_page(fz_context *ctx, pdf_page *page, fz_device *dev,
                  fz_matrix ctm, void *cookie);
pdf_obj *pdf_dict_get_inheritable(fz_context *ctx, pdf_obj *obj, int key);
fz_rect pdf_to_rect(fz_context *ctx, pdf_obj *obj);

#ifdef __cplusplus
}
#endif

#endif
