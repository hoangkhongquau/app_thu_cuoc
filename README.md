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

Để giữ và chuyển các backup cũ (`backups`, `sync_customers`, `sync_state`) mà
không khóa quyền đọc trước khi di trú:

1. Tạm trỏ `firestore.rules` trong `firebase.json` sang
   `firestore.migration.rules`, rồi deploy rules này. Đây là rules chuyển tiếp
   có quyền truy cập cũ theo UID; không dùng làm cấu hình cuối.
2. Phát hành ứng dụng mới. Khi tài khoản đăng nhập và cho phép Google Drive,
   ứng dụng chép backup sang Drive, đọc kiểm tra `latest.json`, rồi mới xóa
   các subcollection Firestore cũ. Không xóa thủ công các collection cũ trước
   khi thấy di trú thành công trên từng tài khoản.
3. Sau khi các tài khoản cần giữ dữ liệu đã chạy bản mới, trỏ lại
   `firestore.rules` trong `firebase.json` về `firestore.rules` (quy tắc cuối)
   và deploy Firestore rules/indexes. Rules cuối chỉ cho phép document
   `users/{uid}` với `expire_at`, `is_active`, `active_device_id`; đăng nhập
   cũng loại bỏ `ho_ten`/`email` cũ khỏi hồ sơ.

Không deploy rules cuối trước khi các tài khoản cũ di trú xong: rules cuối
không cấp quyền vào dữ liệu khách hàng Firestore và ứng dụng sẽ không thể lấy
được dữ liệu cũ để chuyển.

## Web SQLite

The Web build uses `sqflite_common_ffi_web`. Its `web/sqlite3.wasm` and
`web/sqflite_sw.js` assets are required at runtime. Regenerate them after
upgrading the package:

```shell
flutter pub get
dart run sqflite_common_ffi_web:setup
```
