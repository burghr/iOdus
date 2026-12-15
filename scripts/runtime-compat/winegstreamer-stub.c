#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <mferror.h>
#include <string.h>

/* CLSIDs requested by msmpeg2vdec.dll (H.264) and msauddecmft.dll (AAC) */
static const CLSID CLSID_GStreamerH264Decoder =
    {0x1f1e273d, 0x12c0, 0x4b3a, {0x8e, 0x9b, 0x19, 0x33, 0xc2, 0x49, 0x8a, 0xea}};

static const CLSID CLSID_GStreamerAACDecoder =
    {0xe7889a8a, 0x2083, 0x4844, {0x83, 0x70, 0x5e, 0xe3, 0x49, 0xb1, 0x45, 0x03}};

/* Standard Media Foundation GUIDs (defined explicitly to avoid link-time libmfuuid gaps) */
static const GUID IODUS_MF_MT_MAJOR_TYPE =
    {0x48eba18e, 0xf8c9, 0x4687, {0xbf, 0x11, 0x0a, 0x74, 0xc9, 0xf9, 0x6a, 0x8f}};
static const GUID IODUS_MF_MT_SUBTYPE =
    {0xf7e34c9a, 0x42e8, 0x4714, {0xb7, 0x4b, 0xcb, 0x29, 0xd7, 0x2c, 0x35, 0xe5}};

static const GUID IODUS_MFMediaType_Video =
    {0x73646976, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
static const GUID IODUS_MFMediaType_Audio =
    {0x73647561, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

static const GUID IODUS_MFVideoFormat_H264 =
    {0x34363248, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
static const GUID IODUS_MFVideoFormat_NV12 =
    {0x3231564e, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
static const GUID IODUS_MFAudioFormat_AAC =
    {0x00001610, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
static const GUID IODUS_MFAudioFormat_PCM =
    {0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

static const IID IODUS_IID_IMFTransform =
    {0xbf94c121, 0x5b05, 0x4e6f, {0x80, 0x00, 0xba, 0x59, 0x89, 0x61, 0x41, 0x4d}};
static const IID IODUS_IID_IMFAttributes =
    {0x2cd2d921, 0xc447, 0x44a7, {0xa1, 0x3c, 0x4a, 0xda, 0xbf, 0xc2, 0x47, 0xe3}};

typedef HRESULT (WINAPI *PFN_MFCreateMediaType)(IMFMediaType **ppMFType);
typedef HRESULT (WINAPI *PFN_MFCreateAttributes)(IMFAttributes **ppMFAttributes, UINT32 cInitialSize);

static LONG g_dll_refs = 0;

static HRESULT create_media_type(const GUID *major, const GUID *subtype, IMFMediaType **out)
{
    static HMODULE hMfplat = NULL;
    static PFN_MFCreateMediaType pMFCreateMediaType = NULL;
    IMFMediaType *mt = NULL;
    HRESULT hr;

    if (!out)
        return E_POINTER;
    *out = NULL;

    if (!pMFCreateMediaType)
    {
        hMfplat = LoadLibraryA("mfplat.dll");
        if (hMfplat)
            pMFCreateMediaType = (PFN_MFCreateMediaType)GetProcAddress(hMfplat, "MFCreateMediaType");
    }
    if (!pMFCreateMediaType)
        return E_NOTIMPL;

    hr = pMFCreateMediaType(&mt);
    if (FAILED(hr))
        return hr;

    IMFMediaType_SetGUID(mt, &IODUS_MF_MT_MAJOR_TYPE, major);
    IMFMediaType_SetGUID(mt, &IODUS_MF_MT_SUBTYPE, subtype);
    *out = mt;
    return S_OK;
}

/* ---- Minimal IMFAttributes stub ---- */
typedef struct StubAttributes
{
    IMFAttributes IMFAttributes_iface;
    LONG ref;
} StubAttributes;

static inline StubAttributes *impl_from_IMFAttributes(IMFAttributes *iface)
{
    return (StubAttributes *)((char *)iface - offsetof(StubAttributes, IMFAttributes_iface));
}

static HRESULT WINAPI Attr_QueryInterface(IMFAttributes *iface, REFIID riid, void **ppv)
{
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IODUS_IID_IMFAttributes))
    {
        *ppv = iface;
        IMFAttributes_AddRef(iface);
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static ULONG WINAPI Attr_AddRef(IMFAttributes *iface)
{
    StubAttributes *This = impl_from_IMFAttributes(iface);
    return InterlockedIncrement(&This->ref);
}

static ULONG WINAPI Attr_Release(IMFAttributes *iface)
{
    StubAttributes *This = impl_from_IMFAttributes(iface);
    ULONG ref = InterlockedDecrement(&This->ref);
    if (!ref)
    {
        HeapFree(GetProcessHeap(), 0, This);
        InterlockedDecrement(&g_dll_refs);
    }
    return ref;
}

static HRESULT WINAPI Attr_GetItem(IMFAttributes *iface, REFGUID key, PROPVARIANT *val) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetItemType(IMFAttributes *iface, REFGUID key, MF_ATTRIBUTE_TYPE *type) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_CompareItem(IMFAttributes *iface, REFGUID key, REFPROPVARIANT val, BOOL *res) { if (res) *res = FALSE; return S_OK; }
static HRESULT WINAPI Attr_Compare(IMFAttributes *iface, IMFAttributes *theirs, MF_ATTRIBUTES_MATCH_TYPE type, BOOL *res) { if (res) *res = FALSE; return S_OK; }
static HRESULT WINAPI Attr_GetUINT32(IMFAttributes *iface, REFGUID key, UINT32 *val) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetUINT64(IMFAttributes *iface, REFGUID key, UINT64 *val) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetDouble(IMFAttributes *iface, REFGUID key, double *val) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetGUID(IMFAttributes *iface, REFGUID key, GUID *val) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetStringLength(IMFAttributes *iface, REFGUID key, UINT32 *len) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetString(IMFAttributes *iface, REFGUID key, LPWSTR str, UINT32 size, UINT32 *len) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetAllocatedString(IMFAttributes *iface, REFGUID key, LPWSTR *str, UINT32 *len) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetBlobSize(IMFAttributes *iface, REFGUID key, UINT32 *size) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetBlob(IMFAttributes *iface, REFGUID key, UINT8 *buf, UINT32 size, UINT32 *len) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetAllocatedBlob(IMFAttributes *iface, REFGUID key, UINT8 **buf, UINT32 *size) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_GetUnknown(IMFAttributes *iface, REFGUID key, REFIID riid, LPVOID *ppv) { return MF_E_ATTRIBUTENOTFOUND; }
static HRESULT WINAPI Attr_SetItem(IMFAttributes *iface, REFGUID key, REFPROPVARIANT val) { return S_OK; }
static HRESULT WINAPI Attr_DeleteItem(IMFAttributes *iface, REFGUID key) { return S_OK; }
static HRESULT WINAPI Attr_DeleteAllItems(IMFAttributes *iface) { return S_OK; }
static HRESULT WINAPI Attr_SetUINT32(IMFAttributes *iface, REFGUID key, UINT32 val) { return S_OK; }
static HRESULT WINAPI Attr_SetUINT64(IMFAttributes *iface, REFGUID key, UINT64 val) { return S_OK; }
static HRESULT WINAPI Attr_SetDouble(IMFAttributes *iface, REFGUID key, double val) { return S_OK; }
static HRESULT WINAPI Attr_SetGUID(IMFAttributes *iface, REFGUID key, REFGUID val) { return S_OK; }
static HRESULT WINAPI Attr_SetString(IMFAttributes *iface, REFGUID key, LPCWSTR val) { return S_OK; }
static HRESULT WINAPI Attr_SetBlob(IMFAttributes *iface, REFGUID key, const UINT8 *buf, UINT32 size) { return S_OK; }
static HRESULT WINAPI Attr_SetUnknown(IMFAttributes *iface, REFGUID key, IUnknown *unk) { return S_OK; }
static HRESULT WINAPI Attr_LockStore(IMFAttributes *iface) { return S_OK; }
static HRESULT WINAPI Attr_UnlockStore(IMFAttributes *iface) { return S_OK; }
static HRESULT WINAPI Attr_GetCount(IMFAttributes *iface, UINT32 *items) { if (items) *items = 0; return S_OK; }
static HRESULT WINAPI Attr_GetItemByIndex(IMFAttributes *iface, UINT32 idx, GUID *key, PROPVARIANT *val) { return E_INVALIDARG; }
static HRESULT WINAPI Attr_CopyAllItems(IMFAttributes *iface, IMFAttributes *dest) { return S_OK; }

static const IMFAttributesVtbl g_attr_vtbl = {
    Attr_QueryInterface, Attr_AddRef, Attr_Release,
    Attr_GetItem, Attr_GetItemType, Attr_CompareItem, Attr_Compare,
    Attr_GetUINT32, Attr_GetUINT64, Attr_GetDouble, Attr_GetGUID,
    Attr_GetStringLength, Attr_GetString, Attr_GetAllocatedString,
    Attr_GetBlobSize, Attr_GetBlob, Attr_GetAllocatedBlob, Attr_GetUnknown,
    Attr_SetItem, Attr_DeleteItem, Attr_DeleteAllItems,
    Attr_SetUINT32, Attr_SetUINT64, Attr_SetDouble, Attr_SetGUID,
    Attr_SetString, Attr_SetBlob, Attr_SetUnknown,
    Attr_LockStore, Attr_UnlockStore, Attr_GetCount, Attr_GetItemByIndex, Attr_CopyAllItems
};

/* ---- IMFTransform stub ---- */
typedef struct StubMFT
{
    IMFTransform IMFTransform_iface;
    LONG ref;
    BOOL is_audio;
    IMFMediaType *input_type;
    IMFMediaType *output_type;
} StubMFT;

static inline StubMFT *impl_from_IMFTransform(IMFTransform *iface)
{
    return (StubMFT *)((char *)iface - offsetof(StubMFT, IMFTransform_iface));
}

static HRESULT WINAPI MFT_QueryInterface(IMFTransform *iface, REFIID riid, void **ppv)
{
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IODUS_IID_IMFTransform))
    {
        *ppv = iface;
        IMFTransform_AddRef(iface);
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static ULONG WINAPI MFT_AddRef(IMFTransform *iface)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    return InterlockedIncrement(&This->ref);
}

static ULONG WINAPI MFT_Release(IMFTransform *iface)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    ULONG ref = InterlockedDecrement(&This->ref);
    if (!ref)
    {
        if (This->input_type) IMFMediaType_Release(This->input_type);
        if (This->output_type) IMFMediaType_Release(This->output_type);
        HeapFree(GetProcessHeap(), 0, This);
        InterlockedDecrement(&g_dll_refs);
    }
    return ref;
}

static HRESULT WINAPI MFT_GetStreamLimits(IMFTransform *iface, DWORD *in_min, DWORD *in_max, DWORD *out_min, DWORD *out_max)
{
    if (in_min) *in_min = 1;
    if (in_max) *in_max = 1;
    if (out_min) *out_min = 1;
    if (out_max) *out_max = 1;
    return S_OK;
}

static HRESULT WINAPI MFT_GetStreamCount(IMFTransform *iface, DWORD *in_count, DWORD *out_count)
{
    if (in_count) *in_count = 1;
    if (out_count) *out_count = 1;
    return S_OK;
}

static HRESULT WINAPI MFT_GetStreamIDs(IMFTransform *iface, DWORD in_size, DWORD *in_ids, DWORD out_size, DWORD *out_ids)
{
    return E_NOTIMPL;
}

static HRESULT WINAPI MFT_GetInputStreamInfo(IMFTransform *iface, DWORD id, MFT_INPUT_STREAM_INFO *info)
{
    if (!info) return E_POINTER;
    memset(info, 0, sizeof(*info));
    return S_OK;
}

static HRESULT WINAPI MFT_GetOutputStreamInfo(IMFTransform *iface, DWORD id, MFT_OUTPUT_STREAM_INFO *info)
{
    if (!info) return E_POINTER;
    memset(info, 0, sizeof(*info));
    info->cbSize = 4096;
    return S_OK;
}

static HRESULT create_attr_object(IMFAttributes **out)
{
    static HMODULE hMfplat = NULL;
    static PFN_MFCreateAttributes pMFCreateAttributes = NULL;
    if (!out) return E_POINTER;

    if (!pMFCreateAttributes)
    {
        hMfplat = LoadLibraryA("mfplat.dll");
        if (hMfplat)
            pMFCreateAttributes = (PFN_MFCreateAttributes)GetProcAddress(hMfplat, "MFCreateAttributes");
    }
    if (pMFCreateAttributes && SUCCEEDED(pMFCreateAttributes(out, 0)))
        return S_OK;

    StubAttributes *attr = (StubAttributes *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*attr));
    if (!attr) return E_OUTOFMEMORY;
    attr->IMFAttributes_iface.lpVtbl = &g_attr_vtbl;
    attr->ref = 1;
    InterlockedIncrement(&g_dll_refs);
    *out = &attr->IMFAttributes_iface;
    return S_OK;
}

static HRESULT WINAPI MFT_GetAttributes(IMFTransform *iface, IMFAttributes **attr)
{
    return create_attr_object(attr);
}

static HRESULT WINAPI MFT_GetInputStreamAttributes(IMFTransform *iface, DWORD id, IMFAttributes **attr)
{
    return create_attr_object(attr);
}

static HRESULT WINAPI MFT_GetOutputStreamAttributes(IMFTransform *iface, DWORD id, IMFAttributes **attr)
{
    return create_attr_object(attr);
}

static HRESULT WINAPI MFT_DeleteInputStream(IMFTransform *iface, DWORD id) { return E_NOTIMPL; }
static HRESULT WINAPI MFT_AddInputStreams(IMFTransform *iface, DWORD c, DWORD *ids) { return E_NOTIMPL; }

static HRESULT WINAPI MFT_GetInputAvailableType(IMFTransform *iface, DWORD id, DWORD idx, IMFMediaType **type)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    if (!type) return E_POINTER;
    *type = NULL;
    if (id != 0) return MF_E_INVALIDSTREAMNUMBER;
    if (idx > 0) return MF_E_NO_MORE_TYPES;

    if (This->is_audio)
        return create_media_type(&IODUS_MFMediaType_Audio, &IODUS_MFAudioFormat_AAC, type);
    return create_media_type(&IODUS_MFMediaType_Video, &IODUS_MFVideoFormat_H264, type);
}

static HRESULT WINAPI MFT_GetOutputAvailableType(IMFTransform *iface, DWORD id, DWORD idx, IMFMediaType **type)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    if (!type) return E_POINTER;
    *type = NULL;
    if (id != 0) return MF_E_INVALIDSTREAMNUMBER;
    if (idx > 0) return MF_E_NO_MORE_TYPES;

    if (This->is_audio)
        return create_media_type(&IODUS_MFMediaType_Audio, &IODUS_MFAudioFormat_PCM, type);
    return create_media_type(&IODUS_MFMediaType_Video, &IODUS_MFVideoFormat_NV12, type);
}

static HRESULT WINAPI MFT_SetInputType(IMFTransform *iface, DWORD id, IMFMediaType *type, DWORD flags)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    if (id != 0) return MF_E_INVALIDSTREAMNUMBER;
    if (flags & MFT_SET_TYPE_TEST_ONLY) return S_OK;
    if (This->input_type) IMFMediaType_Release(This->input_type);
    This->input_type = type;
    if (type) IMFMediaType_AddRef(type);
    return S_OK;
}

static HRESULT WINAPI MFT_SetOutputType(IMFTransform *iface, DWORD id, IMFMediaType *type, DWORD flags)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    if (id != 0) return MF_E_INVALIDSTREAMNUMBER;
    if (flags & MFT_SET_TYPE_TEST_ONLY) return S_OK;
    if (This->output_type) IMFMediaType_Release(This->output_type);
    This->output_type = type;
    if (type) IMFMediaType_AddRef(type);
    return S_OK;
}

static HRESULT WINAPI MFT_GetInputCurrentType(IMFTransform *iface, DWORD id, IMFMediaType **type)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    if (!type) return E_POINTER;
    *type = NULL;
    if (id != 0) return MF_E_INVALIDSTREAMNUMBER;
    if (This->input_type)
    {
        *type = This->input_type;
        IMFMediaType_AddRef(*type);
        return S_OK;
    }
    return MFT_GetInputAvailableType(iface, id, 0, type);
}

static HRESULT WINAPI MFT_GetOutputCurrentType(IMFTransform *iface, DWORD id, IMFMediaType **type)
{
    StubMFT *This = impl_from_IMFTransform(iface);
    if (!type) return E_POINTER;
    *type = NULL;
    if (id != 0) return MF_E_INVALIDSTREAMNUMBER;
    if (This->output_type)
    {
        *type = This->output_type;
        IMFMediaType_AddRef(*type);
        return S_OK;
    }
    return MFT_GetOutputAvailableType(iface, id, 0, type);
}

static HRESULT WINAPI MFT_GetInputStatus(IMFTransform *iface, DWORD id, DWORD *flags)
{
    if (flags) *flags = MFT_INPUT_STATUS_ACCEPT_DATA;
    return S_OK;
}

static HRESULT WINAPI MFT_GetOutputStatus(IMFTransform *iface, DWORD *flags)
{
    if (flags) *flags = 0;
    return S_OK;
}

static HRESULT WINAPI MFT_SetOutputBounds(IMFTransform *iface, LONGLONG lower, LONGLONG upper) { return S_OK; }
static HRESULT WINAPI MFT_ProcessEvent(IMFTransform *iface, DWORD id, IMFMediaEvent *evt) { return S_OK; }
static HRESULT WINAPI MFT_ProcessMessage(IMFTransform *iface, MFT_MESSAGE_TYPE msg, ULONG_PTR param) { return S_OK; }
static HRESULT WINAPI MFT_ProcessInput(IMFTransform *iface, DWORD id, IMFSample *sample, DWORD flags) { return S_OK; }
static HRESULT WINAPI MFT_ProcessOutput(IMFTransform *iface, DWORD flags, DWORD count, MFT_OUTPUT_DATA_BUFFER *samples, DWORD *status)
{
    if (status) *status = 0;
    return MF_E_TRANSFORM_NEED_MORE_INPUT;
}

static const IMFTransformVtbl g_mft_vtbl = {
    MFT_QueryInterface, MFT_AddRef, MFT_Release,
    MFT_GetStreamLimits, MFT_GetStreamCount, MFT_GetStreamIDs,
    MFT_GetInputStreamInfo, MFT_GetOutputStreamInfo, MFT_GetAttributes,
    MFT_GetInputStreamAttributes, MFT_GetOutputStreamAttributes,
    MFT_DeleteInputStream, MFT_AddInputStreams,
    MFT_GetInputAvailableType, MFT_GetOutputAvailableType,
    MFT_SetInputType, MFT_SetOutputType,
    MFT_GetInputCurrentType, MFT_GetOutputCurrentType,
    MFT_GetInputStatus, MFT_GetOutputStatus,
    MFT_SetOutputBounds, MFT_ProcessEvent, MFT_ProcessMessage,
    MFT_ProcessInput, MFT_ProcessOutput
};

/* ---- IClassFactory ---- */
typedef struct StubClassFactory
{
    IClassFactory IClassFactory_iface;
    LONG ref;
    BOOL is_audio;
} StubClassFactory;

static inline StubClassFactory *impl_from_IClassFactory(IClassFactory *iface)
{
    return (StubClassFactory *)((char *)iface - offsetof(StubClassFactory, IClassFactory_iface));
}

static HRESULT WINAPI CF_QueryInterface(IClassFactory *iface, REFIID riid, void **ppv)
{
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IClassFactory))
    {
        *ppv = iface;
        IClassFactory_AddRef(iface);
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static ULONG WINAPI CF_AddRef(IClassFactory *iface)
{
    StubClassFactory *This = impl_from_IClassFactory(iface);
    return InterlockedIncrement(&This->ref);
}

static ULONG WINAPI CF_Release(IClassFactory *iface)
{
    StubClassFactory *This = impl_from_IClassFactory(iface);
    ULONG ref = InterlockedDecrement(&This->ref);
    if (!ref)
    {
        HeapFree(GetProcessHeap(), 0, This);
        InterlockedDecrement(&g_dll_refs);
    }
    return ref;
}

static HRESULT WINAPI CF_CreateInstance(IClassFactory *iface, IUnknown *outer, REFIID riid, void **ppv)
{
    StubClassFactory *This = impl_from_IClassFactory(iface);
    StubMFT *mft;
    HRESULT hr;

    if (!ppv) return E_POINTER;
    *ppv = NULL;
    if (outer) return CLASS_E_NOAGGREGATION;

    mft = (StubMFT *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*mft));
    if (!mft) return E_OUTOFMEMORY;

    mft->IMFTransform_iface.lpVtbl = &g_mft_vtbl;
    mft->ref = 1;
    mft->is_audio = This->is_audio;
    InterlockedIncrement(&g_dll_refs);

    hr = IMFTransform_QueryInterface(&mft->IMFTransform_iface, riid, ppv);
    IMFTransform_Release(&mft->IMFTransform_iface);
    return hr;
}

static HRESULT WINAPI CF_LockServer(IClassFactory *iface, BOOL lock)
{
    if (lock) InterlockedIncrement(&g_dll_refs);
    else InterlockedDecrement(&g_dll_refs);
    return S_OK;
}

static const IClassFactoryVtbl g_cf_vtbl = {
    CF_QueryInterface, CF_AddRef, CF_Release,
    CF_CreateInstance, CF_LockServer
};

HRESULT WINAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, void **ppv)
{
    StubClassFactory *cf;
    HRESULT hr;
    BOOL is_audio;

    if (!ppv) return E_POINTER;
    *ppv = NULL;

    if (IsEqualCLSID(rclsid, &CLSID_GStreamerH264Decoder))
        is_audio = FALSE;
    else if (IsEqualCLSID(rclsid, &CLSID_GStreamerAACDecoder))
        is_audio = TRUE;
    else
        return CLASS_E_CLASSNOTAVAILABLE;

    cf = (StubClassFactory *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*cf));
    if (!cf) return E_OUTOFMEMORY;

    cf->IClassFactory_iface.lpVtbl = &g_cf_vtbl;
    cf->ref = 1;
    cf->is_audio = is_audio;
    InterlockedIncrement(&g_dll_refs);

    hr = IClassFactory_QueryInterface(&cf->IClassFactory_iface, riid, ppv);
    IClassFactory_Release(&cf->IClassFactory_iface);
    return hr;
}

HRESULT WINAPI DllCanUnloadNow(void)
{
    return g_dll_refs == 0 ? S_OK : S_FALSE;
}

static HRESULT register_clsid(const char *clsid_str, const char *desc)
{
    char key_path[256];
    char dll_path[MAX_PATH];
    HKEY hkey = NULL;
    LONG res;

    if (!GetModuleFileNameA(GetModuleHandleA("iodus_mft_stub.dll"), dll_path, sizeof(dll_path)))
        lstrcpyA(dll_path, "iodus_mft_stub.dll");

    wsprintfA(key_path, "Software\\Classes\\CLSID\\%s\\InprocServer32", clsid_str);
    res = RegCreateKeyExA(HKEY_LOCAL_MACHINE, key_path, 0, NULL, 0, KEY_WRITE, NULL, &hkey, NULL);
    if (res != ERROR_SUCCESS) return HRESULT_FROM_WIN32(res);

    RegSetValueExA(hkey, NULL, 0, REG_SZ, (const BYTE *)dll_path, lstrlenA(dll_path) + 1);
    RegSetValueExA(hkey, "ThreadingModel", 0, REG_SZ, (const BYTE *)"Both", 5);
    RegCloseKey(hkey);

    wsprintfA(key_path, "Software\\Classes\\CLSID\\%s", clsid_str);
    if (RegCreateKeyExA(HKEY_LOCAL_MACHINE, key_path, 0, NULL, 0, KEY_WRITE, NULL, &hkey, NULL) == ERROR_SUCCESS)
    {
        RegSetValueExA(hkey, NULL, 0, REG_SZ, (const BYTE *)desc, lstrlenA(desc) + 1);
        RegCloseKey(hkey);
    }
    return S_OK;
}

HRESULT WINAPI DllRegisterServer(void)
{
    HRESULT hr = register_clsid("{1f1e273d-12c0-4b3a-8e9b-1933c2498aea}", "iOdus GStreamer H.264 Stub");
    if (FAILED(hr)) return hr;
    return register_clsid("{e7889a8a-2083-4844-8370-5ee349b14503}", "iOdus GStreamer AAC Stub");
}

HRESULT WINAPI DllUnregisterServer(void)
{
    RegDeleteTreeA(HKEY_LOCAL_MACHINE, "Software\\Classes\\CLSID\\{1f1e273d-12c0-4b3a-8e9b-1933c2498aea}");
    RegDeleteTreeA(HKEY_LOCAL_MACHINE, "Software\\Classes\\CLSID\\{e7889a8a-2083-4844-8370-5ee349b14503}");
    return S_OK;
}
