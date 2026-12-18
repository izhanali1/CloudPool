import '../models/cloud_account.dart';
import '../models/cloud_file.dart';

abstract interface class CloudProviderService {
  CloudProvider get provider;
  Future<bool> connect();
  Future<void> disconnect(String accountId);
  Future<CloudAccount?> refreshAccount(CloudAccount account);
  Future<List<CloudFileItem>> listFiles(
    CloudAccount account,
    String? parentId,
  );
  Future<List<CloudFileItem>> searchFiles(CloudAccount account, String query);
  Future<String?> createFolder(
    CloudAccount account,
    String name,
    String? parentId,
  );
  Future<void> deleteItem(CloudAccount account, String itemId);
  Future<void> renameItem(
    CloudAccount account,
    String itemId,
    String newName,
  );
  Future<String?> downloadUrl(CloudAccount account, String itemId);
  Future<String?> uploadFile(
    CloudAccount account,
    String localPath,
    String? parentId,
  );
}
