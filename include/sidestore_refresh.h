#ifndef SIDESTORE_REFRESH_H
#define SIDESTORE_REFRESH_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Event JSON is emitted on a background thread.
 * The callback must copy event_json before returning; it owns the pointer only
 * for the duration of the call.
 */
typedef void (*sidestore_refresh_callback_t)(const char *event_json, void *context);

void sidestore_refresh_init(sidestore_refresh_callback_t callback, void *context);

/*
 * Request JSON:
 * {
 *   "apple_id": "you@example.com",
 *   "password": "optional-if-session-is-already-saved",
 *   "team_id": "optional",
 *   "keychain_service": "optional",
 *   "anisette_server": "https://ani.sidestore.io",
 *   "xcode_version": "26.0 (26A242)",
 *   "save_password": false
 * }
 *
 * Returns 0 when the request was accepted. Results and 2FA challenges arrive
 * through the callback as JSON events.
 */
int32_t sidestore_refresh_login(const char *request_json);

/*
 * Response JSON for a pending two-factor challenge:
 *   {"type":"code","code":"123456"}
 *   {"type":"trustedDevice"}
 *   {"type":"sms","phone_id":"..."}
 *   {"type":"voice","phone_id":"..."}
 *   {"type":"cancel"}
 */
int32_t sidestore_refresh_submit_two_factor(const char *response_json);

/*
 * Request JSON:
 * {
 *   "bundle_id": "optional; defaults to Bundle.main.bundleIdentifier",
 *   "team_id": "optional; defaults to the team saved at login",
 *   "udid": "optional; fetched from the device when omitted",
 *   "device_name": "optional",
 *   "device_type": "iphone|ipad|tvos|watch|vision",
 *
 *   "install": true,
 *   "pairing_file_content": "the pairing file string (not a path)",
 *   "pairing_file_path": "alternative to pairing_file_content",
 *   "mount_path": "optional local path used by minimuxer",
 *
 *   "keychain_service": "optional",
 *   "anisette_server": "https://ani.sidestore.io",
 *   "xcode_version": "26.0 (26A242)"
 * }
 *
 * With "install": false, the profile is returned as "profile_base64" and no
 * minimuxer connection is started. With "install": true (the default), the
 * profile is injected through misagent using Minimuxer.
 */
int32_t sidestore_refresh_start(const char *request_json);

#ifdef __cplusplus
}
#endif

#endif
