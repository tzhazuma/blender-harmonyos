# GHOST OHOS backend architecture

OpenHarmony does not let a native library create a top-level window on its own:
the compositor surface is owned by ArkUI and handed to native code through an
**XComponent**. The GHOST OHOS backend therefore has two halves:

```
ArkTS page                        NAPI module (libghost_ohos.so)             GHOST (libblender.so)
──────────                        ──────────────────────────────             ────────────────────
XComponent({ id: 'blender',  ──▶  GHOST_OHOS_NAPI.cc :: Init()                GHOST_SystemOHOS
  type: 'surface',                unwraps __NATIVE_XCOMPONENT_OBJ__           ├─ processEvents()
  libraryname: 'ghost_ohos' })    registers callbacks:                        │   queue → GHOST events
                                  OnSurfaceCreated/Changed/Destroyed          ├─ createWindow()  ─▶ GHOST_WindowOHOS
                                  DispatchTouchEvent / Mouse / Key            │      └─ GHOST_ContextEGL (GLES 3.x)
                                        │                                   │            eglCreateWindowSurface(
                                        ▼                                   │              OHNativeWindow*)
                                  GHOST_OHOS_bridge.cc  ◀── C API ───────────┤
                                  (mutex-protected event queue,              │
                                   surface info, key mapping)                └─ pushEvent() → WM
```

## Surface hand-off

ArkUI gives the NAPI module an `OH_NativeXComponent*` (`napi_unwrap` of
`__NATIVE_XCOMPONENT_OBJ__`). When the surface is ready, `OnSurfaceCreated`
receives `void *window`, which is an `OHNativeWindow*` (`struct NativeWindow*`).
The glue calls:

```c
GHOST_OHOS_surface_created(window, width, height);
```

`GHOST_OHOS_bridge.cc` stores it in a thread-safe surface record and enqueues a
`SurfaceCreated` event. On Blender's main thread `GHOST_SystemOHOS::processEvents()`
copies the handle into `GHOST_WindowOHOS` (recreating the EGL window surface if
needed) and pushes `GHOST_kEventWindowSize`.

Alternative path (surface id only): ArkTS or native code can obtain a
`surfaceId` from `OH_NativeWindow_GetSurfaceId()` and call the exported JS
function `surfaceCreatedFromId(surfaceId, width, height)`; the bridge calls
`OH_NativeWindow_CreateNativeWindowFromSurfaceId()` and owns the resulting
`OHNativeWindow*`.

If Blender runs before ArkUI delivers a surface (background start, tests), the
window is created with `native_window = nullptr`; `GHOST_ContextEGL` then
creates an **EGL pbuffer** surface (`EGL_PBUFFER_BIT`, 1×1) and keeps working
offscreen until a real surface arrives.

## EGL / GLES

`GHOST_WindowOHOS::newDrawingContext()` constructs `GHOST_ContextEGL` with:

- `EGLNativeWindowType(native_window_)` (`struct NativeWindow*`, because the
  OHOS EGL headers define `EGLNativeWindowType` under `OHOS_PLATFORM`)
- `EGL_DEFAULT_DISPLAY`
- `EGL_OPENGL_ES_API`, requesting ES 3.2, then 3.1, 3.0, then 2.0.

On `__OHOS__` the context implementation includes `<EGL/egl.h>`,
`<EGL/eglext.h>`, `<GLES3/gl3.h>` directly instead of epoxy, uses native
`eglQueryString` for version/extension checks, and falls back to
`eglGetPlatformDisplay(EGL_PLATFORM_OHOS_KHR, EGL_DEFAULT_DISPLAY, nullptr)`.
The render loop's `swapBuffers` goes through `eglSwapBuffers` on the native
window surface (which presents to the ArkUI XComponent via the OHOS render
service).

## Input

`GHOST_OHOS_NAPI.cc` registers:

- `OH_NativeXComponent_Callback` (surface + `DispatchTouchEvent`)
- `OH_NativeXComponent_MouseEvent_Callback` (`DispatchMouseEvent`)
- `OH_NativeXComponent_RegisterKeyEventCallback`

and translates them into `GHOST_OHOS_on_pointer`, `GHOST_OHOS_on_wheel`,
`GHOST_OHOS_on_key` and `GHOST_OHOS_on_text`. `GHOST_SystemOHOS::processEvents()`
maps them to `GHOST_EventCursor`, `GHOST_EventButton`, `GHOST_EventWheel`,
`GHOST_EventKey` on the active window, and tracks `GHOST_ModifierKeys` /
`GHOST_Buttons`. OHOS key codes (`KEY_A = 2017` ... `KEY_Z = 2042`,
`KEY_DPAD_*`, `KEY_CTRL_LEFT`, etc.) are mapped by `GHOST_OHOS_map_keycode()`.

## ArkTS usage sketch

```ts
// entry/src/main/ets/pages/Index.ets
import { surfaceCreatedFromId } from 'libghost_ohos.so';

@Entry
@Component
struct Index {
  build() {
    Column() {
      XComponent({
        id: 'blender',
        type: XComponentType.SURFACE,
        libraryname: 'ghost_ohos',
      })
        .onLoad(() => {
          // Optional surface-id path if you don't rely on OnSurfaceCreated.
          // surfaceCreatedFromId(surfaceId, widthPx, heightPx);
        })
        .width('100%').height('100%')
    }
  }
}
```

`libghost_ohos.so` is produced by compiling `GHOST_OHOS_NAPI.cc` with the OHOS
NDK Clang and linking it against `libblender.so` (for the `GHOST_OHOS_*`
symbols), `libace_napi.z.so`, `libace_ndk.z.so` and `libnative_window.so`.
That module build + `.hap` packaging is future work — see
`docs/build-status.md` §3–4.

## Files

| File | Role |
| --- | --- |
| `GHOST_SystemOHOS.hh/.cc` | `GHOST_System` implementation, event queue → GHOST events, offscreen context |
| `GHOST_WindowOHOS.hh/.cc` | `GHOST_Window` implementation, EGL surface lifecycle, bounds/state/cursor stubs |
| `GHOST_OHOS_bridge.h/.cc` | C ABI + thread-safe event queue linking NAPI glue to GHOST |
| `GHOST_OHOS_NAPI.cc` | ArkUI XComponent NAPI glue module |
| `GHOST_ContextEGL.hh/.cc` | shared EGL context, extended with native OHOS path |
