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
import 'services/db_helper.dart';

export 'services/db_helper.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
      title: 'Quản Lý Thu Cước',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFD32F2F)),
        useMaterial3: true,
      ),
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
    if (await licenseService.hasNotebookBackup(widget.user.uid)) {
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
        switch (snapshot.data!) {
          case _InitialRoute.quickAssign:
            return const QuickAssignScreen();
          case _InitialRoute.restorePrompt:
            if (!_cloudPromptScheduled) {
              _cloudPromptScheduled = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _showCloudRestorePrompt(),
              );
            }
            return const _StatusScreen(
              message: 'Đang kiểm tra bản sao lưu Sổ tay...',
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

  Future<void> _showCloudRestorePrompt() async {
    final shouldRestore = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Tải bản sao lưu Sổ tay?'),
        content: const Text(
          'Máy hiện trống dữ liệu, nhưng tài khoản có bản sao lưu Sổ tay trên cloud.',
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

    if (shouldRestore == true) {
      try {
        final contents = await AuthLicenseService.instance
            .downloadNotebookBackup(widget.user.uid);
        if (contents != null) {
          final customers = DbHelper.parseNotebookBackup(contents);
          await DbHelper.restoreNotebookCustomers(customers);
          if (!mounted) return;
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => const HomeScreen()),
            (_) => false,
          );
          return;
        }
      } on Exception catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Không thể tải Sổ tay: $error')));
      }
    }
    if (mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const QuickAssignScreen()),
        (_) => false,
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
