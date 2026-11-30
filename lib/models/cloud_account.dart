enum CloudProvider { googleDrive, oneDrive, dropbox }

class CloudAccount {
  const CloudAccount({
    required this.id,
    required this.provider,
    required this.email,
    required this.displayName,
    required this.usedBytes,
    required this.totalBytes,
    required this.connected,
  });

  final String id;
  final CloudProvider provider;
  final String email;
  final String displayName;
  final int usedBytes;
  final int totalBytes;
  final bool connected;

  int get availableBytes => totalBytes > usedBytes ? totalBytes - usedBytes : 0;

  Map<String, Object?> toMap() => {
        'id': id,
        'provider': provider.name,
        'email': email,
        'displayName': displayName,
        'usedBytes': usedBytes,
        'totalBytes': totalBytes,
        'connected': connected ? 1 : 0,
      };

  factory CloudAccount.fromMap(Map<String, Object?> map) => CloudAccount(
        id: map['id'] as String,
        provider: CloudProvider.values.byName(map['provider'] as String),
        email: map['email'] as String,
        displayName: map['displayName'] as String,
        usedBytes: map['usedBytes'] as int,
        totalBytes: map['totalBytes'] as int,
        connected: (map['connected'] as int) == 1,
      );
}
