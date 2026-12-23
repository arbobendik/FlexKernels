// What the test programs share: the generated kernels, vectors, and a row's line of output
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include "pathtracer.cpp"

using V = Vector<float, 3>;
static const V ZERO(0, 0, 0), ONE(1, 1, 1);
static float dotv(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V scaled(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
static V crossv(V a, V b) { return V(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x); }
// Marked where it failed, as which it is returned
__attribute__((format(printf, 2, 3))) static bool failedIf(bool failed, const char* format, ...) {
    va_list values;
    va_start(values, format);
    vprintf(format, values);
    va_end(values);
    puts(failed ? "  FAILED" : "");
    return failed;
}
