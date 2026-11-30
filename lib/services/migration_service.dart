import 'package:crypto/crypto.dart' as crypto;

import '../models/migration_models.dart';

class MigrationService {
  VerificationStatus verify({
    required int sourceSize,
    required int? destinationSize,
    required String? sourceSha256,
    required String? destinationSha256,
  }) {
    if (destinationSize == null) return VerificationStatus.failed;
    if (destinationSize != sourceSize) return VerificationStatus.failed;
    if (sourceSha256 != null &&
        destinationSha256 != null &&
        sourceSha256 == destinationSha256) {
      return VerificationStatus.hashVerified;
    }
    return VerificationStatus.providerVerified;
  }

  String sha256(List<int> bytes) =>
      crypto.sha256.convert(bytes).toString();

  bool canApproveDeletion(MigrationItem item) => item.mayDeleteOriginal;

  MigrationItem start({
    required String id,
    required String sourceAccountId,
    required String destinationAccountId,
    required String sourcePath,
    required String destinationPath,
    required String fileName,
    required int fileSize,
  }) =>
      MigrationItem(
        id: id,
        sourceAccountId: sourceAccountId,
        destinationAccountId: destinationAccountId,
        sourcePath: sourcePath,
        destinationPath: destinationPath,
        fileName: fileName,
        fileSize: fileSize,
        status: MigrationStatus.pending,
        verification: VerificationStatus.notStarted,
        createdAt: DateTime.now(),
      );
}
