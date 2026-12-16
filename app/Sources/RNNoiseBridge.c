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

float ykd_rnnoise_process(void *state, float *samples) {
    if (state == NULL || samples == NULL) {
        return 0.0f;
    }
    int n = rnnoise_get_frame_size();
    if (n <= 0) {
        return 0.0f;
    }
    float stack_in[YKD_RNNOISE_MAX_FRAME];
    float stack_out[YKD_RNNOISE_MAX_FRAME];
    float *in = stack_in;
    float *out = stack_out;
    if (n > YKD_RNNOISE_MAX_FRAME) {
        in = (float *)malloc((size_t)n * sizeof(float));
        out = (float *)malloc((size_t)n * sizeof(float));
        if (in == NULL || out == NULL) {
            free(in);
            free(out);
            return 0.0f;
        }
    }
    // RNNoise 的输入是 16 位 PCM 数值范围（±32768）的浮点，不是 [-1, 1]；
    // 以前直接喂 [-1, 1]，网络把语音当成极弱噪声，开头几帧增益乱跳，把前几个字切掉了。
    for (int i = 0; i < n; i++) {
        in[i] = samples[i] * 32768.0f;
    }
    float vad = rnnoise_process_frame((DenoiseState *)state, out, in);
    for (int i = 0; i < n; i++) {
        samples[i] = out[i] / 32768.0f;
    }
    if (in != stack_in) {
        free(in);
    }
    if (out != stack_out) {
        free(out);
    }
    return vad;
}

void ykd_rnnoise_destroy(void *state) {
    if (state != NULL) {
        rnnoise_destroy((DenoiseState *)state);
    }
}
