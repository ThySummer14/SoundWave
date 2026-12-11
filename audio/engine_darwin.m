#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardware.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <AudioToolbox/AudioToolbox.h>
#import <libproc.h>
#import <sys/sysctl.h>
#import <math.h>
#import <stdatomic.h>
#import <string.h>
#import <stdlib.h>

#import "engine_darwin.h"

// Soft-clipping limiter for overdrive (> 1.0 gain)
static inline float sw_soft_limit(float x) {
    if (x > 0.92f) {
        return 0.92f + 0.08f * tanhf((x - 0.92f) / 0.08f);
    }
    if (x < -0.92f) {
        return -0.92f + 0.08f * tanhf((x + 0.92f) / 0.08f);
    }
    return x;
}

typedef struct {
    char app_id[256];
    uint32_t proc_ids[SW_MAX_PROCS_PER_APP];
    int32_t proc_count;
    char output_device_uid[256];

    AudioObjectID tap_id;
    AudioDeviceID agg_device_id;
    AudioDeviceIOProcID io_proc_id;
    bool active;
    bool monitor_enabled;

    // Lock-free atomic audio parameters shared with IOProc
    _Atomic float target_volume;
    _Atomic bool muted;
    float current_gain;

    // Lock-free metering written by IOProc
    _Atomic float rms_left;
    _Atomic float rms_right;
    _Atomic float peak;
    _Atomic float bands[SW_MAX_BANDS];
    _Atomic uint64_t non_silent_frames;

    // Simple 1-pole filter states for 8-band spectral split (zero-alloc)
    float lp_state[SW_MAX_BANDS];
} SWTapSession;

static NSMutableDictionary<NSString *, NSValue *> *g_sessions = nil;
static NSLock *g_lock = nil;
static pid_t g_self_pid = 0;
static bool g_has_ever_heard_audio = false;

static SWTapSession *sw_get_session_locked(NSString *key) {
    NSValue *val = g_sessions[key];
    if (!val) return NULL;
    return (SWTapSession *)[val pointerValue];
}

static bool sw_get_default_output_device_info(AudioDeviceID *out_id, NSString **out_uid, NSString **out_name) {
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioDeviceID devID = kAudioObjectUnknown;
    UInt32 size = sizeof(devID);
    OSStatus err = AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, &devID);
    if (err != noErr || devID == kAudioObjectUnknown) {
        return false;
    }
    if (out_id) *out_id = devID;

    if (out_uid) {
        AudioObjectPropertyAddress uidAddr = {
            kAudioDevicePropertyDeviceUID,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        CFStringRef uidRef = NULL;
        UInt32 uidSize = sizeof(uidRef);
        if (AudioObjectGetPropertyData(devID, &uidAddr, 0, NULL, &uidSize, &uidRef) == noErr && uidRef) {
            *out_uid = (__bridge_transfer NSString *)uidRef;
        } else {
            *out_uid = @"";
        }
    }

    if (out_name) {
        AudioObjectPropertyAddress nameAddr = {
            kAudioObjectPropertyName,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        CFStringRef nameRef = NULL;
        UInt32 nameSize = sizeof(nameRef);
        if (AudioObjectGetPropertyData(devID, &nameAddr, 0, NULL, &nameSize, &nameRef) == noErr && nameRef) {
            *out_name = (__bridge_transfer NSString *)nameRef;
        } else {
            *out_name = @"Default Output";
        }
    }
    return true;
}

// Real-time Core Audio IOProc: zero heap allocations, zero Objective-C, zero locks.
static OSStatus sw_tap_io_proc(AudioDeviceID inDevice,
                               const AudioTimeStamp *inNow,
                               const AudioBufferList *inInputData,
                               const AudioTimeStamp *inInputTime,
                               AudioBufferList *outOutputData,
                               const AudioTimeStamp *inOutputTime,
                               void *inClientData) {
    (void)inDevice; (void)inNow; (void)inInputTime; (void)inOutputTime;
    SWTapSession *s = (SWTapSession *)inClientData;
    if (!s || !inInputData || !outOutputData) {
        return noErr;
    }

    bool isMuted = atomic_load_explicit(&s->muted, memory_order_relaxed);
    float targetVol = isMuted ? 0.0f : atomic_load_explicit(&s->target_volume, memory_order_relaxed);
    if (targetVol < 0.0f) targetVol = 0.0f;
    if (targetVol > 1.5f) targetVol = 1.5f;

    float gain = s->current_gain;
    const float smooth = 0.015f; // smooth ramp to prevent clicks/pops

    // Cutoff alphas for 8 pseudo-logarithmic spectral bands (at ~48kHz)
    static const float kAlphas[SW_MAX_BANDS] = {
        0.012f, 0.028f, 0.060f, 0.125f, 0.240f, 0.420f, 0.680f, 0.940f
    };

    float sumSqL = 0.0f;
    float sumSqR = 0.0f;
    float maxPeak = 0.0f;
    float bandAcc[SW_MAX_BANDS] = {0};
    uint32_t totalFrames = 0;

    // First zero all output buffers
    for (UInt32 ob = 0; ob < outOutputData->mNumberBuffers; ++ob) {
        AudioBuffer *outBuf = &outOutputData->mBuffers[ob];
        if (outBuf->mData && outBuf->mDataByteSize > 0) {
            memset(outBuf->mData, 0, outBuf->mDataByteSize);
        }
    }

    UInt32 numInBufs = inInputData->mNumberBuffers;
    UInt32 numOutBufs = outOutputData->mNumberBuffers;
    if (numInBufs == 0 || numOutBufs == 0) {
        return noErr;
    }

    // Handle interleaved stereo (common case: 1 buffer with 2 channels) or non-interleaved (2 buffers with 1 channel)
    if (numInBufs == 1 && inInputData->mBuffers[0].mNumberChannels >= 2) {
        const float *inPtr = (const float *)inInputData->mBuffers[0].mData;
        UInt32 inCh = inInputData->mBuffers[0].mNumberChannels;
        UInt32 frames = inInputData->mBuffers[0].mDataByteSize / (sizeof(float) * inCh);
        totalFrames = frames;

        if (numOutBufs == 1 && outOutputData->mBuffers[0].mNumberChannels >= 2) {
            float *outPtr = (float *)outOutputData->mBuffers[0].mData;
            UInt32 outCh = outOutputData->mBuffers[0].mNumberChannels;
            UInt32 outFrames = outOutputData->mBuffers[0].mDataByteSize / (sizeof(float) * outCh);
            if (frames > outFrames) frames = outFrames;

            for (UInt32 i = 0; i < frames; ++i) {
                gain += (targetVol - gain) * smooth;
                float l = inPtr[i * inCh + 0] * gain;
                float r = inPtr[i * inCh + 1] * gain;
                if (gain > 1.0f) {
                    l = sw_soft_limit(l);
                    r = sw_soft_limit(r);
                }
                outPtr[i * outCh + 0] = l;
                outPtr[i * outCh + 1] = r;

                sumSqL += l * l;
                sumSqR += r * r;
                float m = 0.5f * (l + r);
                float am = fabsf(m);
                if (am > maxPeak) maxPeak = am;

                float prev = 0.0f;
                for (int b = 0; b < SW_MAX_BANDS; ++b) {
                    s->lp_state[b] += kAlphas[b] * (m - s->lp_state[b]);
                    float bandSig = (b == 0) ? s->lp_state[0] : (s->lp_state[b] - prev);
                    prev = s->lp_state[b];
                    bandAcc[b] += bandSig * bandSig;
                }
            }
        } else if (numOutBufs >= 2) {
            float *outL = (float *)outOutputData->mBuffers[0].mData;
            float *outR = (float *)outOutputData->mBuffers[1].mData;
            UInt32 outFrames = outOutputData->mBuffers[0].mDataByteSize / sizeof(float);
            if (frames > outFrames) frames = outFrames;

            for (UInt32 i = 0; i < frames; ++i) {
                gain += (targetVol - gain) * smooth;
                float l = inPtr[i * inCh + 0] * gain;
                float r = inPtr[i * inCh + 1] * gain;
                if (gain > 1.0f) {
                    l = sw_soft_limit(l);
                    r = sw_soft_limit(r);
                }
                outL[i] = l;
                outR[i] = r;

                sumSqL += l * l;
                sumSqR += r * r;
                float m = 0.5f * (l + r);
                float am = fabsf(m);
                if (am > maxPeak) maxPeak = am;

                float prev = 0.0f;
                for (int b = 0; b < SW_MAX_BANDS; ++b) {
                    s->lp_state[b] += kAlphas[b] * (m - s->lp_state[b]);
                    float bandSig = (b == 0) ? s->lp_state[0] : (s->lp_state[b] - prev);
                    prev = s->lp_state[b];
                    bandAcc[b] += bandSig * bandSig;
                }
            }
        }
    } else if (numInBufs >= 2) {
        const float *inL = (const float *)inInputData->mBuffers[0].mData;
        const float *inR = (const float *)inInputData->mBuffers[1].mData;
        UInt32 frames = inInputData->mBuffers[0].mDataByteSize / sizeof(float);
        totalFrames = frames;

        if (numOutBufs == 1 && outOutputData->mBuffers[0].mNumberChannels >= 2) {
            float *outPtr = (float *)outOutputData->mBuffers[0].mData;
            UInt32 outCh = outOutputData->mBuffers[0].mNumberChannels;
            UInt32 outFrames = outOutputData->mBuffers[0].mDataByteSize / (sizeof(float) * outCh);
            if (frames > outFrames) frames = outFrames;

            for (UInt32 i = 0; i < frames; ++i) {
                gain += (targetVol - gain) * smooth;
                float l = inL[i] * gain;
                float r = inR[i] * gain;
                if (gain > 1.0f) {
                    l = sw_soft_limit(l);
                    r = sw_soft_limit(r);
                }
                outPtr[i * outCh + 0] = l;
                outPtr[i * outCh + 1] = r;

                sumSqL += l * l;
                sumSqR += r * r;
                float m = 0.5f * (l + r);
                float am = fabsf(m);
                if (am > maxPeak) maxPeak = am;

                float prev = 0.0f;
                for (int b = 0; b < SW_MAX_BANDS; ++b) {
                    s->lp_state[b] += kAlphas[b] * (m - s->lp_state[b]);
                    float bandSig = (b == 0) ? s->lp_state[0] : (s->lp_state[b] - prev);
                    prev = s->lp_state[b];
                    bandAcc[b] += bandSig * bandSig;
                }
            }
        } else if (numOutBufs >= 2) {
            float *outL = (float *)outOutputData->mBuffers[0].mData;
            float *outR = (float *)outOutputData->mBuffers[1].mData;
            UInt32 outFrames = outOutputData->mBuffers[0].mDataByteSize / sizeof(float);
            if (frames > outFrames) frames = outFrames;

            for (UInt32 i = 0; i < frames; ++i) {
                gain += (targetVol - gain) * smooth;
                float l = inL[i] * gain;
                float r = inR[i] * gain;
                if (gain > 1.0f) {
                    l = sw_soft_limit(l);
                    r = sw_soft_limit(r);
                }
                outL[i] = l;
                outR[i] = r;

                sumSqL += l * l;
                sumSqR += r * r;
                float m = 0.5f * (l + r);
                float am = fabsf(m);
                if (am > maxPeak) maxPeak = am;

                float prev = 0.0f;
                for (int b = 0; b < SW_MAX_BANDS; ++b) {
                    s->lp_state[b] += kAlphas[b] * (m - s->lp_state[b]);
                    float bandSig = (b == 0) ? s->lp_state[0] : (s->lp_state[b] - prev);
                    prev = s->lp_state[b];
                    bandAcc[b] += bandSig * bandSig;
                }
            }
        }
    }

    s->current_gain = gain;

    if (totalFrames > 0) {
        float invN = 1.0f / (float)totalFrames;
        float rmsL = sqrtf(sumSqL * invN);
        float rmsR = sqrtf(sumSqR * invN);
        // Gentle boost for visual readability
        float visL = fminf(1.0f, powf(rmsL * 2.4f, 0.72f));
        float visR = fminf(1.0f, powf(rmsR * 2.4f, 0.72f));
        float visP = fminf(1.0f, maxPeak);

        // Smooth decay
        float prevL = atomic_load_explicit(&s->rms_left, memory_order_relaxed);
        float prevR = atomic_load_explicit(&s->rms_right, memory_order_relaxed);
        float prevP = atomic_load_explicit(&s->peak, memory_order_relaxed);

        atomic_store_explicit(&s->rms_left, visL > prevL ? visL : (prevL * 0.82f + visL * 0.18f), memory_order_relaxed);
        atomic_store_explicit(&s->rms_right, visR > prevR ? visR : (prevR * 0.82f + visR * 0.18f), memory_order_relaxed);
        atomic_store_explicit(&s->peak, visP > prevP ? visP : (prevP * 0.86f + visP * 0.14f), memory_order_relaxed);

        for (int b = 0; b < SW_MAX_BANDS; ++b) {
            float br = sqrtf(bandAcc[b] * invN);
            // Weight higher bands slightly so spectrum looks balanced
            float boost = 2.6f + (float)b * 0.55f;
            float vb = fminf(1.0f, powf(br * boost, 0.75f));
            float pb = atomic_load_explicit(&s->bands[b], memory_order_relaxed);
            atomic_store_explicit(&s->bands[b], vb > pb ? vb : (pb * 0.78f + vb * 0.22f), memory_order_relaxed);
        }

        if (maxPeak > 0.0001f) {
            atomic_fetch_add_explicit(&s->non_silent_frames, 1, memory_order_relaxed);
        }
    }

    return noErr;
}

static void sw_teardown_session_audio_locked(SWTapSession *s) {
    if (!s) return;
    if (s->agg_device_id != kAudioObjectUnknown && s->io_proc_id != NULL) {
        AudioDeviceStop(s->agg_device_id, s->io_proc_id);
        AudioDeviceDestroyIOProcID(s->agg_device_id, s->io_proc_id);
        s->io_proc_id = NULL;
    }
    if (s->agg_device_id != kAudioObjectUnknown) {
        AudioHardwareDestroyAggregateDevice(s->agg_device_id);
        s->agg_device_id = kAudioObjectUnknown;
    }
    if (s->tap_id != kAudioObjectUnknown) {
        AudioHardwareDestroyProcessTap(s->tap_id);
        s->tap_id = kAudioObjectUnknown;
    }
    s->active = false;
    atomic_store_explicit(&s->rms_left, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&s->rms_right, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&s->peak, 0.0f, memory_order_relaxed);
    for (int b = 0; b < SW_MAX_BANDS; ++b) {
        atomic_store_explicit(&s->bands[b], 0.0f, memory_order_relaxed);
        s->lp_state[b] = 0.0f;
    }
}

static bool sw_start_session_audio_locked(SWTapSession *s, const uint32_t *proc_ids, int32_t proc_count) {
    if (!s || proc_count <= 0) return false;

    NSString *outUID = nil;
    if (!sw_get_default_output_device_info(NULL, &outUID, NULL) || outUID.length == 0) {
        return false;
    }

    // Check if already active with identical proc_ids and output device
    if (s->active && strcmp(s->output_device_uid, outUID.UTF8String) == 0 && s->proc_count == proc_count) {
        bool same = true;
        for (int32_t i = 0; i < proc_count; ++i) {
            if (s->proc_ids[i] != proc_ids[i]) {
                same = false;
                break;
            }
        }
        if (same) return true;
    }

    sw_teardown_session_audio_locked(s);

    NSMutableArray<NSNumber *> *procNumbers = [NSMutableArray arrayWithCapacity:proc_count];
    for (int32_t i = 0; i < proc_count && i < SW_MAX_PROCS_PER_APP; ++i) {
        [procNumbers addObject:@(proc_ids[i])];
        s->proc_ids[i] = proc_ids[i];
    }
    s->proc_count = proc_count < SW_MAX_PROCS_PER_APP ? proc_count : SW_MAX_PROCS_PER_APP;
    strncpy(s->output_device_uid, outUID.UTF8String, sizeof(s->output_device_uid) - 1);

    CATapDescription *tapDesc = [[CATapDescription alloc] initStereoMixdownOfProcesses:procNumbers];
    if (!tapDesc) {
        return false;
    }
    tapDesc.muteBehavior = CATapMutedWhenTapped;
    tapDesc.privateTap = YES;
    tapDesc.exclusive = NO;
    tapDesc.name = [NSString stringWithFormat:@"SoundWaveTap-%s", s->app_id];

    AudioObjectID tapID = kAudioObjectUnknown;
    OSStatus err = AudioHardwareCreateProcessTap(tapDesc, &tapID);
    if (err != noErr || tapID == kAudioObjectUnknown) {
        return false;
    }

    NSString *tapUID = tapDesc.UUID.UUIDString;
    NSString *aggUID = [NSString stringWithFormat:@"com.soundwave.agg.%@", [[NSUUID UUID] UUIDString]];

    NSDictionary *subDeviceDict = @{
        @kAudioSubDeviceUIDKey: outUID,
        @kAudioSubDeviceDriftCompensationKey: @NO
    };
    NSDictionary *subTapDict = @{
        @kAudioSubTapUIDKey: tapUID,
        @kAudioSubTapDriftCompensationKey: @YES
    };

    NSDictionary *aggDesc = @{
        @kAudioAggregateDeviceNameKey: [NSString stringWithFormat:@"SoundWave-%s", s->app_id],
        @kAudioAggregateDeviceUIDKey: aggUID,
        @kAudioAggregateDeviceMainSubDeviceKey: outUID,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceTapAutoStartKey: @YES,
        @kAudioAggregateDeviceSubDeviceListKey: @[subDeviceDict],
        @kAudioAggregateDeviceTapListKey: @[subTapDict]
    };

    AudioDeviceID aggID = kAudioObjectUnknown;
    err = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)aggDesc, &aggID);
    if (err != noErr || aggID == kAudioObjectUnknown) {
        AudioHardwareDestroyProcessTap(tapID);
        return false;
    }

    AudioDeviceIOProcID ioProcID = NULL;
    err = AudioDeviceCreateIOProcID(aggID, sw_tap_io_proc, s, &ioProcID);
    if (err != noErr || ioProcID == NULL) {
        AudioHardwareDestroyAggregateDevice(aggID);
        AudioHardwareDestroyProcessTap(tapID);
        return false;
    }

    s->current_gain = atomic_load_explicit(&s->muted, memory_order_relaxed)
        ? 0.0f
        : atomic_load_explicit(&s->target_volume, memory_order_relaxed);

    err = AudioDeviceStart(aggID, ioProcID);
    if (err != noErr) {
        AudioDeviceDestroyIOProcID(aggID, ioProcID);
        AudioHardwareDestroyAggregateDevice(aggID);
        AudioHardwareDestroyProcessTap(tapID);
        return false;
    }

    s->tap_id = tapID;
    s->agg_device_id = aggID;
    s->io_proc_id = ioProcID;
    s->active = true;
    return true;
}

// Resolve parent GUI application for helper/renderer processes (e.g. Chrome Helper -> Chrome)
static pid_t sw_parent_pid(pid_t pid) {
    struct kinfo_proc info;
    size_t size = sizeof(info);
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    if (sysctl(mib, 4, &info, &size, NULL, 0) == 0 && size > 0) {
        return info.kp_eproc.e_ppid;
    }
    return 0;
}

static NSRunningApplication *sw_resolve_running_app(pid_t pid) {
    pid_t cur = pid;
    NSRunningApplication *fallback = nil;
    for (int depth = 0; depth < 6 && cur > 1; ++depth) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:cur];
        if (app) {
            if (!fallback) fallback = app;
            if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.bundleIdentifier.length > 0) {
                return app;
            }
        }
        pid_t parent = sw_parent_pid(cur);
        if (parent <= 1 || parent == cur) break;
        cur = parent;
    }
    return fallback;
}

void sw_engine_init(void) {
    @autoreleasepool {
        if (!g_lock) {
            g_lock = [[NSLock alloc] init];
        }
        [g_lock lock];
        if (!g_sessions) {
            g_sessions = [[NSMutableDictionary alloc] init];
        }
        g_self_pid = getpid();
        [g_lock unlock];
    }
}

void sw_engine_shutdown(void) {
    @autoreleasepool {
        if (!g_lock) return;
        [g_lock lock];
        for (NSString *key in g_sessions) {
            SWTapSession *s = (SWTapSession *)[g_sessions[key] pointerValue];
            if (s) {
                sw_teardown_session_audio_locked(s);
                free(s);
            }
        }
        [g_sessions removeAllObjects];
        [g_lock unlock];
    }
}

int sw_list_apps(SWAppInfo *out_apps, int max_apps) {
    if (!out_apps || max_apps <= 0) return 0;

    @autoreleasepool {
        AudioObjectPropertyAddress addr = {
            kAudioHardwarePropertyProcessObjectList,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };

        UInt32 dataSize = 0;
        if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &addr, 0, NULL, &dataSize) != noErr || dataSize == 0) {
            return 0;
        }

        UInt32 count = dataSize / sizeof(AudioObjectID);
        AudioObjectID *procIDs = (AudioObjectID *)malloc(dataSize);
        if (!procIDs) return 0;

        if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &dataSize, procIDs) != noErr) {
            free(procIDs);
            return 0;
        }

        // Group processes by resolved app key
        NSMutableDictionary<NSString *, NSMutableDictionary *> *grouped = [NSMutableDictionary dictionary];
        NSMutableArray<NSString *> *order = [NSMutableArray array];

        for (UInt32 i = 0; i < count; ++i) {
            AudioObjectID objID = procIDs[i];

            pid_t pid = 0;
            UInt32 pidSize = sizeof(pid);
            AudioObjectPropertyAddress pidAddr = {
                kAudioProcessPropertyPID,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            if (AudioObjectGetPropertyData(objID, &pidAddr, 0, NULL, &pidSize, &pid) != noErr || pid <= 0) {
                continue;
            }
            if (pid == g_self_pid) {
                continue; // never tap ourselves
            }

            UInt32 isRunningOut = 0;
            UInt32 runSize = sizeof(isRunningOut);
            AudioObjectPropertyAddress runAddr = {
                kAudioProcessPropertyIsRunningOutput,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            AudioObjectGetPropertyData(objID, &runAddr, 0, NULL, &runSize, &isRunningOut);

            CFStringRef bundleRef = NULL;
            UInt32 bundleSize = sizeof(bundleRef);
            AudioObjectPropertyAddress bundleAddr = {
                kAudioProcessPropertyBundleID,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            AudioObjectGetPropertyData(objID, &bundleAddr, 0, NULL, &bundleSize, &bundleRef);
            NSString *rawBundle = bundleRef ? (__bridge_transfer NSString *)bundleRef : @"";

            NSRunningApplication *runApp = sw_resolve_running_app(pid);
            NSString *bundleID = runApp.bundleIdentifier.length > 0 ? runApp.bundleIdentifier : rawBundle;
            NSString *appName = runApp.localizedName;
            pid_t displayPID = runApp ? runApp.processIdentifier : pid;

            if (appName.length == 0) {
                char nameBuf[PROC_PIDPATHINFO_MAXSIZE] = {0};
                if (proc_name(pid, nameBuf, sizeof(nameBuf)) > 0) {
                    appName = [NSString stringWithUTF8String:nameBuf];
                } else {
                    appName = [NSString stringWithFormat:@"Process %d", pid];
                }
            }

            // Skip system audio daemons that shouldn't be shown unless running
            if ([bundleID hasPrefix:@"com.apple.audio."] || [appName isEqualToString:@"coreaudiod"]) {
                continue;
            }

            NSString *key = bundleID.length > 0 ? bundleID : [NSString stringWithFormat:@"pid:%d", displayPID];

            NSMutableDictionary *entry = grouped[key];
            if (!entry) {
                entry = [NSMutableDictionary dictionaryWithDictionary:@{
                    @"id": key,
                    @"name": appName,
                    @"bundleID": bundleID ?: @"",
                    @"pid": @(displayPID),
                    @"running": @(isRunningOut != 0),
                    @"procs": [NSMutableArray arrayWithObject:@(objID)]
                }];
                grouped[key] = entry;
                [order addObject:key];
            } else {
                if (isRunningOut != 0) {
                    entry[@"running"] = @YES;
                }
                NSMutableArray *procs = entry[@"procs"];
                if (procs.count < SW_MAX_PROCS_PER_APP) {
                    [procs addObject:@(objID)];
                }
            }
        }
        free(procIDs);

        [g_lock lock];
        int outCount = 0;
        for (NSString *key in order) {
            if (outCount >= max_apps) break;
            NSMutableDictionary *entry = grouped[key];
            bool isRunning = [entry[@"running"] boolValue];
            SWTapSession *s = sw_get_session_locked(key);

            // Show apps that are running audio OR already have a session (user adjusted volume/muted)
            if (!isRunning && !s) {
                continue;
            }

            NSArray<NSNumber *> *procs = entry[@"procs"];
            uint32_t procArr[SW_MAX_PROCS_PER_APP];
            int32_t procCnt = (int32_t)procs.count;
            if (procCnt > SW_MAX_PROCS_PER_APP) procCnt = SW_MAX_PROCS_PER_APP;
            for (int32_t p = 0; p < procCnt; ++p) {
                procArr[p] = [procs[p] unsignedIntValue];
            }

            // Keep active tap synced if process list or default output device changed
            if (s) {
                float vol = atomic_load_explicit(&s->target_volume, memory_order_relaxed);
                bool muted = atomic_load_explicit(&s->muted, memory_order_relaxed);
                bool needsTap = (isRunning && (fabsf(vol - 1.0f) > 0.005f || muted || s->monitor_enabled));
                if (needsTap) {
                    sw_start_session_audio_locked(s, procArr, procCnt);
                } else if (!isRunning && s->active) {
                    sw_teardown_session_audio_locked(s);
                }
                if (atomic_load_explicit(&s->non_silent_frames, memory_order_relaxed) > 0) {
                    g_has_ever_heard_audio = true;
                }
            }

            SWAppInfo *info = &out_apps[outCount++];
            memset(info, 0, sizeof(SWAppInfo));
            strncpy(info->id, [entry[@"id"] UTF8String], sizeof(info->id) - 1);
            strncpy(info->name, [entry[@"name"] UTF8String], sizeof(info->name) - 1);
            strncpy(info->bundle_id, [entry[@"bundleID"] UTF8String], sizeof(info->bundle_id) - 1);
            info->pid = [entry[@"pid"] intValue];
            info->proc_count = procCnt;
            for (int32_t p = 0; p < procCnt; ++p) {
                info->proc_ids[p] = procArr[p];
            }
            info->is_running = isRunning;

            if (s) {
                info->is_tapped = s->active;
                info->volume = atomic_load_explicit(&s->target_volume, memory_order_relaxed);
                info->muted = atomic_load_explicit(&s->muted, memory_order_relaxed);
                info->rms_left = atomic_load_explicit(&s->rms_left, memory_order_relaxed);
                info->rms_right = atomic_load_explicit(&s->rms_right, memory_order_relaxed);
                info->peak = atomic_load_explicit(&s->peak, memory_order_relaxed);
                for (int b = 0; b < SW_MAX_BANDS; ++b) {
                    info->bands[b] = atomic_load_explicit(&s->bands[b], memory_order_relaxed);
                }
            } else {
                info->is_tapped = false;
                info->volume = 1.0f;
                info->muted = false;
            }
        }
        [g_lock unlock];
        return outCount;
    }
}

static SWTapSession *sw_ensure_session_locked(const char *app_id) {
    NSString *key = [NSString stringWithUTF8String:app_id];
    SWTapSession *s = sw_get_session_locked(key);
    if (!s) {
        s = (SWTapSession *)calloc(1, sizeof(SWTapSession));
        strncpy(s->app_id, app_id, sizeof(s->app_id) - 1);
        s->tap_id = kAudioObjectUnknown;
        s->agg_device_id = kAudioObjectUnknown;
        atomic_init(&s->target_volume, 1.0f);
        atomic_init(&s->muted, false);
        atomic_init(&s->rms_left, 0.0f);
        atomic_init(&s->rms_right, 0.0f);
        atomic_init(&s->peak, 0.0f);
        atomic_init(&s->non_silent_frames, 0);
        for (int b = 0; b < SW_MAX_BANDS; ++b) {
            atomic_init(&s->bands[b], 0.0f);
        }
        s->current_gain = 1.0f;
        g_sessions[key] = [NSValue valueWithPointer:s];
    }
    return s;
}

int sw_set_app_volume(const char *app_id, float volume) {
    if (!app_id) return -1;
    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.5f) volume = 1.5f;

    @autoreleasepool {
        [g_lock lock];
        SWTapSession *s = sw_ensure_session_locked(app_id);
        atomic_store_explicit(&s->target_volume, volume, memory_order_relaxed);
        [g_lock unlock];
    }
    return 0;
}

int sw_set_app_mute(const char *app_id, bool muted) {
    if (!app_id) return -1;
    @autoreleasepool {
        [g_lock lock];
        SWTapSession *s = sw_ensure_session_locked(app_id);
        atomic_store_explicit(&s->muted, muted, memory_order_relaxed);
        [g_lock unlock];
    }
    return 0;
}

int sw_set_app_monitor(const char *app_id, bool enabled) {
    if (!app_id) return -1;
    @autoreleasepool {
        [g_lock lock];
        SWTapSession *s = sw_ensure_session_locked(app_id);
        s->monitor_enabled = enabled;
        if (!enabled && fabsf(atomic_load_explicit(&s->target_volume, memory_order_relaxed) - 1.0f) <= 0.005f &&
            !atomic_load_explicit(&s->muted, memory_order_relaxed) && s->active) {
            sw_teardown_session_audio_locked(s);
        }
        [g_lock unlock];
    }
    return 0;
}

void sw_reset_all_apps(void) {
    @autoreleasepool {
        [g_lock lock];
        for (NSString *key in g_sessions) {
            SWTapSession *s = (SWTapSession *)[g_sessions[key] pointerValue];
            if (s) {
                atomic_store_explicit(&s->target_volume, 1.0f, memory_order_relaxed);
                atomic_store_explicit(&s->muted, false, memory_order_relaxed);
                if (!s->monitor_enabled && s->active) {
                    sw_teardown_session_audio_locked(s);
                }
            }
        }
        [g_lock unlock];
    }
}

int sw_list_output_devices(SWDeviceInfo *out_devices, int max_devices) {
    if (!out_devices || max_devices <= 0) return 0;

    @autoreleasepool {
        AudioDeviceID defaultID = kAudioObjectUnknown;
        sw_get_default_output_device_info(&defaultID, NULL, NULL);

        AudioObjectPropertyAddress addr = {
            kAudioHardwarePropertyDevices,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        UInt32 dataSize = 0;
        if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &addr, 0, NULL, &dataSize) != noErr || dataSize == 0) {
            return 0;
        }

        UInt32 count = dataSize / sizeof(AudioDeviceID);
        AudioDeviceID *devs = (AudioDeviceID *)malloc(dataSize);
        if (!devs) return 0;

        if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &dataSize, devs) != noErr) {
            free(devs);
            return 0;
        }

        int outCount = 0;
        for (UInt32 i = 0; i < count && outCount < max_devices; ++i) {
            AudioDeviceID devID = devs[i];

            // Check output stream count
            AudioObjectPropertyAddress streamAddr = {
                kAudioDevicePropertyStreams,
                kAudioDevicePropertyScopeOutput,
                kAudioObjectPropertyElementMain
            };
            UInt32 streamSize = 0;
            if (AudioObjectGetPropertyDataSize(devID, &streamAddr, 0, NULL, &streamSize) != noErr || streamSize == 0) {
                continue;
            }

            // Skip our own aggregate devices
            CFStringRef nameRef = NULL;
            UInt32 nameSize = sizeof(nameRef);
            AudioObjectPropertyAddress nameAddr = {
                kAudioObjectPropertyName,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            if (AudioObjectGetPropertyData(devID, &nameAddr, 0, NULL, &nameSize, &nameRef) != noErr || !nameRef) {
                continue;
            }
            NSString *name = (__bridge_transfer NSString *)nameRef;
            if ([name hasPrefix:@"SoundWave-"]) {
                continue;
            }

            CFStringRef uidRef = NULL;
            UInt32 uidSize = sizeof(uidRef);
            AudioObjectPropertyAddress uidAddr = {
                kAudioDevicePropertyDeviceUID,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            AudioObjectGetPropertyData(devID, &uidAddr, 0, NULL, &uidSize, &uidRef);
            NSString *uid = uidRef ? (__bridge_transfer NSString *)uidRef : @"";

            SWDeviceInfo *info = &out_devices[outCount++];
            memset(info, 0, sizeof(SWDeviceInfo));
            info->device_id = devID;
            strncpy(info->uid, uid.UTF8String, sizeof(info->uid) - 1);
            strncpy(info->name, name.UTF8String, sizeof(info->name) - 1);
            info->is_default = (devID == defaultID);
            info->is_output = true;
        }

        free(devs);
        return outCount;
    }
}

void sw_get_master_state(SWMasterState *out_state) {
    if (!out_state) return;
    memset(out_state, 0, sizeof(SWMasterState));

    @autoreleasepool {
        AudioDeviceID devID = kAudioObjectUnknown;
        NSString *uid = nil;
        NSString *name = nil;
        if (!sw_get_default_output_device_info(&devID, &uid, &name)) {
            out_state->volume = 1.0f;
            return;
        }

        out_state->default_device_id = devID;
        if (uid) strncpy(out_state->default_device_uid, uid.UTF8String, sizeof(out_state->default_device_uid) - 1);
        if (name) strncpy(out_state->default_device_name, name.UTF8String, sizeof(out_state->default_device_name) - 1);

        Float32 vol = 1.0f;
        UInt32 volSize = sizeof(vol);
        AudioObjectPropertyAddress volAddr = {
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            kAudioDevicePropertyScopeOutput,
            kAudioObjectPropertyElementMain
        };
        if (AudioObjectGetPropertyData(devID, &volAddr, 0, NULL, &volSize, &vol) == noErr) {
            out_state->volume = vol;
        } else {
            out_state->volume = 1.0f;
        }

        UInt32 muted = 0;
        UInt32 muteSize = sizeof(muted);
        AudioObjectPropertyAddress muteAddr = {
            kAudioDevicePropertyMute,
            kAudioDevicePropertyScopeOutput,
            kAudioObjectPropertyElementMain
        };
        if (AudioObjectGetPropertyData(devID, &muteAddr, 0, NULL, &muteSize, &muted) == noErr) {
            out_state->muted = (muted != 0);
        }

        out_state->has_permission = g_has_ever_heard_audio;
    }
}

int sw_set_master_volume(float volume) {
    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.0f) volume = 1.0f;
    AudioDeviceID devID = kAudioObjectUnknown;
    if (!sw_get_default_output_device_info(&devID, NULL, NULL)) return -1;

    Float32 vol = volume;
    AudioObjectPropertyAddress volAddr = {
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    OSStatus err = AudioObjectSetPropertyData(devID, &volAddr, 0, NULL, sizeof(vol), &vol);
    return err == noErr ? 0 : (int)err;
}

int sw_set_master_mute(bool muted) {
    AudioDeviceID devID = kAudioObjectUnknown;
    if (!sw_get_default_output_device_info(&devID, NULL, NULL)) return -1;

    UInt32 val = muted ? 1 : 0;
    AudioObjectPropertyAddress muteAddr = {
        kAudioDevicePropertyMute,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    OSStatus err = AudioObjectSetPropertyData(devID, &muteAddr, 0, NULL, sizeof(val), &val);
    return err == noErr ? 0 : (int)err;
}

int sw_set_default_output_device(uint32_t device_id) {
    AudioDeviceID devID = (AudioDeviceID)device_id;
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    OSStatus err = AudioObjectSetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, sizeof(devID), &devID);
    return err == noErr ? 0 : (int)err;
}

char *sw_get_app_icon_base64(int32_t pid, const char *bundle_id) {
    @autoreleasepool {
        NSImage *icon = nil;
        if (pid > 0) {
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            if (app && app.icon) {
                icon = app.icon;
            }
        }
        if (!icon && bundle_id && strlen(bundle_id) > 0) {
            NSString *bid = [NSString stringWithUTF8String:bundle_id];
            NSURL *appURL = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:bid];
            if (appURL) {
                icon = [[NSWorkspace sharedWorkspace] iconForFile:appURL.path];
            }
        }
        if (!icon) {
            return NULL;
        }

        NSSize targetSize = NSMakeSize(64, 64);
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL
                          pixelsWide:(NSInteger)targetSize.width
                          pixelsHigh:(NSInteger)targetSize.height
                       bitsPerSample:8
                     samplesPerPixel:4
                            hasAlpha:YES
                            isPlanar:NO
                      colorSpaceName:NSCalibratedRGBColorSpace
                         bytesPerRow:0
                        bitsPerPixel:0];
        if (!rep) return NULL;
        rep.size = targetSize;

        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSGraphicsContext setCurrentContext:ctx];
        ctx.imageInterpolation = NSImageInterpolationHigh;
        [icon drawInRect:NSMakeRect(0, 0, targetSize.width, targetSize.height)
                fromRect:NSZeroRect
               operation:NSCompositingOperationCopy
                fraction:1.0];
        [NSGraphicsContext restoreGraphicsState];

        NSData *pngData = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!pngData || pngData.length == 0) return NULL;

        NSString *b64 = [pngData base64EncodedStringWithOptions:0];
        if (!b64) return NULL;

        const char *utf8 = b64.UTF8String;
        size_t len = strlen(utf8);
        char *copy = (char *)malloc(len + 1);
        if (!copy) return NULL;
        memcpy(copy, utf8, len + 1);
        return copy;
    }
}

void sw_free_string(char *s) {
    if (s) free(s);
}
