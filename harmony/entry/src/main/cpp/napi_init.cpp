// Blender on OpenHarmony: NAPI wrapper around cross-compiled Blender libraries.
//
// Linked Blender code (aarch64-unknown-linux-ohos, musl, OHOS NDK Clang 15):
//   - bf_blenlib: BLI Delaunay 2D CDT, Perlin noise / fBm, 2D convex hull, math
//   - bf_dna:     Blender DNA layouts
//   - bf_intern_ghost: GHOST OHOS bridge + GHOST_ContextEGL (native EGL/GLES path)
//
// The renderer uses GHOST_ContextEGL (from libbf_intern_ghost.a) on the
// OHNativeWindow handed over by ArkUI's XComponent, generates a terrain mesh
// with Blender's meshintersect::delaunay_2d_calc + noise::perlin, and draws it
// with GLES 3.

#include "napi/native_api.h"

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <native_window/external_window.h>

#include <GLES3/gl3.h>
#include <EGL/egl.h>

#include "BLI_convexhull_2d.hh"
#include "BLI_delaunay_2d.hh"
#include "BLI_noise.hh"
#include "GHOST_ContextEGL.hh"
#include "GHOST_OHOS_bridge.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

using namespace blender;

namespace {

std::mutex g_mutex;
void *g_native_window = nullptr;
int g_surface_w = 0;
int g_surface_h = 0;
GHOST_ContextEGL *g_ctx = nullptr;
bool g_gl_ready = false;
bool g_wireframe = false;
bool g_mesh_dirty = false;
std::string g_last_error;
std::string g_gl_info = "(GL not initialized)";

GLuint g_prog = 0;
GLuint g_line_prog = 0;
GLuint g_vao = 0;
GLuint g_vbo_pos = 0;
GLuint g_vbo_nrm = 0;
GLuint g_ibo = 0;
GLuint g_line_vao = 0;
GLuint g_line_vbo = 0;
GLuint g_line_ibo = 0;

struct MeshData {
  std::vector<float> pos;
  std::vector<float> nrm;
  std::vector<uint32_t> idx;
  std::vector<uint32_t> lines;
  int verts = 0;
  int tris = 0;
  int hull2d = 0;
  double area = 0.0;
  float ymin = 0.0f;
  float ymax = 0.0f;
  double gen_ms = 0.0;
};
MeshData g_mesh;

float g_azim = 0.75f;
float g_elev = 0.55f;
float g_dist = 3.1f;
uint64_t g_frames = 0;

inline float hash01(uint32_t x)
{
  x ^= x >> 16;
  x *= 0x7feb352dU;
  x ^= x >> 15;
  x *= 0x846ca68bU;
  x ^= x >> 16;
  return float(x & 0xFFFFFFu) / float(0xFFFFFFu);
}

// ---------------------------------------------------------------------------
// Minimal column-major 4x4 matrix helpers
// ---------------------------------------------------------------------------
struct Mat4 {
  float m[16];
};

Mat4 mat4_identity()
{
  Mat4 r;
  memset(r.m, 0, sizeof(r.m));
  r.m[0] = r.m[5] = r.m[10] = r.m[15] = 1.0f;
  return r;
}

Mat4 mat4_mul(const Mat4 &a, const Mat4 &b)
{
  Mat4 r;
  for (int c = 0; c < 4; c++) {
    for (int rr = 0; rr < 4; rr++) {
      float s = 0.0f;
      for (int k = 0; k < 4; k++) {
        s += a.m[k * 4 + rr] * b.m[c * 4 + k];
      }
      r.m[c * 4 + rr] = s;
    }
  }
  return r;
}

Mat4 mat4_perspective(float fovy_rad, float aspect, float znear, float zfar)
{
  Mat4 r;
  memset(r.m, 0, sizeof(r.m));
  const float f = 1.0f / tanf(fovy_rad * 0.5f);
  r.m[0] = f / aspect;
  r.m[5] = f;
  r.m[10] = (zfar + znear) / (znear - zfar);
  r.m[11] = -1.0f;
  r.m[14] = (2.0f * zfar * znear) / (znear - zfar);
  return r;
}

Mat4 mat4_look_at(float ex, float ey, float ez, float cx, float cy, float cz)
{
  float fx = cx - ex, fy = cy - ey, fz = cz - ez;
  float fl = sqrtf(fx * fx + fy * fy + fz * fz);
  fx /= fl; fy /= fl; fz /= fl;
  float upx = 0.0f, upy = 1.0f, upz = 0.0f;
  float sx = fy * upz - fz * upy;
  float sy = fz * upx - fx * upz;
  float sz = fx * upy - fy * upx;
  float sl = sqrtf(sx * sx + sy * sy + sz * sz);
  sx /= sl; sy /= sl; sz /= sl;
  float ux = sy * fz - sz * fy;
  float uy = sz * fx - sx * fz;
  float uz = sx * fy - sy * fx;
  Mat4 r;
  r.m[0] = sx; r.m[1] = ux; r.m[2] = -fx; r.m[3] = 0.0f;
  r.m[4] = sy; r.m[5] = uy; r.m[6] = -fy; r.m[7] = 0.0f;
  r.m[8] = sz; r.m[9] = uz; r.m[10] = -fz; r.m[11] = 0.0f;
  r.m[12] = -(sx * ex + sy * ey + sz * ez);
  r.m[13] = -(ux * ex + uy * ey + uz * ez);
  r.m[14] = (fx * ex + fy * ey + fz * ez);
  r.m[15] = 1.0f;
  return r;
}

// ---------------------------------------------------------------------------
// Shaders (GLES 3.0)
// ---------------------------------------------------------------------------
const char *kShaderVS =
    "#version 300 es\n"
    "layout(location=0) in vec3 aPos;\n"
    "layout(location=1) in vec3 aNrm;\n"
    "uniform mat4 uMVP;\n"
    "out vec3 vNrm;\n"
    "out float vH;\n"
    "void main() {\n"
    "  gl_Position = uMVP * vec4(aPos, 1.0);\n"
    "  vNrm = aNrm;\n"
    "  vH = aPos.y;\n"
    "}\n";

const char *kShaderFS =
    "#version 300 es\n"
    "precision mediump float;\n"
    "in vec3 vNrm;\n"
    "in float vH;\n"
    "uniform vec3 uLightDir;\n"
    "out vec4 oColor;\n"
    "void main() {\n"
    "  vec3 n = normalize(vNrm);\n"
    "  float ndl = max(dot(n, normalize(uLightDir)), 0.0);\n"
    "  float sky = 0.5 + 0.5 * n.y;\n"
    "  float t = clamp(vH * 0.85 + 0.5, 0.0, 1.0);\n"
    "  vec3 low = vec3(0.08, 0.28, 0.42);\n"
    "  vec3 mid = vec3(0.42, 0.60, 0.36);\n"
    "  vec3 high = vec3(0.94, 0.96, 0.99);\n"
    "  vec3 base = t < 0.55 ? mix(low, mid, t / 0.55) : mix(mid, high, (t - 0.55) / 0.45);\n"
    "  vec3 c = base * (0.20 + 0.80 * ndl) + vec3(0.05, 0.06, 0.09) * sky;\n"
    "  oColor = vec4(c, 1.0);\n"
    "}\n";

const char *kLineVS =
    "#version 300 es\n"
    "layout(location=0) in vec3 aPos;\n"
    "uniform mat4 uMVP;\n"
    "void main() { gl_Position = uMVP * vec4(aPos, 1.0); }\n";

const char *kLineFS =
    "#version 300 es\n"
    "precision mediump float;\n"
    "uniform vec4 uColor;\n"
    "out vec4 oColor;\n"
    "void main() { oColor = uColor; }\n";

GLuint compile_shader(GLenum type, const char *src)
{
  GLuint s = glCreateShader(type);
  glShaderSource(s, 1, &src, nullptr);
  glCompileShader(s);
  GLint ok = 0;
  glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
  if (!ok) {
    char log[512];
    glGetShaderInfoLog(s, sizeof(log), nullptr, log);
    g_last_error = std::string("shader compile failed: ") + log;
    glDeleteShader(s);
    return 0;
  }
  return s;
}

GLuint link_program(const char *vs, const char *fs)
{
  GLuint v = compile_shader(GL_VERTEX_SHADER, vs);
  GLuint f = compile_shader(GL_FRAGMENT_SHADER, fs);
  if (!v || !f) {
    return 0;
  }
  GLuint p = glCreateProgram();
  glAttachShader(p, v);
  glAttachShader(p, f);
  glLinkProgram(p);
  glDeleteShader(v);
  glDeleteShader(f);
  GLint ok = 0;
  glGetProgramiv(p, GL_LINK_STATUS, &ok);
  if (!ok) {
    char log[512];
    glGetProgramInfoLog(p, sizeof(log), nullptr, log);
    g_last_error = std::string("program link failed: ") + log;
    glDeleteProgram(p);
    return 0;
  }
  return p;
}

bool init_gl_locked()
{
  if (g_gl_ready) {
    return true;
  }
  if (!g_native_window) {
    g_last_error = "no native window";
    return false;
  }
  if (!g_ctx) {
    GHOST_ContextParams params = GHOST_CONTEXT_PARAMS_NONE;
    for (int minor = 2; minor >= 0 && !g_ctx; --minor) {
      GHOST_ContextEGL *candidate = new GHOST_ContextEGL(nullptr,
                                                         params,
                                                         EGLNativeWindowType(g_native_window),
                                                         EGL_DEFAULT_DISPLAY,
                                                         0,
                                                         3,
                                                         minor,
                                                         0,
                                                         0,
                                                         EGL_OPENGL_ES_API);
      if (candidate->initializeDrawingContext() == GHOST_kSuccess) {
        g_ctx = candidate;
      }
      else {
        delete candidate;
      }
    }
    if (!g_ctx) {
      g_last_error = "GHOST_ContextEGL initializeDrawingContext failed";
      return false;
    }
  }
  g_ctx->activateDrawingContext();

  g_prog = link_program(kShaderVS, kShaderFS);
  g_line_prog = link_program(kLineVS, kLineFS);
  if (!g_prog || !g_line_prog) {
    return false;
  }

  glGenVertexArrays(1, &g_vao);
  glGenBuffers(1, &g_vbo_pos);
  glGenBuffers(1, &g_vbo_nrm);
  glGenBuffers(1, &g_ibo);
  glGenVertexArrays(1, &g_line_vao);
  glGenBuffers(1, &g_line_vbo);
  glGenBuffers(1, &g_line_ibo);

  glBindVertexArray(g_vao);
  glBindBuffer(GL_ARRAY_BUFFER, g_vbo_pos);
  glEnableVertexAttribArray(0);
  glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 3 * sizeof(float), nullptr);
  glBindBuffer(GL_ARRAY_BUFFER, g_vbo_nrm);
  glEnableVertexAttribArray(1);
  glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 3 * sizeof(float), nullptr);
  glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, g_ibo);

  glBindVertexArray(g_line_vao);
  glBindBuffer(GL_ARRAY_BUFFER, g_line_vbo);
  glEnableVertexAttribArray(0);
  glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 3 * sizeof(float), nullptr);
  glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, g_line_ibo);
  glBindVertexArray(0);

  const char *renderer = reinterpret_cast<const char *>(glGetString(GL_RENDERER));
  const char *vendor = reinterpret_cast<const char *>(glGetString(GL_VENDOR));
  const char *version = reinterpret_cast<const char *>(glGetString(GL_VERSION));
  char buf[512];
  snprintf(buf,
           sizeof(buf),
           "%s | %s | %s",
           vendor ? vendor : "?",
           renderer ? renderer : "?",
           version ? version : "?");
  g_gl_info = buf;
  g_gl_ready = true;
  return true;
}

void upload_mesh_locked()
{
  if (!g_gl_ready) {
    return;
  }
  glBindVertexArray(g_vao);
  glBindBuffer(GL_ARRAY_BUFFER, g_vbo_pos);
  glBufferData(GL_ARRAY_BUFFER,
               GLsizeiptr(g_mesh.pos.size() * sizeof(float)),
               g_mesh.pos.data(),
               GL_STATIC_DRAW);
  glBindBuffer(GL_ARRAY_BUFFER, g_vbo_nrm);
  glBufferData(GL_ARRAY_BUFFER,
               GLsizeiptr(g_mesh.nrm.size() * sizeof(float)),
               g_mesh.nrm.data(),
               GL_STATIC_DRAW);
  glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, g_ibo);
  glBufferData(GL_ELEMENT_ARRAY_BUFFER,
               GLsizeiptr(g_mesh.idx.size() * sizeof(uint32_t)),
               g_mesh.idx.data(),
               GL_STATIC_DRAW);

  glBindVertexArray(g_line_vao);
  glBindBuffer(GL_ARRAY_BUFFER, g_line_vbo);
  glBufferData(GL_ARRAY_BUFFER,
               GLsizeiptr(g_mesh.pos.size() * sizeof(float)),
               g_mesh.pos.data(),
               GL_STATIC_DRAW);
  glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, g_line_ibo);
  glBufferData(GL_ELEMENT_ARRAY_BUFFER,
               GLsizeiptr(g_mesh.lines.size() * sizeof(uint32_t)),
               g_mesh.lines.data(),
               GL_STATIC_DRAW);
  glBindVertexArray(0);
  g_mesh_dirty = false;
}

// ---------------------------------------------------------------------------
// Terrain generation using Blender BLI
// ---------------------------------------------------------------------------
void generate_terrain_locked(int resolution, float height_scale, int seed, float jitter)
{
  const auto t0 = std::chrono::steady_clock::now();
  resolution = std::max(4, std::min(resolution, 96));

  // Input 2D points: jittered grid plus four corners (so the CDT hull is a square).
  std::vector<VecBase<double, 2>> input_pts;
  input_pts.reserve(size_t(resolution) * size_t(resolution) + 6);
  input_pts.push_back({-1.0, -1.0});
  input_pts.push_back({1.0, -1.0});
  input_pts.push_back({1.0, 1.0});
  input_pts.push_back({-1.0, 1.0});

  const float seed_f = float(seed % 1000) * 0.137f;
  const double jitter_amp = double(jitter) * 0.45 / double(resolution);
  for (int gy = 0; gy < resolution; gy++) {
    for (int gx = 0; gx < resolution; gx++) {
      const uint32_t h = uint32_t(gx * 73856093) ^ uint32_t(gy * 19349663) ^
                         uint32_t(uint32_t(seed) * 83492791u);
      const double ux = (double(gx) + 0.5) / double(resolution) * 2.0 - 1.0;
      const double uy = (double(gy) + 0.5) / double(resolution) * 2.0 - 1.0;
      const double dx = (double(hash01(h)) - 0.5) * 2.0 * jitter_amp;
      const double dy = (double(hash01(h ^ 0x9e3779b9u)) - 0.5) * 2.0 * jitter_amp;
      input_pts.push_back({std::max(-0.98, std::min(0.98, ux + dx)),
                           std::max(-0.98, std::min(0.98, uy + dy))});
    }
  }

  meshintersect::CDT_input<double> cdt_in;
  cdt_in.vert = Span<VecBase<double, 2>>(input_pts.data(), int64_t(input_pts.size()));
  cdt_in.epsilon = 0.0;
  meshintersect::CDT_result<double> result = meshintersect::delaunay_2d_calc<double>(
      cdt_in, CDT_FULL);

  const int nv = int(result.vert.size());
  MeshData mesh;
  mesh.pos.resize(size_t(nv) * 3);
  mesh.nrm.assign(size_t(nv) * 3, 0.0f);

  double ymin = 1e9, ymax = -1e9;
  for (int i = 0; i < nv; i++) {
    const float x = float(result.vert[i].x);
    const float z = float(result.vert[i].y);
    // Real Blender Perlin noise + fBm from bf_blenlib.
    const float p1 = noise::perlin(float2(x * 1.9f + seed_f, z * 1.9f - seed_f * 0.6f));
    const float p2 = noise::perlin(float2(x * 4.7f - seed_f * 0.3f, z * 4.7f + seed_f * 0.8f));
    const float fbm = noise::perlin_fbm(
        float2(x * 2.4f + seed_f, z * 2.4f - seed_f), 4.0f, 0.52f, 2.0f, true);
    const float ridge = 1.0f - fabsf(p1);
    const float h = (p1 * 0.42f + p2 * 0.18f + (fbm - 0.5f) * 0.55f + ridge * 0.22f - 0.28f) *
                    height_scale;
    mesh.pos[size_t(i) * 3 + 0] = x;
    mesh.pos[size_t(i) * 3 + 1] = h;
    mesh.pos[size_t(i) * 3 + 2] = z;
    if (h < ymin) ymin = h;
    if (h > ymax) ymax = h;
  }

  // Tessellate CDT faces into triangles (CDT_FULL yields triangles).
  double area = 0.0;
  for (int fi = 0; fi < int(result.face.size()); fi++) {
    const Vector<int> &face = result.face[fi];
    for (int k = 1; k + 1 < int(face.size()); k++) {
      int a = face[0];
      int b = face[k];
      int c = face[k + 1];
      if (a < 0 || b < 0 || c < 0 || a >= nv || b >= nv || c >= nv) {
        continue;
      }
      const float *pa = &mesh.pos[size_t(a) * 3];
      const float *pb = &mesh.pos[size_t(b) * 3];
      const float *pc = &mesh.pos[size_t(c) * 3];
      const float e1x = pb[0] - pa[0], e1y = pb[1] - pa[1], e1z = pb[2] - pa[2];
      const float e2x = pc[0] - pa[0], e2y = pc[1] - pa[1], e2z = pc[2] - pa[2];
      float nx = e1y * e2z - e1z * e2y;
      float ny = e1z * e2x - e1x * e2z;
      float nz = e1x * e2y - e1y * e2x;
      if (ny < 0.0f) {
        std::swap(b, c);
        nx = -nx; ny = -ny; nz = -nz;
      }
      mesh.idx.push_back(uint32_t(a));
      mesh.idx.push_back(uint32_t(b));
      mesh.idx.push_back(uint32_t(c));
      mesh.lines.push_back(uint32_t(a)); mesh.lines.push_back(uint32_t(b));
      mesh.lines.push_back(uint32_t(b)); mesh.lines.push_back(uint32_t(c));
      mesh.lines.push_back(uint32_t(c)); mesh.lines.push_back(uint32_t(a));
      mesh.nrm[size_t(a) * 3 + 0] += nx; mesh.nrm[size_t(a) * 3 + 1] += ny; mesh.nrm[size_t(a) * 3 + 2] += nz;
      mesh.nrm[size_t(b) * 3 + 0] += nx; mesh.nrm[size_t(b) * 3 + 1] += ny; mesh.nrm[size_t(b) * 3 + 2] += nz;
      mesh.nrm[size_t(c) * 3 + 0] += nx; mesh.nrm[size_t(c) * 3 + 1] += ny; mesh.nrm[size_t(c) * 3 + 2] += nz;
      area += 0.5 * double(sqrtf(nx * nx + ny * ny + nz * nz));
    }
  }
  for (int i = 0; i < nv; i++) {
    float *n = &mesh.nrm[size_t(i) * 3];
    const float len = sqrtf(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
    if (len > 1e-12f) {
      n[0] /= len; n[1] /= len; n[2] /= len;
    }
    else {
      n[0] = 0.0f; n[1] = 1.0f; n[2] = 0.0f;
    }
  }

  // Blender's 2D convex hull on the input points (used for the stats display).
  Vector<float2> hull_pts;
  hull_pts.reserve(input_pts.size());
  for (const auto &p : input_pts) {
    hull_pts.append(float2(float(p.x), float(p.y)));
  }
  std::vector<int> hull_idx(input_pts.size());
  mesh.hull2d = BLI_convexhull_2d(hull_pts.as_span(), hull_idx.data());

  const auto t1 = std::chrono::steady_clock::now();
  mesh.gen_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
  mesh.verts = nv;
  mesh.tris = int(mesh.idx.size() / 3);
  mesh.area = area;
  mesh.ymin = float(ymin);
  mesh.ymax = float(ymax);
  g_mesh = std::move(mesh);
  g_mesh_dirty = true;
}

std::string stats_json_locked()
{
  char buf[512];
  snprintf(buf,
           sizeof(buf),
           "{\"ok\":%s,\"verts\":%d,\"tris\":%d,\"hull2d\":%d,\"area\":%.4f,"
           "\"ymin\":%.4f,\"ymax\":%.4f,\"genMs\":%.2f,\"ghostKeyA\":%d}",
           g_mesh.verts > 0 ? "true" : "false",
           g_mesh.verts,
           g_mesh.tris,
           g_mesh.hull2d,
           g_mesh.area,
           g_mesh.ymin,
           g_mesh.ymax,
           g_mesh.gen_ms,
           int(GHOST_OHOS_map_keycode(2017)));
  return buf;
}

// ---------------------------------------------------------------------------
// XComponent callbacks (ArkUI surface hand-off)
// ---------------------------------------------------------------------------
void OnSurfaceCreated(OH_NativeXComponent *component, void *window)
{
  uint64_t width = 0, height = 0;
  OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
  std::lock_guard<std::mutex> lock(g_mutex);
  g_native_window = window;
  g_surface_w = int(width);
  g_surface_h = int(height);
  // Feed the real GHOST OHOS bridge (compiled from bf_intern_ghost).
  GHOST_OHOS_surface_created(window, int32_t(width), int32_t(height));
  GHOST_OHOS_request_redraw(0);
}

void OnSurfaceChanged(OH_NativeXComponent *component, void *window)
{
  uint64_t width = 0, height = 0;
  OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
  std::lock_guard<std::mutex> lock(g_mutex);
  g_surface_w = int(width);
  g_surface_h = int(height);
  GHOST_OHOS_surface_changed(int32_t(width), int32_t(height));
}

void OnSurfaceDestroyed(OH_NativeXComponent * /*component*/, void * /*window*/)
{
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_ctx) {
    delete g_ctx;
    g_ctx = nullptr;
  }
  g_gl_ready = false;
  g_native_window = nullptr;
  g_surface_w = 0;
  g_surface_h = 0;
  GHOST_OHOS_surface_destroyed();
}

}  // namespace

// ---------------------------------------------------------------------------
// C ABI used by the NAPI wrappers
// ---------------------------------------------------------------------------
extern "C" {

const char *blender_version(void)
{
  return "Blender 5.3.0-alpha | OHOS aarch64 musl | bf_blenlib + bf_dna + bf_intern_ghost";
}

const char *blender_generate_terrain(int resolution, float height_scale, int seed, float jitter)
{
  static std::string result;
  std::lock_guard<std::mutex> lock(g_mutex);
  generate_terrain_locked(resolution, height_scale, seed, jitter);
  result = stats_json_locked();
  return result.c_str();
}

void blender_orbit(float dx, float dy)
{
  std::lock_guard<std::mutex> lock(g_mutex);
  g_azim -= dx * 0.008f;
  g_elev = std::max(-0.15f, std::min(1.45f, g_elev + dy * 0.008f));
}

void blender_zoom(float delta)
{
  std::lock_guard<std::mutex> lock(g_mutex);
  g_dist = std::max(1.4f, std::min(9.0f, g_dist * (1.0f - delta * 0.01f)));
}

void blender_reset_camera(void)
{
  std::lock_guard<std::mutex> lock(g_mutex);
  g_azim = 0.75f;
  g_elev = 0.55f;
  g_dist = 3.1f;
}

void blender_set_wireframe(int on)
{
  std::lock_guard<std::mutex> lock(g_mutex);
  g_wireframe = on != 0;
}

int blender_render_frame(void)
{
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!g_native_window || g_surface_w <= 0 || g_surface_h <= 0) {
    return 0;
  }
  if (!init_gl_locked()) {
    return -1;
  }
  if (g_mesh_dirty) {
    upload_mesh_locked();
  }
  g_ctx->activateDrawingContext();
  glViewport(0, 0, g_surface_w, g_surface_h);
  glEnable(GL_DEPTH_TEST);
  glDepthFunc(GL_LEQUAL);
  glEnable(GL_CULL_FACE);
  glCullFace(GL_BACK);
  glFrontFace(GL_CCW);
  glClearColor(0.035f, 0.045f, 0.068f, 1.0f);
  glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);

  const float aspect = float(g_surface_w) / float(g_surface_h);
  const Mat4 proj = mat4_perspective(50.0f * 3.14159265f / 180.0f, aspect, 0.05f, 60.0f);
  const float ce = cosf(g_elev), se = sinf(g_elev);
  const float ex = g_dist * ce * sinf(g_azim);
  const float ey = g_dist * se;
  const float ez = g_dist * ce * cosf(g_azim);
  const Mat4 view = mat4_look_at(ex, ey, ez, 0.0f, 0.0f, 0.0f);
  const Mat4 mvp = mat4_mul(proj, view);
  const float light[3] = {0.45f, 0.80f, 0.38f};

  if (!g_mesh.idx.empty()) {
    glUseProgram(g_prog);
    glUniformMatrix4fv(glGetUniformLocation(g_prog, "uMVP"), 1, GL_FALSE, mvp.m);
    glUniform3fv(glGetUniformLocation(g_prog, "uLightDir"), 1, light);
    glEnable(GL_POLYGON_OFFSET_FILL);
    glPolygonOffset(1.0f, 1.0f);
    glBindVertexArray(g_vao);
    glDrawElements(GL_TRIANGLES,
                   GLsizei(g_mesh.idx.size()),
                   GL_UNSIGNED_INT,
                   nullptr);
    glDisable(GL_POLYGON_OFFSET_FILL);

    if (g_wireframe && !g_mesh.lines.empty()) {
      glDisable(GL_CULL_FACE);
      glEnable(GL_BLEND);
      glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
      glUseProgram(g_line_prog);
      glUniformMatrix4fv(glGetUniformLocation(g_line_prog, "uMVP"), 1, GL_FALSE, mvp.m);
      const float line_color[4] = {0.92f, 0.96f, 1.0f, 0.32f};
      glUniform4fv(glGetUniformLocation(g_line_prog, "uColor"), 1, line_color);
      glLineWidth(1.0f);
      glBindVertexArray(g_line_vao);
      glDrawElements(GL_LINES,
                     GLsizei(g_mesh.lines.size()),
                     GL_UNSIGNED_INT,
                     nullptr);
      glDisable(GL_BLEND);
      glEnable(GL_CULL_FACE);
    }
    glBindVertexArray(0);
  }

  g_ctx->swapBufferRelease();
  g_frames++;
  return 1;
}

const char *blender_status_json(void)
{
  static std::string out;
  std::lock_guard<std::mutex> lock(g_mutex);
  char buf[768];
  snprintf(buf,
           sizeof(buf),
           "{\"surface\":%s,\"width\":%d,\"height\":%d,\"frames\":%llu,\"gl\":\"%s\","
           "\"lastError\":\"%s\",\"ghostWindow\":%s,\"ghostSurfaceW\":%d,\"ghostSurfaceH\":%d}",
           g_native_window ? "true" : "false",
           g_surface_w,
           g_surface_h,
           (unsigned long long)g_frames,
           g_gl_info.c_str(),
           g_last_error.c_str(),
           GHOST_OHOS_get_native_window() != nullptr ? "true" : "false",
           0,
           0);
  out = buf;
  return out.c_str();
}

int blender_map_keycode(int ohos_keycode)
{
  return int(GHOST_OHOS_map_keycode(ohos_keycode));
}

}  // extern "C"

// ---------------------------------------------------------------------------
// NAPI wrappers
// ---------------------------------------------------------------------------
namespace {

std::string arg_string(napi_env env, napi_value v)
{
  size_t len = 0;
  if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) {
    return std::string();
  }
  std::string s(len, '\0');
  size_t copied = 0;
  napi_get_value_string_utf8(env, v, &s[0], len, &copied);
  s.resize(copied);
  return s;
}

double arg_number(napi_env env, napi_value v, double def)
{
  double out = def;
  if (napi_get_value_double(env, v, &out) != napi_ok) {
    return def;
  }
  return out;
}

napi_value make_string(napi_env env, const std::string &s)
{
  napi_value out = nullptr;
  napi_create_string_utf8(env, s.c_str(), s.size(), &out);
  return out;
}

napi_value NVersion(napi_env env, napi_callback_info /*info*/)
{
  return make_string(env, blender_version());
}

napi_value NGenerateTerrain(napi_env env, napi_callback_info info)
{
  size_t argc = 4;
  napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  int res = argc > 0 ? int(arg_number(env, args[0], 28)) : 28;
  float hs = argc > 1 ? float(arg_number(env, args[1], 0.95)) : 0.95f;
  int seed = argc > 2 ? int(arg_number(env, args[2], 7)) : 7;
  float jitter = argc > 3 ? float(arg_number(env, args[3], 0.9)) : 0.9f;
  return make_string(env, blender_generate_terrain(res, hs, seed, jitter));
}

napi_value NOrbit(napi_env env, napi_callback_info info)
{
  size_t argc = 2;
  napi_value args[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  blender_orbit(argc > 0 ? float(arg_number(env, args[0], 0.0)) : 0.0f,
                argc > 1 ? float(arg_number(env, args[1], 0.0)) : 0.0f);
  napi_value undef = nullptr;
  napi_get_undefined(env, &undef);
  return undef;
}

napi_value NZoom(napi_env env, napi_callback_info info)
{
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  blender_zoom(argc > 0 ? float(arg_number(env, args[0], 0.0)) : 0.0f);
  napi_value undef = nullptr;
  napi_get_undefined(env, &undef);
  return undef;
}

napi_value NResetCamera(napi_env env, napi_callback_info /*info*/)
{
  blender_reset_camera();
  napi_value undef = nullptr;
  napi_get_undefined(env, &undef);
  return undef;
}

napi_value NWireframe(napi_env env, napi_callback_info info)
{
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  blender_set_wireframe(argc > 0 ? int(arg_number(env, args[0], 0.0)) : 0);
  napi_value undef = nullptr;
  napi_get_undefined(env, &undef);
  return undef;
}

napi_value NRenderFrame(napi_env env, napi_callback_info /*info*/)
{
  int rc = blender_render_frame();
  napi_value out = nullptr;
  napi_create_int32(env, rc, &out);
  return out;
}

napi_value NStatus(napi_env env, napi_callback_info /*info*/)
{
  return make_string(env, blender_status_json());
}

napi_value NMapKeycode(napi_env env, napi_callback_info info)
{
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  int code = argc > 0 ? int(arg_number(env, args[0], 0)) : 0;
  napi_value out = nullptr;
  napi_create_int32(env, blender_map_keycode(code), &out);
  return out;
}

}  // namespace

extern "C" __attribute__((visibility("default"))) napi_value Init(napi_env env,
                                                                 napi_value exports)
{
  napi_value export_instance = nullptr;
  if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &export_instance) == napi_ok) {
    OH_NativeXComponent *component = nullptr;
    if (napi_unwrap(env, export_instance, reinterpret_cast<void **>(&component)) == napi_ok &&
        component != nullptr)
    {
      static OH_NativeXComponent_Callback callback = {};
      callback.OnSurfaceCreated = OnSurfaceCreated;
      callback.OnSurfaceChanged = OnSurfaceChanged;
      callback.OnSurfaceDestroyed = OnSurfaceDestroyed;
      callback.DispatchTouchEvent = nullptr;
      OH_NativeXComponent_RegisterCallback(component, &callback);
    }
  }

  static napi_property_descriptor desc[] = {
      {"version", nullptr, NVersion, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"generateTerrain", nullptr, NGenerateTerrain, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"orbit", nullptr, NOrbit, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"zoom", nullptr, NZoom, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"resetCamera", nullptr, NResetCamera, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setWireframe", nullptr, NWireframe, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"renderFrame", nullptr, NRenderFrame, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"status", nullptr, NStatus, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"mapKeycode", nullptr, NMapKeycode, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}
