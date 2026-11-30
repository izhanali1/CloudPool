import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class IdentityService {
  static const _url = String.fromEnvironment('SUPABASE_URL');
  static const _anonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  final _secureStorage = const FlutterSecureStorage();
  final _localAuth = LocalAuthentication();

  bool get configured => _url.isNotEmpty && _anonKey.isNotEmpty;

  Future<void> initialize() async {
    if (!configured) return;
    await Supabase.initialize(
      url: _url,
      publishableKey: _anonKey,
    );
  }

  SupabaseClient? get client =>
      configured ? Supabase.instance.client : null;

  User? get currentUser => client?.auth.currentUser;

  Future<AuthResponse?> signIn(String email, String password) async {
    if (!configured) return null;
    return client!.auth.signInWithPassword(
      email: email,
      password: password,
    );
  }

  Future<AuthResponse?> signUp(String email, String password) async {
    if (!configured) return null;
    return client!.auth.signUp(email: email, password: password);
  }

  Future<void> signOut() async {
    await client?.auth.signOut();
  }

  Future<void> savePin(String pin) async {
    await _secureStorage.write(key: 'cloudpool_pin', value: pin);
  }

  Future<bool> verifyPin(String pin) async {
    return await _secureStorage.read(key: 'cloudpool_pin') == pin;
  }

  Future<bool> authenticateBiometric() async {
    final canAuthenticate = await _localAuth.canCheckBiometrics ||
        await _localAuth.isDeviceSupported();
    if (!canAuthenticate) return false;
    return _localAuth.authenticate(
      localizedReason: 'Authenticate to open CloudPool',
      biometricOnly: true,
    );
  }
}
