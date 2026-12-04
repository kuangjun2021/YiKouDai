#ifndef YKD_RNNOISE_BRIDGE_H
#define YKD_RNNOISE_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

void *ykd_rnnoise_create(void);
int ykd_rnnoise_frame_size(void);
void ykd_rnnoise_process(void *state, float *samples);
void ykd_rnnoise_destroy(void *state);

#ifdef __cplusplus
}
#endif

#endif
