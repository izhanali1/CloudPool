enum BackupStatus { queued, running, paused, completed, failed, cancelled }

class BackupRule {
  const BackupRule({
    required this.destinationAccountId,
    required this.photos,
    required this.videos,
    required this.wifiOnly,
    required this.chargingOnly,
    required this.mobileDataAllowed,
    required this.scheduleMinutes,
  });

  final String destinationAccountId;
  final bool photos;
  final bool videos;
  final bool wifiOnly;
  final bool chargingOnly;
  final bool mobileDataAllowed;
  final int scheduleMinutes;

  Map<String, Object?> toMap() => {
        'destinationAccountId': destinationAccountId,
        'photos': photos ? 1 : 0,
        'videos': videos ? 1 : 0,
        'wifiOnly': wifiOnly ? 1 : 0,
        'chargingOnly': chargingOnly ? 1 : 0,
        'mobileDataAllowed': mobileDataAllowed ? 1 : 0,
        'scheduleMinutes': scheduleMinutes,
      };
}

class BackupJob {
  const BackupJob({
    required this.id,
    required this.localUri,
    required this.fileName,
    required this.fileSize,
    required this.destinationAccountId,
    required this.status,
    required this.attempt,
    required this.createdAt,
    this.error,
  });

  final String id;
  final String localUri;
  final String fileName;
  final int fileSize;
  final String destinationAccountId;
  final BackupStatus status;
  final int attempt;
  final DateTime createdAt;
  final String? error;
}
