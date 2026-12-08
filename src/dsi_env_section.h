// Internal: puts the functions that follow into the code section whose bytes are hashed into the
// secure env key (see dsi_env_code_hash in dsi_env.c). Patching or inline-hooking any of them
// changes the key, so decryption fails instead of revealing values. Clang only (NDK, Xcode).
#ifndef DSI_ENV_SECTION_H_
#define DSI_ENV_SECTION_H_

#if defined(__clang__)
#if defined(__APPLE__)
#pragma clang section text = "__TEXT,__dsienv,regular,pure_instructions"
#else
#pragma clang section text = "dsienv_text"
#endif
#define DSI_ENV_HAS_CODE_SECTION 1
#endif

#endif  // DSI_ENV_SECTION_H_
