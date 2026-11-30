enum CloudFileKind { file, folder }

class CloudFileItem {
  const CloudFileItem({
    required this.id,
    required this.name,
    required this.accountId,
    required this.accountEmail,
    required this.provider,
    required this.kind,
    required this.size,
    required this.modified,
    this.mimeType,
    this.parentId,
  });

  final String id;
  final String name;
  final String accountId;
  final String accountEmail;
  final String provider;
  final CloudFileKind kind;
  final int size;
  final DateTime modified;
  final String? mimeType;
  final String? parentId;
}
