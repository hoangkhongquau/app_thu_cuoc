import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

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
    final statusLabel = switch (status) {
      1 => 'Đã thu tiền mặt',
      2 => 'Đã gạch nợ cước',
      3 => 'Gạch chưa thu',
      4 => 'Hẹn lại',
      _ => null,
    };
    final statusColor = switch (status) {
      1 => AppColors.success,
      2 => Colors.blue.shade700,
      3 => AppColors.warning,
      4 => Colors.purple,
      _ => AppColors.textSecondary,
    };
    final rawName = (customer['ho_ten'] ?? '').toString().trim();
    final displayName = rawName.isEmpty || rawName == '#N/A'
        ? account
        : rawName;
    final address = (customer['dia_chi'] ?? '').toString().trim();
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
      color: Colors.white,
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    displayName,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  (customer['_formatted_ton_cuoc'] ?? '').toString(),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Tooltip(
              message: 'Chạm để sao chép mã Account',
              child: InkWell(
                onTap: onCopyAccount,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.copy_rounded,
                        size: 14,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          account,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primary,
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
              runSpacing: 6,
              children: [
                if (statusLabel != null) _badge(statusLabel, statusColor),
                if (distanceLabel != null)
                  _badge(distanceLabel!, Colors.green.shade700),
                if ((customer['khu_vuc'] ?? '').toString().isNotEmpty)
                  _badge(
                    (customer['khu_vuc'] ?? '').toString(),
                    AppColors.textSecondary,
                  ),
                if ((customer['dich_vu'] ?? '').toString().isNotEmpty)
                  _badge((customer['dich_vu'] ?? '').toString(), Colors.blue),
                if (methods.isNotEmpty)
                  _badge('HT: $methods', AppColors.success),
                if (scheduledBlock.isNotEmpty)
                  _badge('Chặn ngày $scheduledBlock', AppColors.primary),
                for (final label in statusLabels)
                  _badge(
                    label,
                    label.toLowerCase().contains('chặn') ||
                            label.toLowerCase().contains('ngưng')
                        ? AppColors.primary
                        : AppColors.success,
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
            if (address.isNotEmpty && address != '#N/A')
              Text(
                address,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondary,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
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
            const Divider(height: 22, color: AppColors.border),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: () => _showPaymentOptions(context, status),
                  icon: const Icon(Icons.payments_outlined, size: 18),
                  label: const Text('Thu tiền'),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                ),
                OutlinedButton(
                  onPressed: () => onStatus(status == 4 ? 0 : 4),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    side: const BorderSide(color: AppColors.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    foregroundColor: AppColors.textPrimary,
                  ),
                  child: Text(status == 4 ? 'Bỏ hẹn' : 'Hẹn lại'),
                ),
                if (hasCoordinates)
                  IconButton(
                    icon: const Icon(Icons.location_on_outlined),
                    color: AppColors.textSecondary,
                    tooltip: 'Mở Google Maps chỉ đường tới khách',
                    onPressed: onOpenMaps,
                  ),
                IconButton(
                  icon: Icon(
                    hasCoordinates
                        ? Icons.my_location
                        : Icons.location_on_outlined,
                  ),
                  color: hasCoordinates
                      ? AppColors.success
                      : AppColors.textSecondary,
                  tooltip: 'Lưu vị trí GPS tại nhà khách',
                  onPressed: onSaveLocation,
                ),
                IconButton(
                  icon: const Icon(
                    Icons.edit_note_rounded,
                    color: AppColors.textSecondary,
                  ),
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

  Future<void> _showPaymentOptions(
    BuildContext context,
    int currentStatus,
  ) async {
    final selectedStatus = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                'Chọn trạng thái thu',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            _paymentOption(
              context,
              currentStatus,
              1,
              'Tiền mặt',
              Icons.payments_outlined,
            ),
            _paymentOption(
              context,
              currentStatus,
              2,
              'Đã gạch nợ cước',
              Icons.account_balance_wallet_outlined,
            ),
            _paymentOption(
              context,
              currentStatus,
              3,
              'Gạch chưa thu',
              Icons.receipt_long_outlined,
            ),
          ],
        ),
      ),
    );
    if (selectedStatus != null) {
      onStatus(selectedStatus == currentStatus ? 0 : selectedStatus);
    }
  }

  Widget _paymentOption(
    BuildContext context,
    int currentStatus,
    int status,
    String label,
    IconData icon,
  ) {
    return ListTile(
      leading: Icon(icon),
      title: Text(label),
      trailing: currentStatus == status ? const Icon(Icons.check) : null,
      onTap: () => Navigator.of(context).pop(status),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
