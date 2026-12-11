#ifndef SOUNDWAVE_ENGINE_DARWIN_H
#define SOUNDWAVE_ENGINE_DARWIN_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SW_MAX_BANDS 8
#define SW_MAX_APPS 64
#define SW_MAX_DEVICES 32
#define SW_MAX_PROCS_PER_APP 32

typedef struct {
    char id[256];            // bundleID or "pid:<pid>"
    char name[256];          // display name
    char bundle_id[256];     // bundle identifier
    int32_t pid;             // main PID
    uint32_t proc_ids[SW_MAX_PROCS_PER_APP];
    int32_t proc_count;
    bool is_running;         // currently outputting audio
    bool is_tapped;          // active process tap attached
    float volume;            // 0.0 .. 1.5
    bool muted;
    float rms_left;          // 0.0 .. 1.0
    float rms_right;         // 0.0 .. 1.0
    float peak;              // 0.0 .. 1.0
    float bands[SW_MAX_BANDS]; // 8-band real-time energy
} SWAppInfo;

typedef struct {
    uint32_t device_id;
    char uid[256];
    char name[256];
    bool is_default;
    bool is_output;
} SWDeviceInfo;

typedef struct {
    float volume;            // 0.0 .. 1.0
    bool muted;
    uint32_t default_device_id;
    char default_device_uid[256];
    char default_device_name[256];
    bool has_permission;     // heuristic: true if tap succeeded and non-zero or tapped ok
} SWMasterState;

// Lifecycle
void sw_engine_init(void);
void sw_engine_shutdown(void);

// Enumeration
int sw_list_apps(SWAppInfo *out_apps, int max_apps);
int sw_list_output_devices(SWDeviceInfo *out_devices, int max_devices);
void sw_get_master_state(SWMasterState *out_state);

// Master controls
int sw_set_master_volume(float volume);
int sw_set_master_mute(bool muted);
int sw_set_default_output_device(uint32_t device_id);

// Per-app controls
int sw_set_app_volume(const char *app_id, float volume);
int sw_set_app_mute(const char *app_id, bool muted);
int sw_set_app_monitor(const char *app_id, bool enabled);
void sw_reset_all_apps(void);

// App icon (returns malloc'd base64 PNG string, caller must free with sw_free_string)
char *sw_get_app_icon_base64(int32_t pid, const char *bundle_id);
void sw_free_string(char *s);

#ifdef __cplusplus
}
#endif

#endif // SOUNDWAVE_ENGINE_DARWIN_H
