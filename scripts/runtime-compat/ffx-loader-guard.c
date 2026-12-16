// A guard in front of amd_fidelityfx_loader_dx12.dll, for The Witcher 3 (GDK, 5.02).
//
// The game imports the AMD loader directly, so this DLL is in the process before the
// game starts. iodus-wine-launch puts it in the temporary launch folder; the AMD
// loader stays available there as iodus_ffx_native.dll. It does this:
//
// 1. ffxQuery(versions): AMD's library can find no upscaler for the GPU. The game reads
//    the first version of the list without a check, also when the list is empty, and
//    crashes. The guard then answers with one version. (On an M5 Pro the list is not
//    empty, and the guard does not change it.)
// 2. ffxCreateContext: when AMD's library fails, the game gets a context that does
//    nothing, so FSR has no effect.
// 3. Stream-output pipelines: Apple's shader converter crashes on them, so the device
//    refuses them (E_INVALIDARG).
// 4. D3D12CreateDevice without an output pointer returns S_FALSE in Wine and S_OK here.
// 5. MiniDumpWriteDump: the crash reporter of the game crashes in Wine (see below). The
//    guard writes the crash to its log (%LOCALAPPDATA%\\iodus-ffx-guard.log) instead.
//
// The causes 1 to 4 were found by the authors of
// https://github.com/tholtman1-del/witcher3-crossover-fix and
// https://github.com/Dellety/witcher3-501-crossover-fix (MIT). This is a new
// implementation for iOdus: it changes no game file and no Wine setting.
#define COBJMACROS
#include <windows.h>
#include <d3d12.h>
#include <stdint.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>

typedef struct header { uint64_t type; struct header *next; } header;
struct versions { header h; uint64_t create_type; void *device; uint64_t *count; uint64_t *ids; const char **names; };
struct provider_version { header h; uint64_t id; const char *name; };
struct memory_usage { header h; uint64_t *usage; };

typedef uint32_t (*create_fn)(void **, header *, const void *);
typedef uint32_t (*destroy_fn)(void **, const void *);
typedef uint32_t (*configure_fn)(void **, const header *);
typedef uint32_t (*query_fn)(void **, header *);

#define QUERY_VERSIONS          4u
#define QUERY_PROVIDER_VERSION  6u
#define CREATE_UPSCALE          0x00010000u
#define CREATE_FRAMEGEN         0x00020001u
#define FFX_OK                  0u
#define FFX_ERROR               1u
#define VERSION_NAME            "FSR (not available)"

static HMODULE native;
static create_fn native_create;
static destroy_fn native_destroy;
static configure_fn native_configure, native_dispatch;
static query_fn native_query;
static INIT_ONCE native_once = INIT_ONCE_STATIC_INIT;
static HANDLE log_file = INVALID_HANDLE_VALUE;
static int empty_context;               // its address marks a context that does nothing

static void say(const char *format, ...)
{
    char text[1100];
    va_list args;
    int size = snprintf(text, sizeof text, "[%lu %04lx] ", GetTickCount(), GetCurrentThreadId());
    va_start(args, format);
    int more = vsnprintf(text + size, sizeof text - size - 1, format, args);
    va_end(args);
    if (more < 0) return;
    size += more;
    if (size > (int)sizeof text - 2) size = sizeof text - 2;
    text[size++] = '\n';
    DWORD done;
    if (log_file != INVALID_HANDLE_VALUE) WriteFile(log_file, text, size, &done, NULL);
}

static BOOL CALLBACK load_native(INIT_ONCE *once, void *param, void **context)
{
    (void)once; (void)param; (void)context;
    native = LoadLibraryW(L"iodus_ffx_native.dll");
    if (!native) { say("AMD loader: error %lu", GetLastError()); return TRUE; }
    native_create = (create_fn)(void *)GetProcAddress(native, "ffxCreateContext");
    native_destroy = (destroy_fn)(void *)GetProcAddress(native, "ffxDestroyContext");
    native_configure = (configure_fn)(void *)GetProcAddress(native, "ffxConfigure");
    native_query = (query_fn)(void *)GetProcAddress(native, "ffxQuery");
    native_dispatch = (configure_fn)(void *)GetProcAddress(native, "ffxDispatch");
    return TRUE;
}

static void need_native(void) { InitOnceExecuteOnce(&native_once, load_native, NULL, NULL); }
static int is_empty(void **context) { return context && *context == &empty_context; }

uint32_t ffxQuery(void **context, header *desc)
{
    uint64_t type = desc ? desc->type : 0;
    need_native();
    if (is_empty(context)) {
        if (type == QUERY_PROVIDER_VERSION) {
            struct provider_version *q = (struct provider_version *)desc;
            q->id = 1; q->name = VERSION_NAME;
            return FFX_OK;
        }
        // Questions about ratios and jitter need no context.
        return native_query ? native_query(NULL, desc) : FFX_ERROR;
    }
    uint32_t result = native_query ? native_query(context, desc) : FFX_ERROR;
    if (type == QUERY_VERSIONS) {
        struct versions *q = (struct versions *)desc;
        uint64_t count = q->count ? *q->count : 0;
        say("FSR versions for %#llx: result %u, count %llu", (unsigned long long)q->create_type, result, (unsigned long long)count);
        // One made-up version stays one on the second call, when the game gives the arrays.
        if (result != FFX_OK || !count || (q->ids && !q->ids[0] && q->names && !q->names[0])) {
            if (q->count) *q->count = 1;
            if (q->ids) q->ids[0] = 1;
            if (q->names) q->names[0] = VERSION_NAME;
            return FFX_OK;
        }
    }
    return result;
}

uint32_t ffxCreateContext(void **context, header *desc, const void *memory)
{
    uint64_t type = desc ? desc->type : 0;
    need_native();
    uint32_t result = native_create ? native_create(context, desc, memory) : FFX_ERROR;
    say("FSR context %#llx: result %u", (unsigned long long)type, result);
    if (result != FFX_OK && context && (type == CREATE_UPSCALE || type == CREATE_FRAMEGEN)) {
        *context = &empty_context;
        return FFX_OK;
    }
    return result;
}

uint32_t ffxDestroyContext(void **context, const void *memory)
{
    if (is_empty(context)) { *context = NULL; return FFX_OK; }
    need_native();
    return native_destroy ? native_destroy(context, memory) : FFX_ERROR;
}

uint32_t ffxConfigure(void **context, const header *desc)
{
    if (is_empty(context)) return FFX_OK;
    need_native();
    return native_configure ? native_configure(context, desc) : FFX_ERROR;
}

uint32_t ffxDispatch(void **context, const header *desc)
{
    if (is_empty(context)) return FFX_OK;
    need_native();
    return native_dispatch ? native_dispatch(context, desc) : FFX_ERROR;
}

// ---- the Direct3D 12 device ----

typedef HRESULT (STDMETHODCALLTYPE *query_interface_fn)(void *, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *graphics_fn)(void *, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *stream_fn)(void *, const D3D12_PIPELINE_STATE_STREAM_DESC *, REFIID, void **);
typedef HRESULT (WINAPI *create_device_fn)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);

#define SLOT_GRAPHICS   10      // ID3D12Device::CreateGraphicsPipelineState
#define SLOT_STREAM     47      // ID3D12Device2::CreatePipelineState
#define TABLE_SLOTS     160     // more than ID3D12Device14 has
#define TABLE_PREFIX    32      // C++ data in front of the table: D3DMetal reads its base class offsets there

static create_device_fn native_create_device;
static query_interface_fn native_query_interface;
static graphics_fn native_graphics;
static stream_fn native_stream;
static void **native_table, **guard_table;
static SRWLOCK table_lock = SRWLOCK_INIT;

static void guard_device(void *device);

static HRESULT STDMETHODCALLTYPE guard_query_interface(void *device, REFIID iid, void **out)
{
    HRESULT hr = native_query_interface(device, iid, out);
    // A newer device interface can be a different pointer.
    if (hr == S_OK && out && *out && *out != device && *(void ***)*out == native_table) guard_device(*out);
    return hr;
}

static HRESULT STDMETHODCALLTYPE guard_graphics(void *device, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *desc, REFIID iid, void **out)
{
    if (desc && desc->StreamOutput.NumEntries) {
        say("refused a stream-output pipeline (%u entries, GS %u, PS %u bytes)", desc->StreamOutput.NumEntries,
            (unsigned)desc->GS.BytecodeLength, (unsigned)desc->PS.BytecodeLength);
        if (out) *out = NULL;
        return E_INVALIDARG;
    }
    HRESULT hr = native_graphics(device, desc, iid, out);
    if (FAILED(hr)) say("graphics pipeline: %08lx", hr);
    return hr;
}

// The size of a part of a pipeline stream, without its type. 0: unknown.
static size_t part_size(unsigned type, size_t *align)
{
    *align = 4;
    switch (type) {
    case 0: case 1: case 2: case 3: case 4: case 5: case 6: case 24: case 25:
        *align = 8; return type ? sizeof(D3D12_SHADER_BYTECODE) : sizeof(void *);
    case 7: *align = 8; return sizeof(D3D12_STREAM_OUTPUT_DESC);
    case 8: return sizeof(D3D12_BLEND_DESC);
    case 10: return sizeof(D3D12_RASTERIZER_DESC);
    case 11: return sizeof(D3D12_DEPTH_STENCIL_DESC);
    case 12: *align = 8; return sizeof(D3D12_INPUT_LAYOUT_DESC);
    case 15: return 36;     // eight formats and their number
    case 17: return sizeof(DXGI_SAMPLE_DESC);
    case 19: *align = 8; return sizeof(D3D12_CACHED_PIPELINE_STATE);
    case 21: return sizeof(D3D12_DEPTH_STENCIL_DESC1);
    case 22: *align = 8; return sizeof(D3D12_VIEW_INSTANCING_DESC);
    case 9: case 13: case 14: case 16: case 18: case 20: return 4;
    default: return 0;
    }
}

static HRESULT STDMETHODCALLTYPE guard_stream(void *device, const D3D12_PIPELINE_STATE_STREAM_DESC *desc, REFIID iid, void **out)
{
    const BYTE *data = desc ? desc->pPipelineStateSubobjectStream : NULL;
    size_t size = desc ? desc->SizeInBytes : 0, at = 0, align;
    while (data && at + 8 <= size) {
        unsigned type = *(const unsigned *)(data + at);
        size_t part = part_size(type, &align), body = (at + 4 + align - 1) & ~(align - 1);
        if (!part || body + part > size) break;
        if (type == 7 && ((const D3D12_STREAM_OUTPUT_DESC *)(data + body))->NumEntries) {
            say("refused a stream-output pipeline (stream form)");
            if (out) *out = NULL;
            return E_INVALIDARG;
        }
        at = (body + part + 7) & ~(size_t)7;
    }
    HRESULT hr = native_stream(device, desc, iid, out);
    if (FAILED(hr)) say("pipeline stream: %08lx", hr);
    return hr;
}

// Gives this one device a copy of its method table. The table of D3DMetal does not change.
static void guard_device(void *device)
{
    void **table = *(void ***)device;
    AcquireSRWLockExclusive(&table_lock);
    if (!guard_table) {
        void **copy = HeapAlloc(GetProcessHeap(), 0, (TABLE_PREFIX + TABLE_SLOTS) * sizeof(void *));
        if (copy) {
            memcpy(copy, table - TABLE_PREFIX, (TABLE_PREFIX + TABLE_SLOTS) * sizeof(void *));
            copy += TABLE_PREFIX;
            native_table = table;
            native_query_interface = (query_interface_fn)table[0];
            native_graphics = (graphics_fn)table[SLOT_GRAPHICS];
            native_stream = (stream_fn)table[SLOT_STREAM];
            copy[0] = (void *)guard_query_interface;
            copy[SLOT_GRAPHICS] = (void *)guard_graphics;
            copy[SLOT_STREAM] = (void *)guard_stream;
            guard_table = copy;
        }
    }
    if (guard_table && table == native_table) {
        *(void ***)device = guard_table;
        say("device %p is guarded", device);
    } else if (table != guard_table) {
        say("device %p has an unknown method table", device);
    }
    ReleaseSRWLockExclusive(&table_lock);
}

static HRESULT WINAPI guard_create_device(IUnknown *adapter, D3D_FEATURE_LEVEL level, REFIID iid, void **out)
{
    HRESULT hr = native_create_device(adapter, level, iid, out);
    say("D3D12CreateDevice level %#x: %08lx, device %p", level, hr, out ? *out : NULL);
    if (hr == S_FALSE && !out) return S_OK;
    if (SUCCEEDED(hr) && out && !*out) return E_FAIL;
    if (SUCCEEDED(hr) && out) guard_device(*out);
    return hr;
}

// ---- crash reports ----
//
// Wine's dbghelp also gives the macOS modules of the process to the callback of
// MiniDumpWriteDump. Their names have no extension. The game looks for the "." without
// a limit, so its crash reporter crashes, and the player sees a black screen. The guard
// writes the crash to its log and makes no dump. The game can then close.

#pragma pack(push, 4)
struct dump_exception { DWORD thread; EXCEPTION_POINTERS *pointers; BOOL client; };
#pragma pack(pop)

static void log_stack(uint64_t rsp)
{
    BYTE *base = (BYTE *)GetModuleHandleW(NULL);
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    char line[600] = "";
    size_t used = 0;
    for (int block = 0; block < 64 && used < sizeof line - 20; block++) {
        uint64_t part[16];
        SIZE_T got = 0;
        if (!ReadProcessMemory(GetCurrentProcess(), (void *)(rsp + block * sizeof part), part, sizeof part, &got)) break;
        for (int i = 0; i < 16 && used < sizeof line - 20; i++)
            if (part[i] > (uint64_t)base + 0x1000 && part[i] < (uint64_t)base + nt->OptionalHeader.SizeOfImage)
                used += snprintf(line + used, sizeof line - used, " %llx", (unsigned long long)part[i]);
    }
    say("  stack:%s", line);
}

static void log_crash(const char *from, DWORD thread, const EXCEPTION_POINTERS *info)
{
    const EXCEPTION_RECORD *r = info->ExceptionRecord;
    const CONTEXT *c = info->ContextRecord;
    char name[MAX_PATH] = "?";
    HMODULE module = NULL;
    if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           (const WCHAR *)r->ExceptionAddress, &module)) GetModuleFileNameA(module, name, sizeof name);
    const char *file = strrchr(name, '\\');
    say("%s: %08lx in thread %04lx at %p (%s+%#llx) info %llx %llx %llx", from, r->ExceptionCode, thread, r->ExceptionAddress,
        file ? file + 1 : name, module ? (unsigned long long)((BYTE *)r->ExceptionAddress - (BYTE *)module) : 0ull,
        r->NumberParameters > 0 ? (unsigned long long)r->ExceptionInformation[0] : 0ull,
        r->NumberParameters > 1 ? (unsigned long long)r->ExceptionInformation[1] : 0ull,
        r->NumberParameters > 2 ? (unsigned long long)r->ExceptionInformation[2] : 0ull);
    say("  rax=%llx rbx=%llx rcx=%llx rdx=%llx rsi=%llx rdi=%llx rbp=%llx rsp=%llx r8=%llx r9=%llx r10=%llx r11=%llx r12=%llx r13=%llx r14=%llx r15=%llx",
        c->Rax, c->Rbx, c->Rcx, c->Rdx, c->Rsi, c->Rdi, c->Rbp, c->Rsp, c->R8, c->R9, c->R10, c->R11, c->R12, c->R13, c->R14, c->R15);
    log_stack(c->Rsp);
}

static BOOL WINAPI guard_dump(HANDLE process, DWORD pid, HANDLE file, DWORD type, const struct dump_exception *exception,
                              const void *user, const void *callback)
{
    (void)process; (void)pid; (void)file; (void)type; (void)user; (void)callback;
    if (exception && exception->pointers) {
        log_crash("CRASH", exception->thread, exception->pointers);
    } else {
        say("CRASH REPORT without an exception");
        log_stack((uint64_t)__builtin_frame_address(0));
    }
    SetLastError(ERROR_NOT_SUPPORTED);
    return FALSE;
}

static void WINAPI guard_debug_string(const char *text)
{
    static LONG count;
    if (text && InterlockedIncrement(&count) <= 200) say("game: %.500s", text);
}

// Replaces functions that the game program imports. Other modules keep theirs.
static void guard_imports(void)
{
    struct { const WCHAR *dll; const char *name; void *guard, *native; int changed; } list[] = {
        { L"d3d12.dll", "D3D12CreateDevice", (void *)guard_create_device, NULL, 0 },
        { L"dbghelp.dll", "MiniDumpWriteDump", (void *)guard_dump, NULL, 0 },
        { L"kernel32.dll", "OutputDebugStringA", (void *)guard_debug_string, NULL, 0 },
    };
    const int count = sizeof list / sizeof *list;
    BYTE *base = (BYTE *)GetModuleHandleW(NULL);
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY *dir = &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    for (int i = 0; i < count; i++) {
        HMODULE module = GetModuleHandleW(list[i].dll);
        list[i].native = module ? (void *)GetProcAddress(module, list[i].name) : NULL;
    }
    native_create_device = (create_device_fn)list[0].native;
    if (dir->VirtualAddress) {
        IMAGE_IMPORT_DESCRIPTOR *import = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir->VirtualAddress);
        for (; import->Name; import++)
            for (void **entry = (void **)(base + import->FirstThunk); *entry; entry++)
                for (int i = 0; i < count; i++) {
                    DWORD old;
                    if (!list[i].native || *entry != list[i].native) continue;
                    if (!VirtualProtect(entry, sizeof *entry, PAGE_READWRITE, &old)) break;
                    *entry = list[i].guard;
                    VirtualProtect(entry, sizeof *entry, old, &old);
                    list[i].changed++;
                    break;
                }
    }
    for (int i = 0; i < count; i++) say("import %s: %d changed", list[i].name, list[i].changed);
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason != DLL_PROCESS_ATTACH) return TRUE;
    DisableThreadLibraryCalls(instance);
    WCHAR path[MAX_PATH + 40];
    DWORD size = GetEnvironmentVariableW(L"LOCALAPPDATA", path, MAX_PATH);
    if (size && size < MAX_PATH) {
        wcscat(path, L"\\iodus-ffx-guard.log");
        log_file = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    }
    guard_imports();
    return TRUE;
}
