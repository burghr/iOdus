/* Multisample textures with an alignment of 64 KB, for the d3d12.dll layer (iOdus, GPL-3.0).
 *
 * D3DMetal 4.0b3 answers TRUE for D3D12_FEATURE_D3D12_OPTIONS4.MSAA64KBAlignedTextureSupported,
 * but refuses a multisample texture larger than 4 MB that asks for an alignment of 64 KB:
 * GetResourceAllocationInfo answers the size UINT64_MAX, and the create calls answer E_INVALIDARG
 * (measured 2026-12-07 with Metal 3 and Metal 4). Gears of War: E-Day (Unreal Engine 5.6) stops
 * there when it draws hair strands: "Transient allocator failed to allocate Texture
 * Hair.VisibilityDepthTexture" (3840 x 2160, R24G8, 2 samples).
 *
 * When D3DMetal refuses such a texture, the layer asks again with the default alignment (4 MB),
 * which is also a multiple of 64 KB. A call that D3DMetal accepts does not change. */
#ifndef IODUS_MSAA_ALIGNMENT_H
#define IODUS_MSAA_ALIGNMENT_H
#include <stdint.h>

#define MSAA_64K(d) ((d)->SampleDesc.Count > 1 && (d)->Alignment == D3D12_SMALL_MSAA_RESOURCE_PLACEMENT_ALIGNMENT)

/* Calls `call` with the descriptor `d`, and a second time with a copy that has the default alignment. */
#define MSAA_RETRY(type, d, call) do { \
        const type *desc_ = (d); \
        hr = call; \
        if (hr == E_INVALIDARG && desc_ && MSAA_64K(desc_)) { \
            type copy_ = *desc_; copy_.Alignment = 0; desc_ = &copy_; \
            hr = call; \
            LOG("multisample texture %llux%u format=%u samples=%u: default alignment, hr=0x%08lx", (unsigned long long)copy_.Width, \
                (unsigned)copy_.Height, (unsigned)copy_.Format, (unsigned)copy_.SampleDesc.Count, (unsigned long)hr); \
        } \
    } while (0)

/* The same for the size queries: `call` fills `ret` for the descriptors desc_. */
#define MSAA_INFO_RETRY(type, n, d, call) do { \
        const type *desc_ = (d); \
        call; \
        if (ret->SizeInBytes == UINT64_MAX && desc_) { \
            UINT i_, found_ = 0; \
            for (i_ = 0; i_ < (n); i_++) found_ += MSAA_64K(&desc_[i_]); \
            type *copy_ = found_ ? malloc((n) * sizeof *copy_) : NULL; \
            if (copy_) { \
                memcpy(copy_, desc_, (n) * sizeof *copy_); \
                for (i_ = 0; i_ < (n); i_++) if (MSAA_64K(&copy_[i_])) copy_[i_].Alignment = 0; \
                desc_ = copy_; \
                call; \
                LOG("multisample texture size with the default alignment: %llu", (unsigned long long)ret->SizeInBytes); \
                free(copy_); \
            } \
        } \
    } while (0)

static D3D12_RESOURCE_ALLOCATION_INFO *(STDMETHODCALLTYPE *real_GetResourceAllocationInfo)(ID3D12Device *, D3D12_RESOURCE_ALLOCATION_INFO *, UINT, UINT, const D3D12_RESOURCE_DESC *);
static D3D12_RESOURCE_ALLOCATION_INFO *STDMETHODCALLTYPE hook_GetResourceAllocationInfo(ID3D12Device *dev, D3D12_RESOURCE_ALLOCATION_INFO *ret, UINT mask, UINT n, const D3D12_RESOURCE_DESC *d)
{
    MSAA_INFO_RETRY(D3D12_RESOURCE_DESC, n, d, real_GetResourceAllocationInfo(dev, ret, mask, n, desc_));
    return ret;
}

/* ID3D12Device4 */
static D3D12_RESOURCE_ALLOCATION_INFO *(STDMETHODCALLTYPE *real_GetResourceAllocationInfo1)(ID3D12Device4 *, D3D12_RESOURCE_ALLOCATION_INFO *, UINT, UINT, const D3D12_RESOURCE_DESC *, D3D12_RESOURCE_ALLOCATION_INFO1 *);
static D3D12_RESOURCE_ALLOCATION_INFO *STDMETHODCALLTYPE hook_GetResourceAllocationInfo1(ID3D12Device4 *dev, D3D12_RESOURCE_ALLOCATION_INFO *ret, UINT mask, UINT n, const D3D12_RESOURCE_DESC *d, D3D12_RESOURCE_ALLOCATION_INFO1 *info)
{
    MSAA_INFO_RETRY(D3D12_RESOURCE_DESC, n, d, real_GetResourceAllocationInfo1(dev, ret, mask, n, desc_, info));
    return ret;
}
static HRESULT (STDMETHODCALLTYPE *real_CreateCommittedResource1)(ID3D12Device4 *, const D3D12_HEAP_PROPERTIES *, D3D12_HEAP_FLAGS, const D3D12_RESOURCE_DESC *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, ID3D12ProtectedResourceSession *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateCommittedResource1(ID3D12Device4 *dev, const D3D12_HEAP_PROPERTIES *hp, D3D12_HEAP_FLAGS hf, const D3D12_RESOURCE_DESC *d, D3D12_RESOURCE_STATES st, const D3D12_CLEAR_VALUE *cv, ID3D12ProtectedResourceSession *ps, REFIID riid, void **out)
{
    HRESULT hr;
    MSAA_RETRY(D3D12_RESOURCE_DESC, d, real_CreateCommittedResource1(dev, hp, hf, desc_, st, cv, ps, riid, out));
    return hr;
}
static void patch_msaa_device4(void *iface)
{
    ID3D12Device4Vtbl *vt = *(ID3D12Device4Vtbl **)iface;
    patch_slot((void **)&vt->GetResourceAllocationInfo1, (void *)hook_GetResourceAllocationInfo1, (void **)&real_GetResourceAllocationInfo1);
    patch_slot((void **)&vt->CreateCommittedResource1, (void *)hook_CreateCommittedResource1, (void **)&real_CreateCommittedResource1);
}

/* ID3D12Device8 */
static D3D12_RESOURCE_ALLOCATION_INFO *(STDMETHODCALLTYPE *real_GetResourceAllocationInfo2)(ID3D12Device8 *, D3D12_RESOURCE_ALLOCATION_INFO *, UINT, UINT, const D3D12_RESOURCE_DESC1 *, D3D12_RESOURCE_ALLOCATION_INFO1 *);
static D3D12_RESOURCE_ALLOCATION_INFO *STDMETHODCALLTYPE hook_GetResourceAllocationInfo2(ID3D12Device8 *dev, D3D12_RESOURCE_ALLOCATION_INFO *ret, UINT mask, UINT n, const D3D12_RESOURCE_DESC1 *d, D3D12_RESOURCE_ALLOCATION_INFO1 *info)
{
    MSAA_INFO_RETRY(D3D12_RESOURCE_DESC1, n, d, real_GetResourceAllocationInfo2(dev, ret, mask, n, desc_, info));
    return ret;
}
static HRESULT (STDMETHODCALLTYPE *real_CreateCommittedResource2)(ID3D12Device8 *, const D3D12_HEAP_PROPERTIES *, D3D12_HEAP_FLAGS, const D3D12_RESOURCE_DESC1 *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, ID3D12ProtectedResourceSession *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateCommittedResource2(ID3D12Device8 *dev, const D3D12_HEAP_PROPERTIES *hp, D3D12_HEAP_FLAGS hf, const D3D12_RESOURCE_DESC1 *d, D3D12_RESOURCE_STATES st, const D3D12_CLEAR_VALUE *cv, ID3D12ProtectedResourceSession *ps, REFIID riid, void **out)
{
    HRESULT hr;
    MSAA_RETRY(D3D12_RESOURCE_DESC1, d, real_CreateCommittedResource2(dev, hp, hf, desc_, st, cv, ps, riid, out));
    return hr;
}
static HRESULT (STDMETHODCALLTYPE *real_CreatePlacedResource1)(ID3D12Device8 *, ID3D12Heap *, UINT64, const D3D12_RESOURCE_DESC1 *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreatePlacedResource1(ID3D12Device8 *dev, ID3D12Heap *heap, UINT64 off, const D3D12_RESOURCE_DESC1 *d, D3D12_RESOURCE_STATES st, const D3D12_CLEAR_VALUE *cv, REFIID riid, void **out)
{
    HRESULT hr;
    MSAA_RETRY(D3D12_RESOURCE_DESC1, d, real_CreatePlacedResource1(dev, heap, off, desc_, st, cv, riid, out));
    return hr;
}
static void patch_msaa_device8(void *iface)
{
    ID3D12Device8Vtbl *vt = *(ID3D12Device8Vtbl **)iface;
    patch_slot((void **)&vt->GetResourceAllocationInfo2, (void *)hook_GetResourceAllocationInfo2, (void **)&real_GetResourceAllocationInfo2);
    patch_slot((void **)&vt->CreateCommittedResource2, (void *)hook_CreateCommittedResource2, (void **)&real_CreateCommittedResource2);
    patch_slot((void **)&vt->CreatePlacedResource1, (void *)hook_CreatePlacedResource1, (void **)&real_CreatePlacedResource1);
}

/* ID3D12Device10 (enhanced barriers) */
static HRESULT (STDMETHODCALLTYPE *real_CreateCommittedResource3)(ID3D12Device10 *, const D3D12_HEAP_PROPERTIES *, D3D12_HEAP_FLAGS, const D3D12_RESOURCE_DESC1 *, D3D12_BARRIER_LAYOUT, const D3D12_CLEAR_VALUE *, ID3D12ProtectedResourceSession *, UINT32, DXGI_FORMAT *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateCommittedResource3(ID3D12Device10 *dev, const D3D12_HEAP_PROPERTIES *hp, D3D12_HEAP_FLAGS hf, const D3D12_RESOURCE_DESC1 *d, D3D12_BARRIER_LAYOUT layout, const D3D12_CLEAR_VALUE *cv, ID3D12ProtectedResourceSession *ps, UINT32 nf, DXGI_FORMAT *f, REFIID riid, void **out)
{
    HRESULT hr;
    MSAA_RETRY(D3D12_RESOURCE_DESC1, d, real_CreateCommittedResource3(dev, hp, hf, desc_, layout, cv, ps, nf, f, riid, out));
    return hr;
}
static HRESULT (STDMETHODCALLTYPE *real_CreatePlacedResource2)(ID3D12Device10 *, ID3D12Heap *, UINT64, const D3D12_RESOURCE_DESC1 *, D3D12_BARRIER_LAYOUT, const D3D12_CLEAR_VALUE *, UINT32, DXGI_FORMAT *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreatePlacedResource2(ID3D12Device10 *dev, ID3D12Heap *heap, UINT64 off, const D3D12_RESOURCE_DESC1 *d, D3D12_BARRIER_LAYOUT layout, const D3D12_CLEAR_VALUE *cv, UINT32 nf, DXGI_FORMAT *f, REFIID riid, void **out)
{
    HRESULT hr;
    MSAA_RETRY(D3D12_RESOURCE_DESC1, d, real_CreatePlacedResource2(dev, heap, off, desc_, layout, cv, nf, f, riid, out));
    return hr;
}
static void patch_msaa_device10(void *iface)
{
    ID3D12Device10Vtbl *vt = *(ID3D12Device10Vtbl **)iface;
    patch_slot((void **)&vt->CreateCommittedResource3, (void *)hook_CreateCommittedResource3, (void **)&real_CreateCommittedResource3);
    patch_slot((void **)&vt->CreatePlacedResource2, (void *)hook_CreatePlacedResource2, (void **)&real_CreatePlacedResource2);
}

/* Each interface generation can have its own vtable, so patch every one that has the calls. */
static void patch_msaa_device(ID3D12Device *dev)
{
    static const IID *const ids[] = { &IID_ID3D12Device4, &IID_ID3D12Device5, &IID_ID3D12Device6, &IID_ID3D12Device7,
                                      &IID_ID3D12Device8, &IID_ID3D12Device9, &IID_ID3D12Device10 };
    int i;
    for (i = 0; i < (int)(sizeof ids / sizeof *ids); i++) {
        void *p = NULL;
        if (FAILED(dev->lpVtbl->QueryInterface(dev, ids[i], &p)) || !p) continue;
        patch_msaa_device4(p);
        if (i >= 4) patch_msaa_device8(p);
        if (i >= 6) patch_msaa_device10(p);
        ((IUnknown *)p)->lpVtbl->Release((IUnknown *)p);
    }
}
#endif
