import 'package:material_ui/material_ui.dart';

class CustomerCard extends StatelessWidget {
  const CustomerCard({
    super.key,
    required this.customer,
    required this.today,
    required this.distanceLabel,
    required this.onCopyAccount,
    required this.onPhone,
    required this.onStatus,
    required this.onSaveLocation,
    required this.onOpenMaps,
    required this.onEdit,
  });

  final Map<String, dynamic> customer;
  final String today;
  final String? distanceLabel;
  final VoidCallback onCopyAccount;
  final VoidCallback onPhone;
  final ValueChanged<int> onStatus;
  final VoidCallback onSaveLocation;
  final VoidCallback onOpenMaps;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final account = (customer['ma_tb'] ?? '').toString();
    final phone = (customer['sdt'] ?? '').toString();
    final status = (customer['trang_thai'] as num?)?.toInt() ?? 0;
    final scheduledBlock = (customer['du_kien_chan'] ?? '').toString();
    final subscriberStatus = (customer['trang_thai_tb'] ?? '').toString();
    final methods = (customer['hinh_thuc'] ?? '').toString();
    final note = (customer['ghi_chu'] ?? '').toString();
    final updatedDate = (customer['ngay_cap_nhat'] ?? '').toString();
    final updatedTime = (customer['gio_cap_nhat'] ?? '').toString();
    final hasCoordinates =
        customer['latitude'] != null && customer['longitude'] != null;
    final statusLabels = subscriberStatus
        .split(RegExp(r'[,，]'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    (customer['ho_ten'] ?? '').toString(),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Text(
                  (customer['_formatted_ton_cuoc'] ?? '').toString(),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: Color(0xFFD32F2F),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Tooltip(
              message: 'Chạm để sao chép mã Account',
              child: InkWell(
                onTap: onCopyAccount,
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.copy,
                        size: 15,
                        color: Color(0xFFD32F2F),
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          'Account: $account',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFFD32F2F),
                          ),
                        ),
                      ),
                      if (updatedDate == today &&
                          status != 0 &&
                          updatedTime.isNotEmpty)
                        Text(
                          'Hôm nay $updatedTime',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.green.shade800,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (distanceLabel != null)
                  _badge(distanceLabel!, Colors.green.shade700),
                _badge((customer['khu_vuc'] ?? '').toString(), Colors.blueGrey),
                _badge((customer['dich_vu'] ?? '').toString(), Colors.indigo),
                if (methods.isNotEmpty)
                  _badge('HT: $methods', Colors.teal.shade700),
                if (scheduledBlock.isNotEmpty)
                  _badge('Chặn ngày $scheduledBlock', Colors.red.shade700),
                for (final label in statusLabels)
                  _badge(
                    label,
                    label.toLowerCase().contains('chặn') ||
                            label.toLowerCase().contains('ngưng')
                        ? Colors.red.shade700
                        : Colors.green.shade700,
                  ),
                if (phone.isNotEmpty)
                  InkWell(
                    onTap: onPhone,
                    borderRadius: BorderRadius.circular(4),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade800.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.phone,
                            size: 12,
                            color: Colors.grey.shade800,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'SĐT: $phone',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.grey.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Đ/c: ${customer['dia_chi'] ?? ''}',
              style: const TextStyle(fontSize: 13.5, color: Colors.black87),
            ),
            if (note.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.amber.shade100,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.sticky_note_2_outlined,
                      size: 16,
                      color: Colors.brown,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        'Ghi chú: $note',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                _statusButton(status, 1, 'Tiền mặt', Colors.green),
                _statusButton(status, 2, 'Đã gạch nợ cước', Colors.blue),
                _statusButton(
                  status,
                  3,
                  'Gạch chưa thu',
                  Colors.orange.shade800,
                ),
                _statusButton(status, 4, 'Hẹn lại', Colors.purple),
                if (hasCoordinates)
                  IconButton(
                    icon: const Icon(Icons.directions),
                    color: Colors.blue.shade700,
                    tooltip: 'Mở Google Maps chỉ đường tới khách',
                    onPressed: onOpenMaps,
                  ),
                IconButton(
                  icon: Icon(
                    hasCoordinates
                        ? Icons.location_on
                        : Icons.location_on_outlined,
                  ),
                  color: hasCoordinates
                      ? Colors.green.shade700
                      : Colors.black54,
                  tooltip: 'Lưu vị trí GPS tại nhà khách',
                  onPressed: onSaveLocation,
                ),
                IconButton(
                  icon: const Icon(Icons.edit_note, color: Colors.black54),
                  tooltip: 'Sửa Hình thức / Ghi chú',
                  onPressed: onEdit,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _statusButton(
    int currentStatus,
    int targetStatus,
    String label,
    Color color,
  ) {
    final selected = currentStatus == targetStatus;
    return InkWell(
      onTap: () => onStatus(selected ? 0 : targetStatus),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.bold,
            color: selected ? Colors.white : Colors.black87,
          ),
        ),
      ),
    );
  }
}
