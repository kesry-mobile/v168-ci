// V168：EmulationStation 的 EGL 垫片和 EGL 配置探测程序（同一份源码，编译两次）。
//
// 背景（2026-12-25 实机）：GPU 这条路是通的 —— sway 用 panfrost 建立了 GLES2 渲染器
// （「GL renderer: Mali-T720 MC2 (Panfrost)」），但 EmulationStation 每次启动都报
// 「Couldn't find matching EGL config」。它向 EGL 要的配置是（Renderer_GLES30.cpp 的 setupWindow，
// 经 SDL 转成 eglChooseConfig 的条件）：红绿蓝各 8 位、模板缓冲 8 位、可渲染 GLES3、窗口表面。
// 哪一项在这台机器上找不到匹配，只能上机探测。
//
//   -DSHIM  → libv168-eglshim.so.1：一个转发用的 EGL 库。SDL 允许用环境变量 SDL_VIDEO_EGL_DRIVER
//            指定加载哪个 EGL 库（它会用 dlopen 打开、再用 dlsym 按名字取 EGL 函数），所以这里导出
//            SDL 会按名字取的那 21 个函数，原样转给真正的 libEGL.so.1；只有 eglChooseConfig 不同：
//            按原条件一个配置都找不到时，逐项放宽条件（去掉模板缓冲、改成只要求 GLES2、……）再找，
//            并把是哪一项不满足写进内核日志。图形仍然由 GPU 画。
//   -DPROBE → v168-eglprobe：连上 sway，列出 EGL 提供的配置，并分别统计「原条件」和各个放宽条件
//            能找到多少个配置，再试着建立一个 GLES 上下文、打印 GL_RENDERER。
//
// 不依赖目标系统的头文件：EGL 的类型、常量和函数原型都在这里手写。
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef void *EGLDisplay;
typedef void *EGLConfig;
typedef void *EGLContext;
typedef void *EGLSurface;
typedef void *EGLClientBuffer;
typedef void *EGLNativeDisplayType;
typedef void *EGLNativeWindowType;
typedef void *EGLNativePixmapType;
typedef int EGLint;
typedef unsigned int EGLBoolean;
typedef unsigned int EGLenum;
typedef void (*__eglMustCastToProperFunctionPointerType)(void);

#define EGL_SUCCESS 0x3000
#define EGL_FALSE 0
#define EGL_TRUE 1
#define EGL_NO_DISPLAY ((EGLDisplay)0)
#define EGL_OPENGL_ES_API 0x30A0
#define EGL_OPENGL_API 0x30A2
#define EGL_CLIENT_EXTENSIONS 0x3055
#define EGL_BUFFER_SIZE 0x3020
#define EGL_ALPHA_SIZE 0x3021
#define EGL_BLUE_SIZE 0x3022
#define EGL_GREEN_SIZE 0x3023
#define EGL_RED_SIZE 0x3024
#define EGL_DEPTH_SIZE 0x3025
#define EGL_STENCIL_SIZE 0x3026
#define EGL_CONFIG_CAVEAT 0x3027
#define EGL_CONFIG_ID 0x3028
#define EGL_NATIVE_VISUAL_ID 0x302E
#define EGL_SURFACE_TYPE 0x3033
#define EGL_NONE 0x3038
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_CONFORMANT 0x3042
#define EGL_COLOR_BUFFER_TYPE 0x303F
#define EGL_RGB_BUFFER 0x308E
#define EGL_CONTEXT_CLIENT_VERSION 0x3098
#define EGL_WINDOW_BIT 0x0004
#define EGL_PBUFFER_BIT 0x0001
#define EGL_OPENGL_ES_BIT 0x0001
#define EGL_OPENGL_ES2_BIT 0x0004
#define EGL_OPENGL_BIT 0x0008
#define EGL_OPENGL_ES3_BIT_KHR 0x0040
#define EGL_PLATFORM_WAYLAND_EXT 0x31D8
#define EGL_CONTEXT_MAJOR_VERSION_KHR 0x30D8
#define EGL_CONTEXT_MINOR_VERSION_KHR 0x30FB
#define GL_VENDOR 0x1F00
#define GL_RENDERER 0x1F01
#define GL_VERSION 0x1F02

#define EGL_NO_CONFIG_KHR ((EGLConfig)0)

/* EGL 函数原型（REAL() 用 __typeof__ 取它们的类型；eglGetConfigs 只有声明，由探测程序按名字取） */
EGLBoolean eglBindAPI(EGLenum api);
EGLBoolean eglChooseConfig(EGLDisplay dpy, const EGLint *attrib_list, EGLConfig *configs, EGLint config_size, EGLint *num_config);
EGLContext eglCreateContext(EGLDisplay dpy, EGLConfig config, EGLContext share, const EGLint *attrib_list);
EGLSurface eglCreatePbufferSurface(EGLDisplay dpy, EGLConfig config, const EGLint *attrib_list);
EGLSurface eglCreateWindowSurface(EGLDisplay dpy, EGLConfig config, EGLNativeWindowType win, const EGLint *attrib_list);
EGLBoolean eglDestroyContext(EGLDisplay dpy, EGLContext ctx);
EGLBoolean eglDestroySurface(EGLDisplay dpy, EGLSurface surface);
EGLBoolean eglGetConfigAttrib(EGLDisplay dpy, EGLConfig config, EGLint attribute, EGLint *value);
EGLDisplay eglGetDisplay(EGLNativeDisplayType display);
EGLint eglGetError(void);
EGLBoolean eglGetConfigs(EGLDisplay dpy, EGLConfig *configs, EGLint config_size, EGLint *num_config);
EGLDisplay eglGetPlatformDisplay(EGLenum platform, void *native_display, const EGLint *attrib_list);
__eglMustCastToProperFunctionPointerType eglGetProcAddress(const char *procname);
EGLBoolean eglInitialize(EGLDisplay dpy, EGLint *major, EGLint *minor);
EGLBoolean eglMakeCurrent(EGLDisplay dpy, EGLSurface draw, EGLSurface read, EGLContext ctx);
EGLenum eglQueryAPI(void);
const char *eglQueryString(EGLDisplay dpy, EGLint name);
EGLBoolean eglSwapBuffers(EGLDisplay dpy, EGLSurface surface);
EGLBoolean eglSwapInterval(EGLDisplay dpy, EGLint interval);
EGLBoolean eglTerminate(EGLDisplay dpy);
EGLBoolean eglWaitGL(void);
EGLBoolean eglWaitNative(EGLint engine);

#define REAL_LIB "libEGL.so.1"

static void *real_lib;

static void v168_log(const char *fmt, ...)
{
    static int kmsg = -2;
    va_list ap;
    char buf[1024];
    int n;

    va_start(ap, fmt);
    n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0)
        return;
    fprintf(stderr, "v168-egl: %s\n", buf);
    if (kmsg == -2)
        kmsg = open("/dev/kmsg", O_WRONLY | O_APPEND | O_CLOEXEC);
    if (kmsg >= 0) {
        char line[1200];
        int m = snprintf(line, sizeof(line), "v168-egl: %s\n", buf);
        if (m > 0) {
            ssize_t r = write(kmsg, line, (size_t)m);
            (void)r;
        }
    }
}

/* 打开真正的 libEGL.so.1 并按名字取函数 */
static void *real_fn(const char *name)
{
    if (!real_lib) {
        real_lib = dlopen(REAL_LIB, RTLD_NOW | RTLD_LOCAL);
        if (!real_lib)
            v168_log("dlopen %s failed: %s", REAL_LIB, dlerror());
    }
    return real_lib ? dlsym(real_lib, name) : NULL;
}

#define REAL(name) ((__typeof__(&name))real_fn(#name))

/* ------------------------------------------------------------------ */
/* 配置条件的整理：把 (key, value) 列表复制一份，并按需去掉或改写某几项 */

struct relax {
    const char *name;
    int drop_stencil;   /* 去掉 EGL_STENCIL_SIZE */
    int renderable;     /* 非 0：把 EGL_RENDERABLE_TYPE 改成这个值 */
    int drop_surface;   /* 去掉 EGL_SURFACE_TYPE */
    int minimal;        /* 非 0：忽略其余条件，只用 RGB888 + GLES2 + 窗口表面 */
};

static const struct relax relaxations[] = {
    {"drop EGL_STENCIL_SIZE", 1, 0, 0},
    {"EGL_RENDERABLE_TYPE = EGL_OPENGL_ES2_BIT", 0, EGL_OPENGL_ES2_BIT, 0},
    {"drop EGL_STENCIL_SIZE + EGL_OPENGL_ES2_BIT", 1, EGL_OPENGL_ES2_BIT, 0},
    {"drop EGL_STENCIL_SIZE + EGL_SURFACE_TYPE", 1, 0, 1},
    {"drop EGL_STENCIL_SIZE + EGL_OPENGL_ES2_BIT + EGL_SURFACE_TYPE", 1, EGL_OPENGL_ES2_BIT, 1},
    {"minimal RGB888 + EGL_OPENGL_ES2_BIT", 0, 0, 0, 1},
};
#define RELAX_COUNT (int)(sizeof(relaxations) / sizeof(relaxations[0]))

/* 返回写入的项数；放不下时返回 -1 */
static int build_attribs(const EGLint *src, const struct relax *r, EGLint *dst, int cap)
{
    static const EGLint min_attribs[] = {EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8,
                                         EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_NONE};
    int n = 0, i;
    if (r && r->minimal) {
        if (cap < (int)(sizeof(min_attribs) / sizeof(min_attribs[0])))
            return -1;
        memcpy(dst, min_attribs, sizeof(min_attribs));
        return (int)(sizeof(min_attribs) / sizeof(min_attribs[0]));
    }
    for (i = 0; src && src[i] != EGL_NONE; i += 2) {
        EGLint key = src[i], val = src[i + 1];
        if (n + 2 > cap)
            return -1;
        if (r) {
            if (r->drop_stencil && key == EGL_STENCIL_SIZE)
                continue;
            if (r->drop_surface && key == EGL_SURFACE_TYPE)
                continue;
            if (r->renderable && key == EGL_RENDERABLE_TYPE)
                val = r->renderable;
        }
        dst[n++] = key;
        dst[n++] = val;
    }
    if (n + 1 > cap)
        return -1;
    dst[n++] = EGL_NONE;
    return n;
}

static void describe_attribs(const EGLint *a, char *out, size_t cap)
{
    size_t used = 0;
    int i;
    out[0] = 0;
    for (i = 0; a && a[i] != EGL_NONE && used + 40 < cap; i += 2) {
        const char *key = "?";
        switch (a[i]) {
        case EGL_RED_SIZE: key = "RED"; break;
        case EGL_GREEN_SIZE: key = "GREEN"; break;
        case EGL_BLUE_SIZE: key = "BLUE"; break;
        case EGL_ALPHA_SIZE: key = "ALPHA"; break;
        case EGL_DEPTH_SIZE: key = "DEPTH"; break;
        case EGL_STENCIL_SIZE: key = "STENCIL"; break;
        case EGL_RENDERABLE_TYPE: key = "RENDERABLE"; break;
        case EGL_SURFACE_TYPE: key = "SURFACE_TYPE"; break;
        case EGL_CONFIG_CAVEAT: key = "CAVEAT"; break;
        default: break;
        }
        used += (size_t)snprintf(out + used, cap - used, "%s=%d ", key, a[i + 1]);
    }
}

typedef EGLBoolean (*choose_config_fn)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);

/* 用原条件找不到配置时，逐项放宽再找。找到时返回 1 并在 *chosen 里说明用了哪一项。 */
static int choose_with_fallback(choose_config_fn choose, EGLDisplay dpy, const EGLint *attrib_list,
                                EGLConfig *configs, EGLint config_size, EGLint *num_config,
                                const char **chosen, EGLint *found)
{
    EGLint a[128];
    int k, n;
    char desc[512];

    *chosen = NULL;
    *found = 0;
    for (k = 0; k < RELAX_COUNT; k++) {
        EGLint got = 0;
        EGLBoolean ok;
        n = build_attribs(attrib_list, &relaxations[k], a, (int)(sizeof(a) / sizeof(a[0])));
        if (n < 0) {
            v168_log("attribute list too long, giving up");
            return 0;
        }
        ok = choose(dpy, a, configs, config_size, &got);
        if (ok == EGL_TRUE && got > 0) {
            *chosen = relaxations[k].name;
            *found = got;
            if (num_config)
                *num_config = got;
            return 1;
        }
    }
    describe_attribs(attrib_list, desc, sizeof(desc));
    v168_log("eglChooseConfig: no EGL config for [%s] even after relaxing the request", desc);
    return 0;
}

/* ------------------------------------------------------------------ */
/* SDL 按名字从 EGL 库里取的函数：全部原样转发 */

EGLBoolean eglBindAPI(EGLenum api)
{
    EGLBoolean (*f)(EGLenum) = REAL(eglBindAPI);
    return f ? f(api) : EGL_FALSE;
}

EGLBoolean eglChooseConfig(EGLDisplay dpy, const EGLint *attrib_list, EGLConfig *configs,
                           EGLint config_size, EGLint *num_config)
{
    EGLBoolean (*f)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *) = REAL(eglChooseConfig);
    EGLBoolean ok;
    EGLint got = 0;

    if (!f)
        return EGL_FALSE;
    ok = f(dpy, attrib_list, configs, config_size, &got);
    if (ok != EGL_TRUE || got > 0 || !attrib_list) {
        if (num_config)
            *num_config = got;
        return ok;
    }
    {
        static int reported;
        char desc[512];
        const char *chosen = NULL;
        EGLint found = 0;
        if (!reported) {
            reported = 1;
            describe_attribs(attrib_list, desc, sizeof(desc));
            v168_log("eglChooseConfig: no EGL config matches [%s]; trying relaxed requests", desc);
        }
        if (choose_with_fallback(f, dpy, attrib_list, configs, config_size, &found, &chosen, &found)) {
            v168_log("eglChooseConfig: using a config found with '%s' (%d configs)", chosen, found);
            if (num_config)
                *num_config = found;
            return EGL_TRUE;
        }
        if (num_config)
            *num_config = 0;
        return ok;
    }
}

EGLContext eglCreateContext(EGLDisplay dpy, EGLConfig config, EGLContext share, const EGLint *attrib_list)
{
    EGLContext (*f)(EGLDisplay, EGLConfig, EGLContext, const EGLint *) = REAL(eglCreateContext);
    return f ? f(dpy, config, share, attrib_list) : NULL;
}

EGLSurface eglCreatePbufferSurface(EGLDisplay dpy, EGLConfig config, const EGLint *attrib_list)
{
    EGLSurface (*f)(EGLDisplay, EGLConfig, const EGLint *) = REAL(eglCreatePbufferSurface);
    return f ? f(dpy, config, attrib_list) : NULL;
}

EGLSurface eglCreateWindowSurface(EGLDisplay dpy, EGLConfig config, EGLNativeWindowType win,
                                  const EGLint *attrib_list)
{
    EGLSurface (*f)(EGLDisplay, EGLConfig, EGLNativeWindowType, const EGLint *) = REAL(eglCreateWindowSurface);
    return f ? f(dpy, config, win, attrib_list) : NULL;
}

EGLBoolean eglDestroyContext(EGLDisplay dpy, EGLContext ctx)
{
    EGLBoolean (*f)(EGLDisplay, EGLContext) = REAL(eglDestroyContext);
    return f ? f(dpy, ctx) : EGL_FALSE;
}

EGLBoolean eglDestroySurface(EGLDisplay dpy, EGLSurface surface)
{
    EGLBoolean (*f)(EGLDisplay, EGLSurface) = REAL(eglDestroySurface);
    return f ? f(dpy, surface) : EGL_FALSE;
}

EGLBoolean eglGetConfigAttrib(EGLDisplay dpy, EGLConfig config, EGLint attribute, EGLint *value)
{
    EGLBoolean (*f)(EGLDisplay, EGLConfig, EGLint, EGLint *) = REAL(eglGetConfigAttrib);
    return f ? f(dpy, config, attribute, value) : EGL_FALSE;
}

EGLDisplay eglGetDisplay(EGLNativeDisplayType display)
{
    EGLDisplay (*f)(EGLNativeDisplayType) = REAL(eglGetDisplay);
    return f ? f(display) : EGL_NO_DISPLAY;
}

EGLint eglGetError(void)
{
    EGLint (*f)(void) = REAL(eglGetError);
    return f ? f() : EGL_SUCCESS;
}

EGLDisplay eglGetPlatformDisplay(EGLenum platform, void *native_display, const EGLint *attrib_list)
{
    EGLDisplay (*f)(EGLenum, void *, const EGLint *) = REAL(eglGetPlatformDisplay);
    return f ? f(platform, native_display, attrib_list) : EGL_NO_DISPLAY;
}

__eglMustCastToProperFunctionPointerType eglGetProcAddress(const char *procname)
{
    __eglMustCastToProperFunctionPointerType (*f)(const char *) = REAL(eglGetProcAddress);
    return f ? f(procname) : NULL;
}

EGLBoolean eglInitialize(EGLDisplay dpy, EGLint *major, EGLint *minor)
{
    EGLBoolean (*f)(EGLDisplay, EGLint *, EGLint *) = REAL(eglInitialize);
    return f ? f(dpy, major, minor) : EGL_FALSE;
}

EGLBoolean eglMakeCurrent(EGLDisplay dpy, EGLSurface draw, EGLSurface read, EGLContext ctx)
{
    EGLBoolean (*f)(EGLDisplay, EGLSurface, EGLSurface, EGLContext) = REAL(eglMakeCurrent);
    return f ? f(dpy, draw, read, ctx) : EGL_FALSE;
}

EGLenum eglQueryAPI(void)
{
    EGLenum (*f)(void) = REAL(eglQueryAPI);
    return f ? f() : 0;
}

const char *eglQueryString(EGLDisplay dpy, EGLint name)
{
    const char *(*f)(EGLDisplay, EGLint) = REAL(eglQueryString);
    return f ? f(dpy, name) : NULL;
}

EGLBoolean eglSwapBuffers(EGLDisplay dpy, EGLSurface surface)
{
    EGLBoolean (*f)(EGLDisplay, EGLSurface) = REAL(eglSwapBuffers);
    return f ? f(dpy, surface) : EGL_FALSE;
}

EGLBoolean eglSwapInterval(EGLDisplay dpy, EGLint interval)
{
    EGLBoolean (*f)(EGLDisplay, EGLint) = REAL(eglSwapInterval);
    return f ? f(dpy, interval) : EGL_FALSE;
}

EGLBoolean eglTerminate(EGLDisplay dpy)
{
    EGLBoolean (*f)(EGLDisplay) = REAL(eglTerminate);
    return f ? f(dpy) : EGL_FALSE;
}

EGLBoolean eglWaitGL(void)
{
    EGLBoolean (*f)(void) = REAL(eglWaitGL);
    return f ? f() : EGL_FALSE;
}

EGLBoolean eglWaitNative(EGLint engine)
{
    EGLBoolean (*f)(EGLint) = REAL(eglWaitNative);
    return f ? f(engine) : EGL_FALSE;
}

/* ------------------------------------------------------------------ */

#ifdef PROBE

typedef void *wl_display_ptr;
typedef EGLBoolean (*get_configs_fn)(EGLDisplay, EGLConfig *, EGLint, EGLint *);
typedef void *(*get_string_fn)(EGLint);

static void print_exts(const char *tag, const char *s)
{
    int i;
    printf("%s:", tag);
    if (!s) {
        printf(" (null)\n");
        return;
    }
    /* 逐项换行，方便阅读 */
    for (i = 0; s[i];) {
        int j = i;
        while (s[j] && s[j] != ' ')
            j++;
        printf(" %.*s", j - i, s + i);
        i = j;
        while (s[i] == ' ')
            i++;
    }
    printf("\n");
}

static int count_configs(choose_config_fn choose, EGLDisplay dpy, const EGLint *attribs, const char *label,
                         const char *prefix)
{
    EGLint n = 0;
    EGLBoolean ok = choose(dpy, attribs, NULL, 0, &n);
    printf("%s%s: %d%s\n", prefix, label, ok == EGL_TRUE ? n : -1, ok == EGL_TRUE ? "" : " (eglChooseConfig failed)");
    return ok == EGL_TRUE ? n : -1;
}

int main(int argc, char **argv)
{
    void *wl;
    wl_display_ptr (*wl_connect)(const char *);
    void (*wl_disconnect)(wl_display_ptr);
    wl_display_ptr disp;
    EGLDisplay dpy;
    EGLint major = 0, minor = 0, total = 0, i;
    const char *client_ext;
    __eglMustCastToProperFunctionPointerType (*gpa)(const char *);
    EGLDisplay (*gpd)(EGLenum, void *, const EGLint *);
    EGLBoolean (*bind)(EGLenum);
    EGLBoolean (*init)(EGLDisplay, EGLint *, EGLint *);
    const char *(*qs)(EGLDisplay, EGLint);
    get_configs_fn get_configs;
    choose_config_fn choose;
    EGLBoolean (*cfg_attrib)(EGLDisplay, EGLConfig, EGLint, EGLint *);
    EGLContext (*create_ctx)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
    EGLBoolean (*make_current)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);

    (void)argc;
    (void)argv;
    setvbuf(stdout, NULL, _IONBF, 0);

    wl = dlopen("libwayland-client.so.0", RTLD_NOW);
    if (!wl)
        wl = dlopen("libwayland-client.so", RTLD_NOW);
    if (!wl) {
        printf("dlopen libwayland-client failed: %s\n", dlerror());
        return 2;
    }
    wl_connect = (__typeof__(wl_connect))dlsym(wl, "wl_display_connect");
    wl_disconnect = (__typeof__(wl_disconnect))dlsym(wl, "wl_display_disconnect");
    if (!wl_connect)
        return 2;
    disp = wl_connect(NULL);
    if (!disp) {
        printf("wl_display_connect failed (WAYLAND_DISPLAY=%s XDG_RUNTIME_DIR=%s)\n",
               getenv("WAYLAND_DISPLAY") ? getenv("WAYLAND_DISPLAY") : "(unset)",
               getenv("XDG_RUNTIME_DIR") ? getenv("XDG_RUNTIME_DIR") : "(unset)");
        return 1;
    }
    printf("wayland: connected\n");

    gpa = REAL(eglGetProcAddress);
    bind = REAL(eglBindAPI);
    init = REAL(eglInitialize);
    qs = REAL(eglQueryString);
    client_ext = qs ? qs(EGL_NO_DISPLAY, EGL_CLIENT_EXTENSIONS) : NULL;
    print_exts("client extensions", client_ext);
    gpd = NULL;
    if (client_ext && gpa && strstr(client_ext, "EGL_EXT_platform_wayland"))
        gpd = (__typeof__(gpd))gpa("eglGetPlatformDisplayEXT");
    if (!gpd)
        gpd = REAL(eglGetPlatformDisplay);
    if (gpd) {
        dpy = gpd(EGL_PLATFORM_WAYLAND_EXT, disp, NULL);
    } else {
        EGLDisplay (*gd)(EGLNativeDisplayType) = REAL(eglGetDisplay);
        dpy = gd(disp);
    }
    if (dpy == EGL_NO_DISPLAY) {
        printf("eglGetPlatformDisplay(wayland) failed\n");
        return 1;
    }
    if (!init || init(dpy, &major, &minor) != EGL_TRUE) {
        printf("eglInitialize failed\n");
        return 1;
    }
    printf("EGL version: %d.%d\n", major, minor);
    printf("EGL vendor: %s\n", qs(dpy, 0x3053));
    printf("EGL version string: %s\n", qs(dpy, 0x3054));
    print_exts("display extensions", qs(dpy, 0x3055));
    if (bind)
        bind(EGL_OPENGL_ES_API);

    get_configs = REAL(eglGetConfigs);
    choose = REAL(eglChooseConfig);
    cfg_attrib = REAL(eglGetConfigAttrib);
    if (!get_configs || !choose || !cfg_attrib) {
        printf("missing eglGetConfigs / eglChooseConfig / eglGetConfigAttrib\n");
        return 1;
    }
    if (get_configs(dpy, NULL, 0, &total) != EGL_TRUE)
        total = 0;
    printf("configs on this display: %d\n", total);
    {
        EGLConfig cfgs[64];
        EGLint n = 0;
        if (total > 0 && get_configs(dpy, cfgs, (EGLint)(sizeof(cfgs) / sizeof(cfgs[0])), &n) == EGL_TRUE) {
            printf("config id | R G B A | depth stencil | renderable | surface | caveat | visual\n");
            for (i = 0; i < n && i < 64; i++) {
                EGLint r = 0, g = 0, b = 0, a = 0, d = 0, s = 0, rt = 0, st = 0, cv = 0, id = 0, vid = 0;
                cfg_attrib(dpy, cfgs[i], EGL_CONFIG_ID, &id);
                cfg_attrib(dpy, cfgs[i], EGL_RED_SIZE, &r);
                cfg_attrib(dpy, cfgs[i], EGL_GREEN_SIZE, &g);
                cfg_attrib(dpy, cfgs[i], EGL_BLUE_SIZE, &b);
                cfg_attrib(dpy, cfgs[i], EGL_ALPHA_SIZE, &a);
                cfg_attrib(dpy, cfgs[i], EGL_DEPTH_SIZE, &d);
                cfg_attrib(dpy, cfgs[i], EGL_STENCIL_SIZE, &s);
                cfg_attrib(dpy, cfgs[i], EGL_RENDERABLE_TYPE, &rt);
                cfg_attrib(dpy, cfgs[i], EGL_SURFACE_TYPE, &st);
                cfg_attrib(dpy, cfgs[i], EGL_CONFIG_CAVEAT, &cv);
                cfg_attrib(dpy, cfgs[i], EGL_NATIVE_VISUAL_ID, &vid);
                printf("%9d | %d %d %d %d | %5d %7d | 0x%x | 0x%x | %d | 0x%x\n", id, r, g, b, a, d, s, rt, st, cv, vid);
            }
        }
    }

    /* EmulationStation 的原条件（SDL_EGL_PrivateChooseConfig 的写法） */
    {
        EGLint exact[] = {EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_STENCIL_SIZE, 8,
                          EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR, EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_NONE};
        EGLint any_config[] = {EGL_NONE};
        EGLint k;
        int n_exact __attribute__((unused));
        char desc[512];
        printf("--- requests ---\n");
        count_configs(choose, dpy, any_config, "no requirements (all configs)", "ALL: ");
        n_exact = count_configs(choose, dpy, exact, "EmulationStation: RGB888 + stencil 8 + GLES3 + window", "EXACT: ");
        for (k = 0; k < RELAX_COUNT; k++) {
            EGLint a[128];
            char label[128];
            if (build_attribs(exact, &relaxations[k], a, (int)(sizeof(a) / sizeof(a[0]))) < 0)
                continue;
            snprintf(label, sizeof(label), "%s", relaxations[k].name);
            {
                char prefix[32];
                snprintf(prefix, sizeof(prefix), "RELAXED %d: ", (int)k + 1);
                count_configs(choose, dpy, a, label, prefix);
            }
        }
        describe_attribs(exact, desc, sizeof(desc));
        printf("exact attributes: %s\n", desc);
    }

    /* 建一个 GLES 上下文，看看是哪个渲染器（和 EmulationStation 一样的 3.2 → 3.1 → 3.0 顺序） */
    create_ctx = REAL(eglCreateContext);
    make_current = REAL(eglMakeCurrent);
    if (create_ctx && make_current) {
        static const int versions[4][2] = {{3, 2}, {3, 1}, {3, 0}, {2, 0}};
        const char *display_ext = qs ? qs(dpy, EGL_CLIENT_EXTENSIONS) : NULL;
        int has_khr = display_ext && strstr(display_ext, "EGL_KHR_create_context") != NULL;
        EGLint any[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_NONE};
        EGLConfig cfg0 = NULL;
        EGLint got = 0;
        int v;
        if (choose(dpy, any, &cfg0, 1, &got) != EGL_TRUE || got < 1)
            cfg0 = NULL;
        printf("context test config: %s\n", cfg0 ? "first GLES2 window config" : "EGL_NO_CONFIG_KHR (may be unsupported)");
        for (v = 0; v < 4; v++) {
            EGLint khr_attribs[] = {EGL_CONTEXT_MAJOR_VERSION_KHR, versions[v][0],
                                    EGL_CONTEXT_MINOR_VERSION_KHR, versions[v][1], EGL_NONE};
            EGLint old_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, versions[v][0], EGL_NONE};
            const EGLint *ctx_attribs = has_khr ? khr_attribs : old_attribs;
            EGLContext ctx = create_ctx(dpy, cfg0, NULL, ctx_attribs);
            if (ctx) {
                if (make_current(dpy, NULL, NULL, ctx) == EGL_TRUE) {
                    get_string_fn glGetString = (__typeof__(glGetString))gpa("glGetString");
                    printf("GLES context %d.%d created; GL_VENDOR: %s; GL_RENDERER: %s; GL_VERSION: %s\n",
                           versions[v][0], versions[v][1],
                           glGetString ? (const char *)glGetString(GL_VENDOR) : "?",
                           glGetString ? (const char *)glGetString(GL_RENDERER) : "?",
                           glGetString ? (const char *)glGetString(GL_VERSION) : "?");
                    make_current(dpy, NULL, NULL, NULL);
                } else {
                    printf("GLES context %d.%d created but eglMakeCurrent failed (0x%x)\n",
                           versions[v][0], versions[v][1], (unsigned)eglGetError());
                }
                REAL(eglDestroyContext)(dpy, ctx);
                break;
            }
            printf("GLES context %d.%d failed (0x%x)\n", versions[v][0], versions[v][1], (unsigned)eglGetError());
        }
    }
    return 0;
}

#endif /* PROBE */
