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
    this.automatic = false,
    this.organizeByDate = false,
    this.organizeByAlbum = false,
    this.albumNames = const [],
  });

  final String destinationAccountId;
  final bool photos;
  final bool videos;
  final bool wifiOnly;
  final bool chargingOnly;
  final bool mobileDataAllowed;
  final int scheduleMinutes;
  final bool automatic;
  final bool organizeByDate;
  final bool organizeByAlbum;
  final List<String> albumNames;

  Map<String, Object?> toMap() => {
    'destinationAccountId': destinationAccountId,
    'photos': photos,
    'videos': videos,
    'wifiOnly': wifiOnly,
    'chargingOnly': chargingOnly,
    'mobileDataAllowed': mobileDataAllowed,
    'scheduleMinutes': scheduleMinutes,
    'automatic': automatic,
    'organizeByDate': organizeByDate,
    'organizeByAlbum': organizeByAlbum,
    'albumNames': albumNames,
  };

  factory BackupRule.fromMap(Map<String, Object?> map) {
    bool readBool(String key, {bool defaultValue = false}) {
      final value = map[key];
      if (value is bool) return value;
      if (value is num) return value != 0;
      return defaultValue;
    }

    final albumValue = map['albumNames'];
    final albums = albumValue is List
        ? albumValue.whereType<String>().toList()
        : albumValue is String
        ? albumValue.split('|').where((name) => name.isNotEmpty).toList()
        : const <String>[];
    return BackupRule(
      destinationAccountId: map['destinationAccountId'] as String,
      photos: readBool('photos', defaultValue: true),
      videos: readBool('videos', defaultValue: true),
      wifiOnly: readBool('wifiOnly', defaultValue: true),
      chargingOnly: readBool('chargingOnly'),
      mobileDataAllowed: readBool('mobileDataAllowed'),
      scheduleMinutes: (map['scheduleMinutes'] as num? ?? 60).toInt(),
      automatic: readBool('automatic'),
      organizeByDate: readBool('organizeByDate'),
      organizeByAlbum: readBool('organizeByAlbum'),
      albumNames: albums,
    );
  }
}

class BackupJob {
  const BackupJob({
    required this.id,
    required this.fileName,
    required this.fileSize,
    required this.destinationAccountId,
    required this.status,
    required this.attempt,
    required this.createdAt,
    this.error,
    this.albumName,
    this.localUri = '',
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
  final String? albumName;

  Map<String, Object?> toSyncMap() => {
    'id': id,
    'fileName': fileName,
    'fileSize': fileSize,
    'destinationAccountId': destinationAccountId,
    'status': status.name,
    'attempt': attempt,
    'createdAt': createdAt.toIso8601String(),
    'error': error,
    'albumName': albumName,
  };

  factory BackupJob.fromSyncMap(Map<String, Object?> map) => BackupJob(
    id: map['id'] as String,
    localUri: '',
    fileName: map['fileName'] as String,
    fileSize: (map['fileSize'] as num).toInt(),
    destinationAccountId: map['destinationAccountId'] as String,
    status: BackupStatus.values.byName(map['status'] as String),
    attempt: (map['attempt'] as num? ?? 0).toInt(),
    createdAt: DateTime.parse(map['createdAt'] as String),
    error: map['error'] as String?,
    albumName: map['albumName'] as String?,
  );
}
