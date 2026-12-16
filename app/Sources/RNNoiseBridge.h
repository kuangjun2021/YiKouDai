#ifndef YKD_RNNOISE_BRIDGE_H
#define YKD_RNNOISE_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

void *ykd_rnnoise_create(void);
int ykd_rnnoise_frame_size(void);
/// 降噪一帧（rnnoise_get_frame_size() 个 48k 采样，原地写回）。
/// samples 传 App 内部的 [-1, 1] 浮点即可，桥接里按 RNNoise 要求换算成 ±32768；
/// 返回这一帧的 VAD 概率（0～1），调用方用它判断刚进说话，保住开头弱音。
float ykd_rnnoise_process(void *state, float *samples);
void ykd_rnnoise_destroy(void *state);

#ifdef __cplusplus
}
#endif

#endif
