import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/auth_license_service.dart';

class LicenseScreen extends StatefulWidget {
  const LicenseScreen({super.key, required this.user, required this.onRetry});

  final User user;
  final Future<void> Function() onRetry;

  @override
  State<LicenseScreen> createState() => _LicenseScreenState();
}

class _LicenseScreenState extends State<LicenseScreen> {
  bool _isChecking = false;
  String? _errorMessage;

  Future<void> _copyAccountNumber() async {
    try {
      await Clipboard.setData(
        const ClipboardData(text: AuthLicenseService.renewalAccountNumber),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã sao chép số tài khoản TPBank.')),
      );
    } on Exception catch (error) {
      if (mounted) {
        setState(
          () => _errorMessage = 'Không thể sao chép số tài khoản: $error',
        );
      }
    }
  }

  Future<void> _checkLicenseAgain() async {
    if (_isChecking) return;
    setState(() {
      _isChecking = true;
      _errorMessage = null;
    });
    try {
      await widget.onRetry();
    } on Exception catch (error) {
      if (mounted) {
        setState(() => _errorMessage = 'Chưa thể xác nhận bản quyền: $error');
      }
    } finally {
      if (mounted) setState(() => _isChecking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paymentReference = AuthLicenseService.renewalPaymentReference(
      widget.user.uid,
      email: widget.user.email,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Gia hạn bản quyền')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.lock_clock_outlined,
                      size: 48,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Bản quyền đã hết hạn',
                      style: Theme.of(context).textTheme.headlineSmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Chuyển khoản ${AuthLicenseService.renewalAmountVnd} đ '
                      'để gia hạn ${AuthLicenseService.renewalDurationDays} ngày.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    Image.network(
                      AuthLicenseService.vietQrPaymentUri(
                        widget.user.uid,
                        email: widget.user.email,
                      ).toString(),
                      height: 240,
                      width: 240,
                      webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
                      errorBuilder: (context, error, stackTrace) =>
                          const SizedBox(
                            height: 120,
                            child: Center(
                              child: Text('Không tải được mã VietQR.'),
                            ),
                          ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '${AuthLicenseService.renewalBankName} · '
                      '${AuthLicenseService.renewalAccountName}',
                      textAlign: TextAlign.center,
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SelectableText(
                          AuthLicenseService.renewalAccountNumber,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        IconButton(
                          tooltip: 'Sao chép số tài khoản',
                          onPressed: _copyAccountNumber,
                          icon: const Icon(Icons.copy),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    const Text('Nội dung chuyển khoản'),
                    SelectableText(
                      paymentReference,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Sau khi quản trị viên gia hạn trên hệ thống, '
                      'bấm “Kiểm tra lại bản quyền”.',
                      textAlign: TextAlign.center,
                    ),
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _errorMessage!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _isChecking ? null : _checkLicenseAgain,
                        icon: _isChecking
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh),
                        label: const Text('Kiểm tra lại bản quyền'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
