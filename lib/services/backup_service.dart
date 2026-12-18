import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/backup_models.dart';

class BackupService {
  Future<bool> requestMediaPermission() async {
    final state = await PhotoManager.requestPermissionExtend(
      requestOption: const PermissionRequestOption(
        androidPermission: AndroidPermission(
          type: RequestType.common,
          mediaLocation: false,
        ),
      ),
    );
    return state.isAuth || state == PermissionState.limited;
  }

  Future<List<BackupJob>> discoverMedia(BackupRule rule) async {
    if (!await requestMediaPermission()) return const [];
    final types = <RequestType>[
      if (rule.photos) RequestType.image,
      if (rule.videos) RequestType.video,
    ];
    if (types.isEmpty) return const [];

    final paths = await PhotoManager.getAssetPathList(
      type: types.length == 1 ? types.first : RequestType.common,
      hasAll: false,
    );
    if (paths.isEmpty) return const [];
    final jobs = <BackupJob>[];
    final visited = <String>{};
    for (final path in paths.where(
      (path) => rule.albumNames.isEmpty || rule.albumNames.contains(path.name),
    )) {
      final assets = await path.getAssetListPaged(page: 0, size: 500);
      for (final asset in assets) {
        if (!visited.add(asset.id)) continue;
        final file = await asset.originFile;
        if (file == null) continue;
        final size = await file.length();
        jobs.add(
          BackupJob(
            id: 'backup:${asset.id}',
            localUri: file.path,
            fileName: (asset.title?.isNotEmpty ?? false)
                ? asset.title!
                : 'media-${asset.id}',
            fileSize: size,
            destinationAccountId: rule.destinationAccountId,
            status: BackupStatus.queued,
            attempt: 0,
            createdAt: asset.createDateTime,
            albumName: path.name,
          ),
        );
      }
    }
    return jobs;
  }

  Future<List<String>> albumNames({
    required bool photos,
    required bool videos,
  }) async {
    final types = <RequestType>[
      if (photos) RequestType.image,
      if (videos) RequestType.video,
    ];
    if (types.isEmpty) return const [];
    final paths = await PhotoManager.getAssetPathList(
      type: types.length == 1 ? types.first : RequestType.common,
      hasAll: false,
    );
    return paths.map((path) => path.name).toSet().toList()..sort();
  }

  Future<bool> networkAllowed(BackupRule rule) async {
    final result = await Connectivity().checkConnectivity();
    final hasNetwork =
        result.contains(ConnectivityResult.wifi) ||
        result.contains(ConnectivityResult.mobile) ||
        result.contains(ConnectivityResult.ethernet);
    if (!hasNetwork) return false;
    if (rule.wifiOnly) {
      return result.contains(ConnectivityResult.wifi);
    }
    return rule.mobileDataAllowed || result.contains(ConnectivityResult.wifi);
  }
}
