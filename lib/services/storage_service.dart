import '../models/cloud_account.dart';

enum RoutingStrategy { maximumAvailable, balanced, manual }

class StorageService {
  int totalUsed(List<CloudAccount> accounts) =>
      accounts.fold(0, (sum, account) => sum + account.usedBytes);

  int totalCapacity(List<CloudAccount> accounts) =>
      accounts.fold(0, (sum, account) => sum + account.totalBytes);

  CloudAccount? selectDestination(
    List<CloudAccount> accounts,
    int fileSize,
    RoutingStrategy strategy,
  ) {
    final eligible = accounts
        .where(
          (account) => account.connected && account.availableBytes >= fileSize,
        )
        .toList();
    if (eligible.isEmpty) return null;

    switch (strategy) {
      case RoutingStrategy.maximumAvailable:
        eligible.sort((a, b) => b.availableBytes.compareTo(a.availableBytes));
        return eligible.first;
      case RoutingStrategy.balanced:
        eligible.sort((a, b) {
          final aUsed = a.totalBytes == 0 ? 1.0 : a.usedBytes / a.totalBytes;
          final bUsed = b.totalBytes == 0 ? 1.0 : b.usedBytes / b.totalBytes;
          return aUsed.compareTo(bUsed);
        });
        return eligible.first;
      case RoutingStrategy.manual:
        return null;
    }
  }
}
