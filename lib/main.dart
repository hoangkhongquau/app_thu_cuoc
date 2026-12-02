import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart'
    show databaseFactoryFfiWeb;

import 'firebase_options.dart';
import 'screens/auth_screen.dart';
import 'screens/home_screen.dart';
import 'screens/license_screen.dart';
import 'screens/quick_assign_screen.dart';
import 'services/auth_license_service.dart';
import 'services/cloud_sync_service.dart';
import 'services/db_helper.dart';
import 'services/task_reminder_service.dart';
import 'theme/app_theme.dart';

export 'services/db_helper.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  TaskReminderService.initializeTimeZoneDatabase();
  if (kIsWeb) {
    databaseFactory = databaseFactoryFfiWeb;
  } else if (Platform.isWindows || Platform.isLinux) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } on UnsupportedError catch (error) {
    runApp(_StartupErrorApp(message: error.message));
    return;
  } on Exception catch (error) {
    runApp(_StartupErrorApp(message: error.toString()));
    return;
  }
  runApp(const ThuCuocApp());
}

class ThuCuocApp extends StatelessWidget {
  const ThuCuocApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Thu cước nhanh',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: const _AuthGate(),
    );
  }
}

class _AuthGate extends StatelessWidget {
  const _AuthGate();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _StatusScreen(
            message:
                'Không thể kiểm tra trạng thái đăng nhập: '
                '${snapshot.error}',
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const _StatusScreen(
            message: 'Đang kiểm tra tài khoản...',
            isLoading: true,
          );
        }
        final user = snapshot.data;
        if (user == null) {
          DbHelper.clearCurrentUserId();
          return const AuthScreen();
        }
        return _AuthenticatedHome(key: ValueKey(user.uid), user: user);
      },
    );
  }
}

class _AuthenticatedHome extends StatefulWidget {
  const _AuthenticatedHome({super.key, required this.user});

  final User user;

  @override
  State<_AuthenticatedHome> createState() => _AuthenticatedHomeState();
}

class _AuthenticatedHomeState extends State<_AuthenticatedHome> {
  late Future<_InitialRoute> _prepareUser;
  _InitialRoute? _routeOverride;
  bool _cloudPromptScheduled = false;

  @override
  void initState() {
    super.initState();
    _prepareUser = _prepare();
  }

  Future<_InitialRoute> _prepare() async {
    DbHelper.setCurrentUserId(widget.user.uid);
    final licenseService = AuthLicenseService.instance;
    await licenseService.waitForAuthenticationSetup();
    if (FirebaseAuth.instance.currentUser?.uid != widget.user.uid) {
      throw const LicenseAccessException('Phiên đăng nhập không còn hợp lệ.');
    }
    await licenseService.validateAccess(widget.user.uid);
    await DbHelper.claimLegacyData(widget.user.uid);
    if (await DbHelper.hasLocalCustomerData(widget.user.uid)) {
      return _InitialRoute.home;
    }
    if (await CloudSyncService.instance.hasBackup(widget.user.uid)) {
      return _InitialRoute.restorePrompt;
    }
    return _InitialRoute.quickAssign;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_InitialRoute>(
      future: _prepareUser,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          if (snapshot.error is LicenseExpiredException) {
            return LicenseScreen(
              user: widget.user,
              onRetry: _retryUserPreparation,
            );
          }
          return _StatusScreen(
            message: 'Không thể chuẩn bị dữ liệu tài khoản: ${snapshot.error}',
            onRetry: () => setState(() => _prepareUser = _prepare()),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const _StatusScreen(
            message: 'Đang chuẩn bị dữ liệu...',
            isLoading: true,
          );
        }
        switch (_routeOverride ?? snapshot.data!) {
          case _InitialRoute.quickAssign:
            return QuickAssignScreen(onFinished: _finishQuickAssign);
          case _InitialRoute.restorePrompt:
            if (!_cloudPromptScheduled) {
              _cloudPromptScheduled = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _showCloudRestorePrompt(),
              );
            }
            return const _StatusScreen(
              message: 'Đang kiểm tra bản sao lưu Google Drive...',
              isLoading: true,
            );
          case _InitialRoute.home:
            return const HomeScreen();
        }
      },
    );
  }

  Future<void> _retryUserPreparation() {
    final preparation = _prepare();
    setState(() => _prepareUser = preparation);
    return preparation;
  }

  void _finishQuickAssign() {
    setState(() => _routeOverride = _InitialRoute.home);
  }

  Future<void> _showCloudRestorePrompt() async {
    final shouldRestore = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Tải bản sao lưu dữ liệu?'),
        content: const Text(
          'Máy hiện trống dữ liệu, nhưng Google Drive có bản sao lưu.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Không, bắt đầu mới'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Tải về máy'),
          ),
        ],
      ),
    );
    if (!mounted) return;

    var restored = false;
    if (shouldRestore == true) {
      try {
        await CloudSyncService.instance.restoreBackup('latest', merge: true);
        if (!mounted) return;
        restored = true;
      } on Exception catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Không thể tải dữ liệu từ Google Drive: $error'),
          ),
        );
      }
    }
    if (mounted) {
      setState(
        () => _routeOverride = restored
            ? _InitialRoute.home
            : _InitialRoute.quickAssign,
      );
    }
  }
}

enum _InitialRoute { home, restorePrompt, quickAssign }

class _StatusScreen extends StatelessWidget {
  const _StatusScreen({
    required this.message,
    this.isLoading = false,
    this.onRetry,
  });

  final String message;
  final bool isLoading;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLoading) const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(message, textAlign: TextAlign.center),
              if (onRetry != null) ...[
                const SizedBox(height: 16),
                FilledButton(onPressed: onRetry, child: const Text('Thử lại')),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StartupErrorApp extends StatelessWidget {
  const _StartupErrorApp({required this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: _StatusScreen(
        message: 'Không thể khởi động Firebase: ${message ?? 'Lỗi không rõ.'}',
      ),
    );
  }
}
