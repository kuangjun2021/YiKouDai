#include "RNNoiseBridge.h"
#include "rnnoise.h"
#include <stdlib.h>
#include <string.h>

#define YKD_RNNOISE_MAX_FRAME 480

void *ykd_rnnoise_create(void) {
    return (void *)rnnoise_create(NULL);
}

int ykd_rnnoise_frame_size(void) {
    return rnnoise_get_frame_size();
}

void ykd_rnnoise_process(void *state, float *samples) {
    if (state == NULL || samples == NULL) {
        return;
    }
    int n = rnnoise_get_frame_size();
    if (n <= 0) {
        return;
    }
    if (n <= YKD_RNNOISE_MAX_FRAME) {
        float out[YKD_RNNOISE_MAX_FRAME];
        rnnoise_process_frame((DenoiseState *)state, out, samples);
        memcpy(samples, out, (size_t)n * sizeof(float));
    } else {
        float *out = (float *)malloc((size_t)n * sizeof(float));
        if (out == NULL) {
            return;
        }
        rnnoise_process_frame((DenoiseState *)state, out, samples);
        memcpy(samples, out, (size_t)n * sizeof(float));
        free(out);
    }
}

void ykd_rnnoise_destroy(void *state) {
    if (state != NULL) {
        rnnoise_destroy((DenoiseState *)state);
    }
}
