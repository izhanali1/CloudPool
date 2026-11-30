import 'dart:convert';
import 'dart:io';

import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/cloud_account.dart';
import '../models/cloud_file.dart';
import 'provider_contract.dart';

class OAuthProviderService implements CloudProviderService {
  OAuthProviderService({required this.provider});

  @override
  final CloudProvider provider;

  final FlutterAppAuth _appAuth = const FlutterAppAuth();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  String get _tokenKey => 'cloudpool_${provider.name}_access_token';
  String get _refreshKey => 'cloudpool_${provider.name}_refresh_token';

  String get _clientId => const String.fromEnvironment(
    'CLOUDPOOL_ONEDRIVE_CLIENT_ID',
    defaultValue: '',
  );

  String get _dropboxClientId => const String.fromEnvironment(
    'CLOUDPOOL_DROPBOX_CLIENT_ID',
    defaultValue: '',
  );

  AuthorizationServiceConfiguration get _configuration {
    if (provider == CloudProvider.oneDrive) {
      return const AuthorizationServiceConfiguration(
        authorizationEndpoint:
            'https://login.microsoftonline.com/common/oauth2/v2.0/authorize',
        tokenEndpoint:
            'https://login.microsoftonline.com/common/oauth2/v2.0/token',
      );
    }
    return const AuthorizationServiceConfiguration(
      authorizationEndpoint: 'https://www.dropbox.com/oauth2/authorize',
      tokenEndpoint: 'https://api.dropboxapi.com/oauth2/token',
    );
  }

  List<String> get _scopes => provider == CloudProvider.oneDrive
      ? const [
          'openid',
          'profile',
          'offline_access',
          'User.Read',
          'Files.ReadWrite',
        ]
      : const [
          'account_info.read',
          'files.metadata.read',
          'files.metadata.write',
          'files.content.read',
          'files.content.write',
        ];

  String get _redirectUrl => 'com.example.cloudpool:/oauthredirect';

  @override
  Future<bool> connect() async {
    final clientId = provider == CloudProvider.oneDrive
        ? _clientId
        : _dropboxClientId;
    if (clientId.isEmpty) return false;
    final result = await _appAuth.authorizeAndExchangeCode(
      AuthorizationTokenRequest(
        clientId,
        _redirectUrl,
        serviceConfiguration: _configuration,
        scopes: _scopes,
        promptValues: const ['consent'],
      ),
    );
    if (result.accessToken == null) return false;
    await _storage.write(key: _tokenKey, value: result.accessToken);
    if (result.refreshToken != null) {
      await _storage.write(key: _refreshKey, value: result.refreshToken);
    }
    return true;
  }

  Future<String?> get _accessToken async => await _storage.read(key: _tokenKey);

  Future<Map<String, String>> get _headers async {
    final token = await _accessToken;
    return {'Authorization': 'Bearer $token', 'Accept': 'application/json'};
  }

  @override
  Future<void> disconnect(String accountId) async {
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _refreshKey);
  }

  @override
  Future<CloudAccount?> refreshAccount(CloudAccount account) async {
    final token = await _accessToken;
    if (token == null) return null;
    if (provider == CloudProvider.oneDrive) {
      final response = await http.get(
        Uri.parse('https://graph.microsoft.com/v1.0/me'),
        headers: await _headers,
      );
      final drive = await http.get(
        Uri.parse('https://graph.microsoft.com/v1.0/me/drive'),
        headers: await _headers,
      );
      if (response.statusCode >= 400 || drive.statusCode >= 400) return null;
      final profile = jsonDecode(response.body) as Map<String, dynamic>;
      final quota = jsonDecode(drive.body)['quota'] as Map<String, dynamic>;
      return CloudAccount(
        id: 'onedrive:${profile['id']}',
        provider: provider,
        email: profile['mail'] ?? profile['userPrincipalName'] ?? '',
        displayName: profile['displayName'] ?? 'Microsoft OneDrive',
        usedBytes: (quota['used'] as num?)?.toInt() ?? 0,
        totalBytes: (quota['total'] as num?)?.toInt() ?? 0,
        connected: true,
      );
    }

    final response = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/users/get_current_account'),
      headers: await _headers,
    );
    final usage = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/users/get_space_usage'),
      headers: await _headers,
    );
    if (response.statusCode >= 400 || usage.statusCode >= 400) return null;
    final profile = jsonDecode(response.body) as Map<String, dynamic>;
    final quota = jsonDecode(usage.body) as Map<String, dynamic>;
    final allocated = quota['allocation'] as Map<String, dynamic>?;
    return CloudAccount(
      id: 'dropbox:${profile['account_id']}',
      provider: provider,
      email: profile['email'] ?? '',
      displayName: profile['name']?['display_name'] ?? 'Dropbox',
      usedBytes: (quota['used'] as num?)?.toInt() ?? 0,
      totalBytes: (allocated?['allocated'] as num?)?.toInt() ?? 0,
      connected: true,
    );
  }

  @override
  Future<List<CloudFileItem>> listFiles(
    CloudAccount account,
    String? parentId,
  ) async {
    if (provider == CloudProvider.oneDrive) {
      final path = parentId == null
          ? 'https://graph.microsoft.com/v1.0/me/drive/root/children'
          : 'https://graph.microsoft.com/v1.0/me/drive/items/$parentId/children';
      final response = await http.get(Uri.parse(path), headers: await _headers);
      if (response.statusCode >= 400) return const [];
      final values = (jsonDecode(response.body)['value'] as List)
          .cast<Map<String, dynamic>>();
      return values
          .map(
            (file) => CloudFileItem(
              id: file['id'] as String,
              name: file['name'] as String,
              accountId: account.id,
              accountEmail: account.email,
              provider: 'Microsoft OneDrive',
              kind: file['folder'] != null
                  ? CloudFileKind.folder
                  : CloudFileKind.file,
              size: (file['size'] as num?)?.toInt() ?? 0,
              modified:
                  DateTime.tryParse(file['lastModifiedDateTime'] ?? '') ??
                  DateTime.fromMillisecondsSinceEpoch(0),
              mimeType: file['file']?['mimeType'] as String?,
              parentId: parentId,
            ),
          )
          .toList();
    }

    final response = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/list_folder'),
      headers: {...await _headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'path': parentId ?? '', 'limit': 200}),
    );
    if (response.statusCode >= 400) return const [];
    final entries = (jsonDecode(response.body)['entries'] as List)
        .cast<Map<String, dynamic>>();
    return entries
        .map(
          (file) => CloudFileItem(
            id: file['path_lower'] as String,
            name: file['name'] as String,
            accountId: account.id,
            accountEmail: account.email,
            provider: 'Dropbox',
            kind: file['.tag'] == 'folder'
                ? CloudFileKind.folder
                : CloudFileKind.file,
            size: (file['size'] as num?)?.toInt() ?? 0,
            modified:
                DateTime.tryParse(file['client_modified'] ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0),
            parentId: parentId,
          ),
        )
        .toList();
  }

  @override
  Future<String?> createFolder(
    CloudAccount account,
    String name,
    String? parentId,
  ) async {
    if (provider == CloudProvider.oneDrive) {
      final path = parentId == null
          ? 'https://graph.microsoft.com/v1.0/me/drive/root/children'
          : 'https://graph.microsoft.com/v1.0/me/drive/items/$parentId/children';
      final response = await http.post(
        Uri.parse(path),
        headers: {...await _headers, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'name': name,
          'folder': <String, dynamic>{},
          '@microsoft.graph.conflictBehavior': 'rename',
        }),
      );
      return response.statusCode < 400
          ? jsonDecode(response.body)['id'] as String?
          : null;
    }
    final path = '${parentId ?? ''}/$name';
    final response = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/create_folder_v2'),
      headers: {...await _headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'path': path}),
    );
    return response.statusCode < 400
        ? jsonDecode(response.body)['metadata']['id'] as String?
        : null;
  }

  @override
  Future<void> deleteItem(CloudAccount account, String itemId) async {
    if (provider == CloudProvider.oneDrive) {
      await http.delete(
        Uri.parse('https://graph.microsoft.com/v1.0/me/drive/items/$itemId'),
        headers: await _headers,
      );
      return;
    }
    await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/delete_v2'),
      headers: {...await _headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'path': itemId}),
    );
  }

  @override
  Future<void> renameItem(
    CloudAccount account,
    String itemId,
    String newName,
  ) async {
    if (provider == CloudProvider.oneDrive) {
      await http.patch(
        Uri.parse('https://graph.microsoft.com/v1.0/me/drive/items/$itemId'),
        headers: {...await _headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'name': newName}),
      );
      return;
    }
    await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/move_v2'),
      headers: {...await _headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'from_path': itemId,
        'to_path':
            '${itemId.substring(0, itemId.lastIndexOf('/') + 1)}$newName',
      }),
    );
  }

  @override
  Future<String?> downloadUrl(CloudAccount account, String itemId) async {
    final response = provider == CloudProvider.oneDrive
        ? await http.get(
            Uri.parse(
              'https://graph.microsoft.com/v1.0/me/drive/items/$itemId/content',
            ),
            headers: await _headers,
          )
        : await http.post(
            Uri.parse('https://content.dropboxapi.com/2/files/download'),
            headers: {
              ...await _headers,
              'Dropbox-API-Arg': jsonEncode({'path': itemId}),
            },
          );
    if (response.statusCode >= 400) return null;
    final directory = await getApplicationDocumentsDirectory();
    final file = File(
      '${directory.path}${Platform.pathSeparator}${provider.name}-${itemId.split('/').last}',
    );
    await file.writeAsBytes(response.bodyBytes);
    return file.path;
  }

  @override
  Future<String?> uploadFile(
    CloudAccount account,
    String localPath,
    String? parentId,
  ) async {
    final bytes = await File(localPath).readAsBytes();
    final name = File(localPath).uri.pathSegments.last;
    if (provider == CloudProvider.oneDrive) {
      final path = parentId == null ? 'root' : 'items/$parentId';
      final response = await http.put(
        Uri.parse(
          'https://graph.microsoft.com/v1.0/me/drive/$path:/'
          '$name:/content',
        ),
        headers: {
          ...await _headers,
          'Content-Type': 'application/octet-stream',
        },
        body: bytes,
      );
      return response.statusCode < 400
          ? jsonDecode(response.body)['id'] as String?
          : null;
    }
    final path = '${parentId ?? ''}/$name';
    final response = await http.post(
      Uri.parse('https://content.dropboxapi.com/2/files/upload'),
      headers: {
        ...await _headers,
        'Content-Type': 'application/octet-stream',
        'Dropbox-API-Arg': jsonEncode({
          'path': path,
          'mode': 'add',
          'autorename': true,
        }),
      },
      body: bytes,
    );
    return response.statusCode < 400
        ? jsonDecode(response.body)['path_lower'] as String?
        : null;
  }
}
