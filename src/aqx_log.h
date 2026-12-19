/*
 * aqx_log.h -- extract TeX errors and line numbers from engine transcripts.
 */
#ifndef AQX_LOG_H
#define AQX_LOG_H

#include <stddef.h>

typedef struct
{
  int line;          /* 1-based source line, 0 if unknown */
  char *file;        /* source file guess or NULL for the root document */
  char *message;     /* error text without leading "! " */
} aqx_tex_error;

typedef struct
{
  aqx_tex_error *items;
  int count;
  int cap;
} aqx_error_list;

void aqx_error_list_init(aqx_error_list *list);
void aqx_error_list_free(aqx_error_list *list);

/* Parse `log` for lines beginning with "! " and the following "l.<num>" line.
   Returns 0 on success. */
int aqx_parse_tex_log(const char *log, size_t len, aqx_error_list *list);

#endif /* AQX_LOG_H */
