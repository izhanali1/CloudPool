import '../models/cloud_account.dart';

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
