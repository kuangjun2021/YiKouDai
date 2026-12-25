#import <Foundation/Foundation.h>
#import "SherpaASRBridge.h"
#include "sherpa-onnx/c-api/c-api.h"

#include <string.h>

@interface YKDSherpaHandle : NSObject
@property(nonatomic, assign) const SherpaOnnxOnlineRecognizer *recognizer;
@property(nonatomic, copy) NSArray<NSString *> *paths;
@end

@implementation YKDSherpaHandle
- (void)dealloc {
    if (_recognizer) {
        SherpaOnnxDestroyOnlineRecognizer(_recognizer);
        _recognizer = NULL;
    }
}
@end

static void ykd_sherpa_set_error(char *buf, int len, NSString *msg) {
    if (!buf || len <= 0) return;
    const char *c = msg.UTF8String ?: "";
    strncpy(buf, c, (size_t)len - 1);
    buf[len - 1] = '\0';
}

void *ykd_sherpa_create(const char *modelDir, char *errorBuf, int errorBufLen) {
    @autoreleasepool {
        if (!modelDir) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Sherpa 模型目录为空");
            return NULL;
        }
        NSString *dir = [NSString stringWithUTF8String:modelDir];
        if (!dir) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Sherpa 模型目录编码无效");
            return NULL;
        }
        NSArray<NSString *> *names = @[@"encoder.int8.onnx", @"decoder.onnx", @"joiner.int8.onnx", @"tokens.txt"];
        NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:names.count];
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *name in names) {
            NSString *path = [dir stringByAppendingPathComponent:name];
            if (![fm fileExistsAtPath:path]) {
                ykd_sherpa_set_error(errorBuf, errorBufLen,
                                     [NSString stringWithFormat:@"Sherpa 模型文件不完整：%@", name]);
                return NULL;
            }
            [paths addObject:path];
        }

        SherpaOnnxOnlineRecognizerConfig cfg;
        memset(&cfg, 0, sizeof(cfg));
        cfg.feat_config.sample_rate = 16000;
        cfg.feat_config.feature_dim = 80;
        cfg.model_config.transducer.encoder = paths[0].UTF8String;
        cfg.model_config.transducer.decoder = paths[1].UTF8String;
        cfg.model_config.transducer.joiner = paths[2].UTF8String;
        cfg.model_config.tokens = paths[3].UTF8String;
        cfg.model_config.num_threads = 2;
        cfg.model_config.provider = "cpu";
        cfg.model_config.model_type = "zipformer";
        cfg.decoding_method = "greedy_search";
        cfg.max_active_paths = 4;
        cfg.enable_endpoint = 0;

        const SherpaOnnxOnlineRecognizer *recognizer = SherpaOnnxCreateOnlineRecognizer(&cfg);
        if (!recognizer) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Sherpa 中文识别模型加载失败");
            return NULL;
        }
        YKDSherpaHandle *handle = [YKDSherpaHandle new];
        handle.paths = paths;
        handle.recognizer = recognizer;
        return (__bridge_retained void *)handle;
    }
}

void ykd_sherpa_destroy(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        YKDSherpaHandle *obj = (__bridge_transfer YKDSherpaHandle *)handle;
        obj = nil;
    }
}

int32_t ykd_sherpa_transcribe(void *handle,
                              const float *samples,
                              int32_t count,
                              char *outText,
                              int32_t outCap,
                              char *errorBuf,
                              int errorBufLen) {
    @autoreleasepool {
        if (!handle || !samples || count <= 0 || !outText || outCap <= 0) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Sherpa 识别参数无效");
            return -1;
        }
        YKDSherpaHandle *h = (__bridge YKDSherpaHandle *)handle;
        const SherpaOnnxOnlineRecognizer *recognizer = h.recognizer;
        if (!recognizer) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Sherpa 识别器未就绪");
            return -1;
        }
        const SherpaOnnxOnlineStream *stream = SherpaOnnxCreateOnlineStream(recognizer);
        if (!stream) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Sherpa 识别流创建失败");
            return -1;
        }
        const int32_t chunk = 3200; // 200ms @ 16k
        for (int32_t pos = 0; pos < count; pos += chunk) {
            int32_t n = count - pos;
            if (n > chunk) n = chunk;
            SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, samples + pos, n);
            while (SherpaOnnxIsOnlineStreamReady(recognizer, stream)) {
                SherpaOnnxDecodeOnlineStream(recognizer, stream);
            }
        }
        // zh-14M 是流式模型，尾部需要静音把 look-ahead 缓存的最后 1~2 个字冲出来（实测无尾静音会丢尾字）
        static const float zeroTail[3200] = {0};
        for (int tail = 0; tail < 3; tail++) {
            SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, zeroTail, chunk);
            while (SherpaOnnxIsOnlineStreamReady(recognizer, stream)) {
                SherpaOnnxDecodeOnlineStream(recognizer, stream);
            }
        }
        SherpaOnnxOnlineStreamInputFinished(stream);
        while (SherpaOnnxIsOnlineStreamReady(recognizer, stream)) {
            SherpaOnnxDecodeOnlineStream(recognizer, stream);
        }
        const SherpaOnnxOnlineRecognizerResult *result =
            SherpaOnnxGetOnlineStreamResult(recognizer, stream);
        NSString *text = nil;
        if (result && result->text) {
            text = [NSString stringWithUTF8String:result->text];
        }
        if (result) {
            SherpaOnnxDestroyOnlineRecognizerResult(result);
        }
        SherpaOnnxDestroyOnlineStream(stream);

        const char *utf8 = (text ?: @"").UTF8String ?: "";
        strncpy(outText, utf8, (size_t)outCap - 1);
        outText[outCap - 1] = '\0';
        return (int32_t)strlen(outText);
    }
}

#pragma mark - 离线 Transducer（Tiny Malaysian STT）

@interface YKDSherpaOfflineHandle : NSObject
@property(nonatomic, assign) const SherpaOnnxOfflineRecognizer *recognizer;
@property(nonatomic, copy) NSArray<NSString *> *paths;
@end

@implementation YKDSherpaOfflineHandle
- (void)dealloc {
    if (_recognizer) {
        SherpaOnnxDestroyOfflineRecognizer(_recognizer);
        _recognizer = NULL;
    }
}
@end

void *ykd_sherpa_offline_create(const char *modelDir, char *errorBuf, int errorBufLen) {
    @autoreleasepool {
        if (!modelDir) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Tiny Malaysian 模型目录为空");
            return NULL;
        }
        NSString *dir = [NSString stringWithUTF8String:modelDir];
        if (!dir) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Tiny Malaysian 模型目录编码无效");
            return NULL;
        }
        NSArray<NSString *> *names = @[@"encoder.int8.onnx", @"decoder.int8.onnx", @"joiner.int8.onnx", @"tokens.txt"];
        NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:names.count];
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *name in names) {
            NSString *path = [dir stringByAppendingPathComponent:name];
            if (![fm fileExistsAtPath:path]) {
                ykd_sherpa_set_error(errorBuf, errorBufLen,
                                     [NSString stringWithFormat:@"Tiny Malaysian 模型文件不完整：%@", name]);
                return NULL;
            }
            [paths addObject:path];
        }

        SherpaOnnxOfflineRecognizerConfig cfg;
        memset(&cfg, 0, sizeof(cfg));
        cfg.feat_config.sample_rate = 16000;
        cfg.feat_config.feature_dim = 80;
        cfg.model_config.transducer.encoder = paths[0].UTF8String;
        cfg.model_config.transducer.decoder = paths[1].UTF8String;
        cfg.model_config.transducer.joiner = paths[2].UTF8String;
        cfg.model_config.tokens = paths[3].UTF8String;
        cfg.model_config.num_threads = 2;
        cfg.model_config.provider = "cpu";
        cfg.model_config.model_type = "transducer";
        cfg.decoding_method = "greedy_search";
        cfg.max_active_paths = 4;

        const SherpaOnnxOfflineRecognizer *recognizer = SherpaOnnxCreateOfflineRecognizer(&cfg);
        if (!recognizer) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Tiny Malaysian 识别模型加载失败");
            return NULL;
        }
        YKDSherpaOfflineHandle *handle = [YKDSherpaOfflineHandle new];
        handle.paths = paths;
        handle.recognizer = recognizer;
        return (__bridge_retained void *)handle;
    }
}

void ykd_sherpa_offline_destroy(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        YKDSherpaOfflineHandle *obj = (__bridge_transfer YKDSherpaOfflineHandle *)handle;
        obj = nil;
    }
}

int32_t ykd_sherpa_offline_transcribe(void *handle,
                                      const float *samples,
                                      int32_t count,
                                      char *outText,
                                      int32_t outCap,
                                      char *errorBuf,
                                      int errorBufLen) {
    @autoreleasepool {
        if (!handle || !samples || count <= 0 || !outText || outCap <= 0) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Tiny Malaysian 识别参数无效");
            return -1;
        }
        YKDSherpaOfflineHandle *h = (__bridge YKDSherpaOfflineHandle *)handle;
        const SherpaOnnxOfflineRecognizer *recognizer = h.recognizer;
        if (!recognizer) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Tiny Malaysian 识别器未就绪");
            return -1;
        }
        const SherpaOnnxOfflineStream *stream = SherpaOnnxCreateOfflineStream(recognizer);
        if (!stream) {
            ykd_sherpa_set_error(errorBuf, errorBufLen, @"Tiny Malaysian 识别流创建失败");
            return -1;
        }
        SherpaOnnxAcceptWaveformOffline(stream, 16000, samples, count);
        SherpaOnnxDecodeOfflineStream(recognizer, stream);
        const SherpaOnnxOfflineRecognizerResult *result = SherpaOnnxGetOfflineStreamResult(stream);
        NSString *text = nil;
        if (result && result->text) {
            text = [NSString stringWithUTF8String:result->text];
        }
        if (result) {
            SherpaOnnxDestroyOfflineRecognizerResult(result);
        }
        SherpaOnnxDestroyOfflineStream(stream);

        const char *utf8 = (text ?: @"").UTF8String ?: "";
        strncpy(outText, utf8, (size_t)outCap - 1);
        outText[outCap - 1] = '\0';
        return (int32_t)strlen(outText);
    }
}
