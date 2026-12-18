/// Public, compile-time configuration shared by app services.
///
/// Set GOOGLE_SERVER_CLIENT_ID with --dart-define or
/// --dart-define-from-file. This is a public OAuth client identifier, not a
/// client secret.
class AppConfig {
  static const googleServerClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
    defaultValue: '',
  );
}
