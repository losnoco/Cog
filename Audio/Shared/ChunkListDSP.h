//
//  ChunkListDSP.h
//  CogAudio Framework
//
//  The pure-C sample conversion and DSD-to-PCM FIR helpers ChunkList's
//  Swift orchestration calls. Kept in C for the pointer-tight inner loops.
//

#ifndef ChunkListDSP_h
#define ChunkListDSP_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// DSD-to-PCM decimation filter (Sebastian Gesemann's dsd2pcm).
void *dsd2pcm_alloc(void);
void *dsd2pcm_dup(void *state);
void dsd2pcm_free(void *state);
void dsd2pcm_reset(void *state);
int dsd2pcm_latency(void *state);

void convert_dsd_to_f32(float *output, const uint8_t *input, size_t count, size_t channels, bool reverseBits, void **dsd2pcm);
size_t convert_dsd_to_dop_f32(float *output, const uint8_t *input, size_t inputFrames, size_t channels, bool reverseBits, uint8_t *pendingFrame, bool *hasPendingFrame, uint8_t *nextMarker);

void convert_u8_to_s16(int16_t *output, const uint8_t *input, size_t count);
void convert_s8_to_s16(int16_t *output, const uint8_t *input, size_t count);
void convert_u16_to_s16(int16_t *buffer, size_t count);
void convert_s16_to_hdcd_input(int32_t *output, const int16_t *input, size_t count);
void convert_s24_to_s32(int32_t *output, const uint8_t *input, size_t count);
void convert_u24_to_s32(int32_t *output, const uint8_t *input, size_t count);
void convert_u32_to_s32(int32_t *buffer, size_t count);
void convert_f64_to_f32(float *output, const double *input, size_t count);
void convert_be_to_le(uint8_t *buffer, size_t bitsPerSample, size_t bytes);

#ifdef __cplusplus
}
#endif

#endif /* ChunkListDSP_h */
