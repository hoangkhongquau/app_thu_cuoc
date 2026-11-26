class Customer {
  const Customer({
    required this.account,
    this.fullName = '',
    this.address = '',
    this.phone = '',
    this.service = '',
    this.originalTeam = '',
    this.area = '',
    this.method = '',
    this.note = '',
    this.beginningBalance = 0,
    this.outstandingBalance = 0,
    this.status = 0,
    this.latitude,
    this.longitude,
  });

  final String account;
  final String fullName;
  final String address;
  final String phone;
  final String service;
  final String originalTeam;
  final String area;
  final String method;
  final String note;
  final int beginningBalance;
  final int outstandingBalance;
  final int status;
  final double? latitude;
  final double? longitude;

  factory Customer.fromMap(Map<String, dynamic> map) {
    final latitude = map['latitude'];
    final longitude = map['longitude'];
    return Customer(
      account: (map['ma_tb'] ?? '').toString(),
      fullName: (map['ho_ten'] ?? '').toString(),
      address: (map['dia_chi'] ?? '').toString(),
      phone: (map['sdt'] ?? '').toString(),
      service: (map['dich_vu'] ?? '').toString(),
      originalTeam: (map['to_thu_goc'] ?? '').toString(),
      area: (map['khu_vuc'] ?? '').toString(),
      method: (map['hinh_thuc'] ?? '').toString(),
      note: (map['ghi_chu'] ?? '').toString(),
      beginningBalance: (map['dau_ky'] as num?)?.toInt() ?? 0,
      outstandingBalance: (map['ton_cuoc'] as num?)?.toInt() ?? 0,
      status: (map['trang_thai'] as num?)?.toInt() ?? 0,
      latitude: latitude is num ? latitude.toDouble() : null,
      longitude: longitude is num ? longitude.toDouble() : null,
    );
  }
}
