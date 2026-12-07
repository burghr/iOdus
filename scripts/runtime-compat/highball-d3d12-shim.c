/* The iOdus copy of Highball's d3d12.dll layer (tsshim) for D3DMetal.
 * Source: https://github.com/gauthierpiarrette/highball, spike/tsshim/d3d12.c
 * (Highball, GPL-3.0; the same license as iOdus), with additions in their own
 * headers: exception_chain.h, dxil_shadingrate.h, and msaa_alignment.h.
 * iOdus also changes the export name in highball-d3d12-shim.def: the layer is
 * "d3d12_iodus.dll" inside, so that Apple's d3d12.dll (renamed on disk to
 * d3d12_d3dmetal.dll, its content unchanged) keeps its own name. Apple's
 * license does not allow a change to Apple's files.
 * Thanks to the Highball project for this work. */

// tsshim: a d3d12.dll that sits in front of D3DMetal's and serves DirectX 12 timestamp queries.
//
// D3DMetal 3.0 has no timestamp queries: CreateQueryHeap hands back a heap, then EndQuery and
// ResolveQueryData for query type 2 log a refusal and do nothing, so a game that times its
// frames reads garbage and crashes (Guardians of the Galaxy, highball #63). This proxy loads
// the real D3DMetal d3d12.dll (HB_D3D12_REAL, a Windows path), forwards everything, and after
// D3D12CreateDevice patches four vtable slots: the device's CreateQueryHeap answers timestamp
// heaps itself, the command list's EndQuery stamps the CPU clock into that heap, its
// ResolveQueryData copies the stamps into the destination buffer through an upload ring, and
// the queue reports the CPU clock's frequency. Everything else is D3DMetal untouched.
//
// Two more gaps are closed the same way (both found on D3DMetal 4.0b2 with Forza Horizon 6,
// 2026-10-05, see the hooks for the measurements):
// - CheckFeatureSupport(D3D12_FEATURE_SHADER_MODEL) with a shader model D3DMetal does not know
//   returns E_INVALIDARG where a current Windows runtime answers with the highest model it
//   supports. The hook asks again with lower values and returns that answer.
// - ResolveSubresource from a multisampled depth texture into a colour texture ends in a Metal
//   assertion that aborts the thread. The hook drops the call (HB_TSSHIM_DEPTHRESOLVE=1 lets it
//   through, for a D3DMetal that has learned to do it).
//
// And one wrong result (D3DMetal 4.0b2 and 4.0b3, Forza Horizon 6, 2026-10-20):
// - Input layouts that place elements with D3D12_APPEND_ALIGNED_ELEMENT get them at the wrong
//   offsets, so a vertex shader reads another attribute's bytes. Pipelines are handed to D3DMetal
//   with those offsets written out explicitly, as D3D12's rules give them (HB_TSSHIM_APPEND_OFFSETS=0
//   passes the layouts through as the game wrote them).
//
// Build: x86_64-w64-mingw32-gcc -shared -O2 -Wall -static-libgcc -o d3d12.dll d3d12.c d3d12.def
// then stamp the "Wine builtin DLL" marker so WINEDLLPATH_PREPEND picks it up.
#define INITGUID
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <winternl.h>
#include "dxil_shadingrate.h"
#include "exception_chain.h"

static HMODULE real_dll;
static HINSTANCE self;
static int dbg, idle;
static UINT64 qpc_freq;
// Debug lines go to a file: a GUI-subsystem game started by Steam has no stderr handle on the
// Windows side, so fprintf(stderr) vanished (The Last Caretaker, 2026-09-19). C:\highball\logs is
// where Highball keeps the renderers' own logs inside the bottle.
static FILE *dbg_file;
static FILE *dbg_out(void)
{
    if (!dbg_file) {
        char path[MAX_PATH]; snprintf(path, sizeof path, "C:\\highball\\logs\\tsshim-%lu.log", (unsigned long)GetCurrentProcessId());
        dbg_file = fopen(path, "a");
        if (!dbg_file) dbg_file = stderr;
    }
    return dbg_file;
}
static CRITICAL_SECTION log_lock; static int log_lock_ready;
#define LOG(...) do { if (dbg) { if (!log_lock_ready) { InitializeCriticalSection(&log_lock); log_lock_ready = 1; } \
    EnterCriticalSection(&log_lock); FILE *f_ = dbg_out(); SYSTEMTIME st_; GetLocalTime(&st_); \
    fprintf(f_, "%02u:%02u:%02u.%03u tsshim[%lu]: ", st_.wHour, st_.wMinute, st_.wSecond, st_.wMilliseconds, (unsigned long)GetCurrentThreadId()); fprintf(f_, __VA_ARGS__); fputc('\n', f_); fflush(f_); LeaveCriticalSection(&log_lock); } } while (0)

// Wine tells builtin modules apart by name (the file name on Wine 10, the PE's internal export name
// on CrossOver's Wine 11), so a second "d3d12.dll" at another path comes back as this shim. Highball
// lays the real one out beside the shim as apd12.dll, export name patched to match, with its Mach-O
// half as x86_64-unix/apd12.so (InstalledEngine.timestampShimDir), and passes the path in
// HB_D3D12_REAL. The bare-name fallback below is for experiments only.
static HMODULE load_real(void)
{
    WCHAR path[1024];
    DWORD n;
    if (real_dll) return real_dll;
    n = GetEnvironmentVariableW(L"HB_D3D12_REAL", path, 1024);
    if (n && n < 1024) real_dll = LoadLibraryW(path);
    else real_dll = LoadLibraryW(L"d3d12_d3dmetal.dll");
    if (real_dll == self) { fprintf(stderr, "tsshim: the real d3d12.dll resolved to the shim itself\n"); real_dll = NULL; }
    if (!real_dll) fprintf(stderr, "tsshim: cannot load the real D3DMetal d3d12.dll (%ls, error %lu)\n", n ? path : L"d3d12_d3dmetal.dll", GetLastError());
    return real_dll;
}

// Forwarded exports: a jump through a pointer resolved at load, so no signature is guessed.
#define FORWARD(name) \
    static void *p_##name __attribute__((used)); \
    __asm__(".text\n.globl " #name "\n" #name ":\n\tjmp *p_" #name "(%rip)\n");
FORWARD(D3D12CoreCreateLayeredDevice)
FORWARD(D3D12CoreGetLayeredDeviceSize)
FORWARD(D3D12CoreRegisterLayers)
FORWARD(D3D12CreateRootSignatureDeserializer)
FORWARD(D3D12CreateVersionedRootSignatureDeserializer)
FORWARD(D3D12EnableExperimentalFeatures)
static void *p_D3D12GetDebugInterface;
FORWARD(D3D12SerializeRootSignature)
FORWARD(D3D12SerializeVersionedRootSignature)
FORWARD(GetBehaviorValue)
#define RESOLVE(name) do { p_##name = (void *)GetProcAddress(real_dll, #name); if (!p_##name) LOG("real d3d12.dll lacks %s", #name); } while (0)

// ---- the fake timestamp query heap -------------------------------------------------------

typedef struct FakeHeap {
    const ID3D12QueryHeapVtbl *lpVtbl;
    LONG ref;
    UINT count;
    UINT64 *values;
    ID3D12Device *device;
} FakeHeap;

static const ID3D12QueryHeapVtbl fake_heap_vtbl;
static int is_fake(ID3D12QueryHeap *h) { return h && h->lpVtbl == &fake_heap_vtbl; }

static HRESULT STDMETHODCALLTYPE fh_QueryInterface(ID3D12QueryHeap *iface, REFIID riid, void **out)
{
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &IID_IUnknown) || IsEqualGUID(riid, &IID_ID3D12Object) || IsEqualGUID(riid, &IID_ID3D12DeviceChild)
        || IsEqualGUID(riid, &IID_ID3D12Pageable) || IsEqualGUID(riid, &IID_ID3D12QueryHeap)) {
        InterlockedIncrement(&((FakeHeap *)iface)->ref); *out = iface; return S_OK;
    }
    *out = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE fh_AddRef(ID3D12QueryHeap *iface) { return InterlockedIncrement(&((FakeHeap *)iface)->ref); }
static ULONG STDMETHODCALLTYPE fh_Release(ID3D12QueryHeap *iface)
{
    FakeHeap *h = (FakeHeap *)iface; ULONG r = InterlockedDecrement(&h->ref);
    if (!r) { h->device->lpVtbl->Release(h->device); free(h->values); free(h); }
    return r;
}
static HRESULT STDMETHODCALLTYPE fh_GetPrivateData(ID3D12QueryHeap *iface, REFGUID guid, UINT *size, void *data) { if (size) *size = 0; return (HRESULT)0x887A0002L; /* DXGI_ERROR_NOT_FOUND */ }
static HRESULT STDMETHODCALLTYPE fh_SetPrivateData(ID3D12QueryHeap *iface, REFGUID guid, UINT size, const void *data) { return S_OK; }
static HRESULT STDMETHODCALLTYPE fh_SetPrivateDataInterface(ID3D12QueryHeap *iface, REFGUID guid, const IUnknown *data) { return S_OK; }
static HRESULT STDMETHODCALLTYPE fh_SetName(ID3D12QueryHeap *iface, LPCWSTR name) { return S_OK; }
static HRESULT STDMETHODCALLTYPE fh_GetDevice(ID3D12QueryHeap *iface, REFIID riid, void **out)
{
    FakeHeap *h = (FakeHeap *)iface; return h->device->lpVtbl->QueryInterface(h->device, riid, out);
}
static const ID3D12QueryHeapVtbl fake_heap_vtbl = {
    fh_QueryInterface, fh_AddRef, fh_Release, fh_GetPrivateData, fh_SetPrivateData, fh_SetPrivateDataInterface, fh_SetName, fh_GetDevice
};

// ---- the upload ring the stamps travel through ---------------------------------------------

#define RING_BYTES (8u << 20)
typedef struct Ring { ID3D12Device *device; ID3D12Resource *buffer; UINT8 *cpu; volatile LONG64 cursor; } Ring;
static Ring rings[4];
static CRITICAL_SECTION ring_lock;

static Ring *ring_for(ID3D12Device *dev)
{
    Ring *r = NULL; int i;
    EnterCriticalSection(&ring_lock);
    for (i = 0; i < 4 && !r; i++) if (rings[i].device == dev) r = &rings[i];
    for (i = 0; i < 4 && !r; i++) if (!rings[i].device) {
        D3D12_HEAP_PROPERTIES hp = { D3D12_HEAP_TYPE_UPLOAD, D3D12_CPU_PAGE_PROPERTY_UNKNOWN, D3D12_MEMORY_POOL_UNKNOWN, 0, 0 };
        D3D12_RESOURCE_DESC rd = { D3D12_RESOURCE_DIMENSION_BUFFER, 0, RING_BYTES, 1, 1, 1, DXGI_FORMAT_UNKNOWN, { 1, 0 }, D3D12_TEXTURE_LAYOUT_ROW_MAJOR, D3D12_RESOURCE_FLAG_NONE };
        ID3D12Resource *buf = NULL; void *cpu = NULL;
        if (SUCCEEDED(dev->lpVtbl->CreateCommittedResource(dev, &hp, D3D12_HEAP_FLAG_NONE, &rd, D3D12_RESOURCE_STATE_GENERIC_READ, NULL, &IID_ID3D12Resource, (void **)&buf))
            && SUCCEEDED(buf->lpVtbl->Map(buf, 0, NULL, &cpu))) {
            rings[i].device = dev; dev->lpVtbl->AddRef(dev);
            rings[i].buffer = buf; rings[i].cpu = cpu; rings[i].cursor = 0; r = &rings[i];
            LOG("upload ring of %u bytes created", RING_BYTES);
        } else { if (buf) buf->lpVtbl->Release(buf); LOG("upload ring creation failed"); }
        break;
    }
    LeaveCriticalSection(&ring_lock);
    return r;
}

static UINT64 now_ticks(void) { LARGE_INTEGER c; QueryPerformanceCounter(&c); return (UINT64)c.QuadPart; }

// ---- the hooks -----------------------------------------------------------------------------

typedef HRESULT (STDMETHODCALLTYPE *PFN_CreateQueryHeap)(ID3D12Device *, const D3D12_QUERY_HEAP_DESC *, REFIID, void **);
typedef void (STDMETHODCALLTYPE *PFN_Query)(ID3D12GraphicsCommandList *, ID3D12QueryHeap *, D3D12_QUERY_TYPE, UINT);
typedef void (STDMETHODCALLTYPE *PFN_ResolveQueryData)(ID3D12GraphicsCommandList *, ID3D12QueryHeap *, D3D12_QUERY_TYPE, UINT, UINT, ID3D12Resource *, UINT64);
typedef HRESULT (STDMETHODCALLTYPE *PFN_GetTimestampFrequency)(ID3D12CommandQueue *, UINT64 *);
typedef HRESULT (STDMETHODCALLTYPE *PFN_GetClockCalibration)(ID3D12CommandQueue *, UINT64 *, UINT64 *);
static PFN_CreateQueryHeap real_CreateQueryHeap;
static PFN_Query real_EndQuery, real_BeginQuery;
static PFN_ResolveQueryData real_ResolveQueryData;
static PFN_GetTimestampFrequency real_GetTimestampFrequency;
static PFN_GetClockCalibration real_GetClockCalibration;

static HRESULT STDMETHODCALLTYPE hook_CreateQueryHeap(ID3D12Device *dev, const D3D12_QUERY_HEAP_DESC *desc, REFIID riid, void **out)
{
    FakeHeap *h; HRESULT hr;
    if (!desc || (desc->Type != D3D12_QUERY_HEAP_TYPE_TIMESTAMP && desc->Type != D3D12_QUERY_HEAP_TYPE_COPY_QUEUE_TIMESTAMP))
        return real_CreateQueryHeap(dev, desc, riid, out);
    if (!out) return S_FALSE;
    h = calloc(1, sizeof *h); if (!h) return E_OUTOFMEMORY;
    h->lpVtbl = &fake_heap_vtbl; h->ref = 1; h->count = desc->Count;
    h->values = calloc(desc->Count ? desc->Count : 1, sizeof(UINT64));
    h->device = dev; dev->lpVtbl->AddRef(dev);
    hr = fh_QueryInterface((ID3D12QueryHeap *)h, riid, out);
    fh_Release((ID3D12QueryHeap *)h);
    LOG("timestamp query heap of %u entries served by the shim (hr 0x%08lx)", desc->Count, (unsigned long)hr);
    return hr;
}

static void STDMETHODCALLTYPE hook_EndQuery(ID3D12GraphicsCommandList *list, ID3D12QueryHeap *heap, D3D12_QUERY_TYPE type, UINT index)
{
    FakeHeap *h;
    if (!is_fake(heap)) { real_EndQuery(list, heap, type, index); return; }
    h = (FakeHeap *)heap; if (index < h->count) h->values[index] = now_ticks();
}

static void STDMETHODCALLTYPE hook_BeginQuery(ID3D12GraphicsCommandList *list, ID3D12QueryHeap *heap, D3D12_QUERY_TYPE type, UINT index)
{
    if (!is_fake(heap)) real_BeginQuery(list, heap, type, index);
}

static void STDMETHODCALLTYPE hook_ResolveQueryData(ID3D12GraphicsCommandList *list, ID3D12QueryHeap *heap, D3D12_QUERY_TYPE type,
                                                    UINT start, UINT count, ID3D12Resource *dst, UINT64 offset)
{
    FakeHeap *h; Ring *r; UINT64 bytes, off; LONG64 pos; int tries;
    if (!is_fake(heap)) { real_ResolveQueryData(list, heap, type, start, count, dst, offset); return; }
    h = (FakeHeap *)heap; r = ring_for(h->device);
    if (!r || !dst || !count || start >= h->count) return;
    if (start + count > h->count) count = h->count - start;
    bytes = (UINT64)count * 8; if (bytes > RING_BYTES / 2) return;
    for (tries = 0; tries < 2; tries++) {
        pos = InterlockedExchangeAdd64(&r->cursor, (LONG64)bytes); off = (UINT64)pos % RING_BYTES;
        if (off + bytes <= RING_BYTES) break;
        InterlockedExchangeAdd64(&r->cursor, (LONG64)(RING_BYTES - off));   // skip the tail, start over
    }
    if (tries == 2) return;
    memcpy(r->cpu + off, h->values + start, (size_t)bytes);
    list->lpVtbl->CopyBufferRegion(list, dst, offset, r->buffer, off, bytes);
}

static HRESULT STDMETHODCALLTYPE hook_GetTimestampFrequency(ID3D12CommandQueue *q, UINT64 *f)
{
    if (!f) return E_INVALIDARG;
    *f = qpc_freq; return S_OK;
}
static HRESULT STDMETHODCALLTYPE hook_GetClockCalibration(ID3D12CommandQueue *q, UINT64 *gpu, UINT64 *cpu)
{
    UINT64 t = now_ticks(); if (gpu) *gpu = t; if (cpu) *cpu = t; return S_OK;
}

// ---- patching ------------------------------------------------------------------------------

static void patch_slot(void **slot, void *hook, void **saved)
{
    DWORD old;
    if (*slot == hook) return;
    // D3DMetal's vtables live in its framework's __DATA segment on the Mach-O side: writable, but
    // outside Wine's view of memory, so VirtualProtect refuses the address. Try it for the PE case,
    // then write regardless (verified on D3DMetal 3.0 with Wine 10 and 11, 2026-09-07).
    if (!VirtualProtect(slot, sizeof(void *), PAGE_READWRITE, &old)) old = 0;
    if (!*saved) *saved = *slot;
    *slot = hook;
    if (old) VirtualProtect(slot, sizeof(void *), old, &old);
}

#include "msaa_alignment.h"   // iOdus: after LOG and patch_slot

// Diagnostic only (HB_TSSHIM_DEBUG), except the retry of msaa_alignment.h: log each resource the game creates, so a Metal assertion
// such as "MTLTextureDescriptor has invalid pixelFormat (0)" (The Last Caretaker, 2026-09-19)
// can be tied to the DXGI format D3DMetal failed to map. Forwarded untouched otherwise.
static HRESULT (STDMETHODCALLTYPE *real_CreateCommittedResource)(ID3D12Device *, const D3D12_HEAP_PROPERTIES *, D3D12_HEAP_FLAGS, const D3D12_RESOURCE_DESC *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, REFIID, void **);
static HRESULT (STDMETHODCALLTYPE *real_CreatePlacedResource)(ID3D12Device *, ID3D12Heap *, UINT64, const D3D12_RESOURCE_DESC *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, REFIID, void **);
static void log_resource(const char *what, const D3D12_RESOURCE_DESC *d, HRESULT hr)
{
    if (!d || d->Dimension == D3D12_RESOURCE_DIMENSION_BUFFER) return;
    LOG("%s dim=%d format=%u %llux%u depth/array=%u mips=%u samples=%u flags=0x%x hr=0x%lx", what, (int)d->Dimension, (unsigned)d->Format,
        (unsigned long long)d->Width, (unsigned)d->Height, (unsigned)d->DepthOrArraySize, (unsigned)d->MipLevels, (unsigned)d->SampleDesc.Count, (unsigned)d->Flags, (unsigned long)hr);
}
static HRESULT STDMETHODCALLTYPE hook_CreateCommittedResource(ID3D12Device *dev, const D3D12_HEAP_PROPERTIES *hp, D3D12_HEAP_FLAGS hf, const D3D12_RESOURCE_DESC *d, D3D12_RESOURCE_STATES st, const D3D12_CLEAR_VALUE *cv, REFIID riid, void **out)
{
    if (dbg) { log_resource("CreateCommittedResource begin", d, 0); }
    HRESULT hr;
    MSAA_RETRY(D3D12_RESOURCE_DESC, d, real_CreateCommittedResource(dev, hp, hf, desc_, st, cv, riid, out));
    if (dbg) { log_resource("CreateCommittedResource done", d, hr); if (d && d->Dimension != D3D12_RESOURCE_DIMENSION_BUFFER) LOG("  -> res=%p", out ? *out : NULL); }
    return hr;
}
static HRESULT STDMETHODCALLTYPE hook_CreatePlacedResource(ID3D12Device *dev, ID3D12Heap *heap, UINT64 off, const D3D12_RESOURCE_DESC *d, D3D12_RESOURCE_STATES st, const D3D12_CLEAR_VALUE *cv, REFIID riid, void **out)
{
    if (dbg) { log_resource("CreatePlacedResource begin", d, 0); }
    HRESULT hr;
    MSAA_RETRY(D3D12_RESOURCE_DESC, d, real_CreatePlacedResource(dev, heap, off, desc_, st, cv, riid, out));
    if (dbg) { log_resource("CreatePlacedResource done", d, hr); if (d && d->Dimension != D3D12_RESOURCE_DIMENSION_BUFFER) LOG("  -> res=%p", out ? *out : NULL); }
    return hr;
}
static HRESULT (STDMETHODCALLTYPE *real_CreateReservedResource)(ID3D12Device *, const D3D12_RESOURCE_DESC *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateReservedResource(ID3D12Device *dev, const D3D12_RESOURCE_DESC *d, D3D12_RESOURCE_STATES st, const D3D12_CLEAR_VALUE *cv, REFIID riid, void **out)
{
    if (dbg) { log_resource("CreateReservedResource begin", d, 0); }
    HRESULT hr = real_CreateReservedResource(dev, d, st, cv, riid, out);
    if (dbg) { log_resource("CreateReservedResource done", d, hr); if (d && d->Dimension != D3D12_RESOURCE_DIMENSION_BUFFER) LOG("  -> res=%p", out ? *out : NULL); }
    return hr;
}
// Views: a cast over a typeless texture is where a format D3DMetal cannot map would surface.
static void (STDMETHODCALLTYPE *real_CreateShaderResourceView)(ID3D12Device *, ID3D12Resource *, const D3D12_SHADER_RESOURCE_VIEW_DESC *, D3D12_CPU_DESCRIPTOR_HANDLE);
static void (STDMETHODCALLTYPE *real_CreateUnorderedAccessView)(ID3D12Device *, ID3D12Resource *, ID3D12Resource *, const D3D12_UNORDERED_ACCESS_VIEW_DESC *, D3D12_CPU_DESCRIPTOR_HANDLE);
static void (STDMETHODCALLTYPE *real_CreateRenderTargetView)(ID3D12Device *, ID3D12Resource *, const D3D12_RENDER_TARGET_VIEW_DESC *, D3D12_CPU_DESCRIPTOR_HANDLE);
static void (STDMETHODCALLTYPE *real_CreateDepthStencilView)(ID3D12Device *, ID3D12Resource *, const D3D12_DEPTH_STENCIL_VIEW_DESC *, D3D12_CPU_DESCRIPTOR_HANDLE);
static void STDMETHODCALLTYPE hook_CreateShaderResourceView(ID3D12Device *dev, ID3D12Resource *res, const D3D12_SHADER_RESOURCE_VIEW_DESC *d, D3D12_CPU_DESCRIPTOR_HANDLE h)
{
    if (dbg && d) LOG("SRV begin res=%p format=%u viewdim=%d", res, (unsigned)d->Format, (int)d->ViewDimension);
    real_CreateShaderResourceView(dev, res, d, h);
    if (dbg && d) LOG("SRV done res=%p", res);
}
static void STDMETHODCALLTYPE hook_CreateUnorderedAccessView(ID3D12Device *dev, ID3D12Resource *res, ID3D12Resource *counter, const D3D12_UNORDERED_ACCESS_VIEW_DESC *d, D3D12_CPU_DESCRIPTOR_HANDLE h)
{
    if (dbg && d) LOG("UAV begin res=%p format=%u viewdim=%d", res, (unsigned)d->Format, (int)d->ViewDimension);
    real_CreateUnorderedAccessView(dev, res, counter, d, h);
    if (dbg && d) LOG("UAV done res=%p", res);
}
static void STDMETHODCALLTYPE hook_CreateRenderTargetView(ID3D12Device *dev, ID3D12Resource *res, const D3D12_RENDER_TARGET_VIEW_DESC *d, D3D12_CPU_DESCRIPTOR_HANDLE h)
{
    if (dbg && d) LOG("RTV begin res=%p format=%u viewdim=%d", res, (unsigned)d->Format, (int)d->ViewDimension);
    real_CreateRenderTargetView(dev, res, d, h);
    if (dbg && d) LOG("RTV done res=%p", res);
}
static void STDMETHODCALLTYPE hook_CreateDepthStencilView(ID3D12Device *dev, ID3D12Resource *res, const D3D12_DEPTH_STENCIL_VIEW_DESC *d, D3D12_CPU_DESCRIPTOR_HANDLE h)
{
    if (dbg && d) LOG("DSV begin res=%p format=%u viewdim=%d", res, (unsigned)d->Format, (int)d->ViewDimension);
    real_CreateDepthStencilView(dev, res, d, h);
    if (dbg && d) LOG("DSV done res=%p", res);
}

// ---- feature queries -------------------------------------------------------------------------

// A program asks for the highest shader model it understands and the runtime answers with the
// highest one it supports at or below that. D3DMetal only accepts the values it knows (up to 0x68,
// SM 6.8, on 4.0b2, answering 0x66) and returns E_INVALIDARG for a newer one, which a program built
// against a newer SDK takes as "no usable shader model": Forza Horizon 6's 461.691 build asks with
// 0x6a and stopped at "Your graphics card is not supported (FH206)" (M4, macOS 27.0, D3DMetal 4.0b2).
// The Windows runtime the game ships knows its own enum, so on Windows the question never fails.
//
// OPTIONS11, 64-bit atomics on descriptor heap resources: D3DMetal 3 answers no on an M1 Pro, and
// Capcom's RE Engine then refuses the adapter ("unsupported graphics card", the Onimusha: Way of
// the Sword demo, highball-db#450, and Kunitsu-Gami). A player who patched D3DMetal to answer yes
// ran the Onimusha demo through its benchmark at 32 fps, so the game does not need the feature to
// draw. HB_TSSHIM_ATOMIC64=1, set only by such a game's fix, makes the shim answer yes; nothing
// else changes, and without the variable the answer is D3DMetal's.
static int claim_atomic64;
static HRESULT (STDMETHODCALLTYPE *real_CheckFeatureSupport)(ID3D12Device *, D3D12_FEATURE, void *, UINT);
static HRESULT STDMETHODCALLTYPE hook_CheckFeatureSupport(ID3D12Device *dev, D3D12_FEATURE feature, void *data, UINT size)
{
    HRESULT hr = real_CheckFeatureSupport(dev, feature, data, size);
    if (feature == D3D12_FEATURE_SHADER_MODEL && hr == E_INVALIDARG && data && size >= sizeof(D3D12_FEATURE_DATA_SHADER_MODEL)) {
        D3D12_FEATURE_DATA_SHADER_MODEL *sm = data;
        UINT asked = sm->HighestShaderModel, v;
        for (v = asked - 1; v >= D3D_SHADER_MODEL_6_0 && v < asked; v--) {
            sm->HighestShaderModel = v;
            if (SUCCEEDED(hr = real_CheckFeatureSupport(dev, feature, data, size))) break;
        }
        if (FAILED(hr)) sm->HighestShaderModel = asked;
        LOG("shader model query for 0x%x answered as 0x%x (hr 0x%08lx)", asked, (unsigned)sm->HighestShaderModel, (unsigned long)hr);
    } else if (feature == D3D12_FEATURE_D3D12_OPTIONS11 && claim_atomic64 && SUCCEEDED(hr) && data
               && size >= sizeof(D3D12_FEATURE_DATA_D3D12_OPTIONS11)) {
        D3D12_FEATURE_DATA_D3D12_OPTIONS11 *o = data;
        if (!o->AtomicInt64OnDescriptorHeapResourceSupported) LOG("OPTIONS11: answering yes to 64-bit atomics on descriptor heap resources (HB_TSSHIM_ATOMIC64)");
        o->AtomicInt64OnDescriptorHeapResourceSupported = TRUE;
    } else if (dbg) LOG("CheckFeatureSupport feature=%d size=%u hr=0x%08lx", (int)feature, size, (unsigned long)hr);
    return hr;
}

// ---- depth resolve ---------------------------------------------------------------------------

// ResolveSubresource(colour texture, multisampled depth texture, R32_FLOAT): Windows drivers take
// it. D3DMetal 4.0b2 builds a Metal texture view of the source in the destination's format, and
// Metal has no cast between depth and colour formats:
//   _mtlValidateArgumentsForTextureViewOnDevice: failed assertion `Texture Creation
//   source texture pixelFormat (MTLPixelFormatDepth32Float) not compatible with texture view
//   pixelFormat (MTLPixelFormatR32Float)'
// The assertion aborts D3DMetal's thread with the game's locks held, so the game stands still for
// good. Forza Horizon 6 issues the call every frame in its Character Select scene (960x544, 4
// samples) and froze there on every load; with the call dropped the scene draws and the game goes
// on (820 calls dropped in 36 s, M4, macOS 27.0). The destination keeps whatever it held, so an
// effect that reads it may be off; nothing visible in that scene.
static int pass_depth_resolve;
static void (STDMETHODCALLTYPE *real_ResolveSubresource)(ID3D12GraphicsCommandList *, ID3D12Resource *, UINT, ID3D12Resource *, UINT, DXGI_FORMAT);
static int is_depth_texture(ID3D12Resource *res, D3D12_RESOURCE_DESC *d)
{
    memset(d, 0, sizeof *d);
    if (!res) return 0;
    res->lpVtbl->GetDesc(res, d);
    return d->Dimension != D3D12_RESOURCE_DIMENSION_BUFFER && (d->Flags & D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL) != 0;
}
static void STDMETHODCALLTYPE hook_ResolveSubresource(ID3D12GraphicsCommandList *list, ID3D12Resource *dst, UINT dst_sub, ID3D12Resource *src, UINT src_sub, DXGI_FORMAT format)
{
    D3D12_RESOURCE_DESC dd, sd;
    if (!pass_depth_resolve && is_depth_texture(src, &sd) && sd.SampleDesc.Count > 1 && !is_depth_texture(dst, &dd)) {
        static LONG told;
        if (!InterlockedExchange(&told, 1))
            LOG("multisampled depth resolve into a colour texture dropped (source format %u, %u samples, destination format %u %llux%u, format %u)",
                (unsigned)sd.Format, (unsigned)sd.SampleDesc.Count, (unsigned)dd.Format, (unsigned long long)dd.Width, (unsigned)dd.Height, (unsigned)format);
        return;
    }
    real_ResolveSubresource(list, dst, dst_sub, src, src_sub, format);
}

// ---- input layouts ---------------------------------------------------------------------------

// D3D12_APPEND_ALIGNED_ELEMENT puts an element directly after the previous element of the same input
// slot, in declaration order, aligned to the smaller of 4 bytes and its own size. D3DMetal (4.0b2 and
// 4.0b3) places such elements elsewhere. Forza Horizon 6 draws its livery vinyls with a slot of nine
// appended elements (NORMAL R16G16_SNORM, TEXCOORD0-3 R16G16_UNORM, TANGENT0-2 R10G10B10A2_UNORM,
// COLOR0 R8G8B8A8_UNORM, stride 36) of which the vertex shader reads TEXCOORD0 and COLOR0: the vinyl
// meshes carry COLOR alpha 255 at every vertex, yet the shapes came out as gradients from 0 to 1 across
// each quad, the finished livery had alpha 0.25 to 0.7 inside solid shapes, and a liveried car showed
// mostly its base paint; the vinyl picker's shape thumbnails were gradients too. Other meshes read
// shifted normals and tangents (blotchy, faceted reflections on factory paint) and the trees' wind
// data. With the offsets written out the livery reaches alpha 1 and the car, the thumbnails, the
// reflections and the trees draw right (M4 Max, macOS 27.0.1, D3DMetal 4.0b3). Equivalent by D3D12's
// rules, so it is applied to every pipeline; HB_TSSHIM_APPEND_OFFSETS=0 turns it off.
static int keep_append_offsets;
static UINT vertex_format_size(DXGI_FORMAT f)
{
    if (f >= DXGI_FORMAT_R32G32B32A32_TYPELESS && f <= DXGI_FORMAT_R32G32B32A32_SINT) return 16;
    if (f >= DXGI_FORMAT_R32G32B32_TYPELESS && f <= DXGI_FORMAT_R32G32B32_SINT) return 12;
    if (f >= DXGI_FORMAT_R16G16B16A16_TYPELESS && f <= DXGI_FORMAT_X32_TYPELESS_G8X24_UINT) return 8;
    if (f >= DXGI_FORMAT_R10G10B10A2_TYPELESS && f <= DXGI_FORMAT_X24_TYPELESS_G8_UINT) return 4;
    if (f >= DXGI_FORMAT_R8G8_TYPELESS && f <= DXGI_FORMAT_R16_SINT) return 2;
    if (f >= DXGI_FORMAT_R8_TYPELESS && f <= DXGI_FORMAT_A8_UNORM) return 1;
    if (f == DXGI_FORMAT_B5G6R5_UNORM || f == DXGI_FORMAT_B5G5R5A1_UNORM || f == DXGI_FORMAT_B4G4R4A4_UNORM) return 2;
    if (f >= DXGI_FORMAT_B8G8R8A8_UNORM && f <= DXGI_FORMAT_B8G8R8X8_UNORM_SRGB) return 4;
    return 0;
}
// Writes the layout with every appended offset resolved into out (room for in->NumElements); returns
// FALSE when nothing was appended or an element's format is one this table does not size.
static BOOL resolve_append_offsets(const D3D12_INPUT_LAYOUT_DESC *in, D3D12_INPUT_ELEMENT_DESC *out)
{
    UINT end[D3D12_IA_VERTEX_INPUT_RESOURCE_SLOT_COUNT] = { 0 }, i; BOOL appended = FALSE;
    if (keep_append_offsets || !in || !in->pInputElementDescs || !in->NumElements
        || in->NumElements > D3D12_IA_VERTEX_INPUT_STRUCTURE_ELEMENT_COUNT) return FALSE;
    for (i = 0; i < in->NumElements; i++) {
        D3D12_INPUT_ELEMENT_DESC e = in->pInputElementDescs[i]; UINT size = vertex_format_size(e.Format);
        if (!size || e.InputSlot >= D3D12_IA_VERTEX_INPUT_RESOURCE_SLOT_COUNT) return FALSE;
        if (e.AlignedByteOffset == D3D12_APPEND_ALIGNED_ELEMENT) {
            UINT align = size < 4 ? size : 4;
            e.AlignedByteOffset = (end[e.InputSlot] + align - 1) / align * align;
            appended = TRUE;
        }
        end[e.InputSlot] = e.AlignedByteOffset + size;
        out[i] = e;
    }
    if (appended) {
        static LONG told;
        if (!InterlockedExchange(&told, 1)) LOG("input layouts with appended elements are given explicit offsets");
    }
    return appended;
}

// ---- pixel shaders reading SV_ShadingRate (from MacGameFix, fixes/fh6-d3d12) ----------------------
// The Metal shader converter in D3DMetal 4.0b3 makes a pixel shader's SV_ShadingRate input a varying,
// user(sv_shadingrate0), that no vertex shader writes; Metal refuses the pipeline and D3DMetal marks it no-op
// (Forza Horizon 6: 148 pipelines). D3DMetal reports no variable rate shading, where the input reads 0
// (D3D12_SHADING_RATE_1X1), so the input goes over as SV_ViewportArrayIndex, which Metal supplies as 0
// (dxil_shadingrate.c). HB_TSSHIM_SHADINGRATE=0 turns it off.
static int keep_shadingrate;
static BOOL fix_shadingrate(const D3D12_SHADER_BYTECODE *b, void **copy)
{
    char why[128]; unsigned char *buf;
    *copy = NULL;
    if (keep_shadingrate || !b->pShaderBytecode || b->BytecodeLength < 32 || !dxil_reads_shadingrate(b->pShaderBytecode, b->BytecodeLength))
        return FALSE;
    if (!(buf = malloc(b->BytecodeLength))) return FALSE;
    memcpy(buf, b->pShaderBytecode, b->BytecodeLength);
    if (dxil_fix_shadingrate_input(buf, b->BytecodeLength, why, sizeof why) <= 0) { LOG("pixel shader reading SV_ShadingRate left as it is: %s", why); free(buf); return FALSE; }
    { static LONG n; LONG k = InterlockedIncrement(&n); if (k <= 3 || !(k % 100)) LOG("pixel shader reading SV_ShadingRate handed over with it read as 0 (%ld so far)", (long)k); }
    *copy = buf;
    return TRUE;
}

// ---- blending without a render target (from MacGameFix, fixes/fh6-d3d12) --------------------------
// D3DMetal forces dual-source blending whenever render target 0 blends with a SRC1 factor, even in a pipeline
// with no render target 0, and the shader converter then refuses a pixel shader that does not write exactly
// SV_Target0 and SV_Target1 (Forza Horizon 6's shadow passes: 65 pipelines no-op). Without a render target 0
// D3D12 blends nothing there, so the blend goes over switched off. HB_TSSHIM_UNUSED_BLEND=0 turns it off.
static int keep_unused_blend;
static BOOL is_src1(D3D12_BLEND b) { return b >= D3D12_BLEND_SRC1_COLOR && b <= D3D12_BLEND_INV_SRC1_ALPHA; }
static BOOL fix_unused_blend(D3D12_BLEND_DESC *b, UINT targets, DXGI_FORMAT target0)
{
    D3D12_RENDER_TARGET_BLEND_DESC *t = &b->RenderTarget[0];
    if (keep_unused_blend || !t->BlendEnable) return FALSE;
    // render target 0's description also blends targets 1-7 unless IndependentBlendEnable
    if (targets && (target0 != DXGI_FORMAT_UNKNOWN || !b->IndependentBlendEnable)) return FALSE;
    if (!is_src1(t->SrcBlend) && !is_src1(t->DestBlend) && !is_src1(t->SrcBlendAlpha) && !is_src1(t->DestBlendAlpha)) return FALSE;
    t->BlendEnable = FALSE;
    { static LONG n; LONG k = InterlockedIncrement(&n); if (k <= 3 || !(k % 100)) LOG("dual-source blend on render target 0 of a pipeline without one switched off (%ld so far)", (long)k); }
    return TRUE;
}

// ---- dual-source blending with a pixel shader that is not dual-source (from MacGameFix) -----------
// With render target 0 blending on a SRC1 factor D3DMetal forces dual-source blending, and the shader converter
// refuses unless the pixel shader writes exactly SV_Target0 and SV_Target1 ("Failed to compile fragment
// function", the pipeline no-op). Such a pipeline would draw nothing, so its SRC1 factors become the
// single-source ones (SRC1_COLOR -> SRC_COLOR, ...) and it draws with an approximate blend instead.
// MacGameFix keeps this off in its FH6 build; in iOdus it is on, HB_TSSHIM_DUALSRC_FIX=0 turns it off.
static int keep_dualsrc;
static D3D12_BLEND single_src(D3D12_BLEND b)
{
    switch (b) {
    case D3D12_BLEND_SRC1_COLOR: return D3D12_BLEND_SRC_COLOR;
    case D3D12_BLEND_INV_SRC1_COLOR: return D3D12_BLEND_INV_SRC_COLOR;
    case D3D12_BLEND_SRC1_ALPHA: return D3D12_BLEND_SRC_ALPHA;
    case D3D12_BLEND_INV_SRC1_ALPHA: return D3D12_BLEND_INV_SRC_ALPHA;
    default: return b;
    }
}
static BOOL fix_dual_source(D3D12_BLEND_DESC *b, D3D12_SHADER_BYTECODE ps)
{
    D3D12_RENDER_TARGET_BLEND_DESC *t = &b->RenderTarget[0]; int mask, i;
    if (keep_dualsrc || !t->BlendEnable) return FALSE;
    if (!is_src1(t->SrcBlend) && !is_src1(t->DestBlend) && !is_src1(t->SrcBlendAlpha) && !is_src1(t->DestBlendAlpha)) return FALSE;
    mask = ps.pShaderBytecode ? dxil_ps_target_mask(ps.pShaderBytecode, ps.BytecodeLength) : -1;
    if (mask < 0 || mask == 3) return FALSE;   // unreadable, or really dual-source
    for (i = 0; i < (b->IndependentBlendEnable ? 8 : 1); i++) {
        D3D12_RENDER_TARGET_BLEND_DESC *r = &b->RenderTarget[i];
        if (i && !is_src1(r->SrcBlend) && !is_src1(r->DestBlend) && !is_src1(r->SrcBlendAlpha) && !is_src1(r->DestBlendAlpha)) continue;
        r->SrcBlend = single_src(r->SrcBlend); r->DestBlend = single_src(r->DestBlend);
        r->SrcBlendAlpha = single_src(r->SrcBlendAlpha); r->DestBlendAlpha = single_src(r->DestBlendAlpha);
    }
    { static LONG n; LONG k = InterlockedIncrement(&n); if (k <= 3 || !(k % 100)) LOG("dual-source blend of a pixel shader writing targets %x made single-source (%ld so far)", mask, (long)k); }
    return TRUE;
}

// What a graphics pipeline description goes to D3DMetal with: appended offsets written out, the pixel shader
// fixed and an unused blend switched off, each only where needed. *ps is the shader copy, freed by the caller.
static const D3D12_GRAPHICS_PIPELINE_STATE_DESC *fix_graphics_desc(const D3D12_GRAPHICS_PIPELINE_STATE_DESC *d, D3D12_GRAPHICS_PIPELINE_STATE_DESC *copy,
                                                                   D3D12_INPUT_ELEMENT_DESC *elems, void **ps)
{
    BOOL layout, shader, blended; D3D12_BLEND_DESC blend;
    *ps = NULL;
    if (!d) return d;
    layout = resolve_append_offsets(&d->InputLayout, elems);
    shader = fix_shadingrate(&d->PS, ps);
    blend = d->BlendState; blended = fix_unused_blend(&blend, d->NumRenderTargets, d->RTVFormats[0]);
    blended |= fix_dual_source(&blend, d->PS);
    if (!layout && !shader && !blended) return d;
    *copy = *d;
    if (layout) copy->InputLayout.pInputElementDescs = elems;
    if (shader) copy->PS.pShaderBytecode = *ps;
    if (blended) copy->BlendState = blend;
    return copy;
}

// A pipeline state stream is a run of subobjects, each a D3D12_PIPELINE_STATE_SUBOBJECT_TYPE followed by
// its description at that description's alignment, the pair padded to pointer size. The input layout, the
// pixel shader and the blend description are rewritten; a stream with a subobject type this table does not know is passed through untouched.
static SIZE_T stream_inner_size(UINT type, SIZE_T *inner_align)
{
    static const struct { UINT size, align; } t[] = {
        { 8, 8 },      // ROOT_SIGNATURE
        { 16, 8 }, { 16, 8 }, { 16, 8 }, { 16, 8 }, { 16, 8 }, { 16, 8 },   // VS PS DS HS GS CS
        { 32, 8 },     // STREAM_OUTPUT
        { 328, 4 },    // BLEND
        { 4, 4 },      // SAMPLE_MASK
        { 44, 4 },     // RASTERIZER
        { 52, 4 },     // DEPTH_STENCIL
        { 16, 8 },     // INPUT_LAYOUT
        { 4, 4 },      // IB_STRIP_CUT_VALUE
        { 4, 4 },      // PRIMITIVE_TOPOLOGY
        { 36, 4 },     // RENDER_TARGET_FORMATS
        { 4, 4 },      // DEPTH_STENCIL_FORMAT
        { 8, 4 },      // SAMPLE_DESC
        { 4, 4 },      // NODE_MASK
        { 16, 8 },     // CACHED_PSO
        { 4, 4 },      // FLAGS
        { 56, 4 },     // DEPTH_STENCIL1
        { 24, 8 },     // VIEW_INSTANCING
        { 0, 0 },      // 23 unused
        { 16, 8 }, { 16, 8 },   // AS MS
        { 60, 4 },     // DEPTH_STENCIL2
        { 44, 4 },     // RASTERIZER1
        { 40, 4 },     // RASTERIZER2
    };
    if (type >= sizeof t / sizeof *t || !t[type].size) return 0;
    *inner_align = t[type].align;
    return t[type].size;
}
static BOOL rewrite_stream(const D3D12_PIPELINE_STATE_STREAM_DESC *in, D3D12_PIPELINE_STATE_STREAM_DESC *out, void **copy, void **ps_copy, D3D12_INPUT_ELEMENT_DESC *elems)
{
    const UINT8 *s; SIZE_T o = 0, layout_at = 0, ps_at = 0, blend_at = 0, formats_at = 0;
    D3D12_INPUT_LAYOUT_DESC layout; D3D12_SHADER_BYTECODE ps = { 0 }; D3D12_BLEND_DESC blend;
    struct D3D12_RT_FORMAT_ARRAY formats = { { 0 }, 0 };   // no RENDER_TARGET_FORMATS subobject: no render targets
    BOOL new_layout = FALSE, new_ps = FALSE, new_blend = FALSE; UINT8 *buf;
    *copy = *ps_copy = NULL;
    if (!in || !in->pPipelineStateSubobjectStream || !in->SizeInBytes) return FALSE;
    s = in->pPipelineStateSubobjectStream;
    while (o + sizeof(UINT) <= in->SizeInBytes) {
        UINT type; SIZE_T align, size, at;
        memcpy(&type, s + o, sizeof type);
        if (!(size = stream_inner_size(type, &align))) return FALSE;
        at = (o + sizeof(UINT) + align - 1) & ~(align - 1);
        if (at + size > in->SizeInBytes) return FALSE;
        if (type == D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_INPUT_LAYOUT) layout_at = at;
        else if (type == D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_PS) ps_at = at;
        else if (type == D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_BLEND) blend_at = at;
        else if (type == D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_RENDER_TARGET_FORMATS) formats_at = at;
        o = (at + size + sizeof(void *) - 1) & ~(sizeof(void *) - 1);
    }
    if (layout_at) { memcpy(&layout, s + layout_at, sizeof layout); new_layout = resolve_append_offsets(&layout, elems); }
    if (ps_at) memcpy(&ps, s + ps_at, sizeof ps);
    if (formats_at) memcpy(&formats, s + formats_at, sizeof formats);
    if (blend_at) {
        memcpy(&blend, s + blend_at, sizeof blend);
        new_blend = fix_unused_blend(&blend, formats.NumRenderTargets, formats.RTFormats[0]);
        new_blend |= fix_dual_source(&blend, ps);
    }
    if (ps_at) new_ps = fix_shadingrate(&ps, ps_copy);
    if (!new_layout && !new_ps && !new_blend) return FALSE;
    if (!(buf = malloc(in->SizeInBytes))) { free(*ps_copy); *ps_copy = NULL; return FALSE; }
    memcpy(buf, s, in->SizeInBytes);
    if (new_layout) { layout.pInputElementDescs = elems; memcpy(buf + layout_at, &layout, sizeof layout); }
    if (new_ps) { ps.pShaderBytecode = *ps_copy; memcpy(buf + ps_at, &ps, sizeof ps); }
    if (new_blend) memcpy(buf + blend_at, &blend, sizeof blend);
    out->SizeInBytes = in->SizeInBytes; out->pPipelineStateSubobjectStream = buf; *copy = buf;
    return TRUE;
}

// With HB_TSSHIM_DEBUG every graphics pipeline is logged under the number D3DMetal gives it (one counter
// for graphics and compute pipelines, counted as they are created, so creation is serialised here while
// debugging), which ties D3DMetal's "marking PSO(N) as no-op" errors to the shaders behind them.
static CRITICAL_SECTION pso_lock; static unsigned pso_seq;
static UINT64 bytecode_hash(D3D12_SHADER_BYTECODE b)
{
    UINT64 h = 0;
    if (b.pShaderBytecode && b.BytecodeLength >= 32 && !memcmp(b.pShaderBytecode, "DXBC", 4)) memcpy(&h, (const UINT8 *)b.pShaderBytecode + 4, 8);
    return h;
}
static HRESULT (STDMETHODCALLTYPE *real_CreateGraphicsPipelineState)(ID3D12Device *, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *, REFIID, void **);
static HRESULT (STDMETHODCALLTYPE *real_CreateComputePipelineState)(ID3D12Device *, const D3D12_COMPUTE_PIPELINE_STATE_DESC *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateGraphicsPipelineState(ID3D12Device *dev, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *d, REFIID riid, void **out)
{
    D3D12_GRAPHICS_PIPELINE_STATE_DESC copy; D3D12_INPUT_ELEMENT_DESC elems[D3D12_IA_VERTEX_INPUT_STRUCTURE_ELEMENT_COUNT]; HRESULT hr; unsigned n; void *ps;
    d = fix_graphics_desc(d, &copy, elems, &ps);
    if (!dbg) { hr = real_CreateGraphicsPipelineState(dev, d, riid, out); free(ps); return hr; }
    EnterCriticalSection(&pso_lock);
    hr = real_CreateGraphicsPipelineState(dev, d, riid, out);
    n = pso_seq++;
    LeaveCriticalSection(&pso_lock);
    if (d) LOG("pipeline %u: vs %016llx ps %016llx ds %016llx hs %016llx gs %016llx, %u targets (format %u), %u samples, hr 0x%08lx", n,
               (unsigned long long)bytecode_hash(d->VS), (unsigned long long)bytecode_hash(d->PS), (unsigned long long)bytecode_hash(d->DS),
               (unsigned long long)bytecode_hash(d->HS), (unsigned long long)bytecode_hash(d->GS), d->NumRenderTargets, (unsigned)d->RTVFormats[0],
               d->SampleDesc.Count, (unsigned long)hr);
    free(ps);
    return hr;
}
static HRESULT STDMETHODCALLTYPE hook_CreateComputePipelineState(ID3D12Device *dev, const D3D12_COMPUTE_PIPELINE_STATE_DESC *d, REFIID riid, void **out)
{
    HRESULT hr; unsigned n;
    EnterCriticalSection(&pso_lock);
    hr = real_CreateComputePipelineState(dev, d, riid, out);
    n = pso_seq++;
    LeaveCriticalSection(&pso_lock);
    if (d) LOG("pipeline %u: cs %016llx, hr 0x%08lx", n, (unsigned long long)bytecode_hash(d->CS), (unsigned long)hr);
    return hr;
}
static HRESULT (STDMETHODCALLTYPE *real_CreatePipelineState)(ID3D12Device2 *, const D3D12_PIPELINE_STATE_STREAM_DESC *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreatePipelineState(ID3D12Device2 *dev, const D3D12_PIPELINE_STATE_STREAM_DESC *d, REFIID riid, void **out)
{
    D3D12_PIPELINE_STATE_STREAM_DESC copy; D3D12_INPUT_ELEMENT_DESC elems[D3D12_IA_VERTEX_INPUT_STRUCTURE_ELEMENT_COUNT]; void *buf, *ps; HRESULT hr;
    if (rewrite_stream(d, &copy, &buf, &ps, elems)) d = &copy;
    hr = real_CreatePipelineState(dev, d, riid, out);
    free(buf); free(ps);
    return hr;
}
// A pipeline library hands back a stored pipeline only for the description it was stored with, and the
// stored one went to D3DMetal rewritten, so loads are rewritten the same way.
static HRESULT (STDMETHODCALLTYPE *real_LoadGraphicsPipeline)(ID3D12PipelineLibrary *, LPCWSTR, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_LoadGraphicsPipeline(ID3D12PipelineLibrary *lib, LPCWSTR name, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *d, REFIID riid, void **out)
{
    D3D12_GRAPHICS_PIPELINE_STATE_DESC copy; D3D12_INPUT_ELEMENT_DESC elems[D3D12_IA_VERTEX_INPUT_STRUCTURE_ELEMENT_COUNT]; void *ps; HRESULT hr;
    d = fix_graphics_desc(d, &copy, elems, &ps);
    hr = real_LoadGraphicsPipeline(lib, name, d, riid, out);
    free(ps);
    return hr;
}
static HRESULT (STDMETHODCALLTYPE *real_LoadPipeline)(ID3D12PipelineLibrary1 *, LPCWSTR, const D3D12_PIPELINE_STATE_STREAM_DESC *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_LoadPipeline(ID3D12PipelineLibrary1 *lib, LPCWSTR name, const D3D12_PIPELINE_STATE_STREAM_DESC *d, REFIID riid, void **out)
{
    D3D12_PIPELINE_STATE_STREAM_DESC copy; D3D12_INPUT_ELEMENT_DESC elems[D3D12_IA_VERTEX_INPUT_STRUCTURE_ELEMENT_COUNT]; void *buf, *ps; HRESULT hr;
    if (rewrite_stream(d, &copy, &buf, &ps, elems)) d = &copy;
    hr = real_LoadPipeline(lib, name, d, riid, out);
    free(buf); free(ps);
    return hr;
}
static HRESULT (STDMETHODCALLTYPE *real_CreatePipelineLibrary)(ID3D12Device1 *, const void *, SIZE_T, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreatePipelineLibrary(ID3D12Device1 *dev, const void *blob, SIZE_T len, REFIID riid, void **out)
{
    HRESULT hr = real_CreatePipelineLibrary(dev, blob, len, riid, out);
    if (SUCCEEDED(hr) && out && *out) {
        IUnknown *u = *out; ID3D12PipelineLibrary *lib = NULL; ID3D12PipelineLibrary1 *lib1 = NULL;
        if (SUCCEEDED(u->lpVtbl->QueryInterface(u, &IID_ID3D12PipelineLibrary, (void **)&lib)) && lib) {
            ID3D12PipelineLibraryVtbl *vt = (ID3D12PipelineLibraryVtbl *)lib->lpVtbl;
            patch_slot((void **)&vt->LoadGraphicsPipeline, (void *)hook_LoadGraphicsPipeline, (void **)&real_LoadGraphicsPipeline);
            lib->lpVtbl->Release(lib);
        }
        if (SUCCEEDED(u->lpVtbl->QueryInterface(u, &IID_ID3D12PipelineLibrary1, (void **)&lib1)) && lib1) {
            ID3D12PipelineLibrary1Vtbl *vt = (ID3D12PipelineLibrary1Vtbl *)lib1->lpVtbl;
            patch_slot((void **)&vt->LoadGraphicsPipeline, (void *)hook_LoadGraphicsPipeline, (void **)&real_LoadGraphicsPipeline);
            patch_slot((void **)&vt->LoadPipeline, (void *)hook_LoadPipeline, (void **)&real_LoadPipeline);
            lib1->lpVtbl->Release(lib1);
        }
    }
    return hr;
}
// The two calls below exist only from ID3D12Device1 and ID3D12Device2 on, so they are patched only in
// vtables reached through those interfaces.
static void patch_device1_vtbl(void *iface)
{
    ID3D12Device1Vtbl *vt = *(ID3D12Device1Vtbl **)iface;
    patch_slot((void **)&vt->CreatePipelineLibrary, (void *)hook_CreatePipelineLibrary, (void **)&real_CreatePipelineLibrary);
}
static void patch_device2_vtbl(void *iface)
{
    ID3D12Device2Vtbl *vt = *(ID3D12Device2Vtbl **)iface;
    patch_slot((void **)&vt->CreatePipelineState, (void *)hook_CreatePipelineState, (void **)&real_CreatePipelineState);
}

static void patch_device_vtbl(void *iface)
{
    ID3D12DeviceVtbl *vt = *(ID3D12DeviceVtbl **)iface;
    patch_slot((void **)&vt->CreateQueryHeap, (void *)hook_CreateQueryHeap, (void **)&real_CreateQueryHeap);
    patch_slot((void **)&vt->CheckFeatureSupport, (void *)hook_CheckFeatureSupport, (void **)&real_CheckFeatureSupport);
    patch_slot((void **)&vt->CreateGraphicsPipelineState, (void *)hook_CreateGraphicsPipelineState, (void **)&real_CreateGraphicsPipelineState);
    if (dbg) patch_slot((void **)&vt->CreateComputePipelineState, (void *)hook_CreateComputePipelineState, (void **)&real_CreateComputePipelineState);
    patch_slot((void **)&vt->GetResourceAllocationInfo, (void *)hook_GetResourceAllocationInfo, (void **)&real_GetResourceAllocationInfo);
    patch_slot((void **)&vt->CreateCommittedResource, (void *)hook_CreateCommittedResource, (void **)&real_CreateCommittedResource);
    patch_slot((void **)&vt->CreatePlacedResource, (void *)hook_CreatePlacedResource, (void **)&real_CreatePlacedResource);
    if (dbg) {
        patch_slot((void **)&vt->CreateReservedResource, (void *)hook_CreateReservedResource, (void **)&real_CreateReservedResource);
        patch_slot((void **)&vt->CreateShaderResourceView, (void *)hook_CreateShaderResourceView, (void **)&real_CreateShaderResourceView);
        patch_slot((void **)&vt->CreateUnorderedAccessView, (void *)hook_CreateUnorderedAccessView, (void **)&real_CreateUnorderedAccessView);
        patch_slot((void **)&vt->CreateRenderTargetView, (void *)hook_CreateRenderTargetView, (void **)&real_CreateRenderTargetView);
        patch_slot((void **)&vt->CreateDepthStencilView, (void *)hook_CreateDepthStencilView, (void **)&real_CreateDepthStencilView);
    }
}
static void patch_list_vtbl(void *iface)
{
    ID3D12GraphicsCommandListVtbl *vt = *(ID3D12GraphicsCommandListVtbl **)iface;
    patch_slot((void **)&vt->EndQuery, (void *)hook_EndQuery, (void **)&real_EndQuery);
    patch_slot((void **)&vt->BeginQuery, (void *)hook_BeginQuery, (void **)&real_BeginQuery);
    patch_slot((void **)&vt->ResolveQueryData, (void *)hook_ResolveQueryData, (void **)&real_ResolveQueryData);
    patch_slot((void **)&vt->ResolveSubresource, (void *)hook_ResolveSubresource, (void **)&real_ResolveSubresource);
}
static void patch_queue_vtbl(void *iface)
{
    ID3D12CommandQueueVtbl *vt = *(ID3D12CommandQueueVtbl **)iface;
    patch_slot((void **)&vt->GetTimestampFrequency, (void *)hook_GetTimestampFrequency, (void **)&real_GetTimestampFrequency);
    patch_slot((void **)&vt->GetClockCalibration, (void *)hook_GetClockCalibration, (void **)&real_GetClockCalibration);
}

// Every interface generation may carry its own vtable copy, so patch each one the object answers to.
static void patch_all(IUnknown *obj, const IID *const *ids, int n, void (*patch)(void *))
{
    int i; void *p;
    patch(obj);
    for (i = 0; i < n; i++) {
        if (FAILED(obj->lpVtbl->QueryInterface(obj, ids[i], &p)) || !p) continue;
        patch(p); ((IUnknown *)p)->lpVtbl->Release((IUnknown *)p);
    }
}

static void patch_device(ID3D12Device *dev)
{
    static const IID *const dev_ids[] = {
        &IID_ID3D12Device1, &IID_ID3D12Device2, &IID_ID3D12Device3, &IID_ID3D12Device4, &IID_ID3D12Device5,
#ifdef __ID3D12Device6_INTERFACE_DEFINED__
        &IID_ID3D12Device6,
#endif
#ifdef __ID3D12Device7_INTERFACE_DEFINED__
        &IID_ID3D12Device7,
#endif
#ifdef __ID3D12Device8_INTERFACE_DEFINED__
        &IID_ID3D12Device8,
#endif
#ifdef __ID3D12Device9_INTERFACE_DEFINED__
        &IID_ID3D12Device9,
#endif
#ifdef __ID3D12Device10_INTERFACE_DEFINED__
        &IID_ID3D12Device10,
#endif
    };
    static const IID *const list_ids[] = {
        &IID_ID3D12GraphicsCommandList1, &IID_ID3D12GraphicsCommandList2, &IID_ID3D12GraphicsCommandList3,
        &IID_ID3D12GraphicsCommandList4, &IID_ID3D12GraphicsCommandList5, &IID_ID3D12GraphicsCommandList6,
#ifdef __ID3D12GraphicsCommandList7_INTERFACE_DEFINED__
        &IID_ID3D12GraphicsCommandList7,
#endif
    };
    static const D3D12_COMMAND_LIST_TYPE types[] = { D3D12_COMMAND_LIST_TYPE_DIRECT, D3D12_COMMAND_LIST_TYPE_COMPUTE, D3D12_COMMAND_LIST_TYPE_COPY };
    int t, i;
    patch_all((IUnknown *)dev, dev_ids, sizeof dev_ids / sizeof *dev_ids, patch_device_vtbl);
    patch_msaa_device(dev);
    for (i = 0; i < (int)(sizeof dev_ids / sizeof *dev_ids); i++) {
        void *p = NULL;
        if (FAILED(dev->lpVtbl->QueryInterface(dev, dev_ids[i], &p)) || !p) continue;
        patch_device1_vtbl(p);
        if (i >= 1) patch_device2_vtbl(p);   // dev_ids[0] is ID3D12Device1, the rest are ID3D12Device2 and later
        ((IUnknown *)p)->lpVtbl->Release((IUnknown *)p);
    }
    for (t = 0; t < 3; t++) {
        ID3D12CommandAllocator *alloc = NULL; ID3D12GraphicsCommandList *list = NULL; ID3D12CommandQueue *queue = NULL;
        D3D12_COMMAND_QUEUE_DESC qd = { types[t], 0, D3D12_COMMAND_QUEUE_FLAG_NONE, 0 };
        if (SUCCEEDED(dev->lpVtbl->CreateCommandQueue(dev, &qd, &IID_ID3D12CommandQueue, (void **)&queue)) && queue) {
            patch_queue_vtbl(queue); queue->lpVtbl->Release(queue);
        }
        if (FAILED(dev->lpVtbl->CreateCommandAllocator(dev, types[t], &IID_ID3D12CommandAllocator, (void **)&alloc)) || !alloc) continue;
        if (SUCCEEDED(dev->lpVtbl->CreateCommandList(dev, 0, types[t], alloc, NULL, &IID_ID3D12GraphicsCommandList, (void **)&list)) && list) {
            patch_all((IUnknown *)list, list_ids, sizeof list_ids / sizeof *list_ids, patch_list_vtbl);
            list->lpVtbl->Close(list); list->lpVtbl->Release(list);
        }
        alloc->lpVtbl->Release(alloc);
    }
    LOG("device %p patched (timestamp frequency %llu Hz)", (void *)dev, (unsigned long long)qpc_freq);
}

// ---- exports -------------------------------------------------------------------------------

HRESULT WINAPI D3D12CreateDevice(IUnknown *adapter, D3D_FEATURE_LEVEL level, REFIID riid, void **out)
{
    typedef HRESULT (WINAPI *PFN)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
    PFN fn = real_dll ? (PFN)GetProcAddress(real_dll, "D3D12CreateDevice") : NULL;
    HRESULT hr;
    if (!fn) return E_FAIL;
    hr = fn(adapter, level, riid, out);
    if (SUCCEEDED(hr) && out && *out && !idle) {
        ID3D12Device *dev = NULL; IUnknown *u = (IUnknown *)*out;
        if (SUCCEEDED(u->lpVtbl->QueryInterface(u, &IID_ID3D12Device, (void **)&dev)) && dev) { patch_device(dev); dev->lpVtbl->Release(dev); }
    }
    return hr;
}

// D3D12GetInterface, the Agility SDK entry point D3DMetal exports from 4.0 beta 3 (with a d3d12core.dll
// beside it). A game can create its device through the ID3D12DeviceFactory it hands out instead of
// D3D12CreateDevice, so a factory's CreateDevice is wrapped to patch those devices the same way. A
// D3DMetal without the export (3.0, 4.0 beta 2) gets E_NOINTERFACE, which is what a game would see
// from a Windows d3d12.dll that predates the Agility SDK.
static HRESULT (STDMETHODCALLTYPE *real_FactoryCreateDevice)(ID3D12DeviceFactory *, IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_FactoryCreateDevice(ID3D12DeviceFactory *f, IUnknown *adapter, D3D_FEATURE_LEVEL level, REFIID riid, void **out)
{
    HRESULT hr = real_FactoryCreateDevice(f, adapter, level, riid, out);
    if (SUCCEEDED(hr) && out && *out) {
        ID3D12Device *dev = NULL; IUnknown *u = (IUnknown *)*out;
        if (SUCCEEDED(u->lpVtbl->QueryInterface(u, &IID_ID3D12Device, (void **)&dev)) && dev) { patch_device(dev); dev->lpVtbl->Release(dev); }
    }
    return hr;
}
static void patch_factory_vtbl(void *iface)
{
    ID3D12DeviceFactoryVtbl *vt = *(ID3D12DeviceFactoryVtbl **)iface;
    patch_slot((void **)&vt->CreateDevice, (void *)hook_FactoryCreateDevice, (void **)&real_FactoryCreateDevice);
}

HRESULT WINAPI D3D12GetInterface(REFCLSID clsid, REFIID riid, void **out)
{
    typedef HRESULT (WINAPI *PFN)(REFCLSID, REFIID, void **);
    PFN fn = real_dll ? (PFN)GetProcAddress(real_dll, "D3D12GetInterface") : NULL;
    HRESULT hr;
    if (!fn) {
        LOG("D3D12GetInterface asked of a D3DMetal without it");
        if (out) *out = NULL;
        return E_NOINTERFACE;
    }
    hr = fn(clsid, riid, out);
    if (SUCCEEDED(hr) && out && *out && !idle) {
        ID3D12DeviceFactory *factory = NULL; IUnknown *u = (IUnknown *)*out;
        if (SUCCEEDED(u->lpVtbl->QueryInterface(u, &IID_ID3D12DeviceFactory, (void **)&factory)) && factory) {
            patch_factory_vtbl(factory);
            LOG("device factory %p patched", (void *)factory);
            factory->lpVtbl->Release(factory);
        }
    }
    if (dbg) LOG("D3D12GetInterface hr=0x%08lx", (unsigned long)hr);
    return hr;
}

// D3D12GetDebugInterface: D3DMetal has no debug layer implementation. When returning
// failure (or E_NOINTERFACE), D3DMetal neglects to set *out = NULL, violating COM
// conventions. Games using ComPtr<ID3D12Debug> without prior zero-initialization then
// attempt to call Release() on whatever uninitialized stack garbage was in that local
// slot, triggering an immediate page fault. We ensure *out is always NULL on failure.
HRESULT WINAPI D3D12GetDebugInterface(REFIID riid, void **out)
{
    typedef HRESULT (WINAPI *PFN)(REFIID, void **);
    PFN fn = (PFN)p_D3D12GetDebugInterface;
    HRESULT hr;
    if (out) *out = NULL;
    if (!fn) {
        LOG("D3D12GetDebugInterface asked of a D3DMetal without it");
        return E_NOINTERFACE;
    }
    hr = fn(riid, out);
    if (FAILED(hr) && out) *out = NULL;
    if (dbg) LOG("D3D12GetDebugInterface hr=0x%08lx out=%p", (unsigned long)hr, out ? *out : NULL);
    return hr;
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    if (reason == DLL_PROCESS_ATTACH) {
        LARGE_INTEGER f;
        self = inst;
        DisableThreadLibraryCalls(inst);
        InitializeCriticalSection(&ring_lock);
        InitializeCriticalSection(&pso_lock);
        QueryPerformanceFrequency(&f); qpc_freq = (UINT64)f.QuadPart;
        dbg = GetEnvironmentVariableA("HB_TSSHIM_DEBUG", NULL, 0) > 0;
        { char v[8]; idle = GetEnvironmentVariableA("HB_D3D12_TSSHIM", v, sizeof v) == 1 && v[0] == '0'; }   // kill switch
        { char v[8]; pass_depth_resolve = GetEnvironmentVariableA("HB_TSSHIM_DEPTHRESOLVE", v, sizeof v) == 1 && v[0] == '1'; }
        { char v[8]; claim_atomic64 = GetEnvironmentVariableA("HB_TSSHIM_ATOMIC64", v, sizeof v) == 1 && v[0] == '1'; }
        { char v[8]; keep_append_offsets = GetEnvironmentVariableA("HB_TSSHIM_APPEND_OFFSETS", v, sizeof v) == 1 && v[0] == '0'; }
        { char v[8]; keep_shadingrate = GetEnvironmentVariableA("HB_TSSHIM_SHADINGRATE", v, sizeof v) == 1 && v[0] == '0'; }
        { char v[8]; keep_unused_blend = GetEnvironmentVariableA("HB_TSSHIM_UNUSED_BLEND", v, sizeof v) == 1 && v[0] == '0'; }
        { char v[8]; keep_dualsrc = GetEnvironmentVariableA("HB_TSSHIM_DUALSRC_FIX", v, sizeof v) == 1 && v[0] == '0'; }
        if (!load_real()) return FALSE;
        RESOLVE(D3D12CoreCreateLayeredDevice); RESOLVE(D3D12CoreGetLayeredDeviceSize); RESOLVE(D3D12CoreRegisterLayers);
        RESOLVE(D3D12CreateRootSignatureDeserializer); RESOLVE(D3D12CreateVersionedRootSignatureDeserializer);
        RESOLVE(D3D12EnableExperimentalFeatures); RESOLVE(D3D12GetDebugInterface); RESOLVE(D3D12SerializeRootSignature);
        RESOLVE(D3D12SerializeVersionedRootSignature); RESOLVE(GetBehaviorValue);
        // Forza Horizon 6's exception chain (exception_chain.h), once nothing above can make this DLL fail to
        // load: ntdll.dll then calls into it for good, so it is pinned first. One line about it, and the game's
        // build, goes to C:\windows\temp\iodus-exception-chain.txt.
        {
            HMODULE pinned; const char *why = "this DLL could not be pinned"; FILE *f;
            IMAGE_NT_HEADERS *exe = RtlImageNtHeader(GetModuleHandleW(NULL));
            if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, (LPCWSTR)(void *)DllMain, &pinned))
                chain_install(&why);
            if ((f = fopen("C:\\windows\\temp\\iodus-exception-chain.txt", "w"))) {
                fprintf(f, "exception chain: %s; game build %08lx size %08lx checksum %08lx\n", why,
                        exe ? (unsigned long)exe->FileHeader.TimeDateStamp : 0, exe ? (unsigned long)exe->OptionalHeader.SizeOfImage : 0,
                        exe ? (unsigned long)exe->OptionalHeader.CheckSum : 0);
                fclose(f);
            }
            if (strncmp(why, "not a tested", 12)) fprintf(stderr, "iOdus d3d12: exception chain: %s\n", why);
        }
        LOG("loaded in front of the real d3d12.dll");
    }
    return TRUE;
}
