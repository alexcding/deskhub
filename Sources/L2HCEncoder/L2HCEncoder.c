// A C port of open-l2hc (https://github.com/JngVedere/open-l2hc-v2, src/lib.rs, commit 661d806), an
// independent L2HC 2.0 encoder in Rust; see THIRD-PARTY-NOTICES.md. The frame format is described in
// that project's docs/bitstream.md.
#include "L2HCEncoder.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

// Rounded as the original does, so its published checksums hold.
#pragma STDC FP_CONTRACT OFF

enum { N = L2HC_SAMPLES, M = N / 2, GROUPS = 8, HEADER = 21 + 2 * (32 * 5 + 6) };

/// The frequency groups' first bins (50 Hz each), and how much an error in each matters.
static const int kEdges[GROUPS + 1] = { 0, 6, 26, 62, 112, 176, 256, 352, N };
static const double kWeight[GROUPS] = { 0.75, 1.0, 1.4, 1.4, 0.8, 0.45, 0.2, 0.06 };

// MARK: - Transform

typedef struct { float re, im; } Complex;

static inline Complex mul(Complex a, Complex b) { return (Complex){ a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re }; }
static inline Complex add(Complex a, Complex b) { return (Complex){ a.re + b.re, a.im + b.im }; }
static inline Complex sub(Complex a, Complex b) { return (Complex){ a.re - b.re, a.im - b.im }; }
static inline Complex scale(Complex a, float s) { return (Complex){ a.re * s, a.im * s }; }
/// a × -i.
static inline Complex turn(Complex a) { return (Complex){ a.im, -a.re }; }

/// DCT-IV of 480 values scaled by 1/480, through a 240-point (16 × 3 × 5) FFT.
typedef struct {
    Complex pre[M], post[M];
    Complex tw240[16][15], tw15[2][5], tw16[8];
} DCT4;

static Complex phase(double angle, double gain) {
    return (Complex){ (float)(cos(angle) * gain), (float)(sin(angle) * gain) };
}
static Complex root(int j, int length) { return phase(-2 * M_PI * j / length, 1); }

static void dct_init(DCT4 *t) {
    for (int n = 0; n < M; n++) {
        t->pre[n] = phase(-M_PI * n / N, 1);
        t->post[n] = phase(-M_PI * (n + 0.25) / N, 1.0 / N);
    }
    for (int k = 0; k < 16; k++)
        for (int n = 0; n < 15; n++) t->tw240[k][n] = root(k * n, M);
    for (int c = 0; c < 2; c++)
        for (int b = 0; b < 5; b++) t->tw15[c][b] = root((c + 1) * b, 15);
    for (int j = 0; j < 8; j++) t->tw16[j] = root(j, 16);
}

static void fft5(const Complex x[5], Complex out[5]) {
    // Cosines and sines of 2π/5 and 4π/5.
    const float c1 = 0.309017f, c2 = -0.809017f, s1 = 0.95105654f, s2 = 0.58778524f;
    Complex p = add(x[1], x[4]), q = add(x[2], x[3]), u = sub(x[1], x[4]), v = sub(x[2], x[3]);
    Complex e1 = add(x[0], add(scale(p, c1), scale(q, c2))), e2 = add(x[0], add(scale(p, c2), scale(q, c1)));
    Complex o1 = turn(add(scale(u, s1), scale(v, s2))), o2 = turn(sub(scale(u, s2), scale(v, s1)));
    out[0] = add(x[0], add(p, q));
    out[1] = add(e1, o1);
    out[2] = add(e2, o2);
    out[3] = sub(e2, o2);
    out[4] = sub(e1, o1);
}

static void dct_transform(const DCT4 *t, const float x[N], float out[N]) {
    static const int kReversed[16] = { 0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15 };
    Complex rows[16][15];
    for (int n2 = 0; n2 < 15; n2++) {
        Complex col[16];
        for (int i = 0; i < 16; i++) {
            int n = 15 * kReversed[i] + n2;
            col[i] = mul((Complex){ x[2 * n], x[N - 1 - 2 * n] }, t->pre[n]);
        }
        for (int half = 1; half <= 8; half *= 2)
            for (int start = 0; start < 16; start += 2 * half)
                for (int j = 0; j < half; j++) {
                    Complex a = col[start + j], b = mul(col[start + j + half], t->tw16[j * (8 / half)]);
                    col[start + j] = add(a, b);
                    col[start + j + half] = sub(a, b);
                }
        for (int k = 0; k < 16; k++) rows[k][n2] = mul(col[k], t->tw240[k][n2]);
    }
    for (int k1 = 0; k1 < 16; k1++) {
        Complex y[3][5], z[5];
        for (int b = 0; b < 5; b++) {
            Complex x0 = rows[k1][b], x1 = rows[k1][b + 5], x2 = rows[k1][b + 10], sum = add(x1, x2);
            Complex even = sub(x0, scale(sum, 0.5f)), odd = turn(scale(sub(x1, x2), 0.8660254f));  // √3/2
            y[0][b] = add(x0, sum);
            y[1][b] = mul(add(even, odd), t->tw15[0][b]);
            y[2][b] = mul(sub(even, odd), t->tw15[1][b]);
        }
        for (int c = 0; c < 3; c++) {
            fft5(y[c], z);
            for (int d = 0; d < 5; d++) {
                int k = k1 + 16 * (c + 3 * d);
                Complex v = mul(z[d], t->post[k]);
                out[2 * k] = v.re;
                out[N - 1 - 2 * k] = -v.im;
            }
        }
    }
}

// MARK: - Encoder

typedef float Spectrum[2][N];

struct L2HCEncoder {
    float previous[2][N];
    float window[2 * N];
    DCT4 dct;
    /// Whether the last frame was coded as mid and side: 1 or 0, -1 before the first.
    int last_ms;
};

static double ramp(double x, double start, double length) {
    double s = sin(M_PI / 2 * fmin(fmax((x - start) / length, 0), 1));
    return s * s;
}

/// An asymmetric window whose overlapping halves add up exactly (Princen-Bradley).
static void window_init(float window[2 * N]) {
    double w[2 * N];
    for (int i = 0; i < 2 * N; i++) {
        double x = i + 0.5;
        w[i] = (0.5 * ramp(x, 144, 58) + 0.5 * ramp(x, 202, 72)) * (1 - 0.5 * ramp(x, 682, 84) - 0.5 * ramp(x, 702, 50));
    }
    double s[N];
    for (int i = 0; i < N; i++) s[i] = w[i] * w[2 * N - 1 - i] + w[N + i] * w[N - 1 - i];
    for (int i = 0; i < N; i++) {
        window[i] = (float)(w[i] / sqrt(s[i]));
        window[N + i] = (float)(w[N + i] / sqrt(s[i]));
    }
}

L2HCEncoder *l2hc_encoder_create(void) {
    L2HCEncoder *encoder = calloc(1, sizeof *encoder);
    if (!encoder) return NULL;
    window_init(encoder->window);
    dct_init(&encoder->dct);
    encoder->last_ms = -1;
    return encoder;
}

void l2hc_encoder_reset(L2HCEncoder *encoder) {
    memset(encoder->previous, 0, sizeof encoder->previous);
    encoder->last_ms = -1;
}

void l2hc_encoder_destroy(L2HCEncoder *encoder) { free(encoder); }

/// How a frame is coded: the step (2^gain), each group's bits per value (0 leaves it out) and the
/// rounded magnitudes.
typedef struct {
    const float (*spec)[N];
    bool ms;
    int gain;
    uint8_t depth[2][GROUPS];
    uint32_t mag[2][N];
} Plan;

static int groups_for_bytes(int bytes) { return bytes <= 400 ? 6 : bytes < 1200 ? 7 : 8; }

static int count_bits(const float (*spec)[N], int exponents[2][GROUPS], int groups, int gain) {
    int used = HEADER;
    float half = ldexpf(1, gain - 1);
    for (int ch = 0; ch < 2; ch++)
        for (int g = 0; g < groups; g++) {
            int d = exponents[ch][g] - gain;
            if (d < 3) continue;
            used += d * (kEdges[g + 1] - kEdges[g]);
            for (int k = kEdges[g]; k < kEdges[g + 1]; k++) used += fabsf(spec[ch][k]) >= half;
        }
    return used;
}

/// Fills in `p` for a gain; returns the bits it takes.
static int quantize(Plan *p, const float (*spec)[N], bool ms, int exponents[2][GROUPS], int groups, int gain) {
    memset(p, 0, sizeof *p);
    p->spec = spec;
    p->ms = ms;
    p->gain = gain;
    int used = HEADER;
    float step = ldexpf(1, -gain);
    for (int ch = 0; ch < 2; ch++)
        for (int g = 0; g < groups; g++) {
            int d = exponents[ch][g] - gain;
            if (d < 3) continue;
            p->depth[ch][g] = (uint8_t)d;
            used += d * (kEdges[g + 1] - kEdges[g]);
            uint32_t limit = (UINT32_C(1) << d) - 1;
            for (int k = kEdges[g]; k < kEdges[g + 1]; k++) {
                uint32_t q = (uint32_t)roundf(fabsf(spec[ch][k]) * step);
                p->mag[ch][k] = q < limit ? q : limit;
                used += p->mag[ch][k] != 0;
            }
        }
    return used;
}

typedef struct {
    double score;
    int group, ch, depth, bits;
} Candidate;

/// Sorts by score, then by the group's and channel's `tie` order (1 ascending, -1 descending).
static void sort_candidates(Candidate *list, int count, int order, int tie) {
    for (int i = 1; i < count; i++) {
        Candidate c = list[i];
        int j = i;
        for (; j > 0; j--) {
            Candidate o = list[j - 1];
            bool before = c.score != o.score ? (c.score < o.score) == (order > 0)
                : c.group != o.group ? (c.group < o.group) == (tie > 0) : (c.ch < o.ch) == (tie > 0);
            if (!before) break;
            list[j] = o;
        }
        list[j] = c;
    }
}

static inline double square(double x) { return x * x; }

/// Takes a bit per value from the groups where it hurts least, until the plan fits.
static int trim_groups(Plan *finer, const Plan *base, int groups, int used, int budget) {
    double step = ldexp(1, finer->gain);
    Candidate list[2 * GROUPS];
    int count = 0;
    for (int ch = 0; ch < 2; ch++)
        for (int g = 0; g < groups; g++) {
            int d = finer->depth[ch][g], less;
            if (d >= 4) less = d - 1;
            else if (d == 3 && base->depth[ch][g] == 0) less = 0;
            else continue;
            uint32_t limit = (UINT32_C(1) << less) - 1;
            double peak = 0, old_error = 0, new_error = 0;
            int saved = (d - less) * (kEdges[g + 1] - kEdges[g]);
            for (int k = kEdges[g]; k < kEdges[g + 1]; k++) {
                double x = fabsf(finer->spec[ch][k]);
                uint32_t q = finer->mag[ch][k], clipped = q < limit ? q : limit;
                peak = fmax(peak, x);
                saved += q != 0 && clipped == 0;
                old_error += square(x - q * step);
                new_error += square(x - clipped * step);
            }
            // Never clip a peak by more than 3%.
            if (less > 0 && peak * 0.97 > limit * step) continue;
            list[count++] = (Candidate){ kWeight[g] * (new_error - old_error) / saved, g, ch, less, saved };
        }
    sort_candidates(list, count, 1, -1);
    for (int i = 0; i < count && used > budget; i++) {
        Candidate c = list[i];
        uint32_t limit = (UINT32_C(1) << c.depth) - 1;
        finer->depth[c.ch][c.group] = (uint8_t)c.depth;
        for (int k = kEdges[c.group]; k < kEdges[c.group + 1]; k++)
            if (finer->mag[c.ch][k] > limit) finer->mag[c.ch][k] = limit;
        used -= c.bits;
    }
    return used;
}

/// Spends spare bits on quiet groups that were left out, the most useful first.
static void promote_groups(Plan *p, int exponents[2][GROUPS], int groups, int remaining) {
    double step = ldexp(1, p->gain);
    Candidate list[2 * GROUPS];
    int count = 0;
    for (int ch = 0; ch < 2; ch++)
        for (int g = 0; g < groups; g++) {
            int d = exponents[ch][g] - p->gain;
            if (p->depth[ch][g] != 0 || d < 0 || d > 2) continue;
            int cost = 3 * (kEdges[g + 1] - kEdges[g]);
            double benefit = 0;
            for (int k = kEdges[g]; k < kEdges[g + 1]; k++) {
                double x = fabsf(p->spec[ch][k]), q = fmin(round(x / step), 7);
                cost += q != 0;
                benefit += x * x - square(x - q * step);
            }
            if (benefit > 0 && cost <= remaining)
                list[count++] = (Candidate){ kWeight[g] * benefit / cost, g, ch, 3, cost };
        }
    sort_candidates(list, count, -1, 1);
    for (int i = 0; i < count; i++) {
        Candidate c = list[i];
        if (c.bits > remaining) continue;
        remaining -= c.bits;
        p->depth[c.ch][c.group] = 3;
        for (int k = kEdges[c.group]; k < kEdges[c.group + 1]; k++)
            p->mag[c.ch][k] = (uint32_t)fmin(round(fabsf(p->spec[c.ch][k]) / step), 7);
    }
}

static double plan_error(const Plan *p, int groups) {
    double step = ldexp(1, p->gain), error = 0;
    for (int g = 0; g < groups; g++) {
        double sum = 0;
        for (int ch = 0; ch < 2; ch++)
            for (int k = kEdges[g]; k < kEdges[g + 1]; k++) sum += square(fabsf(p->spec[ch][k]) - p->mag[ch][k] * step);
        error += sum * kWeight[g];
    }
    return error;
}

/// The best plan found that fits in `bytes`; false if none does.
static bool make_plan(Plan *best, const float (*spec)[N], bool ms, int bytes, int groups) {
    int exponents[2][GROUPS];
    for (int ch = 0; ch < 2; ch++)
        for (int g = 0; g < GROUPS; g++) {
            float peak = 0;
            for (int k = kEdges[g]; g < groups && k < kEdges[g + 1]; k++) peak = fmaxf(peak, fabsf(spec[ch][k]));
            int exponent = peak > 0 ? (int)floorf(log2f(peak)) + 1 : -8;
            exponents[ch][g] = exponent < -8 ? -8 : exponent > 23 ? 23 : exponent;
        }
    int budget = bytes * 8, low = -8, high = 23;
    while (low < high) {
        int gain = low + (high - low) / 2;
        if (count_bits(spec, exponents, groups, gain) <= budget) high = gain;
        else low = gain + 1;
    }
    int used = quantize(best, spec, ms, exponents, groups, low);
    if (used > budget) return false;
    if (best->gain <= 20) promote_groups(best, exponents, groups, budget - used);
    if (best->gain > -8) {
        Plan finer;
        used = quantize(&finer, spec, ms, exponents, groups, low - 1);
        if (used > budget) used = trim_groups(&finer, best, groups, used, budget);
        if (used <= budget) {
            if (finer.gain <= 20) promote_groups(&finer, exponents, groups, budget - used);
            if (plan_error(&finer, groups) < plan_error(best, groups)) *best = finer;
        }
    }
    return true;
}

/// A plan's error in the left and right channels, so both stereo modes compare fairly.
static double stereo_error(const Plan *p, const float (*lr)[N], int groups) {
    double step = ldexp(1, p->gain), error = 0;
    for (int g = 0; g < groups; g++) {
        double sum = 0;
        for (int k = kEdges[g]; k < kEdges[g + 1]; k++) {
            double a = copysign(p->mag[0][k] * step, p->spec[0][k]), b = copysign(p->mag[1][k] * step, p->spec[1][k]);
            sum += square((p->ms ? a + b : a) - lr[0][k]) + square((p->ms ? a - b : b) - lr[1][k]);
        }
        error += sum * kWeight[g];
    }
    return error;
}

// MARK: Writing

typedef struct {
    uint8_t *out;
    uint64_t bits;
    int count;
} Writer;

static void put(Writer *w, uint32_t value, int n) {
    if (n <= 0) return;
    w->bits = w->bits << n | (value & ((UINT64_C(1) << n) - 1));
    w->count += n;
    while (w->count >= 8) {
        w->count -= 8;
        *w->out++ = (uint8_t)(w->bits >> w->count);
    }
    w->bits &= (UINT64_C(1) << w->count) - 1;
}

/// The plan is known to fit.
static void write_plan(const Plan *p, uint8_t *out, int bytes) {
    memset(out, 0, (size_t)bytes);
    Writer w = { out, 0, 0 };
    put(&w, 0x2E, 7);
    put(&w, p->ms, 2);  // not low bitrate, then the stereo mode
    put(&w, (uint32_t)(p->gain + 8), 5);
    put(&w, 0, 3);      // no fractional gain
    put(&w, 4, 3);      // band table
    put(&w, 0, 1);      // absolute scale factors
    for (int ch = 0; ch < 2; ch++)
        for (int g = 0; g < GROUPS; g++)
            for (int i = 0; i < 4; i++) put(&w, p->depth[ch][g] ? (uint32_t)(p->gain + 8 + p->depth[ch][g]) : 0, 5);
    put(&w, 3, 6);      // tuple tables 0, 0, 3 for each channel
    put(&w, 3, 6);
    for (int ch = 0; ch < 2; ch++) {
        // The top three bits of every value, then the rest, then the signs.
        for (int high = 1; high >= 0; high--)
            for (int g = 0; g < GROUPS; g++) {
                int d = p->depth[ch][g];
                for (int k = kEdges[g]; d && k < kEdges[g + 1]; k++)
                    if (high) put(&w, p->mag[ch][k] >> (d - 3), 3);
                    else put(&w, p->mag[ch][k], d - 3);
            }
        for (int k = 0; k < N; k++)
            if (p->mag[ch][k]) put(&w, p->spec[ch][k] > 0, 1);
    }
    if (w.count) *w.out = (uint8_t)(w.bits << (8 - w.count));
}

bool l2hc_encoder_encode(L2HCEncoder *e, const float *pcm, int bytes, uint8_t *out) {
    if (bytes < L2HC_MIN_BYTES || bytes > L2HC_MAX_BYTES) return false;
    for (int i = 0; i < 2 * N; i++)
        if (!isfinite(pcm[i])) return false;
    float current[2][N];
    Spectrum lr, ms;
    for (int ch = 0; ch < 2; ch++) {
        float x[2 * N], folded[N];
        for (int i = 0; i < N; i++) {
            current[ch][i] = fminf(fmaxf(pcm[2 * i + ch], -1), 1) * 8388608;
            x[i] = e->previous[ch][i] * e->window[i];
            x[N + i] = current[ch][i] * e->window[N + i];
        }
        for (int i = 0; i < N / 2; i++) {
            folded[i] = -x[3 * N / 2 - 1 - i] - x[3 * N / 2 + i];
            folded[N / 2 + i] = x[i] - x[N - 1 - i];
        }
        dct_transform(&e->dct, folded, lr[ch]);
    }
    for (int k = 0; k < N; k++) {
        ms[0][k] = (lr[0][k] + lr[1][k]) * 0.5f;
        ms[1][k] = (lr[0][k] - lr[1][k]) * 0.5f;
    }
    int groups = groups_for_bytes(bytes);
    Plan independent, joint;
    if (!make_plan(&independent, lr, false, bytes, groups) || !make_plan(&joint, ms, true, bytes, groups)) return false;
    double lr_error = stereo_error(&independent, lr, groups), ms_error = stereo_error(&joint, lr, groups);
    // Switch modes only for a clear gain.
    bool use_ms = e->last_ms < 0 ? ms_error < lr_error
        : e->last_ms ? lr_error > 0 && lr_error >= 0.95 * ms_error : ms_error < 0.95 * lr_error;
    write_plan(use_ms ? &joint : &independent, out, bytes);
    e->last_ms = use_ms;
    memcpy(e->previous, current, sizeof current);
    return true;
}
