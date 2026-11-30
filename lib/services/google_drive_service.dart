import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:path_provider/path_provider.dart';

import 'dart:io';

import '../models/cloud_account.dart';
import '../models/cloud_file.dart';

class GoogleDriveService {
  final GoogleSignIn _signIn = GoogleSignIn.instance;
  static const scopes = <String>[
    drive.DriveApi.driveScope,
    gmail.GmailApi.gmailReadonlyScope,
  ];

  Future<void> initialize() async {
    await _signIn.initialize();
  }

  CloudProvider get provider => CloudProvider.googleDrive;

  Future<_DriveSession?> _session() async {
    await initialize();
    final account = await _signIn.authenticate(scopeHint: scopes);
    final authorization = await account.authorizationClient
        .authorizationForScopes(scopes);
    if (authorization == null) return null;
    final client = authorization.authClient(scopes: scopes);
    return _DriveSession(drive.DriveApi(client), client);
  }

  Future<CloudAccount?> connect() async {
    final account = await _signIn.authenticate(scopeHint: scopes);
    final authorization = await account.authorizationClient
        .authorizationForScopes(scopes);
    if (authorization == null) return null;

    final client = authorization.authClient(scopes: scopes);
    try {
      final api = drive.DriveApi(client);
      final about = await api.about.get($fields: 'storageQuota,user');
      final quota = about.storageQuota;
      final used = int.tryParse(quota?.usage ?? '') ?? 0;
      final limit = int.tryParse(quota?.limit ?? '') ?? 0;
      return CloudAccount(
        id: 'google:${account.id}',
        provider: CloudProvider.googleDrive,
        email: account.email,
        displayName: account.displayName ?? account.email,
        usedBytes: used,
        totalBytes: limit,
        connected: true,
      );
    } finally {
      client.close();
    }
  }

  Future<void> disconnect() async {
    await _signIn.disconnect();
  }

  Future<CloudAccount?> refreshAccount(CloudAccount account) async {
    final session = await _session();
    if (session == null) return null;
    try {
      final about = await session.api.about.get($fields: 'storageQuota,user');
      final quota = about.storageQuota;
      return CloudAccount(
        id: account.id,
        provider: CloudProvider.googleDrive,
        email: about.user?.emailAddress ?? account.email,
        displayName: about.user?.displayName ?? account.displayName,
        usedBytes: int.tryParse(quota?.usage ?? '') ?? 0,
        totalBytes: int.tryParse(quota?.limit ?? '') ?? 0,
        connected: true,
      );
    } finally {
      session.close();
    }
  }

  Future<List<CloudFileItem>> listFiles(
    CloudAccount account,
    String? parentId,
  ) async {
    final session = await _session();
    if (session == null) return const [];
    try {
      final parent = parentId ?? 'root';
      final result = await session.api.files.list(
        q: "'$parent' in parents and trashed=false",
        orderBy: 'folder,name',
        pageSize: 200,
        $fields: 'files(id,name,mimeType,size,modifiedTime,parents)',
      );
      return (result.files ?? []).map((file) {
        final isFolder = file.mimeType == 'application/vnd.google-apps.folder';
        return CloudFileItem(
          id: file.id!,
          name: file.name ?? 'Untitled',
          accountId: account.id,
          accountEmail: account.email,
          provider: 'Google Drive',
          kind: isFolder ? CloudFileKind.folder : CloudFileKind.file,
          size: int.tryParse(file.size ?? '') ?? 0,
          modified: file.modifiedTime ?? DateTime.fromMillisecondsSinceEpoch(0),
          mimeType: file.mimeType,
          parentId: file.parents?.isNotEmpty == true
              ? file.parents!.first
              : parent,
        );
      }).toList();
    } finally {
      session.close();
    }
  }

  Future<String?> createFolder(
    CloudAccount account,
    String name,
    String? parentId,
  ) async {
    final session = await _session();
    if (session == null) return null;
    try {
      final file = await session.api.files.create(
        drive.File(
          name: name,
          mimeType: 'application/vnd.google-apps.folder',
          parents: parentId == null ? null : [parentId],
        ),
        $fields: 'id',
      );
      return file.id;
    } finally {
      session.close();
    }
  }

  Future<void> deleteItem(CloudAccount account, String itemId) async {
    final session = await _session();
    if (session == null) return;
    try {
      await session.api.files.delete(itemId);
    } finally {
      session.close();
    }
  }

  Future<void> renameItem(
    CloudAccount account,
    String itemId,
    String newName,
  ) async {
    final session = await _session();
    if (session == null) return;
    try {
      await session.api.files.update(drive.File(name: newName), itemId);
    } finally {
      session.close();
    }
  }

  Future<String?> downloadUrl(CloudAccount account, String itemId) async {
    final session = await _session();
    if (session == null) return null;
    try {
      final result = await session.api.files.get(
        itemId,
        downloadOptions: drive.DownloadOptions.fullMedia,
        $fields: 'name',
      );
      if (result is! drive.Media) return null;
      final directory = await getApplicationDocumentsDirectory();
      final metadata = await session.api.files.get(itemId, $fields: 'name');
      final name = metadata is drive.File ? metadata.name ?? itemId : itemId;
      final output = File('${directory.path}${Platform.pathSeparator}$name');
      final sink = output.openWrite();
      await for (final chunk in result.stream) {
        sink.add(chunk);
      }
      await sink.close();
      return output.path;
    } finally {
      session.close();
    }
  }

  Future<int?> fileSize(CloudAccount account, String itemId) async {
    final session = await _session();
    if (session == null) return null;
    try {
      final file = await session.api.files.get(itemId, $fields: 'size');
      if (file is! drive.File) return null;
      return int.tryParse(file.size ?? '');
    } finally {
      session.close();
    }
  }

  Future<String?> uploadFile(
    CloudAccount account,
    String localPath,
    String? parentId,
  ) async {
    final session = await _session();
    if (session == null) return null;
    try {
      final localFile = File(localPath);
      final bytes = await localFile.readAsBytes();
      final name = localFile.uri.pathSegments.last;
      final media = drive.Media(
        Stream<List<int>>.value(bytes),
        bytes.length,
        contentType: 'application/octet-stream',
      );
      final uploaded = await session.api.files.create(
        drive.File(name: name, parents: parentId == null ? null : [parentId]),
        uploadMedia: media,
        $fields: 'id',
      );
      return uploaded.id;
    } finally {
      session.close();
    }
  }

  Future<(int messageCount, int estimatedBytes)> gmailStorageSummary() async {
    final session = await _session();
    if (session == null) return (0, 0);
    try {
      final api = gmail.GmailApi(session.client);
      final result = await api.users.messages.list('me', maxResults: 500);
      final messages = result.messages ?? const [];
      var estimatedBytes = 0;
      for (final message in messages) {
        if (message.id == null) continue;
        final detail = await api.users.messages.get(
          'me',
          message.id!,
          format: 'metadata',
          metadataHeaders: const ['Subject'],
        );
        estimatedBytes += detail.sizeEstimate?.toInt() ?? 0;
      }
      return (messages.length, estimatedBytes);
    } finally {
      session.close();
    }
  }
}

class _DriveSession {
  _DriveSession(this.api, this.client);

  final drive.DriveApi api;
  final dynamic client;

  void close() => client.close();
}
