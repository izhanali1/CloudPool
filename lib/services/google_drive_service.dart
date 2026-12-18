import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/gmail/v1.dart' as gmail;

import 'dart:async';
import 'dart:convert';

import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';

import 'dart:io';

import '../models/cloud_account.dart';
import '../models/cloud_file.dart';
import '../models/gmail_attachment.dart';
import '../config/app_config.dart';

class GoogleDriveService {
  final GoogleSignIn _signIn = GoogleSignIn.instance;
  static Future<void>? _initializeFuture;
  static Future<void> _accountSwitchQueue = Future<void>.value();
  static final Map<String, GoogleSignInAccount> _accountsByCloudPoolId = {};
  static const driveScopes = <String>[drive.DriveApi.driveScope];
  static const gmailScopes = <String>[gmail.GmailApi.gmailReadonlyScope];

  Future<GoogleSignInAccount> _authenticate(List<String> scopes) async {
    try {
      return await _signIn.authenticate(scopeHint: scopes);
    } on GoogleSignInException catch (error, stackTrace) {
      debugPrint(
        '[CloudPool.GoogleSignIn] code=${error.code.name}; '
        'description=${error.description ?? '(no description)'}\n$stackTrace',
      );
      rethrow;
    }
  }

  Future<void> initialize() async {
    _initializeFuture ??= _signIn.initialize(
      serverClientId: AppConfig.googleServerClientId.isEmpty
          ? null
          : AppConfig.googleServerClientId,
    );
    await _initializeFuture;
  }

  CloudProvider get provider => CloudProvider.googleDrive;

  Future<T> _withAccountSwitch<T>(Future<T> Function() action) async {
    final previous = _accountSwitchQueue;
    final release = Completer<void>();
    _accountSwitchQueue = release.future;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }

  Future<GoogleSignInAccount> _accountFor(CloudAccount account) async {
    final cached = _accountsByCloudPoolId[account.id];
    if (cached != null) return cached;
    return _withAccountSwitch(() async {
      final queuedCache = _accountsByCloudPoolId[account.id];
      if (queuedCache != null) return queuedCache;

      await initialize();
      // google_sign_in recommends signing out before authenticating a
      // different account. This clears the current credential selection but
      // does not revoke the Drive authorization already granted to the user.
      await _signIn.signOut();
      final selected = await _authenticate(driveScopes);
      final expectedId = account.id.startsWith('google:')
          ? account.id.substring('google:'.length)
          : account.id;
      if (selected.id != expectedId ||
          selected.email.toLowerCase() != account.email.toLowerCase()) {
        throw StateError(
          'Selected ${selected.email}, but this action needs ${account.email}. Select the matching Google account and retry.',
        );
      }
      _accountsByCloudPoolId[account.id] = selected;
      return selected;
    });
  }

  Future<GoogleSignInClientAuthorization> _authorize(
    GoogleSignInAccount account,
    List<String> scopes,
  ) async {
    try {
      return await account.authorizationClient.authorizationForScopes(scopes) ??
          await account.authorizationClient.authorizeScopes(scopes);
    } on GoogleSignInException catch (error, stackTrace) {
      debugPrint(
        '[CloudPool.GoogleSignIn] authorization code=${error.code.name}; '
        'description=${error.description ?? '(no description)'}\n$stackTrace',
      );
      rethrow;
    }
  }

  Future<_DriveSession?> _session({
    CloudAccount? account,
    List<String>? requestedScopes,
  }) async {
    final scopes = requestedScopes ?? driveScopes;
    await initialize();
    final GoogleSignInAccount signedInAccount;
    if (account != null) {
      signedInAccount = await _accountFor(account);
    } else {
      signedInAccount = await _withAccountSwitch(() async {
        await _signIn.signOut();
        return _authenticate(scopes);
      });
    }
    final authorization = await _authorize(signedInAccount, scopes);
    final client = authorization.authClient(scopes: scopes);
    return _DriveSession(drive.DriveApi(client), client);
  }

  Future<CloudAccount?> connect() async {
    await initialize();
    final account = await _withAccountSwitch(() async {
      await _signIn.signOut();
      return _authenticate(driveScopes);
    });
    final cloudAccount = CloudAccount(
      id: 'google:${account.id}',
      provider: CloudProvider.googleDrive,
      email: account.email,
      displayName: account.displayName ?? account.email,
      usedBytes: 0,
      totalBytes: 0,
      connected: true,
    );
    final authorization = await _authorize(account, driveScopes);
    _accountsByCloudPoolId[cloudAccount.id] = account;

    final client = authorization.authClient(scopes: driveScopes);
    try {
      final api = drive.DriveApi(client);
      final about = await api.about.get($fields: 'storageQuota,user');
      final quota = about.storageQuota;
      final used = int.tryParse(quota?.usage ?? '') ?? 0;
      final limit = int.tryParse(quota?.limit ?? '') ?? 0;
      return CloudAccount(
        id: cloudAccount.id,
        provider: CloudProvider.googleDrive,
        email: cloudAccount.email,
        displayName: cloudAccount.displayName,
        usedBytes: used,
        totalBytes: limit,
        connected: true,
      );
    } finally {
      client.close();
    }
  }

  Future<void> disconnect(String accountId) async {
    final removed = _accountsByCloudPoolId.remove(accountId);
    if (removed != null) {
      await initialize();
      await _signIn.signOut();
    }
  }

  /// Clears the active native Google Credential Manager session on CloudPool
  /// logout. Supabase logout alone does not clear this provider session.
  Future<void> signOut() async {
    await _withAccountSwitch(() async {
      try {
        await initialize();
        await _signIn.signOut();
      } finally {
        _accountsByCloudPoolId.clear();
      }
    });
  }

  Future<CloudAccount?> refreshAccount(CloudAccount account) async {
    final session = await _session(account: account);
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
    final session = await _session(account: account);
    if (session == null) return const [];
    try {
      final parent = parentId ?? 'root';
      final files = <drive.File>[];
      String? pageToken;
      do {
        final result = await session.api.files.list(
          q: "'$parent' in parents and trashed=false",
          orderBy: 'folder,name',
          pageSize: 1000,
          pageToken: pageToken,
          $fields:
              'nextPageToken,files(id,name,mimeType,size,modifiedTime,parents)',
        );
        files.addAll(result.files ?? const <drive.File>[]);
        pageToken = result.nextPageToken;
      } while (pageToken != null);
      return files.map((file) {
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

  Future<List<CloudFileItem>> searchFiles(
    CloudAccount account,
    String query,
  ) async {
    final session = await _session(account: account);
    if (session == null) return const [];
    try {
      final escaped = query.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
      final files = <drive.File>[];
      String? pageToken;
      do {
        final result = await session.api.files.list(
          q: "name contains '$escaped' and trashed=false",
          orderBy: 'folder,name',
          pageSize: 1000,
          pageToken: pageToken,
          $fields:
              'nextPageToken,files(id,name,mimeType,size,modifiedTime,parents)',
        );
        files.addAll(result.files ?? const <drive.File>[]);
        pageToken = result.nextPageToken;
      } while (pageToken != null);
      return files.map((file) {
        final parent = file.parents?.firstOrNull;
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
          parentId: parent,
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
    final session = await _session(account: account);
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
    final session = await _session(account: account);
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
    final session = await _session(account: account);
    if (session == null) return;
    try {
      await session.api.files.update(drive.File(name: newName), itemId);
    } finally {
      session.close();
    }
  }

  Future<String?> downloadUrl(CloudAccount account, String itemId) async {
    final session = await _session(account: account);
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
    final session = await _session(account: account);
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
    final session = await _session(account: account);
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
    final session = await _session(requestedScopes: gmailScopes);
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

  Future<List<GmailAttachment>> listGmailAttachments({int limit = 100}) async {
    final session = await _session(requestedScopes: gmailScopes);
    if (session == null) return const [];
    try {
      final api = gmail.GmailApi(session.client);
      final listed = await api.users.messages.list(
        'me',
        q: 'has:attachment',
        maxResults: limit,
      );
      final attachments = <GmailAttachment>[];
      for (final message in listed.messages ?? const <gmail.Message>[]) {
        final messageId = message.id;
        if (messageId == null) continue;
        final detail = await api.users.messages.get(
          'me',
          messageId,
          format: 'full',
        );
        final headers = <String, String>{
          for (final header
              in detail.payload?.headers ?? const <gmail.MessagePartHeader>[])
            if (header.name != null)
              header.name!.toLowerCase(): header.value ?? '',
        };
        final received = DateTime.fromMillisecondsSinceEpoch(
          int.tryParse(detail.internalDate ?? '') ?? 0,
        );
        void collect(List<gmail.MessagePart>? parts) {
          for (final part in parts ?? const <gmail.MessagePart>[]) {
            final attachmentId = part.body?.attachmentId;
            if (attachmentId != null && (part.filename?.isNotEmpty ?? false)) {
              attachments.add(
                GmailAttachment(
                  id: '$messageId:$attachmentId',
                  messageId: messageId,
                  attachmentId: attachmentId,
                  fileName: part.filename!,
                  mimeType: part.mimeType ?? 'application/octet-stream',
                  size: part.body?.size ?? 0,
                  receivedAt: received,
                  subject: headers['subject'],
                  sender: headers['from'],
                ),
              );
            }
            collect(part.parts);
          }
        }

        collect(detail.payload?.parts);
      }
      return attachments;
    } finally {
      session.close();
    }
  }

  Future<List<int>?> downloadGmailAttachment(GmailAttachment attachment) async {
    final session = await _session(requestedScopes: gmailScopes);
    if (session == null) return null;
    try {
      final api = gmail.GmailApi(session.client);
      final body = await api.users.messages.attachments.get(
        'me',
        attachment.messageId,
        attachment.attachmentId,
      );
      final data = body.data;
      if (data == null) return null;
      return base64Url.decode(base64Url.normalize(data));
    } finally {
      session.close();
    }
  }

  Future<bool> deleteGmailMessage(String messageId) async {
    await initialize();
    const modifyScopes = <String>[gmail.GmailApi.gmailModifyScope];
    final account = await _withAccountSwitch(() async {
      await _signIn.signOut();
      return _authenticate(modifyScopes);
    });
    final authorization = await account.authorizationClient
        .authorizationForScopes(modifyScopes);
    final granted =
        authorization ??
        await account.authorizationClient.authorizeScopes(modifyScopes);
    final client = granted.authClient(scopes: modifyScopes);
    try {
      await gmail.GmailApi(client).users.messages.delete('me', messageId);
      return true;
    } finally {
      client.close();
    }
  }
}

class _DriveSession {
  _DriveSession(this.api, this.client);

  final drive.DriveApi api;
  final dynamic client;

  void close() => client.close();
}
