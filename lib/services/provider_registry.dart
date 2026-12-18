import '../models/cloud_account.dart';
import '../models/cloud_file.dart';
import 'google_drive_service.dart';
import 'oauth_provider_service.dart';
import 'provider_contract.dart';

class ProviderCapability {
  const ProviderCapability({
    required this.provider,
    required this.displayName,
    required this.supported,
    required this.reason,
  });

  final CloudProvider provider;
  final String displayName;
  final bool supported;
  final String reason;
}

class ProviderRegistry {
  static CloudProviderService serviceFor(CloudProvider provider) =>
      provider == CloudProvider.googleDrive
      ? _GoogleDriveAdapter()
      : OAuthProviderService(provider: provider);

  static const providers = [
    ProviderCapability(
      provider: CloudProvider.googleDrive,
      displayName: 'Google Drive',
      supported: true,
      reason: 'OAuth and Drive API integration available.',
    ),
    ProviderCapability(
      provider: CloudProvider.oneDrive,
      displayName: 'Microsoft OneDrive',
      supported: true,
      reason: 'Microsoft OAuth integration available when its client ID is configured.',
    ),
    ProviderCapability(
      provider: CloudProvider.dropbox,
      displayName: 'Dropbox',
      supported: true,
      reason:
          'Dropbox OAuth integration available when its app key is configured.',
    ),
  ];
}

class _GoogleDriveAdapter implements CloudProviderService {
  final GoogleDriveService _service = GoogleDriveService();

  @override
  CloudProvider get provider => CloudProvider.googleDrive;
  @override
  Future<bool> connect() async => await _service.connect() != null;
  @override
  Future<void> disconnect(String accountId) => _service.disconnect(accountId);
  @override
  Future<CloudAccount?> refreshAccount(CloudAccount account) =>
      _service.refreshAccount(account);
  @override
  Future<List<CloudFileItem>> listFiles(
    CloudAccount account,
    String? parentId,
  ) => _service.listFiles(account, parentId);
  @override
  Future<List<CloudFileItem>> searchFiles(CloudAccount account, String query) =>
      _service.searchFiles(account, query);
  @override
  Future<String?> createFolder(
    CloudAccount account,
    String name,
    String? parentId,
  ) => _service.createFolder(account, name, parentId);
  @override
  Future<void> deleteItem(CloudAccount account, String itemId) =>
      _service.deleteItem(account, itemId);
  @override
  Future<void> renameItem(
    CloudAccount account,
    String itemId,
    String newName,
  ) => _service.renameItem(account, itemId, newName);
  @override
  Future<String?> downloadUrl(CloudAccount account, String itemId) =>
      _service.downloadUrl(account, itemId);
  @override
  Future<String?> uploadFile(
    CloudAccount account,
    String localPath,
    String? parentId,
  ) => _service.uploadFile(account, localPath, parentId);
}
