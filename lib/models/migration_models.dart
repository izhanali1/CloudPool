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

  bool get mayDeleteOriginal =>
      status == MigrationStatus.completed &&
      (verification == VerificationStatus.providerVerified ||
          verification == VerificationStatus.hashVerified);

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
      };
}
