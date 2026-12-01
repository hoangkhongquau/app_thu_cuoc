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
    final phone = _visibleText(customer['sdt']);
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
    final rawName = _visibleText(customer['ho_ten']);
    final hasRealName =
        rawName.isNotEmpty && rawName.toLowerCase() != account.toLowerCase();
    final address = _visibleText(customer['dia_chi']);
    final scheduledBlock = _visibleText(customer['du_kien_chan']);
    final subscriberStatus = _visibleText(customer['trang_thai_tb']);
    final methods = _visibleText(customer['hinh_thuc']);
    final note = _visibleText(customer['ghi_chu']);
    final updatedDate = _visibleText(customer['ngay_cap_nhat']);
    final updatedTime = _visibleText(customer['gio_cap_nhat']);
    final hasCoordinates =
        customer['latitude'] != null && customer['longitude'] != null;
    final statusLabels = subscriberStatus
        .split(RegExp(r'[,，]'))
        .map((value) => value.trim())
        .where((value) => _visibleText(value).isNotEmpty);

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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hasRealName)
                        Text(
                          rawName,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        )
                      else
                        InkWell(
                          onTap: onCopyAccount,
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    account,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.textPrimary,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                const Icon(
                                  Icons.copy_rounded,
                                  size: 14,
                                  color: AppColors.primary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (hasRealName) ...[
                        const SizedBox(height: 4),
                        Tooltip(
                          message: 'Chạm để sao chép mã Account',
                          child: InkWell(
                            onTap: onCopyAccount,
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              constraints: const BoxConstraints(
                                maxWidth: 250,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primaryLight,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      account,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.primary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  const Icon(
                                    Icons.copy_rounded,
                                    size: 12,
                                    color: AppColors.primary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                    ),
                  ),
                const SizedBox(width: 8),
                Text(
                  (customer['_formatted_ton_cuoc'] ?? '').toString(),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primary,
                  ),
                  ),
              ],
            ),
            if (updatedDate == today && status != 0 && updatedTime.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Hôm nay $updatedTime',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.green.shade800,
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
                if (_visibleText(customer['khu_vuc']).isNotEmpty)
                  _badge(
                    _visibleText(customer['khu_vuc']),
                    AppColors.textSecondary,
                  ),
                if (_visibleText(customer['dich_vu']).isNotEmpty)
                  _badge(_visibleText(customer['dich_vu']), Colors.blue),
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
              ],
            ),
            if (phone.isNotEmpty || address.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (phone.isNotEmpty)
                      InkWell(
                        onTap: onPhone,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.phone_outlined,
                                size: 14,
                                color: AppColors.primary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                phone,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (address.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.location_on_outlined,
                              size: 14,
                              color: AppColors.textSecondary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                address,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AppColors.textSecondary,
                                  height: 1.3,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            if (note.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.amber.shade100.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.sticky_note_2_outlined,
                      size: 14,
                      color: Colors.brown,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF78350F),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const Divider(height: 20, color: AppColors.border),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: () => _showPaymentOptions(context, status),
                  icon: const Icon(Icons.payments_outlined, size: 17),
                  label: Text(status == 1 || status == 2 || status == 3
                      ? 'Đổi trạng thái'
                      : 'Thu tiền'),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                OutlinedButton(
                  onPressed: () => onStatus(status == 4 ? 0 : 4),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    side: const BorderSide(color: AppColors.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    foregroundColor: AppColors.textPrimary,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                  child: Text(status == 4 ? 'Bỏ hẹn' : 'Hẹn lại'),
                ),
                if (hasCoordinates)
                  IconButton(
                    icon: const Icon(Icons.location_on_outlined),
                    color: AppColors.textSecondary,
                    tooltip: 'Mở Google Maps chỉ đường tới khách',
                    onPressed: onOpenMaps,
                    visualDensity: VisualDensity.compact,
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
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  icon: const Icon(
                    Icons.edit_note_rounded,
                    color: AppColors.textSecondary,
                  ),
                  tooltip: 'Sửa Hình thức / Ghi chú',
                  onPressed: onEdit,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _visibleText(Object? value) {
    final text = (value ?? '').toString().trim();
    if (const {'#NA', '#N/A', 'NA', 'N/A', 'NULL', 'UNDEFINED'}.contains(
      text.toUpperCase(),
    )) {
      return '';
    }
    return text;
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
