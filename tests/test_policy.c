/* Regression tests for scheduling/debounce policy. */
#include <stdio.h>
#include "aqx_policy.h"

static int failures = 0;

static void check(int ok, const char *what)
{
    if (ok)
        printf("ok %s\n", what);
    else
    {
        printf("FAIL %s\n", what);
        failures++;
    }
}

int main(void)
{
    float d;

    d = aqx_effective_compile_delay(0, 0.05f, 0.35f, 0.2f, 0.0f);
    check(d > 0.049f && d < 0.051f, "fast doc isolated edit uses idle delay");

    d = aqx_effective_compile_delay(1, 0.05f, 0.35f, 0.2f, 0.1f);
    check(d > 0.349f && d < 0.351f, "fast doc typing burst uses typing delay");

    d = aqx_effective_compile_delay(0, 0.05f, 0.35f, 1.3f, 0.0f);
    check(d > 0.349f && d < 0.351f,
          "slow doc isolated edit uses typing delay");

    d = aqx_effective_compile_delay(0, 0.05f, 0.6f, 25.0f, 0.0f);
    check(d > 0.599f && d < 0.601f,
          "slow doc keeps larger custom typing delay");

    d = aqx_effective_compile_delay(0, 0.5f, 0.2f, 2.0f, 0.0f);
    check(d > 0.499f && d < 0.501f,
          "slow doc does not override larger idle delay");

    d = aqx_effective_compile_delay(0, 0.05f, 0.35f, 0.9f, 0.0f);
    check(d > 0.049f && d < 0.051f,
          "slow threshold excludes exactly 0.9s compile");

    d = aqx_effective_compile_delay(0, 0.05f, 0.35f, 0.91f, 0.0f);
    check(d > 0.349f && d < 0.351f,
          "slow threshold applies above 0.9s compile");

    d = aqx_effective_compile_delay(1, 0.05f, 0.35f, 0.2f, 0.5f);
    check(d > 0.749f && d < 0.751f,
          "slow key cadence scales typing delay to 1.5x gap");

    d = aqx_effective_compile_delay(1, 0.05f, 0.35f, 0.2f, 0.9f);
    check(d > 0.999f && d < 1.001f,
          "typing delay is capped at 1.0s");

    d = aqx_typing_delay_for_gap(0.35f, 0.1f);
    check(d > 0.349f && d < 0.351f,
          "fast typing keeps base typing delay");

    d = aqx_effective_compile_delay(1, 0.0f, 0.0f, 2.0f, 0.5f);
    check(d == 0.0f,
          "zero delays stay immediate despite key cadence and slow compile");

    d = aqx_effective_compile_delay(0, 0.0f, 0.0f, 2.0f, 0.0f);
    check(d == 0.0f,
          "zero idle and typing delays are immediate even after slow compile");

    d = aqx_typing_delay_for_gap(0.0f, 0.5f);
    check(d == 0.0f, "zero typing delay disables gap scaling");

    d = aqx_effective_compile_delay(0, 0.05f, 0.0f, 2.0f, 0.0f);
    check(d > 0.049f && d < 0.051f,
          "zero typing delay keeps configured idle delay for isolated edits");

    check(aqx_engine_child_nice_value() == 15,
          "engine child nice value is background priority");

    d = aqx_preserved_fit_pan_y(-100.0f, 100.0f, 200.0f);
    check(d < -199.9f && d > -200.1f,
          "fit crop reflow keeps top-aligned scroll at top");

    d = aqx_preserved_fit_pan_y(0.0f, 100.0f, 200.0f);
    check(d > -0.1f && d < 0.1f,
          "fit crop reflow keeps centered scroll centered");

    d = aqx_preserved_fit_pan_y(100.0f, 100.0f, 200.0f);
    check(d > 199.9f && d < 200.1f,
          "fit crop reflow keeps bottom-aligned scroll at bottom");

    d = aqx_preserved_fit_pan_y(-100.0f, 100.0f, 100.0f);
    check(d < -99.9f && d > -100.1f,
          "fit crop pan is unchanged when geometry is unchanged");

    d = aqx_preserved_fit_pan_y(0.0f, 0.0f, 250.0f);
    check(d < -249.9f && d > -250.1f,
          "first tall fit crop result defaults to top-aligned");

    d = aqx_preserved_fit_pan_y(-100.0f, 100.0f, 0.0f);
    check(d > -0.01f && d < 0.01f,
          "fit crop pan recenters when page fits viewport");

    if (failures)
    {
        printf("%d policy test(s) failed\n", failures);
        return 1;
    }
    printf("all policy tests passed\n");
    return 0;
}
