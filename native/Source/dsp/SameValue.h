#pragma once

#include <cstring>

namespace voxatl {

/* These caches answer one question: "did the caller hand us the same numbers
   again?" Comparing bitwise is the honest test — a tolerance could swallow a
   real parameter change, and an exact == on floats is what the compiler flags
   because it usually means the author wanted a tolerance. Here neither is the
   case, so the comparison is done on the representation instead.
   -0.0 and 0.0 read as different, which only costs one unnecessary coefficient
   recalculation; NaN never reaches these paths. */
inline bool sameValue(double a, double b) { return std::memcmp(&a, &b, sizeof a) == 0; }
inline bool sameValue(float a, float b) { return std::memcmp(&a, &b, sizeof a) == 0; }

} // namespace voxatl
