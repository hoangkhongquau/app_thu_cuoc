# Thu cước nhanh

Ứng dụng Flutter quản lý sổ tay khách hàng, trạng thái kỳ cước và công việc,
hỗ trợ làm việc ngoại tuyến. Snapshot sao lưu v5 dùng Smart Merge, tách
`so_tay`, `ky_cuoc`, `gia_han` và ghi chú/công việc; Firebase chỉ lưu hồ sơ bản
quyền. Các file backup JSON được lưu riêng tư trong Google Drive `appDataFolder`.

## Cấu hình Google Drive trên Android

1. Từ thư mục `android`, chạy `.\gradlew signingReport` để lấy SHA-1 Debug.
   Thêm fingerprint này trong Firebase Console → Project settings → Android
   app. Khi có release keystore, thêm cả SHA-1 Release. Tải `google-services.json`
   mới và thay file trong `android/app/`.
2. Trong Google Cloud Console của cùng dự án, bật Google Drive API.
3. Cấu hình OAuth consent screen (External nếu dùng tài khoản Gmail cá nhân),
   khai báo tên app/email hỗ trợ và scope Drive
   `https://www.googleapis.com/auth/drive.appdata`. Thêm scope nhạy cảm
   `https://www.googleapis.com/auth/tasks` cho luồng cấp quyền bổ sung khi người
   dùng chủ động bật đồng bộ Google Tasks. Khi app ở Testing, thêm từng tài
   khoản thử nghiệm vào Test users. Việc phát hành rộng rãi cần tuân theo trạng
   thái xét duyệt/chính sách OAuth hiện hành của Google.
4. Chạy `flutter pub get`, sau đó build và kiểm tra trên thiết bị Android có
   SHA-1 đã đăng ký.

Bản Web cần OAuth Client ID loại Web trong
`web/index.html` (`google-signin-client_id`). Trong Google Cloud Console, thêm
origin chạy ứng dụng vào danh sách Authorized JavaScript origins, gồm cả
`localhost` khi chạy thử cục bộ.

Ứng dụng lưu `latest.json`, `monthly_YYYY_MM.json` và tối đa 5 file
`recent_<timestamp>.json`. Các thao tác đồng bộ và khôi phục vẫn đi qua Smart
Merge trong `DbHelper`; bản thay thế toàn bộ vẫn tạo bản dự phòng SQLite trước.
Mỗi snapshot ghi `owner_uid` và mỗi file Drive được gắn metadata chủ sở hữu.
Ứng dụng chặn đọc/ghi file có UID khác hoặc không xác định được chủ sở hữu.
Snapshot v5 tách thông tin cố định trong `so_tay`, trạng thái kỳ cước trong
`ky_cuoc`, gia hạn trong `gia_han` và lưu `nhom_ghi_chu`/`ghi_chu`. Vẫn đọc
được snapshot v3/v4. Công việc được gộp theo ID và `updated_at`, ưu tiên thay
đổi đang chờ đồng bộ để tránh ghi đè thao tác offline. SQLite phiên bản 10 lưu
nhóm và công việc theo UID; tab Ghi chú có lịch, lọc trạng thái, nhắc giờ
offline và có thể đồng bộ hai chiều với Google Tasks sau khi người dùng cấp
scope `https://www.googleapis.com/auth/tasks`. Bản ghi xóa được giữ dạng
tombstone để Smart Merge không làm sống lại công việc. Trên Android, lịch nhắc
chính xác còn cần bật core library desugaring, khai báo notification/boot
receivers và quyền exact alarm theo hướng dẫn của `flutter_local_notifications`.

## Chuyển dữ liệu Firestore cũ

Backup chính hiện được lưu trên Google Drive. Rules trong `firestore.rules`
vẫn cho phép mỗi người dùng đọc/ghi các subcollection cũ của chính UID đó
(`backups`, `sync_customers`, `sync_state`) để tài khoản chưa di trú không bị
chặn quyền. Không có quyền truy cập chéo giữa các UID.

Khi tài khoản đăng nhập và cấp quyền Google Drive, ứng dụng chép dữ liệu cũ
sang Drive, xác minh `latest.json`, rồi mới xóa các document Firestore cũ và
các trường hồ sơ `ho_ten`/`email`. Nếu chưa cấp quyền Drive hoặc quá trình
di trú chưa hoàn tất, dữ liệu cũ vẫn còn trong Firestore và chỉ chủ UID đó
được đọc/ghi. Không xóa thủ công trước khi xác minh bản Drive.

`firestore.migration.rules` là rules chuyển tiếp cho đợt di trú; cấu hình triển
khai lâu dài là `firestore.rules`. Rules lâu dài giữ nguyên giới hạn hồ sơ bản
quyền: chỉ tạo hồ sơ trial trong thời hạn cho phép, và chỉ cập nhật
`active_device_id` (kể cả hồ sơ legacy hợp lệ).

## Web SQLite

The Web build uses `sqflite_common_ffi_web`. Its `web/sqlite3.wasm` and
`web/sqflite_sw.js` assets are required at runtime. Regenerate them after
upgrading the package:

```shell
flutter pub get
dart run sqflite_common_ffi_web:setup
```
