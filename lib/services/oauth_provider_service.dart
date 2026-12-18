import 'dart:convert';
import 'dart:io';

import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/cloud_account.dart';
import '../models/cloud_file.dart';
import 'provider_contract.dart';
import 'identity_service.dart';

class OAuthProviderService implements CloudProviderService {
  OAuthProviderService({required this.provider});

  @override
  final CloudProvider provider;

  final FlutterAppAuth _appAuth = const FlutterAppAuth();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  String get _pendingAccessKey =>
      'cloudpool_${provider.name}_pending_access_token';
  String get _pendingRefreshKey =>
      'cloudpool_${provider.name}_pending_refresh_token';
  String _accessKey(String accountId) =>
      'cloudpool_${provider.name}_${Uri.encodeComponent(accountId)}_access_token';
  String _refreshKey(String accountId) =>
      'cloudpool_${provider.name}_${Uri.encodeComponent(accountId)}_refresh_token';
  String _expiryKey(String accountId) =>
      'cloudpool_${provider.name}_${Uri.encodeComponent(accountId)}_expires_at';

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
        promptValues: provider == CloudProvider.oneDrive
            ? const ['select_account', 'consent']
            : const ['consent'],
        additionalParameters: provider == CloudProvider.dropbox
            ? const {'token_access_type': 'offline'}
            : null,
      ),
    );
    if (result.accessToken == null) return false;
    await _storage.write(key: _pendingAccessKey, value: result.accessToken);
    if (result.refreshToken != null) {
      await _storage.write(key: _pendingRefreshKey, value: result.refreshToken);
    }
    if (result.accessTokenExpirationDateTime != null) {
      await _storage.write(
        key: 'cloudpool_${provider.name}_pending_expires_at',
        value: result.accessTokenExpirationDateTime!.toIso8601String(),
      );
    }
    return true;
  }

  Future<String?> _accessToken(String accountId) async {
    var token =
        await _storage.read(key: _accessKey(accountId)) ??
        await _storage.read(key: _pendingAccessKey);
    final expiry = await _storage.read(key: _expiryKey(accountId));
    if (token == null || expiry == null) return token;
    final expiration = DateTime.tryParse(expiry);
    if (expiration == null ||
        expiration.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
      return token;
    }
    final refreshToken =
        await _storage.read(key: _refreshKey(accountId)) ??
        await _storage.read(key: _pendingRefreshKey);
    final clientId = provider == CloudProvider.oneDrive
        ? _clientId
        : _dropboxClientId;
    if (refreshToken == null || clientId.isEmpty) return token;
    try {
      final refreshed = await _appAuth.token(
        TokenRequest(
          clientId,
          _redirectUrl,
          serviceConfiguration: _configuration,
          scopes: _scopes,
          refreshToken: refreshToken,
        ),
      );
      if (refreshed.accessToken != null) {
        final refreshedToken = refreshed.accessToken!;
        token = refreshedToken;
        await _storage.write(key: _accessKey(accountId), value: refreshedToken);
        if (refreshed.refreshToken != null) {
          await _storage.write(
            key: _refreshKey(accountId),
            value: refreshed.refreshToken,
          );
        }
        if (refreshed.accessTokenExpirationDateTime != null) {
          await _storage.write(
            key: _expiryKey(accountId),
            value: refreshed.accessTokenExpirationDateTime!.toIso8601String(),
          );
        }
        await _storeServerCredential(
          accountId,
          refreshedToken,
          refreshed.refreshToken ?? refreshToken,
          refreshed.accessTokenExpirationDateTime,
        );
      }
    } catch (_) {}
    return token;
  }

  Future<Map<String, String>> _headers(String accountId) async {
    final token = await _accessToken(accountId);
    return {'Authorization': 'Bearer $token', 'Accept': 'application/json'};
  }

  Future<DateTime?> tokenExpiresAt(String accountId) async {
    final value = await _storage.read(key: _expiryKey(accountId));
    return value == null ? null : DateTime.tryParse(value);
  }

  Future<void> _adoptPendingSession(String accountId) async {
    final access = await _storage.read(key: _pendingAccessKey);
    final refresh = await _storage.read(key: _pendingRefreshKey);
    final expiry = await _storage.read(
      key: 'cloudpool_${provider.name}_pending_expires_at',
    );
    if (access != null) {
      await _storage.write(key: _accessKey(accountId), value: access);
    }
    if (refresh != null) {
      await _storage.write(key: _refreshKey(accountId), value: refresh);
    }
    if (expiry != null) {
      await _storage.write(key: _expiryKey(accountId), value: expiry);
    }
    await _storage.delete(key: _pendingAccessKey);
    await _storage.delete(key: _pendingRefreshKey);
    await _storage.delete(key: 'cloudpool_${provider.name}_pending_expires_at');
    if (access != null) {
      await _storeServerCredential(
        accountId,
        access,
        refresh,
        expiry == null ? null : DateTime.tryParse(expiry),
      );
    }
  }

  Future<void> _storeServerCredential(
    String accountId,
    String accessToken,
    String? refreshToken,
    DateTime? expiresAt,
  ) async {
    try {
      await IdentityService().storeProviderCredential(
        provider: provider.name,
        accountId: accountId,
        accessToken: accessToken,
        refreshToken: refreshToken,
        expiresAt: expiresAt,
      );
    } catch (_) {
      // Local secure storage remains the operational token source.
    }
  }

  @override
  Future<void> disconnect(String accountId) async {
    await _storage.delete(key: _accessKey(accountId));
    await _storage.delete(key: _refreshKey(accountId));
    await _storage.delete(key: _expiryKey(accountId));
    try {
      await IdentityService().deleteProviderCredential(
        provider: provider.name,
        accountId: accountId,
      );
    } catch (_) {}
  }

  @override
  Future<CloudAccount?> refreshAccount(CloudAccount account) async {
    final token = await _accessToken(account.id);
    if (token == null) return null;
    if (provider == CloudProvider.oneDrive) {
      final response = await http.get(
        Uri.parse('https://graph.microsoft.com/v1.0/me'),
        headers: await _headers(account.id),
      );
      final drive = await http.get(
        Uri.parse('https://graph.microsoft.com/v1.0/me/drive'),
        headers: await _headers(account.id),
      );
      if (response.statusCode >= 400 || drive.statusCode >= 400) return null;
      final profile = jsonDecode(response.body) as Map<String, dynamic>;
      final quota = jsonDecode(drive.body)['quota'] as Map<String, dynamic>;
      final refreshed = CloudAccount(
        id: 'onedrive:${profile['id']}',
        provider: provider,
        email: profile['mail'] ?? profile['userPrincipalName'] ?? '',
        displayName: profile['displayName'] ?? 'Microsoft OneDrive',
        usedBytes: (quota['used'] as num?)?.toInt() ?? 0,
        totalBytes: (quota['total'] as num?)?.toInt() ?? 0,
        connected: true,
      );
      await _adoptPendingSession(refreshed.id);
      return refreshed;
    }

    final response = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/users/get_current_account'),
      headers: await _headers(account.id),
    );
    final usage = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/users/get_space_usage'),
      headers: await _headers(account.id),
    );
    if (response.statusCode >= 400 || usage.statusCode >= 400) return null;
    final profile = jsonDecode(response.body) as Map<String, dynamic>;
    final quota = jsonDecode(usage.body) as Map<String, dynamic>;
    final allocated = quota['allocation'] as Map<String, dynamic>?;
    final refreshed = CloudAccount(
      id: 'dropbox:${profile['account_id']}',
      provider: provider,
      email: profile['email'] ?? '',
      displayName: profile['name']?['display_name'] ?? 'Dropbox',
      usedBytes: (quota['used'] as num?)?.toInt() ?? 0,
      totalBytes: (allocated?['allocated'] as num?)?.toInt() ?? 0,
      connected: true,
    );
    await _adoptPendingSession(refreshed.id);
    return refreshed;
  }

  @override
  Future<List<CloudFileItem>> listFiles(
    CloudAccount account,
    String? parentId,
  ) async {
    if (provider == CloudProvider.oneDrive) {
      String? nextLink = parentId == null
          ? 'https://graph.microsoft.com/v1.0/me/drive/root/children'
          : 'https://graph.microsoft.com/v1.0/me/drive/items/$parentId/children';
      final values = <Map<String, dynamic>>[];
      while (nextLink != null) {
        final response = await http.get(
          Uri.parse(nextLink),
          headers: await _headers(account.id),
        );
        if (response.statusCode >= 400) {
          throw StateError('OneDrive list failed (${response.statusCode}).');
        }
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        values.addAll((body['value'] as List).cast<Map<String, dynamic>>());
        nextLink = body['@odata.nextLink'] as String?;
      }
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

    final entries = <Map<String, dynamic>>[];
    final headers = {
      ...await _headers(account.id),
      'Content-Type': 'application/json',
    };
    var response = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/list_folder'),
      headers: headers,
      body: jsonEncode({'path': parentId ?? '', 'limit': 200}),
    );
    if (response.statusCode >= 400) {
      throw StateError('Dropbox list failed (${response.statusCode}).');
    }
    var result = jsonDecode(response.body) as Map<String, dynamic>;
    entries.addAll((result['entries'] as List).cast<Map<String, dynamic>>());
    while (result['has_more'] == true) {
      response = await http.post(
        Uri.parse('https://api.dropboxapi.com/2/files/list_folder/continue'),
        headers: headers,
        body: jsonEncode({'cursor': result['cursor']}),
      );
      if (response.statusCode >= 400) {
        throw StateError(
          'Dropbox list continuation failed (${response.statusCode}).',
        );
      }
      result = jsonDecode(response.body) as Map<String, dynamic>;
      entries.addAll((result['entries'] as List).cast<Map<String, dynamic>>());
    }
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
  Future<List<CloudFileItem>> searchFiles(
    CloudAccount account,
    String query,
  ) async {
    if (query.trim().isEmpty) return const [];
    if (provider == CloudProvider.oneDrive) {
      final escaped = query.replaceAll("'", "''");
      var nextLink = Uri.https(
        'graph.microsoft.com',
        "/v1.0/me/drive/root/search(q='$escaped')",
        {
          r'$select':
              'id,name,size,file,folder,lastModifiedDateTime,parentReference',
          r'$top': '200',
        },
      ).toString();
      final values = <Map<String, dynamic>>[];
      while (nextLink.isNotEmpty) {
        final response = await http.get(
          Uri.parse(nextLink),
          headers: await _headers(account.id),
        );
        if (response.statusCode >= 400) {
          throw StateError('OneDrive search failed (${response.statusCode}).');
        }
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        values.addAll((body['value'] as List).cast<Map<String, dynamic>>());
        nextLink = body['@odata.nextLink'] as String? ?? '';
      }
      return values.map((file) {
        final parentPath = file['parentReference']?['path'] as String?;
        return CloudFileItem(
          id: file['id'] as String,
          name: file['name'] as String,
          accountId: account.id,
          accountEmail: account.email,
          provider: 'Microsoft OneDrive',
          kind: file['folder'] != null
              ? CloudFileKind.folder
              : CloudFileKind.file,
          size: (file['size'] as num?)?.toInt() ?? 0,
          modified: DateTime.tryParse(file['lastModifiedDateTime'] ?? '') ??
              DateTime.fromMillisecondsSinceEpoch(0),
          mimeType: file['file']?['mimeType'] as String?,
          parentId: parentPath,
        );
      }).toList();
    }

    final headers = {
      ...await _headers(account.id),
      'Content-Type': 'application/json',
    };
    var response = await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/search_v2'),
      headers: headers,
      body: jsonEncode({
        'query': query,
        'options': {'max_results': 100, 'filename_only': true},
      }),
    );
    if (response.statusCode >= 400) {
      throw StateError('Dropbox search failed (${response.statusCode}).');
    }
    var result = jsonDecode(response.body) as Map<String, dynamic>;
    final entries = <Map<String, dynamic>>[
      ...((result['matches'] as List).map(
        (match) => (match as Map<String, dynamic>)['metadata']
            as Map<String, dynamic>,
      )),
    ];
    while (result['has_more'] == true) {
      response = await http.post(
        Uri.parse('https://api.dropboxapi.com/2/files/search/continue_v2'),
        headers: headers,
        body: jsonEncode({'cursor': result['cursor']}),
      );
      if (response.statusCode >= 400) {
        throw StateError(
          'Dropbox search continuation failed (${response.statusCode}).',
        );
      }
      result = jsonDecode(response.body) as Map<String, dynamic>;
      entries.addAll(
        (result['matches'] as List).map(
          (match) => (match as Map<String, dynamic>)['metadata']
              as Map<String, dynamic>,
        ),
      );
    }
    return entries.map((file) {
      final path = file['path_lower'] as String? ?? '';
      final slash = path.lastIndexOf('/');
      return CloudFileItem(
        id: path,
        name: file['name'] as String,
        accountId: account.id,
        accountEmail: account.email,
        provider: 'Dropbox',
        kind: file['.tag'] == 'folder'
            ? CloudFileKind.folder
            : CloudFileKind.file,
        size: (file['size'] as num?)?.toInt() ?? 0,
        modified: DateTime.tryParse(file['client_modified'] ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        parentId: slash > 0 ? path.substring(0, slash) : null,
      );
    }).toList();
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
        headers: {
          ...await _headers(account.id),
          'Content-Type': 'application/json',
        },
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
      headers: {
        ...await _headers(account.id),
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'path': path}),
    );
    return response.statusCode < 400
        ? jsonDecode(response.body)['metadata']['path_lower'] as String?
        : null;
  }

  @override
  Future<void> deleteItem(CloudAccount account, String itemId) async {
    if (provider == CloudProvider.oneDrive) {
      await http.delete(
        Uri.parse('https://graph.microsoft.com/v1.0/me/drive/items/$itemId'),
        headers: await _headers(account.id),
      );
      return;
    }
    await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/delete_v2'),
      headers: {
        ...await _headers(account.id),
        'Content-Type': 'application/json',
      },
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
        headers: {
          ...await _headers(account.id),
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'name': newName}),
      );
      return;
    }
    await http.post(
      Uri.parse('https://api.dropboxapi.com/2/files/move_v2'),
      headers: {
        ...await _headers(account.id),
        'Content-Type': 'application/json',
      },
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
            headers: await _headers(account.id),
          )
        : await http.post(
            Uri.parse('https://content.dropboxapi.com/2/files/download'),
            headers: {
              ...await _headers(account.id),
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
          ...await _headers(account.id),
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
        ...await _headers(account.id),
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
