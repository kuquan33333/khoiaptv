# Kienplayer iOS 1.0.24 — Source dựng lại, build được

Đây là **project Xcode hoàn chỉnh** cho app Kienplayer iOS, dựng lại từ chính binary của
`Kienplayer-iOS-1.0.24.ipa` (bundle `com.personal.kienplayer`, build 24).
Mở `Kienplayer.xcodeproj` bằng Xcode là build/run/sửa được ngay.

---

## 1. Đọc trước cho khỏi vỡ mộng

IPA là **Swift đã biên dịch**. Compiler **xoá sạch thân hàm, tên biến local, code SwiftUI body** —
không có công cụ nào (kể cả Hopper/IDA/Ghidra) lấy lại được `.swift` nguyên văn.
Nói thẳng: **không tồn tại "mã nguồn gốc copy 100%"** của một app Swift đã ship.

Cái bạn đang cầm là mức cao nhất có thể:

| Hạng mục | Độ chính xác |
|---|---|
| Tên type, tên thuộc tính, kiểu dữ liệu (53 type) | **Chính xác 100%** — đọc từ metadata runtime (`__swift5_fieldmd`, `__swift5_reflstr`) |
| Chữ ký hàm (16.856 hàm) | **Chính xác** — demangle từ symbol table |
| Endpoint, domain, khoá UserDefaults, regex, chuỗi UI tiếng Việt | **Chính xác 100%** — đọc thẳng từ `__cstring` |
| Cấu trúc lớp: proxy HTTP nội bộ, DRM ClearKey, parser MPD/HLS, DoH resolver | **Tái tạo theo đúng hợp đồng** (đúng method, đúng luồng), phần thân viết lại |
| Thân hàm, `body` của từng SwiftUI View | **Dựng lại theo hành vi + chuỗi gốc** — không phải nguyên văn |
| Ảnh trong `Assets.car` | AppIcon + TelegramQR lấy được; BrandLogo trong car là raw BGRA, đang dùng placeholder |

Dòng "dựng lại" nghĩa là: **chạy được, sửa được, đóng gói được**, nhưng pixel/chi tiết UI có thể
không giống 100% bản gốc. Muốn giống tuyệt đối thì dùng lại `Assets-original/Assets.car` (xem mục 6).

---

## 2. Build ngay

Yêu cầu: macOS + Xcode 15 trở lên.

```bash
open Kienplayer.xcodeproj
```

1. Chọn target **Kienplayer** → tab **Signing & Capabilities**
2. Team: chọn Apple ID của bạn (bundle id đổi được ở ô Bundle Identifier)
3. Chọn simulator hoặc máy thật → bấm **Run** (⌘R)

Build bằng dòng lệnh:

```bash
./build.sh              # build cho simulator, không cần sign
./build.sh device       # build cho máy thật
./build.sh archive      # archive Release
```

Nếu bạn thích XcodeGen thay vì file `.xcodeproj` có sẵn:

```bash
brew install xcodegen
xcodegen generate
```

Thêm/xoá file `.swift` trong `Kienplayer/` rồi muốn project tự cập nhật:

```bash
python3 tools/generate_xcodeproj.py
```

---

## 3. Cấu trúc

```
Kienplayer-FullSource/
├── Kienplayer.xcodeproj/          # project thật, mở là chạy (kèm scheme sẵn)
├── project.yml                    # bản XcodeGen tương đương
├── build.sh                       # build simulator / device / archive
├── tools/generate_xcodeproj.py    # sinh lại .xcodeproj khi thêm file
├── Kienplayer/
│   ├── App/KienplayerApp.swift            # @main, audio session, deep link kienplayer://
│   ├── Models/Models.swift                # 27 model: Channel, MovieItem, Playlist, DrmInfo, MpdTrack…
│   ├── Networking/
│   │   ├── KKPhimAPI.swift                # phimapi.com: list / thể loại / quốc gia / search / detail
│   │   └── DohResolver.swift              # DoH 1.1.1.1 / 8.8.8.8, phát hiện IP sinkhole
│   ├── Services/
│   │   ├── PlaylistService.swift          # JSON / M3U / scrape Xoilac (regex gốc trong binary)
│   │   ├── MovieService.swift             # tầng gọi API phim
│   │   ├── MpdManifestParser.swift        # parse MPD (DASH) + segment + track
│   │   ├── ClearKeyParser.swift           # ClearKey + AES-128-CTR giải mã segment
│   │   ├── LocalMpdProxy.swift            # ⭐ HTTP server nội bộ phục vụ MPD đã rewrite
│   │   ├── LocalDohHlsProxy.swift         # ⭐ proxy HLS qua DoH, rewrite URI con, giữ header
│   │   └── SupportServices.swift          # AppUpdateService (vercel) + ViewerPresenceService
│   ├── ViewModels/ViewModels.swift        # MovieViewModel + PlaylistViewModel + UserDefaults
│   ├── Views/
│   │   ├── Views.swift                    # ContentView, SportTab, MoviesTab, Favorites, History, About
│   │   └── PhoneTabView.swift             # PhoneTab, PhoneSourceCardView, TeamBadgeView
│   ├── Player/
│   │   ├── VideoPlaybackController.swift  # ObservableObject bọc AVPlayer
│   │   ├── NativeVideoPlayer.swift        # AVPlayerViewController + fallback DoH/MPD
│   │   └── WebStreamPlayer.swift          # WKWebView cho nguồn phải phát bằng web
│   └── Resources/
│       ├── Info.plist                     # XML, sửa trực tiếp được (ATS, URL scheme…)
│       └── Assets.xcassets                # AppIcon 1024, BrandLogo, TelegramQR, AccentColor
├── Analysis/
│   ├── TYPES.md                           # 53 type + toàn bộ thuộc tính/hàm trích từ binary
│   └── strings_all.txt                    # chuỗi gốc: endpoint, regex, text UI
└── Assets-original/                       # bản gốc: Assets.car + icon + QR
```

### Đối chiếu giao diện và luồng chức năng

- IPA iOS xác nhận `ContentView.bottomNavigationBar` lặp qua `PhoneTab.allCases`; raw value và
  symbol Swift cho thấy 7 tab theo thứ tự: Thể thao, Truyền hình, Phim, Yêu thích, Lịch sử,
  Thông tin, Tìm kiếm. TV có tab riêng với luồng danh mục → kênh; dữ liệu Android hỗ trợ đối
  chiếu cách trình bày danh mục và thẻ kênh.
- Header có logo, phụ đề theo tab, nút làm mới và tìm kiếm toàn cục. Bộ lọc thể thao hỗ trợ môn
  và chỉ trận LIVE; tìm kiếm toàn cục trả cả kênh/trận lẫn phim.
- Yêu thích và lịch sử hiển thị chung kênh, trận đấu và phim. Danh sách phim có bộ lọc loại,
  thể loại, quốc gia; chạm tập sẽ gọi trình phát theo link trực tiếp hoặc link nhúng.

---

## 4. Muốn sửa gì thì sửa ở đâu

**Đổi tên app / icon**
- Tên hiển thị: `Kienplayer/Resources/Info.plist` → `CFBundleDisplayName`
- Icon: thay `Kienplayer/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png` (phải 1024×1024, không alpha)
- Bundle id: Xcode → Signing & Capabilities → Bundle Identifier (hoặc `tools/generate_xcodeproj.py`)

**Đổi nguồn phim**
- `Networking/KKPhimAPI.swift` — `baseURL` (`https://phimapi.com`) và các path `/danh-sach`, `/the-loai`, `/quoc-gia`, `/tim-kiem`
- Ảnh poster: `https://phimimg.com` (đổi trong model `MovieItem.posterImageUrl`)

**Đổi nguồn thể thao / IPTV**
- `Services/PlaylistService.swift` — domain Xoilac (`xoilacvbd.tv`, `xoilacvba.tv`), hàm `parseXoilacHTML`,
  `parseStreamItems`, các regex `luc-(\d{2})(\d{2})-ngay-...`
- Danh sách provider IPTV nằm trong `strings_all.txt` (tctv.pro, vbtv.pro, cktv.pro, hdpe.pro…) —
  thêm vào màn `SportTab`/`PhoneSourceCardView`

**Thêm tính năng**
- UI mới: tạo file trong `Kienplayer/Views/`, chạy `python3 tools/generate_xcodeproj.py`
- Logic mạng: thêm hàm vào `MovieService` / `PlaylistService`, gọi từ ViewModel
- Muốn phát thêm định dạng: `Player/NativeVideoPlayer.swift` đã có sẵn 2 nhánh fallback (MPD → HLS qua DoH)

**Đổi giao diện**
- Màu chủ đạo: `Assets.xcassets/AccentColor.colorset` + `.tint(.red)` trong `ContentView`
- Layout tab: `Views/Views.swift` (bản iPad/TV style) và `Views/PhoneTabView.swift` (bản iPhone)

---

## 5. Ba thứ đáng chú ý nhất trong app gốc (đã dựng lại đủ)

**a) `LocalMpdProxy`** — app tự mở HTTP server trên `127.0.0.1` để phục vụ manifest MPD
đã được chèn `<BaseURL>` tuyệt đối. Lý do: AVPlayer không gửi được header tuỳ biến và
không resolve đúng BaseURL tương đối trong MPD. `register(stream:)` trả về URL local cho player.

**b) `LocalDohHlsProxy`** — proxy HLS: mỗi playlist `.m3u8` được tải về, **viết lại toàn bộ URI con**
(và `URI="..."` trong `#EXT-X-KEY`, `#EXT-X-MAP`) trỏ về `http://127.0.0.1:<port>/hls/<session>/<base64url>`,
rồi proxy từng request ra ngoài kèm `Referer`/`Origin`/`Cookie` gốc. Khi DNS bị nhà mạng chặn,
`DohResolver` phân giải qua `1.1.1.1` / `8.8.8.8` rồi nối thẳng theo IP.

**c) ClearKey + AES-128-CTR** — `ClearKeyParser.parseKeys(drm:)` đọc `license_key` dạng
`kid:key` hoặc base64url, `Aes128CtrCipher.xor(_:)` giải mã segment.
`ClearKeyResourceLoaderDelegate` trong `NativeVideoPlayer.swift` trả key cho AVPlayer.

---

## 6. Nếu cần asset y hệt bản gốc

`Assets-original/Assets.car` là file gốc (3.8 MB, chứa AppIcon, BrandLogo, TelegramQR).
Hai cách:

1. **Dùng lại nguyên khối**: bỏ `Assets.xcassets` khỏi target, thêm `Assets.car` vào
   Copy Bundle Resources. App sẽ đọc đúng asset gốc ngay (Assets.car đã biên dịch sẵn).
2. **Tách ảnh ra**: trên macOS cài *Asset Catalog Tinkerer* (hoặc `assetutil --info Assets.car`)
   để xuất từng ảnh PNG rồi kéo vào `Assets.xcassets`.

Riêng `BrandLogo` trong project đang là placeholder (lấy từ AppIcon) vì ảnh gốc lưu dạng raw BGRA
trong car — dùng cách 1 hoặc 2 để có bản thật.

---

## 7. Ký & phát hành

```bash
./build.sh archive
# rồi: Xcode > Window > Organizer > Distribute App > App Store Connect / Ad Hoc / Development
```

Lưu ý: bản gốc ký bằng chứng chỉ cá nhân, **không phải** cert App Store. Muốn lên App Store
bạn cần: tài khoản Developer Program, đổi bundle id riêng, và **không được dùng nội dung
phim/IPTV không có bản quyền** — Apple sẽ từ chối ở bước review (Guideline 5.2.3).

---

## 8. Giới hạn đã biết

- Thân hàm gốc không lấy lại được → logic viết lại theo đúng input/output quan sát được.
- `body` SwiftUI dựng lại theo chuỗi + luồng dữ liệu; khoảng cách/màu có thể lệch vài px so với bản gốc.
- Một số màn hình phụ (nếu bản gốc có) có thể chưa dựng: đối chiếu `Analysis/TYPES.md` để thấy đủ 53 type.
- DRM ngoài ClearKey (Widevine/FairPlay) không có trong app gốc nên không có gì để dựng lại.
- Build cần macOS; không build được trên Linux/Windows.

---

## 9. Ghi chú pháp lý

Source này dựng lại từ app **bạn tự gửi lên**. Nếu bạn là chủ sở hữu hoặc được uỷ quyền thì
sửa/đóng gói thoải mái. Nếu không, việc phân phối lại app/nội dung của người khác là rủi ro của bạn.
Phần nội dung phim lấy từ `phimapi.com` và các nguồn IPTV bên thứ ba — bản quyền nội dung
không thuộc về app.
