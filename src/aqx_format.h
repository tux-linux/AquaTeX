/*
 * aqx_format.h -- native LaTeX formatting fallback for Puma.
 *
 * When `latexindent` is not installed, AquaTeX uses this small deterministic
 * formatter.  It normalizes indentation from \begin{...}/\end{...} nesting,
 * trims trailing whitespace, and leaves verbatim-like environments alone.
 */
#ifndef AQX_FORMAT_H
#define AQX_FORMAT_H

#include <stddef.h>

/* Returns 0 on success (caller frees *output with free), -1 on error. */
int aqx_format_latex(const char *input, size_t input_len, int indent_width,
                     char **output, size_t *output_len);

#endif /* AQX_FORMAT_H */
