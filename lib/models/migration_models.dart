enum MigrationStatus { pending, copying, paused, completed, failed, cancelled }

enum VerificationStatus { notStarted, providerVerified, hashVerified, failed }

class MigrationItem {
  const MigrationItem({
    required this.id,
    required this.sourceAccountId,
    required this.destinationAccountId,
    required this.sourcePath,
    required this.destinationPath,
    required this.fileName,
    required this.fileSize,
    required this.status,
    required this.verification,
    required this.createdAt,
    this.error,
    this.isFolder = false,
  });

  final String id;
  final String sourceAccountId;
  final String destinationAccountId;
  final String sourcePath;
  final String destinationPath;
  final String fileName;
  final int fileSize;
  final MigrationStatus status;
  final VerificationStatus verification;
  final DateTime createdAt;
  final String? error;
  final bool isFolder;

  Map<String, Object?> toMap() => {
    'id': id,
    'sourceAccountId': sourceAccountId,
    'destinationAccountId': destinationAccountId,
    'sourcePath': sourcePath,
    'destinationPath': destinationPath,
    'fileName': fileName,
    'fileSize': fileSize,
    'status': status.name,
    'verification': verification.name,
    'createdAt': createdAt.toIso8601String(),
    'error': error,
    'isFolder': isFolder ? 1 : 0,
  };

  factory MigrationItem.fromMap(Map<String, Object?> map) => MigrationItem(
    id: map['id'] as String,
    sourceAccountId: map['sourceAccountId'] as String,
    destinationAccountId: map['destinationAccountId'] as String,
    sourcePath: map['sourcePath'] as String,
    destinationPath: map['destinationPath'] as String,
    fileName: map['fileName'] as String,
    fileSize: (map['fileSize'] as num).toInt(),
    status: MigrationStatus.values.byName(map['status'] as String),
    verification: VerificationStatus.values.byName(
      map['verification'] as String,
    ),
    createdAt: DateTime.parse(map['createdAt'] as String),
    error: map['error'] as String?,
    isFolder:
        (map['isFolder'] as num?)?.toInt() == 1 || map['isFolder'] == true,
  );
}
