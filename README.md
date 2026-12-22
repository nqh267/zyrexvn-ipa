# ZyrexVN 5.0 — Build IPA Non-JB (xtool-style, không cần Mac)

Bộ source này build ra `ZyrexVN-NonJB.ipa` (app `SONIC.app`, bundle id `com.apple.mobile.MobileHouseArrest`,
version 5.0 build 9) hoàn toàn trên GitHub Actions (máy macOS của GitHub). Bạn không cần jailbreak,
không cần Xcode, không cần máy Mac.

Cách build: **GitHub Actions tự động** → ra file `.ipa` → cài bằng **TrollStore** (khuyên dùng)
hoặc sideload (Sideloadly / AltStore).

---

## Cách 1 — Nhanh nhất trên điện thoại (chỉ cần trình duyệt)

### Bước 1: Có tài khoản GitHub
Vào https://github.com/signup tạo tài khoản (nếu chưa có). Miễn phí.

### Bước 2: Tạo repo mới
1. Mở https://github.com/new
2. **Repository name**: `zyrexvn-ipa` (đặt gì cũng được)
3. Chọn **Public** ← quan trọng, repo Public thì build free không giới hạn phút
4. Bấm **Create repository**

### Bước 3: Upload file zip
1. Trên trang repo vừa tạo, bấm **Add file → Upload files**
2. Chọn file **`ZyrexVN-NonJB-Build.zip`** (file mình gửi — tên có bị đổi chút cũng không sao, miễn là file `.zip`)
3. Kéo xuống bấm **Commit changes**

### Bước 4: Tạo file workflow
1. Bấm **Add file → Create new file**
2. Ở ô tên file, gõ đúng đường dẫn sau (GitHub tự tạo thư mục):
   ```
   .github/workflows/build-ipa.yml
   ```
3. Mở file **`build-ipa.yml.txt`** (file mình gửi kèm), copy toàn bộ nội dung, dán vào ô nội dung
4. Bấm **Commit changes**

### Bước 5: Chạy build
1. Vào tab **Actions** (trên thanh ngang của repo)
2. Chọn **Build ZyrexVN Non-JB IPA** (bên trái)
3. Bấm **Run workflow** → **Run workflow** (nút xanh)
4. Đợi khoảng **8–12 phút** (lần đầu lâu hơn chút). Bạn có thể ngồi chờ, không cần làm gì.

### Bước 6: Tải IPA
- Cách A (dễ nhất): vào tab **Releases** (bên phải trang repo) → bấm bản mới nhất → tải
  **`ZyrexVN-NonJB.ipa`** (bấm vào là Safari tải thẳng file `.ipa` vào thư mục Files).
- Cách B: tab **Actions** → bấm lần build vừa chạy → kéo xuống mục **Artifacts** → tải
  `ZyrexVN-NonJB-ipa` (nó là file zip, giải nén ra sẽ có `ZyrexVN-NonJB.ipa`).

### Bước 7: Cài lên iPhone
**TrollStore (khuyên dùng — không cần jailbreak):**
- Mở app **Files** → tìm `ZyrexVN-NonJB.ipa` → bấm vào (hoặc giữ → Share) → chọn **TrollStore**
- Xong. App sẽ có đủ entitlements (platform-application, no-sandbox…) nên các tính năng chạy đúng.

**Sideload (Sideloadly / AltStore):**
- Cắm iPhone vào PC, mở Sideloadly, kéo file ipa vào, ký bằng Apple ID của bạn.
- Lưu ý: sideload thường không giữ được các quyền hệ thống đặc biệt → nhiều tính năng lõi
  (đọc container app khác, sửa MobileGestalt…) sẽ bị iOS chặn, app chỉ chạy ở mức sandbox.

---

## Cách 2 — Trên PC (nhanh hơn 1 chút)

1. Tải file zip, **giải nén** ra một thư mục.
2. Tạo repo mới (Public) như Bước 1–2.
3. Mở thư mục vừa giải nén, **chọn hết tất cả** (kể cả thư mục ẩn `.github`) rồi kéo thả vào trang
   **Add file → Upload files** của repo → Commit.
4. Vào tab **Actions** → Run workflow → đợi → tải ở **Releases**.

---

## Có lỗi build thì sao?

Nếu lần chạy bị dấu ❌ (đỏ):

1. Trong tab **Actions**, bấm vào lần chạy đỏ đó, kéo xuống mục **Artifacts**, tải **`build-log`**.
2. Mở file log, gửi lại cho mình (copy đoạn có chữ `error:` hoặc gửi cả file) — mình sửa source
   rồi bạn chỉ việc upload lại thư mục/zip và bấm Run workflow lần nữa.

---

## Build trên máy Mac (nếu bạn có Mac + Xcode)

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project ZyrexVN.xcodeproj -scheme SONIC -configuration Release \
  -sdk iphoneos -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build

mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/SONIC.app Payload/
brew install ldid
ldid -Sentitlements.plist Payload/SONIC.app/SONIC
zip -qry ZyrexVN-NonJB.ipa Payload
```

---

## Nội dung bộ source

```
.github/workflows/build-ipa.yml   # tự động build + đóng gói + tạo Release
project.yml                       # cấu hình xcodegen (sinh ra ZyrexVN.xcodeproj)
entitlements.plist                # entitlements nhúng khi ký (ldid)
Sources/                          # 16 file Swift (SwiftUI, logic app)
Resources/
  Info.plist                      # thông tin bundle (giữ nguyên bundle id gốc)
  Assets.car, icon *.png          # icon & tài nguyên hình ảnh
  OfflinePatches/                 # 15 gói patch .3105 + manifest.json
  en.lproj / vi.lproj / zh-Hans.lproj
  gestalt_capabilities.json
  Data/Resources/zyrex-logo.png
```

## Ghi chú kỹ thuật

- Build ra `SONIC.app` (arm64, iOS 15.0+), đóng gói `Payload/SONIC.app` → `.ipa` không ký (unsigned).
- Bước đóng gói dùng `ldid -Sentitlements.plist` để nhúng entitlements vào binary
  (TrollStore sẽ giữ các quyền này khi cài).
- Phần kernel exploit gốc (`kexploit_opa334`, `bad_query`) vẫn được gọi động qua `dlsym`.
  Không link sẵn thư viện exploit thì app tự fallback sang App Group — muốn bật full như bản gốc
  cần thêm source/.a của kexploit vào target `SONIC` (mục `sources` trong `project.yml`).
- Muốn đổi tên app / bundle id / icon: sửa `Resources/Info.plist`
  (`CFBundleDisplayName`, `CFBundleIdentifier`) và `PRODUCT_BUNDLE_IDENTIFIER` trong `project.yml`.
