#import "NLLBBridge.h"
@import OnnxRuntimeBindings;

#include <float.h>
#include <string.h>

@interface YKDNLLBHandle : NSObject
@property(nonatomic, strong) ORTEnv *env;
@property(nonatomic, strong) ORTSession *encoder;
@property(nonatomic, strong) ORTSession *decoder;
@property(nonatomic, strong) ORTSession *decoderPast;
@property(nonatomic, copy) NSArray<NSString *> *decoderOutputNames;
@property(nonatomic, copy) NSArray<NSString *> *decoderPastOutputNames;
@end

@implementation YKDNLLBHandle
@end

static void ykd_nllb_set_error(char *buf, int len, NSString *msg) {
    if (!buf || len <= 0) return;
    const char *c = msg.UTF8String ?: "";
    strncpy(buf, c, (size_t)len - 1);
    buf[len - 1] = '\0';
}

static ORTValue *ykd_nllb_tensor_i64(const int64_t *values, NSUInteger count,
                                     NSArray<NSNumber *> *shape, NSError **error) {
    NSMutableData *data = [NSMutableData dataWithBytes:values length:count * sizeof(int64_t)];
    return [[ORTValue alloc] initWithTensorData:data
                                    elementType:ORTTensorElementDataTypeInt64
                                          shape:shape
                                          error:error];
}

static int32_t ykd_nllb_argmax(ORTValue *logits, NSUInteger lastIndex, NSString **message) {
    NSError *error = nil;
    ORTTensorTypeAndShapeInfo *info = [logits tensorTypeAndShapeInfoWithError:&error];
    if (!info || info.shape.count < 2) {
        *message = error.localizedDescription ?: @"无法读取 NLLB logits 形状";
        return -1;
    }
    NSArray<NSNumber *> *shape = info.shape;
    NSUInteger vocab = shape.lastObject.unsignedIntegerValue;
    NSUInteger seq = shape[shape.count - 2].unsignedIntegerValue;
    if (seq == 0 || vocab == 0) {
        *message = @"NLLB logits 形状为空";
        return -1;
    }
    if (lastIndex >= seq) lastIndex = seq - 1;
    NSMutableData *data = [logits tensorDataWithError:&error];
    if (!data) {
        *message = error.localizedDescription ?: @"无法读取 NLLB logits";
        return -1;
    }
    NSUInteger offset = lastIndex * vocab;
    if ((offset + vocab) * sizeof(float) > data.length) {
        *message = @"NLLB logits 数据长度不够";
        return -1;
    }
    const float *ptr = (const float *)data.bytes;
    float best = -FLT_MAX;
    int32_t bestId = 0;
    for (NSUInteger i = 0; i < vocab; i++) {
        float v = ptr[offset + i];
        if (v > best) {
            best = v;
            bestId = (int32_t)i;
        }
    }
    return bestId;
}

void *ykd_nllb_create(const char *encoderPath,
                      const char *decoderPath,
                      const char *decoderPastPath,
                      char *errorBuf,
                      int errorBufLen) {
    @autoreleasepool {
        if (!encoderPath || !decoderPath || !decoderPastPath) {
            ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB 模型路径为空");
            return NULL;
        }
        NSString *encPath = [NSString stringWithUTF8String:encoderPath];
        NSString *decPath = [NSString stringWithUTF8String:decoderPath];
        NSString *pastPath = [NSString stringWithUTF8String:decoderPastPath];
        if (!encPath || !decPath || !pastPath) {
            ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB 模型路径编码无效");
            return NULL;
        }

        YKDNLLBHandle *handle = [YKDNLLBHandle new];
        NSError *error = nil;
        handle.env = [[ORTEnv alloc] initWithLoggingLevel:ORTLoggingLevelWarning error:&error];
        if (!handle.env) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"ORTEnv 创建失败");
            return NULL;
        }
        ORTSessionOptions *options = [[ORTSessionOptions alloc] initWithError:&error];
        if (!options) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"ORTSessionOptions 创建失败");
            return NULL;
        }
        [options setIntraOpNumThreads:2 error:&error];
        error = nil;
        [options setGraphOptimizationLevel:ORTGraphOptimizationLevelAll error:&error];

        handle.encoder = [[ORTSession alloc] initWithEnv:handle.env
                                               modelPath:encPath
                                          sessionOptions:options
                                                   error:&error];
        if (!handle.encoder) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB encoder 加载失败");
            return NULL;
        }
        error = nil;
        handle.decoder = [[ORTSession alloc] initWithEnv:handle.env
                                               modelPath:decPath
                                          sessionOptions:options
                                                   error:&error];
        if (!handle.decoder) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB decoder 加载失败");
            return NULL;
        }
        error = nil;
        handle.decoderPast = [[ORTSession alloc] initWithEnv:handle.env
                                                   modelPath:pastPath
                                              sessionOptions:options
                                                       error:&error];
        if (!handle.decoderPast) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB decoder_with_past 加载失败");
            return NULL;
        }
        error = nil;
        handle.decoderOutputNames = [handle.decoder outputNamesWithError:&error];
        if (!handle.decoderOutputNames.count) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"无法读取 NLLB decoder 输出名");
            return NULL;
        }
        error = nil;
        handle.decoderPastOutputNames = [handle.decoderPast outputNamesWithError:&error];
        if (!handle.decoderPastOutputNames.count) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"无法读取 NLLB decoder_with_past 输出名");
            return NULL;
        }
        return (__bridge_retained void *)handle;
    }
}

void ykd_nllb_destroy(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        YKDNLLBHandle *obj = (__bridge_transfer YKDNLLBHandle *)handle;
        obj = nil;
    }
}

int32_t ykd_nllb_generate(void *handle,
                          const int64_t *inputIds,
                          int32_t inputCount,
                          int64_t targetLangId,
                          int32_t maxNewTokens,
                          int64_t *outIds,
                          int32_t outCapacity,
                          char *errorBuf,
                          int errorBufLen) {
    @autoreleasepool {
        if (!handle || !inputIds || inputCount <= 0 || !outIds || outCapacity <= 0) {
            ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB 参数无效");
            return -1;
        }
        if (maxNewTokens <= 0) {
            return 0;
        }
        if (maxNewTokens > outCapacity) {
            maxNewTokens = outCapacity;
        }
        YKDNLLBHandle *h = (__bridge YKDNLLBHandle *)handle;
        NSError *error = nil;
        NSArray<NSNumber *> *encoderShape = @[@1, @(inputCount)];
        ORTValue *srcIds = ykd_nllb_tensor_i64(inputIds, (NSUInteger)inputCount, encoderShape, &error);
        if (!srcIds) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB 输入张量创建失败");
            return -1;
        }
        NSMutableData *maskData = [NSMutableData dataWithLength:(NSUInteger)inputCount * sizeof(int64_t)];
        int64_t *maskPtr = (int64_t *)maskData.mutableBytes;
        for (int32_t i = 0; i < inputCount; i++) maskPtr[i] = 1;
        ORTValue *mask = [[ORTValue alloc] initWithTensorData:maskData
                                                  elementType:ORTTensorElementDataTypeInt64
                                                        shape:encoderShape
                                                        error:&error];
        if (!mask) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB mask 张量创建失败");
            return -1;
        }
        error = nil;
        NSDictionary<NSString *, ORTValue *> *encOut =
            [h.encoder runWithInputs:@{@"input_ids": srcIds, @"attention_mask": mask}
                         outputNames:[NSSet setWithObject:@"last_hidden_state"]
                          runOptions:nil
                               error:&error];
        ORTValue *hidden = encOut[@"last_hidden_state"];
        if (!hidden) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB 编码失败");
            return -1;
        }

        int64_t decoderStart[2] = {2, targetLangId}; // NLLB decoder_start_token_id=2, then target language token
        error = nil;
        ORTValue *decoderIds = ykd_nllb_tensor_i64(decoderStart, 2, @[@1, @2], &error);
        if (!decoderIds) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB 解码起始张量创建失败");
            return -1;
        }
        error = nil;
        NSDictionary<NSString *, ORTValue *> *decOut =
            [h.decoder runWithInputs:@{@"encoder_attention_mask": mask,
                                       @"input_ids": decoderIds,
                                       @"encoder_hidden_states": hidden}
                         outputNames:[NSSet setWithArray:h.decoderOutputNames]
                          runOptions:nil
                               error:&error];
        if (!decOut[@"logits"]) {
            ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB 首步解码失败");
            return -1;
        }

        NSMutableDictionary<NSString *, ORTValue *> *past = [NSMutableDictionary dictionary];
        for (NSString *name in h.decoderOutputNames) {
            if ([name hasPrefix:@"present."] && decOut[name]) {
                past[[@"past_key_values." stringByAppendingString:[name substringFromIndex:8]]] = decOut[name];
            }
        }

        ORTValue *logits = decOut[@"logits"];
        NSUInteger lastIndex = 1;
        int32_t count = 0;
        NSSet<NSString *> *pastOutputs = [NSSet setWithArray:h.decoderPastOutputNames];
        while (count < maxNewTokens) {
            NSString *argmaxError = nil;
            int32_t next = ykd_nllb_argmax(logits, lastIndex, &argmaxError);
            if (next < 0) {
                ykd_nllb_set_error(errorBuf, errorBufLen, argmaxError ?: @"NLLB logits 解析失败");
                return -1;
            }
            if (next == 2) break; // EOS
            outIds[count++] = (int64_t)next;
            if (count >= maxNewTokens) break;

            int64_t one[1] = {(int64_t)next};
            error = nil;
            ORTValue *oneValue = ykd_nllb_tensor_i64(one, 1, @[@1, @1], &error);
            if (!oneValue) {
                ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB next 张量创建失败");
                return -1;
            }
            NSMutableDictionary<NSString *, ORTValue *> *inputs = [NSMutableDictionary dictionaryWithDictionary:past];
            inputs[@"encoder_attention_mask"] = mask;
            inputs[@"input_ids"] = oneValue;
            error = nil;
            NSDictionary<NSString *, ORTValue *> *stepOut =
                [h.decoderPast runWithInputs:inputs outputNames:pastOutputs runOptions:nil error:&error];
            if (!stepOut[@"logits"]) {
                ykd_nllb_set_error(errorBuf, errorBufLen, error.localizedDescription ?: @"NLLB 解码失败");
                return -1;
            }
            for (NSString *name in h.decoderPastOutputNames) {
                if ([name hasPrefix:@"present."] && stepOut[name]) {
                    past[[@"past_key_values." stringByAppendingString:[name substringFromIndex:8]]] = stepOut[name];
                }
            }
            logits = stepOut[@"logits"];
            lastIndex = 0;
        }
        return count;
    }
}
