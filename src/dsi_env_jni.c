// JNI entry points for DsiEnv.kt, so Kotlin code can read secure env values without passing
// them through Dart. Android only; same functions and guard as the Dart side (dsi_env.h).
#if defined(__ANDROID__)
#include <jni.h>
#include <stdlib.h>
#include <string.h>

#include "dsi_env.h"

#define DSI_JNI(ret, name) \
  JNIEXPORT ret JNICALL Java_com_devamitkumartiwari_device_1safety_1info_features_env_DsiEnv_##name

DSI_JNI(jint, nativeInfo)(JNIEnv* env, jclass cls) {
  (void)env;
  (void)cls;
  return (jint)dsi_env_info();
}

// Returns the result code; out[0] receives the fired guard bits.
DSI_JNI(jint, nativeOpen)(JNIEnv* env, jclass cls, jint guard, jbyteArray binding,
                          jintArray out) {
  (void)cls;
  const jsize len = binding ? (*env)->GetArrayLength(env, binding) : 0;
  jbyte* bytes = len > 0 ? (*env)->GetByteArrayElements(env, binding, NULL) : NULL;
  uint32_t fired = 0;
  const int32_t code =
      dsi_env_open((uint32_t)guard, (const uint8_t*)bytes, (uint32_t)len, &fired);
  if (bytes) (*env)->ReleaseByteArrayElements(env, binding, bytes, JNI_ABORT);
  const jint f = (jint)fired;
  if (out && (*env)->GetArrayLength(env, out) > 0) (*env)->SetIntArrayRegion(env, out, 0, 1, &f);
  return code;
}

// Returns the value, or null with meta[0] = code; meta[1] = flags, meta[2] = fired bits.
DSI_JNI(jbyteArray, nativeGet)(JNIEnv* env, jclass cls, jbyteArray name, jintArray meta) {
  (void)cls;
  jint m[3] = {DSI_ENV_INVALID, 0, 0};
  jbyteArray result = NULL;
  const jsize name_len = name ? (*env)->GetArrayLength(env, name) : 0;
  jbyte* name_bytes = name_len > 0 ? (*env)->GetByteArrayElements(env, name, NULL) : NULL;
  if (name_bytes) {
    uint32_t flags = 0, fired = 0;
    int32_t size = dsi_env_get((const uint8_t*)name_bytes, (uint32_t)name_len, NULL, 0, &flags,
                               &fired);
    if (size >= 0) {
      uint8_t* buf = dsi_env_buf_new((uint32_t)size);
      int32_t got = buf ? dsi_env_get((const uint8_t*)name_bytes, (uint32_t)name_len, buf,
                                      (uint32_t)size, &flags, &fired)
                        : DSI_ENV_INVALID;
      if (got >= 0 && got <= size) {
        result = (*env)->NewByteArray(env, got);
        if (result) (*env)->SetByteArrayRegion(env, result, 0, got, (const jbyte*)buf);
        m[0] = got;
      } else {
        m[0] = got < 0 ? got : DSI_ENV_INVALID;
      }
      dsi_env_buf_free(buf, (uint32_t)size);
    } else {
      m[0] = size;
    }
    m[1] = (jint)flags;
    m[2] = (jint)fired;
    (*env)->ReleaseByteArrayElements(env, name, name_bytes, JNI_ABORT);
  }
  if (meta && (*env)->GetArrayLength(env, meta) >= 3) (*env)->SetIntArrayRegion(env, meta, 0, 3, m);
  return result;
}
#else
// Keeps the translation unit non-empty on other platforms.
typedef int dsi_env_jni_unused;
#endif
