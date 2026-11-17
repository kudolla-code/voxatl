/* Radix-2 complex FFT, in-place, tables built once — the worklet's FFT class.
   The pitch detector uses it for autocorrelation, the formant stage for its
   STFT. */
#pragma once

#include "Biquad.h"

#include <vector>

namespace voxatl {

class FFT {
public:
    explicit FFT(int size) : n(size), bits(0) {
        while ((1 << bits) < n) ++bits;
        rev.resize((size_t) n);
        for (int i = 0; i < n; ++i) {
            int x = i, r = 0;
            for (int b = 0; b < bits; ++b) { r = (r << 1) | (x & 1); x >>= 1; }
            rev[(size_t) i] = r;
        }
        cosT.resize((size_t) (n / 2));
        sinT.resize((size_t) (n / 2));
        for (int i = 0; i < n / 2; ++i) {
            cosT[(size_t) i] = float(std::cos((-kTwoPi * i) / n));
            sinT[(size_t) i] = float(std::sin((-kTwoPi * i) / n));
        }
    }

    void transform(float* re, float* im, bool inverse) const {
        for (int i = 0; i < n; ++i) {
            const int j = rev[(size_t) i];
            if (j > i) {
                float t = re[i]; re[i] = re[j]; re[j] = t;
                t = im[i]; im[i] = im[j]; im[j] = t;
            }
        }
        for (int len = 2; len <= n; len <<= 1) {
            const int half = len >> 1;
            const int step = n / len;
            for (int i = 0; i < n; i += len) {
                for (int k = 0; k < half; ++k) {
                    const int ang = k * step;
                    const float c = cosT[(size_t) ang];
                    const float s = inverse ? -sinT[(size_t) ang] : sinT[(size_t) ang];
                    const int a = i + k, b = a + half;
                    const float tr = re[b] * c - im[b] * s;
                    const float ti = re[b] * s + im[b] * c;
                    re[b] = re[a] - tr; im[b] = im[a] - ti;
                    re[a] += tr; im[a] += ti;
                }
            }
        }
        if (inverse) {
            const float s = 1.0f / float(n);
            for (int i = 0; i < n; ++i) { re[i] *= s; im[i] *= s; }
        }
    }
    int size() const { return n; }

private:
    int n {0};
    int bits {0};
    std::vector<int> rev;
    std::vector<float> cosT, sinT;
};

} // namespace voxatl
