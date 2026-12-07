/* Draws a triangle with Direct3D 11 or 12, reads the pixels back, and shows
 * some frames in a window. No Xbox code and no network.
 * check-runtimes.py builds this program and runs it with each runtime.
 * Usage: graphics-check.exe 11|12|xbox
 * "xbox" only loads the Xbox runtime DLL and looks for its exports. It calls no Xbox function.
 * Output: lines with "key=value". The last line is "result=ok" or "result=failed <step> <code>".
 */
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#include <initguid.h>
#include <windows.h>
#include <dxgi1_4.h>
#include <d3d11.h>
#include <d3d12.h>
#include <stdio.h>
#include <string.h>
#include "shaders.h"

#define SIZE 256
#define FRAMES 120
#define FORMAT DXGI_FORMAT_R8G8B8A8_UNORM

static void fail(const char *step, HRESULT hr)
{
    printf("result=failed %s 0x%08lx\n", step, (unsigned long)hr);
    fflush(stdout);
    ExitProcess(1);
}
#define CHECK(step, call) do { HRESULT hr_ = (call); if (FAILED(hr_)) fail(step, hr_); } while (0)

static const float blue[4] = {0, 0, 1, 1};

/* The Direct3D DLLs load here and not with the program, so that the output names a DLL that fails. */
static FARPROC function(const char *dll, const char *name)
{
    HMODULE module = LoadLibraryA(dll);
    if (!module) fail(dll, HRESULT_FROM_WIN32(GetLastError()));
    FARPROC address = GetProcAddress(module, name);
    if (!address) fail(name, HRESULT_FROM_WIN32(GetLastError()));
    return address;
}

/* The shaders draw a triangle that covers the center, but not the top left corner. */
static void check_pixels(const BYTE *data, UINT pitch)
{
    const BYTE *center = data + (SIZE / 2) * pitch + (SIZE / 2) * 4, *corner = data + 4 * pitch + 4 * 4;
    printf("center=%02x%02x%02x corner=%02x%02x%02x\n", center[0], center[1], center[2], corner[0], corner[1], corner[2]);
    if (center[0] || center[1] != 255 || center[2] || corner[0] || corner[1] || corner[2] != 255)
        fail("wrong-pixels", E_FAIL);
}

static HWND make_window(void)
{
    WNDCLASSA wc = {0};
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "iOdusGraphicsCheck";
    RegisterClassA(&wc);
    HWND window = CreateWindowA(wc.lpszClassName, "iOdus graphics check", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                                100, 100, 400, 400, NULL, NULL, wc.hInstance, NULL);
    if (!window) fail("window", HRESULT_FROM_WIN32(GetLastError()));
    return window;
}

static void pump(void)
{
    MSG msg;
    while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
}

static double now_ms(void)
{
    LARGE_INTEGER t, f;
    QueryPerformanceCounter(&t);
    QueryPerformanceFrequency(&f);
    return 1000.0 * t.QuadPart / f.QuadPart;
}

static void print_adapter(IDXGIAdapter *adapter)
{
    DXGI_ADAPTER_DESC desc;
    CHECK("adapter-desc", IDXGIAdapter_GetDesc(adapter, &desc));
    printf("adapter=%ls vendor=0x%04x device=0x%04x\n", desc.Description, desc.VendorId, desc.DeviceId);
}

static void swapchain_desc(DXGI_SWAP_CHAIN_DESC1 *desc)
{
    memset(desc, 0, sizeof(*desc));
    desc->Width = desc->Height = SIZE;
    desc->Format = FORMAT;
    desc->SampleDesc.Count = 1;
    desc->BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc->BufferCount = 2;
    desc->SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
}

static void run11(void)
{
    ID3D11Device *device;
    ID3D11DeviceContext *context;
    D3D_FEATURE_LEVEL wanted[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0}, level;
    PFN_D3D11_CREATE_DEVICE create = (PFN_D3D11_CREATE_DEVICE)(void *)function("d3d11.dll", "D3D11CreateDevice");
    CHECK("device", create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, wanted, 2, D3D11_SDK_VERSION,
                           &device, &level, &context));
    printf("feature_level=%x\n", level);
    IDXGIDevice *dxgi;
    IDXGIAdapter *adapter;
    IDXGIFactory2 *factory;
    CHECK("dxgi-device", ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi));
    CHECK("adapter", IDXGIDevice_GetAdapter(dxgi, &adapter));
    print_adapter(adapter);
    CHECK("factory", IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory2, (void **)&factory));

    ID3D11VertexShader *vs;
    ID3D11PixelShader *ps;
    CHECK("vertex-shader", ID3D11Device_CreateVertexShader(device, vs_code, sizeof(vs_code), NULL, &vs));
    CHECK("pixel-shader", ID3D11Device_CreatePixelShader(device, ps_code, sizeof(ps_code), NULL, &ps));
    D3D11_TEXTURE2D_DESC td = {SIZE, SIZE, 1, 1, FORMAT, {1, 0}, D3D11_USAGE_DEFAULT, D3D11_BIND_RENDER_TARGET, 0, 0};
    ID3D11Texture2D *target, *staging;
    ID3D11RenderTargetView *view;
    CHECK("target", ID3D11Device_CreateTexture2D(device, &td, NULL, &target));
    td.Usage = D3D11_USAGE_STAGING; td.BindFlags = 0; td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    CHECK("staging", ID3D11Device_CreateTexture2D(device, &td, NULL, &staging));
    CHECK("target-view", ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)target, NULL, &view));

    D3D11_VIEWPORT viewport = {0, 0, SIZE, SIZE, 0, 1};
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
    ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
    ID3D11DeviceContext_ClearRenderTargetView(context, view, blue);
    ID3D11DeviceContext_Draw(context, 3, 0);
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)staging, (ID3D11Resource *)target);
    D3D11_MAPPED_SUBRESOURCE map;
    CHECK("map", ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map));
    check_pixels(map.pData, map.RowPitch);
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);

    DXGI_SWAP_CHAIN_DESC1 sd;
    IDXGISwapChain1 *swapchain;
    swapchain_desc(&sd);
    HWND window = make_window();
    CHECK("swapchain", IDXGIFactory2_CreateSwapChainForHwnd(factory, (IUnknown *)device, window, &sd, NULL, NULL, &swapchain));
    double start = now_ms();
    for (int i = 0; i < FRAMES; i++)
    {
        ID3D11Texture2D *back;
        ID3D11RenderTargetView *back_view;
        pump();
        CHECK("back-buffer", IDXGISwapChain1_GetBuffer(swapchain, 0, &IID_ID3D11Texture2D, (void **)&back));
        CHECK("back-view", ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &back_view));
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &back_view, NULL);
        ID3D11DeviceContext_ClearRenderTargetView(context, back_view, blue);
        ID3D11DeviceContext_Draw(context, 3, 0);
        CHECK("present", IDXGISwapChain1_Present(swapchain, 1, 0));
        ID3D11RenderTargetView_Release(back_view);
        ID3D11Texture2D_Release(back);
    }
    printf("frames=%d ms=%.0f\n", FRAMES, now_ms() - start);
    CHECK("device-removed", ID3D11Device_GetDeviceRemovedReason(device));
}

static ID3D12CommandQueue *queue;
static ID3D12Fence *fence;
static HANDLE fence_event;
static UINT64 fence_value;

static void wait_gpu(void)
{
    CHECK("signal", ID3D12CommandQueue_Signal(queue, fence, ++fence_value));
    if (ID3D12Fence_GetCompletedValue(fence) >= fence_value) return;
    CHECK("fence-event", ID3D12Fence_SetEventOnCompletion(fence, fence_value, fence_event));
    if (WaitForSingleObject(fence_event, 20000) != WAIT_OBJECT_0) fail("gpu-timeout", E_FAIL);
}

static void barrier(ID3D12GraphicsCommandList *list, ID3D12Resource *resource, D3D12_RESOURCE_STATES from, D3D12_RESOURCE_STATES to)
{
    D3D12_RESOURCE_BARRIER b = {0};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition.pResource = resource;
    b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    b.Transition.StateBefore = from;
    b.Transition.StateAfter = to;
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &b);
}

static void run12(void)
{
    IDXGIFactory4 *factory;
    IDXGIAdapter1 *adapter;
    ID3D12Device *device;
    HRESULT (WINAPI *create_factory)(REFIID, void **) = (void *)function("dxgi.dll", "CreateDXGIFactory1");
    PFN_D3D12_CREATE_DEVICE create = (PFN_D3D12_CREATE_DEVICE)(void *)function("d3d12.dll", "D3D12CreateDevice");
    PFN_D3D12_SERIALIZE_ROOT_SIGNATURE serialize =
        (PFN_D3D12_SERIALIZE_ROOT_SIGNATURE)(void *)function("d3d12.dll", "D3D12SerializeRootSignature");
    CHECK("factory", create_factory(&IID_IDXGIFactory4, (void **)&factory));
    CHECK("adapter", IDXGIFactory4_EnumAdapters1(factory, 0, &adapter));
    print_adapter((IDXGIAdapter *)adapter);
    CHECK("device", create((IUnknown *)adapter, D3D_FEATURE_LEVEL_12_0, &IID_ID3D12Device, (void **)&device));
    D3D12_FEATURE_DATA_SHADER_MODEL model = {0x66};
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_SHADER_MODEL, &model, sizeof(model))))
        printf("shader_model=%x\n", model.HighestShaderModel);

    D3D12_COMMAND_QUEUE_DESC qd = {D3D12_COMMAND_LIST_TYPE_DIRECT, 0, 0, 0};
    ID3D12CommandAllocator *allocator;
    ID3D12GraphicsCommandList *list;
    CHECK("queue", ID3D12Device_CreateCommandQueue(device, &qd, &IID_ID3D12CommandQueue, (void **)&queue));
    CHECK("fence", ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence));
    fence_event = CreateEventA(NULL, FALSE, FALSE, NULL);
    CHECK("allocator", ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                                           &IID_ID3D12CommandAllocator, (void **)&allocator));

    D3D12_ROOT_SIGNATURE_DESC rd = {0};
    ID3DBlob *blob, *errors = NULL;
    ID3D12RootSignature *root;
    CHECK("serialize-root", serialize(&rd, D3D_ROOT_SIGNATURE_VERSION_1, &blob, &errors));
    CHECK("root-signature", ID3D12Device_CreateRootSignature(device, 0, ID3D10Blob_GetBufferPointer(blob),
                                ID3D10Blob_GetBufferSize(blob), &IID_ID3D12RootSignature, (void **)&root));
    D3D12_GRAPHICS_PIPELINE_STATE_DESC pd = {0};
    ID3D12PipelineState *pipeline;
    pd.pRootSignature = root;
    pd.VS.pShaderBytecode = vs_code; pd.VS.BytecodeLength = sizeof(vs_code);
    pd.PS.pShaderBytecode = ps_code; pd.PS.BytecodeLength = sizeof(ps_code);
    pd.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pd.SampleMask = ~0u;
    pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pd.RasterizerState.DepthClipEnable = TRUE;
    pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pd.NumRenderTargets = 1;
    pd.RTVFormats[0] = FORMAT;
    pd.SampleDesc.Count = 1;
    CHECK("pipeline", ID3D12Device_CreateGraphicsPipelineState(device, &pd, &IID_ID3D12PipelineState, (void **)&pipeline));
    CHECK("list", ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator, pipeline,
                                                 &IID_ID3D12GraphicsCommandList, (void **)&list));
    CHECK("close", ID3D12GraphicsCommandList_Close(list));

    DXGI_SWAP_CHAIN_DESC1 sd;
    IDXGISwapChain1 *swapchain1;
    IDXGISwapChain3 *swapchain;
    swapchain_desc(&sd);
    HWND window = make_window();
    CHECK("swapchain", IDXGIFactory4_CreateSwapChainForHwnd(factory, (IUnknown *)queue, window, &sd, NULL, NULL, &swapchain1));
    CHECK("swapchain3", IDXGISwapChain1_QueryInterface(swapchain1, &IID_IDXGISwapChain3, (void **)&swapchain));

    /* Views 0 and 1: the window. View 2: the texture that the CPU reads back. */
    D3D12_DESCRIPTOR_HEAP_DESC hd = {D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 3, 0, 0};
    ID3D12DescriptorHeap *heap;
    ID3D12Resource *targets[3], *readback;
    D3D12_CPU_DESCRIPTOR_HANDLE first, views[3];
    CHECK("heap", ID3D12Device_CreateDescriptorHeap(device, &hd, &IID_ID3D12DescriptorHeap, (void **)&heap));
    first = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(heap);
    UINT step = ID3D12Device_GetDescriptorHandleIncrementSize(device, D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
    D3D12_HEAP_PROPERTIES gpu = {D3D12_HEAP_TYPE_DEFAULT, 0, 0, 1, 1}, cpu = {D3D12_HEAP_TYPE_READBACK, 0, 0, 1, 1};
    D3D12_RESOURCE_DESC td = {D3D12_RESOURCE_DIMENSION_TEXTURE2D, 0, SIZE, SIZE, 1, 1, FORMAT, {1, 0},
                              D3D12_TEXTURE_LAYOUT_UNKNOWN, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET};
    D3D12_RESOURCE_DESC bd = {D3D12_RESOURCE_DIMENSION_BUFFER, 0, SIZE * SIZE * 4, 1, 1, 1, DXGI_FORMAT_UNKNOWN, {1, 0},
                              D3D12_TEXTURE_LAYOUT_ROW_MAJOR, D3D12_RESOURCE_FLAG_NONE};
    CHECK("back-buffer", IDXGISwapChain3_GetBuffer(swapchain, 0, &IID_ID3D12Resource, (void **)&targets[0]));
    CHECK("back-buffer", IDXGISwapChain3_GetBuffer(swapchain, 1, &IID_ID3D12Resource, (void **)&targets[1]));
    D3D12_CLEAR_VALUE clear = {0};
    clear.Format = FORMAT;
    memcpy(clear.Color, blue, sizeof(blue));
    CHECK("target", ID3D12Device_CreateCommittedResource(device, &gpu, 0, &td, D3D12_RESOURCE_STATE_COPY_SOURCE, &clear,
                                                         &IID_ID3D12Resource, (void **)&targets[2]));
    CHECK("readback", ID3D12Device_CreateCommittedResource(device, &cpu, 0, &bd, D3D12_RESOURCE_STATE_COPY_DEST, NULL,
                                                           &IID_ID3D12Resource, (void **)&readback));
    for (int i = 0; i < 3; i++)
    {
        views[i].ptr = first.ptr + i * step;
        ID3D12Device_CreateRenderTargetView(device, targets[i], NULL, views[i]);
    }

    double start = 0;
    /* Frame -1 goes to the texture. The other frames go to the window. */
    for (int i = -1; i < FRAMES; i++)
    {
        int n = i < 0 ? 2 : (int)IDXGISwapChain3_GetCurrentBackBufferIndex(swapchain);
        D3D12_RESOURCE_STATES idle = i < 0 ? D3D12_RESOURCE_STATE_COPY_SOURCE : D3D12_RESOURCE_STATE_PRESENT;
        D3D12_VIEWPORT viewport = {0, 0, SIZE, SIZE, 0, 1};
        D3D12_RECT scissor = {0, 0, SIZE, SIZE};
        if (i == 0) start = now_ms();
        pump();
        CHECK("reset-allocator", ID3D12CommandAllocator_Reset(allocator));
        CHECK("reset-list", ID3D12GraphicsCommandList_Reset(list, allocator, pipeline));
        barrier(list, targets[n], idle, D3D12_RESOURCE_STATE_RENDER_TARGET);
        ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, root);
        ID3D12GraphicsCommandList_RSSetViewports(list, 1, &viewport);
        ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, &scissor);
        ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &views[n], FALSE, NULL);
        ID3D12GraphicsCommandList_ClearRenderTargetView(list, views[n], blue, 0, NULL);
        ID3D12GraphicsCommandList_IASetPrimitiveTopology(list, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0);
        barrier(list, targets[n], D3D12_RESOURCE_STATE_RENDER_TARGET, idle);
        if (i < 0)
        {
            D3D12_TEXTURE_COPY_LOCATION from = {0}, to = {0};
            from.pResource = targets[2];
            from.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
            to.pResource = readback;
            to.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
            to.PlacedFootprint.Footprint.Format = FORMAT;
            to.PlacedFootprint.Footprint.Width = to.PlacedFootprint.Footprint.Height = SIZE;
            to.PlacedFootprint.Footprint.Depth = 1;
            to.PlacedFootprint.Footprint.RowPitch = SIZE * 4;
            ID3D12GraphicsCommandList_CopyTextureRegion(list, &to, 0, 0, 0, &from, NULL);
        }
        CHECK("close", ID3D12GraphicsCommandList_Close(list));
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, (ID3D12CommandList **)&list);
        if (i >= 0) CHECK("present", IDXGISwapChain3_Present(swapchain, 1, 0));
        wait_gpu();
        if (i < 0)
        {
            void *data;
            CHECK("map", ID3D12Resource_Map(readback, 0, NULL, &data));
            check_pixels(data, SIZE * 4);
            ID3D12Resource_Unmap(readback, 0, NULL);
        }
    }
    printf("frames=%d ms=%.0f\n", FRAMES, now_ms() - start);
    CHECK("device-removed", ID3D12Device_GetDeviceRemovedReason(device));
}

static void run_xbox(void)
{
    HMODULE module = LoadLibraryA("xgameruntime.dll");
    if (!module) fail("load-xgameruntime", HRESULT_FROM_WIN32(GetLastError()));
    if (!GetProcAddress(module, "QueryApiImpl")) fail("QueryApiImpl", E_FAIL);
    if (!GetProcAddress(module, "InitializeApiImpl")) fail("InitializeApiImpl", E_FAIL);
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc == 2 && !strcmp(argv[1], "11")) run11();
    else if (argc == 2 && !strcmp(argv[1], "12")) run12();
    else if (argc == 2 && !strcmp(argv[1], "xbox")) run_xbox();
    else { printf("usage: graphics-check.exe 11|12|xbox\n"); return 2; }
    printf("result=ok\n");
    /* The result is complete. A normal exit would also test the shutdown order of the driver. */
    fflush(stdout);
    ExitProcess(0);
}
