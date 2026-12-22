// L2HC 2.0 audio encoder for 48 kHz stereo in 10 ms frames.
#ifndef L2HC_ENCODER_H
#define L2HC_ENCODER_H

#include <stdbool.h>
#include <stdint.h>

enum {
    /// Samples per channel in a frame.
    L2HC_SAMPLES = 480,
    L2HC_MIN_BYTES = 120,
    L2HC_MAX_BYTES = 1200,
};

typedef struct L2HCEncoder L2HCEncoder;

/// NULL if there is no memory for it.
L2HCEncoder *l2hc_encoder_create(void);
/// Encodes one frame of 480 interleaved stereo samples (-1...1) into exactly `bytes` bytes of `out`:
/// 400 for 320 kbps, 800 for 640, 1200 for 960. False, with the encoder unchanged, if `bytes`
/// is out of range or a sample isn't a number.
bool l2hc_encoder_encode(L2HCEncoder *encoder, const float *pcm, int bytes, uint8_t *out);
/// Forgets the sound so far. Each frame overlaps the one before, so call this between streams.
void l2hc_encoder_reset(L2HCEncoder *encoder);
void l2hc_encoder_destroy(L2HCEncoder *encoder);

#endif
