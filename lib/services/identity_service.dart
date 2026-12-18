import 'package:supabase_flutter/supabase_flutter.dart';

class IdentityService {
  static const _url = String.fromEnvironment('SUPABASE_URL');
  static const _anonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
  );

  bool get configured => _url.isNotEmpty && _anonKey.isNotEmpty;

  Future<void> initialize() async {
    if (!configured) return;
    await Supabase.initialize(url: _url, publishableKey: _anonKey);
  }

  SupabaseClient? get client => configured ? Supabase.instance.client : null;

  User? get currentUser => client?.auth.currentUser;

  Future<AuthResponse?> signIn(String email, String password) async {
    if (!configured) return null;
    return client!.auth.signInWithPassword(email: email, password: password);
  }

  Future<AuthResponse?> signUp(String email, String password) async {
    if (!configured) return null;
    return client!.auth.signUp(email: email, password: password);
  }

  Future<void> signOut() async {
    await client?.auth.signOut();
  }

  Future<Map<String, dynamic>?> fetchSyncSnapshot(String key) async {
    final user = currentUser;
    if (user == null) return null;
    final row = await client!
        .from('cloudpool_sync_snapshots')
        .select('payload')
        .eq('user_id', user.id)
        .eq('snapshot_key', key)
        .maybeSingle();
    final payload = row?['payload'];
    return payload is Map<String, dynamic> ? payload : null;
  }

  Future<void> saveSyncSnapshot(
    String key,
    Map<String, Object?> payload,
  ) async {
    final user = currentUser;
    if (user == null) {
      throw StateError('Sign in before syncing CloudPool data.');
    }
    await client!.from('cloudpool_sync_snapshots').upsert({
      'user_id': user.id,
      'snapshot_key': key,
      'payload': payload,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> storeProviderCredential({
    required String provider,
    required String accountId,
    required String accessToken,
    required String? refreshToken,
    required DateTime? expiresAt,
  }) async {
    if (currentUser == null) return;
    await client!.functions.invoke(
      'provider-token-vault',
      body: {
        'provider': provider,
        'account_id': accountId,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at': expiresAt?.toUtc().toIso8601String(),
      },
    );
  }

  Future<void> deleteProviderCredential({
    required String provider,
    required String accountId,
  }) async {
    if (currentUser == null) return;
    await client!.functions.invoke(
      'provider-token-vault',
      body: {
        'operation': 'delete',
        'provider': provider,
        'account_id': accountId,
      },
    );
  }
}
