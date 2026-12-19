FreeType 2.6.5 on Mac OS X 10.1 Puma / GCC 2.95
================================================

Problem
-------
GCC 2.95 does not implement `__typeof__` well enough for the
`FT_TYPEOF`-based padding macros used by FreeType. The first failure is:

    src/base/fttrigon.c:286: called object is not a function

`FT_TYPEOF` is defined in `builds/unix/ftconfig.h` (the generated config
header used by the unix build) as:

    #if ( __GNUC__ >= 2 ... )
    #define FT_TYPEOF( type )  (__typeof__ (type))
    #else
    #define FT_TYPEOF( type )  /* empty */
    #endif

The same block exists in `include/freetype/config/ftconfig.h`, but the
unix build includes `builds/unix/ftconfig.h` (the Makefile passes
`-DFT_CONFIG_CONFIG_H="<ftconfig.h>"` and `-I./builds/unix`), so that is
the one that matters.

Fix
---
Treat GCC 2.95 like a compiler without `__typeof__` support by requiring
GCC 3 or newer:

    #if ( __GNUC__ >= 3 ... )

Applied to:
  - builds/unix/ftconfig.h          (required)
  - include/freetype/config/ftconfig.h (for consistency; not used by the
                                       unix build)

Patch (apply with `patch -p1` from the FreeType source root):

```diff
--- a/builds/unix/ftconfig.h
+++ b/builds/unix/ftconfig.h
@@
-#if ( __GNUC__ >= 2                         || \
+#if ( __GNUC__ >= 3                         || \
       defined( __IBM__TYPEOF__ )            || \
       ( __SUNPRO_C >= 0x5110 && !__STDC__ ) )
 #define FT_TYPEOF( type )  (__typeof__ (type))
```

Equivalent command:

    sed -i '' 's/#if ( __GNUC__ >= 2 /#if ( __GNUC__ >= 3 /' \
      builds/unix/ftconfig.h include/freetype/config/ftconfig.h

Result
------
With this change FreeType 2.6.5 builds and installs with stock GCC 2.95
on Puma.
