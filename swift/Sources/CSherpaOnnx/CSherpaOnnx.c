// CSherpaOnnx is a header-only target: the module map above imports the
// pinned sherpa-onnx c-api.h (v2.0.4, SHA-256 recorded in
// bench/voice/ASSETS.md). The real C structs and function prototypes come
// from the header; the dylib itself is loaded at runtime with dlopen/dlsym
// from SkyfallVoice. This placeholder source exists so the target produces
// an object file for the linker.