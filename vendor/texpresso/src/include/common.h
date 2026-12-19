#ifndef COMMON_H
#define COMMON_H

#include <stdlib.h>
#include <stdio.h>

/**
 * @brief Logging helper functions for debugging and error handling.
 */

// Is logging enabled
extern int logging;

/**
 * @brief Prints a backtrace to stderr.
 *
 * This function captures the current call stack and prints it to the standard error output.
 * It uses the `backtrace` and `backtrace_symbols` functions to retrieve and format the stack trace.
 */
void print_backtrace(void);

/**
 * @brief Aborts the program and prints a backtrace.
 */
#define do_abort() \
    do { print_backtrace(); abort(); } while(0)

/* C89: GCC 2.95 has no variadic macros; these are functions instead. */
void do_abortf_(const char *fmt, ...);
#define do_abortf do_abortf_

/**
 * @brief Stringification macro.
 *
 * STR(x) expands macros in x and turn the result into a string
 */
#define STR(x) STR_(x)
#define STR_(x) #x

/**
 * @brief Logs entry to a (long-running) function
 *
 * @param kind  Boolean value that determines whether the log should be printed.
 * @param fmt   Format string for the function arguments.
 * @param ...   Arguments to be logged.
 */
/* C89: variadic macros are unavailable on GCC 2.95.  The function name
 * (__func__) is not reproduced by these function versions. */
void log_proc(int kind, const char *fmt, ...);

/**
 * @brief Logs entry to a leaf function
 *
 * @param kind  Boolean value that determines whether the log should be printed.
 * @param fmt   Format string for the function arguments.
 * @param ...   Arguments to be logged.
 */
void log_func(int kind, const char *fmt, ...);

/**
 * @brief Logs function result with a format string.
 *
 * @param kind  Boolean value that determines whether the log should be printed.
 * @param fmt   Format string for the result.
 * @param ...   Result to be logged.
 */
void log_result(int kind, const char *fmt, ...);

#endif // COMMON_H
