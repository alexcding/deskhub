// An L2HC 2.0 encoder. The transform and writing began as a C port of open-l2hc
// (https://github.com/JngVedere/open-l2hc-v2, src/lib.rs, commit 661d806); see THIRD-PARTY-NOTICES.md.
// Unlike it, this gives each of the format's 32 bands its own depth, codes quiet ones with one bit per
// value, and uses fractional gains: about 6 dB less noise at the same bitrate. The format is described
// in open-l2hc's docs/bitstream.md and, for those, in docs/BITSTREAM_FORMAT.md of
// https://github.com/darakcheeff/L2HC-native-linux.
#include "L2HCEncoder.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

// The same bytes whatever the compiler makes of it.
#pragma STDC FP_CONTRACT OFF

enum { N = L2HC_SAMPLES, M = N / 2, BANDS = 32, SILENT = 194, HEADER = 21 + 2 * (BANDS * 5 + 6) };

/// The bands' first bins (50 Hz each): the format's band table 4.
static const int kEdges[BANDS + 1] = {
    0, 1, 2, 4, 6, 10, 14, 18, 26, 34, 42, 50, 62, 74, 86, 98, 112,
    128, 144, 160, 176, 196, 216, 236, 256, 280, 304, 328, 352, 384, 416, 448, N,
};
/// How much an error matters, for every four bands.
static const double kWeight[BANDS / 4] = { 0.75, 1.0, 1.4, 1.4, 0.8, 0.45, 0.2, 0.06 };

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

struct L2HCEncoder {
    /// The last block.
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


/// A spectrum and what its bands cost, worked out as it's needed.
typedef struct {
    const float (*spec)[N];
    /// Each band's peak is below 2^exponent.
    int exponent[2][BANDS];
    /// For steps 2^-8...2^23: values that aren't 0 (-1 until known) and the squared error. The last index
    /// is 1 for bands with one bit per value.
    int16_t count[2][BANDS][32][2];
    double error[2][BANDS][32][2];
    double energy[2][BANDS];
} Bands;

/// How a frame is coded.
typedef struct {
    int gain, frac;
    /// For each band: its scale factor as written, bits per value (0 leaves it out) and step (2^step).
    int8_t factor[2][BANDS], depth[2][BANDS], step[2][BANDS];
    int bits;
    double error;
} Plan;

static inline int width(int b) { return kEdges[b + 1] - kEdges[b]; }

/// The rounded value, of up to 31 bits. Lone ones are rounded up a little later: it saves more than it costs.
static inline uint32_t magnitude(float x, int depth, float scale) {
    uint32_t q = (uint32_t)(fabsf(x) * scale + (depth == 1 ? 0.375f : 0.5f)), limit = (UINT32_C(1) << depth) - 1;
    return q < limit ? q : limit;
}

static void bands_init(Bands *b, const float (*spec)[N]) {
    b->spec = spec;
    memset(b->count, -1, sizeof b->count);
    for (int ch = 0; ch < 2; ch++)
        for (int i = 0; i < BANDS; i++) {
            float peak = 0;
            double energy = 0;
            for (int k = kEdges[i]; k < kEdges[i + 1]; k++) {
                peak = fmaxf(peak, fabsf(spec[ch][k]));
                energy += (double)spec[ch][k] * spec[ch][k];
            }
            int exponent = -8;
            if (peak > 0) frexpf(peak, &exponent);
            b->exponent[ch][i] = exponent < -8 ? -8 : exponent > 23 ? 23 : exponent;
            b->energy[ch][i] = energy;
        }
}

static void measure(Bands *b, int ch, int i, int step, int depth) {
    int one = depth == 1;
    if (b->count[ch][i][step + 8][one] >= 0) return;
    float scale = ldexpf(1, -step), size = ldexpf(1, step);
    int count = 0;
    double error = 0;
    for (int k = kEdges[i]; k < kEdges[i + 1]; k++) {
        float x = b->spec[ch][k];
        uint32_t q = magnitude(x, depth, scale);
        count += q != 0;
        double e = fabsf(x) - (double)q * size;
        error += e * e;
    }
    b->count[ch][i][step + 8][one] = (int16_t)count;
    b->error[ch][i][step + 8][one] = error;
}

/// Plans a frame with a step of 2^gain, one coarser for the highest `frac` eighths of what's coded.
static bool layout(Plan *p, Bands *b, int cutoff, int gain, int frac) {
    p->gain = gain;
    p->frac = frac;
    p->bits = HEADER;
    p->error = 0;
    for (int ch = 0; ch < 2; ch++) {
        int active = 0;
        for (int i = 0; i < BANDS; i++) {
            int factor = i < cutoff ? b->exponent[ch][i] : -8, depth = factor - gain;
            p->depth[ch][i] = (int8_t)(depth > 0 ? depth : 0);
            p->factor[ch][i] = (int8_t)(depth > 0 ? factor : -8);
            p->step[ch][i] = (int8_t)gain;
            if (depth > 0) active += width(i);
        }
        int coarser = active * frac >> 3;
        for (int i = BANDS - 1; i >= 0 && coarser > 0; i--)
            if (p->depth[ch][i] > 0) {
                p->depth[ch][i]--;
                p->step[ch][i]++;
                coarser -= width(i);
            }
        for (int i = 0; i < BANDS; i++) {
            // Two bits per value come only in Huffman codes. Three don't have to.
            if (p->depth[ch][i] == 2) {
                if (p->factor[ch][i] == 23) return false;
                p->factor[ch][i]++;
                p->depth[ch][i]++;
            }
            int depth = p->depth[ch][i];
            double error = b->energy[ch][i];
            if (depth > 0) {
                measure(b, ch, i, p->step[ch][i], depth);
                p->bits += width(i) * depth + b->count[ch][i][p->step[ch][i] + 8][depth == 1];
                error = b->error[ch][i][p->step[ch][i] + 8][depth == 1];
            }
            p->error += error * kWeight[i / 4];
        }
    }
    return true;
}

/// The plan with the least error that fits; false if none does.
static bool make_plan(Plan *best, Bands *b, int budget, int cutoff) {
    bool found = false;
    int gain = 23;
    for (int frac = 0; frac < 8; frac++) {
        Plan p, fit;
        bool fits = false;
        // A coarser step for more of the bands never needs a higher gain.
        for (int g = gain; g >= -8; g--) {
            if (!layout(&p, b, cutoff, g, frac)) continue;
            if (p.bits > budget) break;
            fit = p;
            fits = true;
            gain = g;
        }
        if (fits && (!found || fit.error < best->error)) {
            *best = fit;
            found = true;
        }
    }
    return found;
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
static void write_plan(const Plan *p, const float (*spec)[N], bool ms, uint8_t *out, int bytes) {
    memset(out, 0, (size_t)bytes);
    Writer w = { out, 0, 0 };
    put(&w, 0x2E, 7);
    put(&w, ms, 2);  // not low bitrate, then the stereo mode
    put(&w, (uint32_t)(p->gain + 8), 5);
    put(&w, (uint32_t)p->frac, 3);
    put(&w, 4, 3);   // band table
    put(&w, 0, 1);   // absolute scale factors
    for (int ch = 0; ch < 2; ch++)
        for (int i = 0; i < BANDS; i++) put(&w, (uint32_t)(p->factor[ch][i] + 8), 5);
    put(&w, 3, 6);   // code tables 0, 0, 3 for each channel: the ones that change nothing
    put(&w, 3, 6);
    for (int ch = 0; ch < 2; ch++) {
        uint32_t mag[N] = { 0 };
        for (int i = 0; i < BANDS; i++) {
            float scale = ldexpf(1, -p->step[ch][i]);
            for (int k = kEdges[i]; p->depth[ch][i] && k < kEdges[i + 1]; k++) mag[k] = magnitude(spec[ch][k], p->depth[ch][i], scale);
        }
        // Every value's top three bits, then the rest, then the bands with one bit, then the signs.
        for (int pass = 0; pass < 3; pass++)
            for (int i = 0; i < BANDS; i++) {
                int d = p->depth[ch][i];
                if (pass == 2 ? d != 1 : d < 3) continue;
                for (int k = kEdges[i]; k < kEdges[i + 1]; k++)
                    if (pass == 0) put(&w, mag[k] >> (d - 3), 3);
                    else put(&w, mag[k], pass == 1 ? d - 3 : 1);
            }
        for (int k = 0; k < N; k++)
            if (mag[k]) put(&w, spec[ch][k] > 0, 1);
    }
    if (w.count) *w.out = (uint8_t)(w.bits << (8 - w.count));
}

/// How many bands to code: up to 17.6 kHz at 320 kbps and less, else all.
static int cutoff_for(int bytes) { return bytes <= 400 ? 28 : BANDS; }

bool l2hc_encoder_encode(L2HCEncoder *e, const float *pcm, int bytes, uint8_t *out) {
    if (bytes < L2HC_MIN_BYTES || bytes > L2HC_MAX_BYTES) return false;
    for (int i = 0; i < 2 * N; i++)
        if (!isfinite(pcm[i])) return false;
    float current[2][N], lr[2][N], ms[2][N];
    for (int ch = 0; ch < 2; ch++) {
        float x[2 * N], folded[N];
        for (int i = 0; i < N; i++) {
            current[ch][i] = fminf(fmaxf(pcm[2 * i + ch], -1), 1) * 8388608;
        }
        // The window's last SILENT values are 0: what they would wait for (4 ms) needn't be there yet.
        for (int i = 0; i < 2 * N; i++) {
            int at = i - (N - SILENT);
            x[i] = at >= N || at < -N ? 0 : (at < 0 ? e->previous[ch][at + N] : current[ch][at]) * e->window[i];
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
    Bands sides, sums;
    bands_init(&sides, lr);
    bands_init(&sums, ms);
    Plan independent, joint;
    int cutoff = cutoff_for(bytes);
    if (!make_plan(&independent, &sides, bytes * 8, cutoff) || !make_plan(&joint, &sums, bytes * 8, cutoff)) return false;
    // An error in mid or side is in both left and right.
    double lr_error = independent.error, ms_error = 2 * joint.error;
    // Switch modes only for a clear gain.
    bool use_ms = e->last_ms < 0 ? ms_error < lr_error
        : e->last_ms ? lr_error > 0 && lr_error >= 0.95 * ms_error : ms_error < 0.95 * lr_error;
    const Plan *p = use_ms ? &joint : &independent;
    write_plan(p, use_ms ? ms : lr, use_ms, out, bytes);
    e->last_ms = use_ms;
    memcpy(e->previous, current, sizeof current);
    return true;
}
