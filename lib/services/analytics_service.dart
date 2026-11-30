import '../models/cloud_account.dart';
import '../models/cloud_file.dart';

class DuplicateCandidate {
  const DuplicateCandidate({
    required this.files,
    required this.reasons,
  });

  final List<CloudFileItem> files;
  final List<String> reasons;
}

class AnalyticsService {
  Map<String, int> sizeByProvider(List<CloudAccount> accounts) {
    final result = <String, int>{};
    for (final account in accounts) {
      result.update(
        account.provider.name,
        (value) => value + account.usedBytes,
        ifAbsent: () => account.usedBytes,
      );
    }
    return result;
  }

  Map<String, int> sizeByMime(List<CloudFileItem> files) {
    final result = <String, int>{};
    for (final file in files) {
      final mime = file.mimeType ?? 'Unknown';
      result.update(mime, (value) => value + file.size,
          ifAbsent: () => file.size);
    }
    return result;
  }

  List<CloudFileItem> largestFiles(
    List<CloudFileItem> files, {
    int limit = 20,
  }) {
    final sorted = [...files]
      ..sort((a, b) => b.size.compareTo(a.size));
    return sorted.take(limit).toList();
  }

  List<DuplicateCandidate> findDuplicateCandidates(
    List<CloudFileItem> files,
  ) {
    final groups = <String, List<CloudFileItem>>{};
    for (final file in files) {
      final key = '${file.name}|${file.size}|${file.mimeType ?? ''}';
      groups.putIfAbsent(key, () => []).add(file);
    }
    final candidates = <DuplicateCandidate>[];
    for (final group in groups.values) {
      if (group.length < 2) continue;
      final reasons = <String>[
        'Same file name',
        'Same size',
        if (group.every((file) => file.mimeType != null))
          'Same MIME type',
      ];
      candidates.add(DuplicateCandidate(files: group, reasons: reasons));
    }
    return candidates;
  }
}
