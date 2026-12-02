import 'package:google_sign_in/google_sign_in.dart';

class GoogleAccountService {
  GoogleAccountService._();

  static final GoogleAccountService instance = GoogleAccountService._();

  static const driveScope = 'https://www.googleapis.com/auth/drive.appdata';
  static const tasksScope = 'https://www.googleapis.com/auth/tasks';

  final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: [driveScope, tasksScope],
  );

  Future<GoogleSignInAccount?> signInSilently() =>
      _googleSignIn.signInSilently();

  Future<GoogleSignInAccount?> signInAccount() => _googleSignIn.signIn();

  Future<GoogleSignInAccount?> signInForTasks() async {
    final account = await signInSilently() ?? await signInAccount();
    if (account == null) return null;
    if (!await _googleSignIn.requestScopes([tasksScope])) return null;
    return account;
  }

  Future<void> signOut() => _googleSignIn.signOut();
}
