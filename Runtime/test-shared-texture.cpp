// Two native DXMT D3D11 devices, one shared texture. The importer updates
// a small area before the exporter's first command. Check both views at
// GPU completion, including untouched border pixels and row padding.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11_4.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

#define CHECK(call) do { HRESULT result = (call); if (FAILED(result)) { \
   std::fprintf(stderr, "%s failed: 0x%08x\n", #call, unsigned(result)); std::exit(2); } } while (0)

template<typename T> struct Ptr {
  T *p = nullptr;
  Ptr() = default;
  Ptr(const Ptr&) = delete;
  Ptr &operator=(const Ptr&) = delete;
  T *operator->() const { return p; }
  ~Ptr() { if (p) p->Release(); }
};

struct Device {
  Ptr<ID3D11Device> dev;
  Ptr<ID3D11DeviceContext> ctx;

  Device() {
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    CHECK(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0,
          &level, 1, D3D11_SDK_VERSION, &dev.p, nullptr, &ctx.p));
  }

  bool matches(ID3D11Texture2D *tex, const std::vector<unsigned char> &expected) {
    D3D11_TEXTURE2D_DESC d{};
    tex->GetDesc(&d);
    d.BindFlags = d.MiscFlags = 0;
    d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    d.Usage = D3D11_USAGE_STAGING;
    Ptr<ID3D11Texture2D> staging;
    CHECK(dev->CreateTexture2D(&d, nullptr, &staging.p));
    ctx->CopyResource(staging.p, tex);
    D3D11_MAPPED_SUBRESOURCE map{};
    CHECK(ctx->Map(staging.p, 0, D3D11_MAP_READ, 0, &map));
    const size_t row = expected.size() / d.Height;
    bool ok = map.pData && map.RowPitch >= row;
    for (size_t y = 0; ok && y < d.Height; ++y)
      ok = !std::memcmp(expected.data() + y * row,
                       static_cast<const unsigned char *>(map.pData) + y * map.RowPitch, row);
    ctx->Unmap(staging.p, 0);
    return ok;
  }
};

struct Case {
  DXGI_FORMAT format;
  unsigned w, h;
  bool seeded;
  bool target;
};

bool run(Device &owner, Device &peer, const Case &c, unsigned iterations) {
  const unsigned bpp = c.format == DXGI_FORMAT_A8_UNORM ? 1 : 4;
  const unsigned row = c.w * bpp, pitch = row + 7 * bpp;
  std::vector<unsigned char> initial(pitch * c.h, 0xee);
  std::vector<unsigned char> expected(row * c.h);
  if (c.seeded) {
    for (unsigned y = 0; y < c.h; ++y)
      for (unsigned x = 0; x < row; ++x)
        initial[y * pitch + x] = expected[y * row + x] = (x + 3 * y) % 129;
  }
  D3D11_SUBRESOURCE_DATA data{initial.data(), pitch, pitch * c.h};
  D3D11_TEXTURE2D_DESC d{};
  d.Width = c.w;
  d.Height = c.h;
  d.ArraySize = d.MipLevels = d.SampleDesc.Count = 1;
  d.Format = c.format;
  d.BindFlags = D3D11_BIND_SHADER_RESOURCE | (c.target ? D3D11_BIND_RENDER_TARGET : 0);
  d.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
  const D3D11_BOX box{c.w - 17, c.h - 23, 0, c.w, c.h, 1};
  auto updated = expected;
  std::vector<unsigned char> glyph(17 * 23 * bpp, 0xb7);
  for (unsigned y = box.top; y < box.bottom; ++y)
    std::memcpy(updated.data() + y * row + box.left * bpp, glyph.data(), 17 * bpp);
  unsigned badInit = 0, badUpdate = 0, lost = 0;
  for (unsigned i = 0; i < iterations; ++i) {
    Ptr<ID3D11Texture2D> local, imported;
    Ptr<IDXGIResource> dxgi;
    HANDLE handle = nullptr;
    CHECK(owner.dev->CreateTexture2D(&d, c.seeded ? &data : nullptr, &local.p));
    CHECK(local->QueryInterface(__uuidof(IDXGIResource), (void **)&dxgi.p));
    CHECK(dxgi->GetSharedHandle(&handle));
    CHECK(peer.dev->OpenSharedResource(handle, __uuidof(ID3D11Texture2D), (void **)&imported.p));
    if (!peer.matches(imported.p, expected)) ++badInit;
    peer.ctx->UpdateSubresource(imported.p, 0, &box, glyph.data(), 17 * bpp, 0);
    if (!peer.matches(imported.p, updated)) ++badUpdate;
    if (!owner.matches(local.p, updated)) ++lost;
  }
  std::printf("%s %ux%u %s %s loops=%u bad-initial=%u bad-update=%u lost=%u\n",
              bpp == 1 ? "A8" : "BGRA", c.w, c.h, c.seeded ? "seeded" : "blank",
              c.target ? "RTV" : "SRV", iterations, badInit, badUpdate, lost);
  return !badInit && !badUpdate && !lost;
}

int main() {
  Device owner, peer;
  const Case cases[] = {
    {DXGI_FORMAT_B8G8R8A8_UNORM, 64, 64, false, true},
    {DXGI_FORMAT_B8G8R8A8_UNORM, 63, 37, true, true},
    {DXGI_FORMAT_A8_UNORM, 127, 65, false, false},
    {DXGI_FORMAT_A8_UNORM, 127, 65, true, true},
    {DXGI_FORMAT_A8_UNORM, 2528, 1600, false, true},
    {DXGI_FORMAT_A8_UNORM, 2560, 1664, false, false},
  };
  bool ok = true;
  for (const auto &item : cases)
    ok &= run(owner, peer, item, 4);
  return ok ? 0 : 1;
}
