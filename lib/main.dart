import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:workmanager/workmanager.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models/audit_event.dart';
import 'models/cloud_account.dart';
import 'models/backup_models.dart';
import 'models/cloud_file.dart';
import 'models/migration_models.dart' as migrations;
import 'models/gmail_attachment.dart';
import 'services/database_service.dart';
import 'services/google_drive_service.dart';
import 'services/storage_service.dart';
import 'services/identity_service.dart';
import 'services/backup_service.dart';
import 'services/provider_registry.dart';
import 'services/provider_contract.dart';
import 'services/oauth_provider_service.dart';

const cloudPoolBackupTask = 'cloudpool.backup';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    if (taskName == cloudPoolBackupTask) {
      final destinationId = inputData?['destinationAccountId'] as String?;
      if (destinationId == null) return false;
      final database = DatabaseService();
      final accounts = await database.accounts();
      final destinationMatches = accounts.where(
        (account) => account.id == destinationId,
      );
      if (destinationMatches.isEmpty) return false;
      final destination = destinationMatches.first;
      final destinationService = ProviderRegistry.serviceFor(
        destination.provider,
      );

      final rule = BackupRule(
        destinationAccountId: destinationId,
        photos: inputData?['photos'] as bool? ?? true,
        videos: inputData?['videos'] as bool? ?? true,
        wifiOnly: inputData?['wifiOnly'] as bool? ?? true,
        chargingOnly: inputData?['chargingOnly'] as bool? ?? false,
        mobileDataAllowed: inputData?['mobileDataAllowed'] as bool? ?? false,
        scheduleMinutes: inputData?['scheduleMinutes'] as int? ?? 60,
        organizeByDate: inputData?['organizeByDate'] as bool? ?? false,
        organizeByAlbum: inputData?['organizeByAlbum'] as bool? ?? false,
        albumNames: (inputData?['albumNames'] as String? ?? '')
            .split('|')
            .where((name) => name.isNotEmpty)
            .toList(),
      );
      if (!await BackupService().networkAllowed(rule)) return true;

      final jobs = await BackupService().discoverMedia(rule);
      final completedJobs = (await database.backupJobs())
          .where((job) => job.status == BackupStatus.completed)
          .map((job) => job.id)
          .toSet();
      for (final job in jobs) {
        if (completedJobs.contains(job.id)) continue;
        final parentId = await _backupFolderForJob(
          destinationService,
          destination,
          job,
          rule,
        );
        final uploadedId = await destinationService.uploadFile(
          destination,
          job.localUri,
          parentId,
        );
        await database.saveBackupJob(
          BackupJob(
            id: job.id,
            localUri: job.localUri,
            fileName: job.fileName,
            fileSize: job.fileSize,
            destinationAccountId: destinationId,
            status: uploadedId == null
                ? BackupStatus.failed
                : BackupStatus.completed,
            attempt: 1,
            createdAt: job.createdAt,
            error: uploadedId == null ? 'Cloud upload failed' : null,
            albumName: job.albumName,
          ),
        );
      }
      return true;
    }
    return false;
  });
}

Future<String?> _backupFolderForJob(
  CloudProviderService service,
  CloudAccount destination,
  BackupJob job,
  BackupRule rule,
) async {
  final folders = <String>[];
  if (rule.organizeByAlbum && (job.albumName?.isNotEmpty ?? false)) {
    folders.add(job.albumName!);
  }
  if (rule.organizeByDate) {
    folders.add(job.createdAt.year.toString());
    folders.add(job.createdAt.month.toString().padLeft(2, '0'));
  }
  String? parentId;
  for (final name in folders) {
    final children = await service.listFiles(destination, parentId);
    final existing = children.where(
      (file) => file.kind == CloudFileKind.folder && file.name == name,
    );
    parentId = existing.isNotEmpty
        ? existing.first.id
        : await service.createFolder(destination, name, parentId);
    if (parentId == null) return null;
  }
  return parentId;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Workmanager().initialize(callbackDispatcher);
  await IdentityService().initialize();
  runApp(const CloudPoolApp());
}

const green = Color(0xFF00C853);
const background = Color(0xFF101410);
const surface = Color(0xFF1B211C);

class CloudPoolApp extends StatelessWidget {
  const CloudPoolApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'CloudPool',
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: background,
        colorScheme: ColorScheme.fromSeed(
          seedColor: green,
          brightness: Brightness.dark,
        ),
      ),
      home: const CloudPoolHome(),
    );
  }
}

class CloudPoolHome extends StatefulWidget {
  const CloudPoolHome({super.key});

  @override
  State<CloudPoolHome> createState() => _CloudPoolHomeState();
}

class _CloudPoolHomeState extends State<CloudPoolHome> {
  final database = DatabaseService();
  final googleDrive = GoogleDriveService();
  final storageService = StorageService();
  final List<CloudAccount> accounts = [];
  final List<AuditEvent> operations = [];
  List<CloudFileItem> recentFiles = [];
  int selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await googleDrive.initialize();
    } catch (_) {
      // Platform sign-in is unavailable in desktop/test environments.
    }
    List<CloudAccount> loadedAccounts = const [];
    List<AuditEvent> loadedOperations = const [];
    List<CloudFileItem> loadedRecentFiles = const [];
    try {
      loadedAccounts = await database.accounts();
      loadedOperations = await database.operations();
      loadedRecentFiles = await database.recentFiles();
    } catch (_) {
      // The UI remains usable when a platform database is unavailable.
    }
    if (!context.mounted) return;
    setState(() {
      accounts
        ..clear()
        ..addAll(loadedAccounts);
      operations
        ..clear()
        ..addAll(loadedOperations);
      recentFiles = loadedRecentFiles;
    });
  }

  void _message(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _addGoogleAccount() async {
    try {
      final account = await googleDrive.connect();
      if (account == null) {
        _message('Google authorization was not granted.');
        return;
      }
      await database.saveAccount(account);
      setState(() => accounts.add(account));
      await database.saveOperation(
        AuditEvent(
          id: 'account-${DateTime.now().microsecondsSinceEpoch}',
          operation: 'Google account connected',
          status: AuditStatus.completed,
          verification: VerificationStatus.verified,
          createdAt: DateTime.now(),
          destination: account.email,
        ),
      );
      await _load();
      _message('Google account connected.');
    } on GoogleSignInException catch (error) {
      if (error.code == GoogleSignInExceptionCode.canceled) {
        _message(
          'Google sign-in did not complete. No account was connected. If you selected an account, check the Android OAuth package name and SHA-1 in Google Cloud Console.',
        );
      } else {
        _message(
          'Google sign-in failed (${error.code.name}): ${error.description ?? 'No details provided.'}',
        );
      }
    } catch (error, stackTrace) {
      debugPrint(
        '[CloudPool.GoogleSignIn] Unexpected failure: $error\n$stackTrace',
      );
      _message('Unable to connect Google account: $error');
    }
  }

  Future<void> _addProviderAccount(CloudProvider provider) async {
    final service = OAuthProviderService(provider: provider);
    try {
      final connected = await service.connect();
      if (!connected) {
        _message(
          'Authorization was not completed or ${provider.name} OAuth is not configured.',
        );
        return;
      }
      final placeholder = CloudAccount(
        id: '${provider.name}:pending',
        provider: provider,
        email: 'Authorizing...',
        displayName: provider == CloudProvider.oneDrive
            ? 'Microsoft OneDrive'
            : 'Dropbox',
        usedBytes: 0,
        totalBytes: 0,
        connected: true,
      );
      final account = await service.refreshAccount(placeholder);
      if (account == null) {
        _message(
          'The provider authorized, but account details could not be loaded.',
        );
        return;
      }
      await database.saveAccount(account);
      setState(() {
        accounts.removeWhere((item) => item.id == account.id);
        accounts.add(account);
      });
      await database.saveOperation(
        AuditEvent(
          id: 'account-${DateTime.now().microsecondsSinceEpoch}',
          operation: '${account.displayName} account connected',
          status: AuditStatus.completed,
          verification: VerificationStatus.verified,
          createdAt: DateTime.now(),
          destination: account.email,
        ),
      );
      await _load();
      _message('${account.displayName} account connected.');
    } catch (error) {
      _message('Unable to connect ${provider.name}: $error');
    }
  }

  Future<void> _chooseProviderAccount() async {
    final provider = await showDialog<CloudProvider>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Add cloud account'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, CloudProvider.googleDrive),
            child: const ListTile(
              leading: Icon(Icons.cloud_outlined),
              title: Text('Google Drive'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, CloudProvider.oneDrive),
            child: const ListTile(
              leading: Icon(Icons.cloud_outlined),
              title: Text('Microsoft OneDrive'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, CloudProvider.dropbox),
            child: const ListTile(
              leading: Icon(Icons.cloud_outlined),
              title: Text('Dropbox'),
            ),
          ),
        ],
      ),
    );
    if (provider == CloudProvider.googleDrive) {
      await _addGoogleAccount();
    } else if (provider != null) {
      await _addProviderAccount(provider);
    }
  }

  Future<void> _disconnectAccount(CloudAccount account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disconnect account'),
        content: Text(
          'Remove ${account.email} from CloudPool? Existing transfer history stays available. This does not revoke access from Google; remove CloudPool in your Google Account security settings if you want to revoke that permission too.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ProviderRegistry.serviceFor(account.provider).disconnect(account.id);
    await database.removeAccount(account.id);
    await database.saveOperation(
      AuditEvent(
        id: 'account-disconnect-${DateTime.now().microsecondsSinceEpoch}',
        operation: 'Cloud account disconnected',
        status: AuditStatus.completed,
        verification: VerificationStatus.verified,
        createdAt: DateTime.now(),
        source: account.email,
      ),
    );
    setState(() => accounts.removeWhere((item) => item.id == account.id));
  }

  Future<void> _reconnectAccount(CloudAccount account) async {
    try {
      final service = ProviderRegistry.serviceFor(account.provider);
      if (account.provider != CloudProvider.googleDrive &&
          !await service.connect()) {
        _message('Reconnect authorization was not completed.');
        return;
      }
      final refreshed = await service.refreshAccount(account);
      if (refreshed == null) {
        throw StateError('Account details could not be refreshed');
      }
      await database.saveAccount(refreshed);
      await database.saveOperation(
        AuditEvent(
          id: 'account-reconnect-${DateTime.now().microsecondsSinceEpoch}',
          operation: 'Cloud account reconnected',
          status: AuditStatus.completed,
          verification: VerificationStatus.verified,
          createdAt: DateTime.now(),
          destination: refreshed.email,
        ),
      );
      await _load();
      _message('${refreshed.email} reconnected.');
    } catch (error) {
      _message('Unable to reconnect account: $error');
    }
  }

  Future<void> _pickAndRouteUpload() async {
    if (accounts.isEmpty) {
      _message('Connect a cloud account before uploading.');
      return;
    }
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return;
    final file = files.single;
    if (file.path == null) {
      _message('This file type does not provide a local path.');
      return;
    }
    final fileSize = await file.length() ?? 0;
    RoutingStrategy strategy = RoutingStrategy.maximumAvailable;
    final savedRouting = await database.setting('routing_strategy');
    if (savedRouting != null) {
      strategy = RoutingStrategy.values.firstWhere(
        (item) => item.name == savedRouting,
        orElse: () => RoutingStrategy.maximumAvailable,
      );
    }
    CloudAccount? destination;
    if (strategy == RoutingStrategy.manual) {
      final eligible = accounts
          .where(
            (account) =>
                account.connected && account.availableBytes >= fileSize,
          )
          .toList();
      if (!mounted) return;
      destination = await showDialog<CloudAccount>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Choose upload destination'),
          children: eligible
              .map(
                (account) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, account),
                  child: ListTile(
                    title: Text(account.displayName),
                    subtitle: Text(
                      '${account.email} · ${_formatBytes(account.availableBytes)} available',
                    ),
                  ),
                ),
              )
              .toList(),
        ),
      );
    } else {
      destination = storageService.selectDestination(
        accounts,
        fileSize,
        strategy,
      );
    }
    if (destination == null) {
      _message('No connected account has enough available storage.');
      return;
    }
    final operationId = 'upload-${DateTime.now().microsecondsSinceEpoch}';
    await database.saveOperation(
      AuditEvent(
        id: operationId,
        operation: 'Upload routed',
        status: AuditStatus.pending,
        verification: VerificationStatus.notStarted,
        createdAt: DateTime.now(),
        destination: '${destination.provider.name}: ${destination.email}',
        fileName: file.name,
        fileSize: fileSize,
      ),
    );
    String? uploadedId;
    try {
      uploadedId = await ProviderRegistry.serviceFor(destination.provider)
          .uploadFile(destination, file.path!, null);
      if (uploadedId == null) {
        throw Exception('The destination provider rejected the upload');
      }
      await database.saveOperation(
        AuditEvent(
          id: operationId,
          operation: 'Upload completed',
          status: AuditStatus.completed,
          verification: VerificationStatus.verified,
          createdAt: DateTime.now(),
          destination: '${destination.provider.name}: ${destination.email}',
          fileName: file.name,
          fileSize: fileSize,
        ),
      );
    } catch (error) {
      await database.saveOperation(
        AuditEvent(
          id: operationId,
          operation: 'Upload failed',
          status: AuditStatus.failed,
          verification: VerificationStatus.failed,
          createdAt: DateTime.now(),
          destination: '${destination.provider.name}: ${destination.email}',
          fileName: file.name,
          fileSize: fileSize,
          error: error.toString(),
        ),
      );
    }
    await _load();
    _message(
      uploadedId == null
          ? '${file.name} could not be uploaded.'
          : '${file.name} uploaded to ${destination.email}.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _DashboardPage(
        accounts: accounts,
        operations: operations,
        recentFiles: recentFiles,
        storageService: storageService,
        onUpload: _pickAndRouteUpload,
        onAddAccount: _chooseProviderAccount,
        onRescue: () => setState(() => selectedIndex = 3),
      ),
      _AccountsPage(
        accounts: accounts,
        onAdd: _chooseProviderAccount,
        onDisconnect: _disconnectAccount,
        onReconnect: _reconnectAccount,
      ),
      _FilesPage(
        accounts: accounts,
        googleDrive: googleDrive,
        database: database,
        onUpload: _pickAndRouteUpload,
        onRecentAccess: _load,
      ),
      _RescuePage(accounts: accounts, database: database),
      _MorePage(accounts: accounts, operations: operations, database: database),
    ];

    return Scaffold(
      body: SafeArea(child: pages[selectedIndex]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: (index) => setState(() => selectedIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home, color: green),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.cloud_outlined),
            selectedIcon: Icon(Icons.cloud, color: green),
            label: 'Accounts',
          ),
          NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder, color: green),
            label: 'Files',
          ),
          NavigationDestination(
            icon: Icon(Icons.emergency_outlined),
            selectedIcon: Icon(Icons.emergency, color: green),
            label: 'Rescue',
          ),
          NavigationDestination(
            icon: Icon(Icons.grid_view_rounded),
            label: 'More',
          ),
        ],
      ),
    );
  }
}

class _DashboardPage extends StatelessWidget {
  const _DashboardPage({
    required this.accounts,
    required this.operations,
    required this.recentFiles,
    required this.storageService,
    required this.onUpload,
    required this.onAddAccount,
    required this.onRescue,
  });

  final List<CloudAccount> accounts;
  final List<AuditEvent> operations;
  final List<CloudFileItem> recentFiles;
  final StorageService storageService;
  final VoidCallback onUpload;
  final VoidCallback onAddAccount;
  final VoidCallback onRescue;

  @override
  Widget build(BuildContext context) {
    final used = storageService.totalUsed(accounts);
    final capacity = storageService.totalCapacity(accounts);
    final available = capacity > used ? capacity - used : 0;
    final ratio = capacity == 0 ? 0.0 : (used / capacity).clamp(0.0, 1.0);

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Row(
          children: [
            CircleAvatar(
              backgroundColor: Color(0x2600C853),
              child: Icon(Icons.cloud_done_rounded, color: green),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'CloudPool',
                    style: TextStyle(fontSize: 23, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    'Your storage, unified.',
                    style: TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF183D26), surface],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'TOTAL STORAGE',
                style: TextStyle(color: Colors.white70, letterSpacing: 1.4),
              ),
              const SizedBox(height: 10),
              Text(
                _formatBytes(used),
                style: const TextStyle(
                  fontSize: 38,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'of ${_formatBytes(capacity)} across ${accounts.length} account(s)',
                style: const TextStyle(color: Colors.white54),
              ),
              const SizedBox(height: 4),
              const Text(
                'Each account keeps its own quota; totals are for visibility.',
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 18),
              LinearProgressIndicator(
                value: ratio,
                minHeight: 9,
                backgroundColor: const Color(0xFF354239),
                valueColor: const AlwaysStoppedAnimation(green),
              ),
              const SizedBox(height: 10),
              Text(
                '${_formatBytes(available)} available',
                style: const TextStyle(
                  color: green,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const Text(
          'Cloud accounts',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        if (accounts.isEmpty)
          const _EmptyCard(
            icon: Icons.cloud_outlined,
            title: 'No accounts connected',
            subtitle: 'Connect a cloud account to see its storage usage here.',
          )
        else
          ...accounts.map((account) {
            final usage = account.totalBytes > 0
                ? (account.usedBytes / account.totalBytes).clamp(0.0, 1.0)
                : 0.0;
            final lowSpace = account.totalBytes > 0 && usage >= .85;
            return Card(
              color: surface,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Column(
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        lowSpace
                            ? Icons.warning_amber_rounded
                            : Icons.cloud_outlined,
                        color: lowSpace ? Colors.amber : green,
                      ),
                      title: Text(account.displayName),
                      subtitle: Text(
                        '${account.provider.name} · ${account.email}\n${_formatBytes(account.usedBytes)} used · ${_formatBytes(account.availableBytes)} available${lowSpace ? ' · Running low' : ''}',
                      ),
                      isThreeLine: true,
                    ),
                    if (account.totalBytes > 0)
                      Row(
                        children: [
                          Expanded(
                            child: LinearProgressIndicator(
                              value: usage,
                              color: lowSpace ? Colors.amber : green,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text('${(usage * 100).round()}%'),
                        ],
                      ),
                  ],
                ),
              ),
            );
          }),
        const SizedBox(height: 24),
        const Text(
          'Recently accessed',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        if (recentFiles.isEmpty)
          const Text(
            'Preview or download a cloud file to see it here.',
            style: TextStyle(color: Colors.white54),
          )
        else
          ...recentFiles.map(
            (file) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                file.kind == CloudFileKind.folder
                    ? Icons.folder_outlined
                    : Icons.insert_drive_file_outlined,
                color: green,
              ),
              title: Text(file.name),
              subtitle: Text('${file.provider} · ${file.accountEmail}'),
              trailing: Text(_formatBytes(file.size)),
            ),
          ),
        const SizedBox(height: 24),
        const Text(
          'Quick Actions',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _ActionCard(
                icon: Icons.cloud_upload_outlined,
                title: 'Upload',
                onTap: onUpload,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ActionCard(
                icon: Icons.add_link_rounded,
                title: 'Add account',
                onTap: onAddAccount,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ActionCard(
                icon: Icons.emergency_outlined,
                title: 'Rescue',
                onTap: onRescue,
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        const Text(
          'Recent Activity',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        if (operations.isEmpty)
          const _EmptyCard(
            icon: Icons.history,
            title: 'No activity yet',
            subtitle: 'Provider connections and operations will appear here.',
          )
        else
          ...operations
              .take(5)
              .map(
                (event) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(
                    backgroundColor: Color(0x2600C853),
                    child: Icon(Icons.check_circle_outline, color: green),
                  ),
                  title: Text(event.operation),
                  subtitle: Text(
                    event.fileName ?? event.destination ?? 'CloudPool',
                  ),
                ),
              ),
      ],
    );
  }
}

class _AccountsPage extends StatelessWidget {
  const _AccountsPage({
    required this.accounts,
    required this.onAdd,
    required this.onDisconnect,
    required this.onReconnect,
  });

  final List<CloudAccount> accounts;
  final VoidCallback onAdd;
  final ValueChanged<CloudAccount> onDisconnect;
  final ValueChanged<CloudAccount> onReconnect;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Cloud Accounts',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
            ),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (accounts.isEmpty)
          const _EmptyCard(
            icon: Icons.cloud_off_outlined,
            title: 'No accounts connected',
            subtitle: 'Connect Google Drive with a real Google OAuth account.',
          )
        else
          ...accounts.map(
            (account) => Card(
              margin: const EdgeInsets.only(bottom: 12),
              color: surface,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const CircleAvatar(
                          backgroundColor: Color(0x264285F4),
                          child: Icon(Icons.cloud, color: Color(0xFF4285F4)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                account.displayName,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                account.email,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        PopupMenuButton<String>(
                          onSelected: (value) => value == 'reconnect'
                              ? onReconnect(account)
                              : onDisconnect(account),
                          itemBuilder: (context) => const [
                            PopupMenuItem(
                              value: 'reconnect',
                              child: Text('Reconnect account'),
                            ),
                            PopupMenuItem(
                              value: 'disconnect',
                              child: Text('Disconnect account'),
                            ),
                          ],
                          icon: const Icon(Icons.more_vert),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    LinearProgressIndicator(
                      value: account.totalBytes == 0
                          ? 0
                          : (account.usedBytes / account.totalBytes).clamp(
                              0.0,
                              1.0,
                            ),
                      backgroundColor: Colors.white12,
                      valueColor: const AlwaysStoppedAnimation(
                        Color(0xFF4285F4),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${_formatBytes(account.usedBytes)} used of ${_formatBytes(account.totalBytes)}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _FilesPage extends StatefulWidget {
  const _FilesPage({
    required this.accounts,
    required this.googleDrive,
    required this.database,
    required this.onUpload,
    required this.onRecentAccess,
  });

  final List<CloudAccount> accounts;
  final GoogleDriveService googleDrive;
  final DatabaseService database;
  final VoidCallback onUpload;
  final VoidCallback onRecentAccess;

  @override
  State<_FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<_FilesPage> {
  String query = '';
  CloudAccount? selectedAccount;
  String? parentId;
  List<CloudFileItem> remoteFiles = [];
  bool loading = false;
  List<CloudFileItem> searchResults = [];
  final Set<String> selectedFileKeys = {};
  String typeFilter = 'All';
  String providerFilter = 'All';
  String? searchError;
  Timer? _searchDebounce;
  int _searchRequest = 0;
  String sortBy = 'Date';
  bool sortDescending = true;
  int transferCompleted = 0;
  int transferTotal = 0;
  bool transferring = false;
  bool pauseTransferRequested = false;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    super.dispose();
  }

  Future<void> _browse(CloudAccount account, [String? folderId]) async {
    _searchDebounce?.cancel();
    _searchRequest++;
    setState(() {
      query = '';
      searchResults = [];
      searchError = null;
      selectedAccount = account;
      parentId = folderId;
      loading = true;
      remoteFiles = [];
    });
    try {
      final files = await ProviderRegistry.serviceFor(account.provider)
          .listFiles(account, folderId);
      if (!mounted) return;
      setState(() {
        remoteFiles = files;
        loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Unable to browse ${account.displayName}: $error'),
        ),
      );
    }
  }

  Future<void> _searchEverywhere(String value) async {
    final needle = value.trim().toLowerCase();
    final request = ++_searchRequest;
    if (needle.isEmpty) {
      if (mounted) {
        setState(() {
          searchResults = [];
          searchError = null;
          loading = false;
        });
      }
      return;
    }
    setState(() {
      loading = true;
      searchError = null;
    });
    final results = <CloudFileItem>[];
    final failures = <String>[];
    final matchingAccounts = widget.accounts.where(
      (account) =>
          providerFilter == 'All' ||
          _providerLabel(account.provider) == providerFilter,
    );
    await Future.wait(
      matchingAccounts.map((account) async {
        try {
          final service = ProviderRegistry.serviceFor(account.provider);
          results.addAll(await service.searchFiles(account, needle));
        } catch (error) {
          failures.add('${account.displayName}: $error');
        }
      }),
    );
    if (mounted && request == _searchRequest) {
      setState(() {
        searchResults = results;
        loading = false;
        searchError = failures.isEmpty ? null : failures.join('\n');
      });
    }
  }

  Future<void> _createFolder() async {
    if (selectedAccount == null) return;
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Folder name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    await ProviderRegistry.serviceFor(selectedAccount!.provider)
        .createFolder(selectedAccount!, name, parentId);
    await _browse(selectedAccount!, parentId);
  }

  Future<void> _rename(CloudFileItem file) async {
    final controller = TextEditingController(text: file.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final account = widget.accounts.firstWhere(
      (item) => item.id == file.accountId,
    );
    await ProviderRegistry.serviceFor(account.provider)
        .renameItem(account, file.id, name);
    await _browse(selectedAccount!, parentId);
  }

  Future<void> _delete(CloudFileItem file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete item'),
        content: Text('Delete ${file.name} from ${file.provider}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final account = widget.accounts.firstWhere(
      (item) => item.id == file.accountId,
    );
    await ProviderRegistry.serviceFor(account.provider)
        .deleteItem(account, file.id);
    await _browse(account, account.id == selectedAccount?.id ? parentId : null);
  }

  bool _matchesType(CloudFileItem file) {
    if (typeFilter == 'All') return true;
    if (typeFilter == 'Folders') return file.kind == CloudFileKind.folder;
    if (file.kind == CloudFileKind.folder) return false;
    final mime = (_fileMimeType(file) ?? '').toLowerCase();
    return switch (typeFilter) {
      'Images' => mime.startsWith('image/'),
      'Videos' => mime.startsWith('video/'),
      'Audio' => mime.startsWith('audio/'),
      'PDFs' => mime == 'application/pdf',
      'Documents' =>
        mime.contains('document') ||
            mime.contains('word') ||
            mime.contains('spreadsheet') ||
            mime.contains('presentation') ||
            mime.startsWith('text/'),
      _ => false,
    };
  }

  Future<void> _preview(CloudFileItem file) async {
    final mime = (_fileMimeType(file) ?? '').toLowerCase();
    if (!(mime.startsWith('image/') || mime.startsWith('text/'))) return;
    final account = widget.accounts.firstWhere(
      (item) => item.id == file.accountId,
    );
    final path = await ProviderRegistry.serviceFor(account.provider)
        .downloadUrl(account, file.id);
    if (!mounted) return;
    if (path == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('File preview could not be downloaded.')),
      );
      return;
    }
    await widget.database.recordRecentFile(file);
    widget.onRecentAccess();
    final localFile = File(path);
    if (mime.startsWith('text/') && await localFile.length() > 512 * 1024) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Text preview is limited to 512 KB.')),
      );
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(file.name),
        content: SizedBox(
          width: 520,
          child: mime.startsWith('image/')
              ? Image.file(localFile, fit: BoxFit.contain)
              : FutureBuilder<String>(
                  future: localFile.readAsString(),
                  builder: (context, snapshot) => SingleChildScrollView(
                    child: SelectableText(
                      snapshot.data ??
                          (snapshot.hasError
                              ? 'Could not read this text file.'
                              : 'Loading preview…'),
                    ),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _transferSelected() async {
    final selected = [...remoteFiles, ...searchResults]
        .where(
          (file) => selectedFileKeys.contains('${file.accountId}:${file.id}'),
        )
        .toList();
    if (selected.isEmpty) return;
    final sourceAccountIds = selected.map((file) => file.accountId).toSet();
    final destinations = widget.accounts
        .where((account) => !sourceAccountIds.contains(account.id))
        .toList();
    if (destinations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Connect a destination account that is not in the selected source set.',
          ),
        ),
      );
      return;
    }
    final destination = await showDialog<CloudAccount>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Choose transfer destination'),
        children: destinations
            .map(
              (account) => SimpleDialogOption(
                onPressed: () => Navigator.pop(context, account),
                child: ListTile(
                  title: Text(account.displayName),
                  subtitle: Text(account.email),
                ),
              ),
            )
            .toList(),
      ),
    );
    if (destination == null) return;
    final previousTransfers = await widget.database.migrations();
    setState(() {
      transferring = true;
      transferCompleted = 0;
      transferTotal = selected.length;
      pauseTransferRequested = false;
    });
    var succeeded = 0;
    var duplicateSkips = 0;
    for (var index = 0; index < selected.length; index++) {
      final file = selected[index];
      final source = widget.accounts.firstWhere(
        (account) => account.id == file.accountId,
      );
      final migrationId = 'bulk:${destination.id}:${file.accountId}:${file.id}';
      final wasAlreadyVerified = previousTransfers.any(
        (item) =>
            item.sourceAccountId == source.id &&
            item.destinationAccountId == destination.id &&
            item.sourcePath == file.id &&
            item.fileSize == file.size &&
            item.status == migrations.MigrationStatus.completed,
      );
      if (wasAlreadyVerified) {
        duplicateSkips++;
        selectedFileKeys.remove('${file.accountId}:${file.id}');
        if (mounted) setState(() => transferCompleted++);
        continue;
      }
      if (pauseTransferRequested) {
        for (final remaining in selected.skip(index)) {
          final remainingSource = widget.accounts.firstWhere(
            (account) => account.id == remaining.accountId,
          );
          await widget.database.saveMigration(
            migrations.MigrationItem(
              id: 'bulk:${destination.id}:${remaining.accountId}:${remaining.id}',
              sourceAccountId: remainingSource.id,
              destinationAccountId: destination.id,
              sourcePath: remaining.id,
              destinationPath: '',
              fileName: remaining.name,
              fileSize: remaining.size,
              status: migrations.MigrationStatus.paused,
              verification: migrations.VerificationStatus.notStarted,
              createdAt: DateTime.now(),
              error: 'Paused before transfer; resume to retry this file.',
              isFolder: remaining.kind == CloudFileKind.folder,
            ),
          );
        }
        break;
      }
      await widget.database.saveMigration(
        migrations.MigrationItem(
          id: migrationId,
          sourceAccountId: source.id,
          destinationAccountId: destination.id,
          sourcePath: file.id,
          destinationPath: '',
          fileName: file.name,
          fileSize: file.size,
          status: migrations.MigrationStatus.copying,
          verification: migrations.VerificationStatus.notStarted,
          createdAt: DateTime.now(),
          isFolder: file.kind == CloudFileKind.folder,
        ),
      );
      try {
        if (file.kind == CloudFileKind.folder) {
          final destinationService = ProviderRegistry.serviceFor(
            destination.provider,
          );
          final folderId = await destinationService.createFolder(
            destination,
            file.name,
            null,
          );
          if (folderId == null) {
            throw StateError('Destination folder creation failed');
          }
          final size = await _copyFolderContents(
            source,
            destination,
            file.id,
            folderId,
          );
          await widget.database.saveMigration(
            migrations.MigrationItem(
              id: migrationId,
              sourceAccountId: source.id,
              destinationAccountId: destination.id,
              sourcePath: file.id,
              destinationPath: folderId,
              fileName: file.name,
              fileSize: size,
              status: migrations.MigrationStatus.completed,
              verification: migrations.VerificationStatus.providerVerified,
              createdAt: DateTime.now(),
              isFolder: true,
            ),
          );
          succeeded++;
        } else {
          final localPath = await ProviderRegistry.serviceFor(source.provider)
              .downloadUrl(source, file.id);
          if (localPath == null) throw StateError('Download failed');
          final size = await File(localPath).length();
          final uploadedId = await ProviderRegistry.serviceFor(
            destination.provider,
          ).uploadFile(destination, localPath, null);
          if (uploadedId == null) throw StateError('Upload failed');
          final metadata = await ProviderRegistry.serviceFor(
            destination.provider,
          ).listFiles(destination, null);
          final verifiedSize = metadata
              .where((item) => item.id == uploadedId)
              .map((item) => item.size)
              .firstOrNull;
          final verified = verifiedSize == size;
          await widget.database.saveMigration(
            migrations.MigrationItem(
              id: migrationId,
              sourceAccountId: source.id,
              destinationAccountId: destination.id,
              sourcePath: file.id,
              destinationPath: uploadedId,
              fileName: file.name,
              fileSize: size,
              status: verified
                  ? migrations.MigrationStatus.completed
                  : migrations.MigrationStatus.failed,
              verification: verified
                  ? migrations.VerificationStatus.providerVerified
                  : migrations.VerificationStatus.failed,
              createdAt: DateTime.now(),
              error: verified ? null : 'Destination size verification failed',
            ),
          );
          if (verified) succeeded++;
        }
      } catch (_) {
        await widget.database.saveMigration(
          migrations.MigrationItem(
            id: migrationId,
            sourceAccountId: file.accountId,
            destinationAccountId: destination.id,
            sourcePath: file.id,
            destinationPath: '',
            fileName: file.name,
            fileSize: file.size,
            status: migrations.MigrationStatus.failed,
            verification: migrations.VerificationStatus.failed,
            createdAt: DateTime.now(),
            error: 'Transfer failed; retry from the transfer center.',
            isFolder: file.kind == CloudFileKind.folder,
          ),
        );
      }
      selectedFileKeys.remove('${file.accountId}:${file.id}');
      if (mounted) setState(() => transferCompleted++);
    }
    if (mounted) {
      setState(() {
        transferring = false;
        if (!pauseTransferRequested) selectedFileKeys.clear();
      });
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            pauseTransferRequested
                ? 'Paused after $transferCompleted of ${selected.length}; $succeeded transfer(s) verified. Resume to continue.'
                : '$succeeded of ${selected.length} files transferred and verified; $duplicateSkips already-verified duplicate(s) skipped.',
          ),
        ),
      );
    }
  }

  Future<int> _copyFolderContents(
    CloudAccount source,
    CloudAccount destination,
    String sourceFolderId,
    String destinationFolderId,
  ) async {
    final sourceService = ProviderRegistry.serviceFor(source.provider);
    final destinationService = ProviderRegistry.serviceFor(
      destination.provider,
    );
    final children = await sourceService.listFiles(source, sourceFolderId);
    var totalBytes = 0;
    for (final child in children) {
      if (child.kind == CloudFileKind.folder) {
        final childFolderId = await destinationService.createFolder(
          destination,
          child.name,
          destinationFolderId,
        );
        if (childFolderId == null) {
          throw StateError('Could not create folder ${child.name}');
        }
        totalBytes += await _copyFolderContents(
          source,
          destination,
          child.id,
          childFolderId,
        );
        continue;
      }
      final localPath = await sourceService.downloadUrl(source, child.id);
      if (localPath == null) {
        throw StateError('Could not download ${child.name}');
      }
      final size = await File(localPath).length();
      final uploadedId = await destinationService.uploadFile(
        destination,
        localPath,
        destinationFolderId,
      );
      if (uploadedId == null) {
        throw StateError('Could not upload ${child.name}');
      }
      final targetFiles = await destinationService.listFiles(
        destination,
        destinationFolderId,
      );
      final targetSize = targetFiles
          .where((item) => item.id == uploadedId)
          .map((item) => item.size)
          .firstOrNull;
      if (targetSize != size) {
        throw StateError('Verification failed for ${child.name}');
      }
      totalBytes += size;
    }
    return totalBytes;
  }

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = query.trim().toLowerCase();
    final matches = widget.accounts
        .where(
          (account) =>
              (providerFilter == 'All' ||
                  _providerLabel(account.provider) == providerFilter) &&
              (normalizedQuery.isEmpty ||
                  account.displayName.toLowerCase().contains(normalizedQuery) ||
                  account.email.toLowerCase().contains(normalizedQuery)),
        )
        .toList();
    final visibleFiles =
        (query.trim().isEmpty ? remoteFiles : searchResults)
            .where(
              (file) =>
                  providerFilter == 'All' || file.provider == providerFilter,
            )
            .where(_matchesType)
            .toList()
          ..sort((a, b) {
            final comparison = switch (sortBy) {
              'Name' => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
              'Size' => a.size.compareTo(b.size),
              _ => a.modified.compareTo(b.modified),
            };
            return sortDescending ? -comparison : comparison;
          });
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          'Files',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 16),
        TextField(
          decoration: InputDecoration(
            hintText: 'Search files across connected accounts',
            prefixIcon: const Icon(Icons.search),
            filled: true,
            fillColor: surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
          onChanged: (value) {
            _searchRequest++;
            setState(() {
              query = value;
              searchResults = [];
            });
            _searchDebounce?.cancel();
            if (value.trim().isEmpty) {
              _searchEverywhere(value);
            } else {
              _searchDebounce = Timer(
                const Duration(milliseconds: 350),
                () => _searchEverywhere(value),
              );
            }
          },
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: providerFilter,
          decoration: const InputDecoration(
            labelText: 'Filter by provider',
            filled: true,
            fillColor: surface,
            border: OutlineInputBorder(),
          ),
          items: ['All', ...CloudProvider.values.map(_providerLabel)]
              .map(
                (provider) =>
                    DropdownMenuItem(value: provider, child: Text(provider)),
              )
              .toList(),
          onChanged: (value) {
            if (value == null) return;
            _searchDebounce?.cancel();
            _searchRequest++;
            setState(() {
              providerFilter = value;
              searchResults = [];
            });
            if (query.trim().isNotEmpty) _searchEverywhere(query);
          },
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: typeFilter,
          decoration: const InputDecoration(
            labelText: 'Filter by file type',
            filled: true,
            fillColor: surface,
            border: OutlineInputBorder(),
          ),
          items:
              const [
                    'All',
                    'Folders',
                    'Images',
                    'Videos',
                    'Audio',
                    'PDFs',
                    'Documents',
                  ]
                  .map(
                    (type) => DropdownMenuItem(value: type, child: Text(type)),
                  )
                  .toList(),
          onChanged: (value) {
            if (value != null) setState(() => typeFilter = value);
          },
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: widget.accounts.isEmpty ? null : widget.onUpload,
          icon: const Icon(Icons.upload),
          label: const Text('Upload a local file'),
        ),
        const SizedBox(height: 16),
        if (matches.isEmpty)
          const _EmptyCard(
            icon: Icons.search_off,
            title: 'No matching accounts',
            subtitle: 'Try another account name or email address.',
          )
        else
          ...matches.map(
            (account) => Card(
              color: surface,
              child: ListTile(
                leading: const Icon(Icons.cloud_outlined, color: green),
                title: Text(account.displayName),
                subtitle: Text(account.email),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _browse(account),
              ),
            ),
          ),
        if (selectedAccount != null || query.trim().isNotEmpty) ...[
          if (selectedFileKeys.isNotEmpty) ...[
            if (transferring && transferTotal > 0)
              LinearProgressIndicator(value: transferCompleted / transferTotal),
            FilledButton.icon(
              onPressed: transferring
                  ? () => setState(() => pauseTransferRequested = true)
                  : _transferSelected,
              icon: const Icon(Icons.swap_horiz),
              label: Text(
                transferring
                    ? 'Pause after current file · $transferCompleted/$transferTotal'
                    : pauseTransferRequested
                    ? 'Resume ${selectedFileKeys.length} paused file(s)'
                    : 'Transfer ${selectedFileKeys.length} selected',
              ),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  selectedAccount?.displayName ?? 'Search results',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Sort files',
                onSelected: (value) => setState(() => sortBy = value),
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'Name', child: Text('Sort by name')),
                  PopupMenuItem(value: 'Date', child: Text('Sort by date')),
                  PopupMenuItem(value: 'Size', child: Text('Sort by size')),
                ],
                icon: const Icon(Icons.sort),
              ),
              IconButton(
                tooltip: sortDescending
                    ? 'Ascending order'
                    : 'Descending order',
                onPressed: () =>
                    setState(() => sortDescending = !sortDescending),
                icon: Icon(sortDescending ? Icons.south : Icons.north),
              ),
              if (selectedAccount != null) ...[
                IconButton(
                  tooltip: 'Back to root',
                  onPressed: () => _browse(selectedAccount!, null),
                  icon: const Icon(Icons.home_outlined),
                ),
                IconButton(
                  tooltip: 'New folder',
                  onPressed: _createFolder,
                  icon: const Icon(Icons.create_new_folder_outlined),
                ),
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: () => _browse(selectedAccount!, parentId),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ],
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (visibleFiles.isEmpty)
            const _EmptyCard(
              icon: Icons.folder_open,
              title: 'No matching files',
              subtitle:
                  'Adjust your search or filters, or open an account folder.',
            )
          else
            ...visibleFiles.map(
              (file) => Card(
                color: surface,
                child: ListTile(
                  leading: Checkbox(
                    value: selectedFileKeys.contains(
                      '${file.accountId}:${file.id}',
                    ),
                    onChanged: (checked) => setState(() {
                      final key = '${file.accountId}:${file.id}';
                      if (checked == true) {
                        selectedFileKeys.add(key);
                      } else {
                        selectedFileKeys.remove(key);
                      }
                    }),
                  ),
                  title: Text(file.name),
                  subtitle: Text(
                    '${file.provider} · ${file.accountEmail}\n${file.kind == CloudFileKind.folder ? 'Folder' : '${_formatBytes(file.size)} · ${_fileMimeType(file) ?? 'Unknown type'}'} · ${file.modified.toLocal()}\nLocation: ${file.parentId ?? 'Root'}',
                  ),
                  onTap: file.kind == CloudFileKind.folder
                      ? () => _browse(
                          widget.accounts.firstWhere(
                            (item) => item.id == file.accountId,
                          ),
                          file.id,
                        )
                      : null,
                  trailing: PopupMenuButton<String>(
                    onSelected: (value) async {
                      if (value == 'rename') {
                        selectedAccount = widget.accounts.firstWhere(
                          (item) => item.id == file.accountId,
                        );
                        await _rename(file);
                      } else if (value == 'delete') {
                        selectedAccount = widget.accounts.firstWhere(
                          (item) => item.id == file.accountId,
                        );
                        await _delete(file);
                      } else if (value == 'download') {
                        final account = widget.accounts.firstWhere(
                          (item) => item.id == file.accountId,
                        );
                        final path = await ProviderRegistry.serviceFor(
                          account.provider,
                        ).downloadUrl(account, file.id);
                        if (path != null) {
                          await widget.database.recordRecentFile(file);
                          widget.onRecentAccess();
                        }
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              path == null
                                  ? 'Download failed.'
                                  : 'Downloaded to $path',
                            ),
                          ),
                        );
                      } else if (value == 'preview') {
                        await _preview(file);
                      }
                    },
                    itemBuilder: (context) => [
                      if (file.kind == CloudFileKind.file)
                        const PopupMenuItem(
                          value: 'download',
                          child: Text('Download'),
                        ),
                      if ((_fileMimeType(file) ?? '').startsWith('image/') ||
                          (_fileMimeType(file) ?? '').startsWith('text/'))
                        const PopupMenuItem(
                          value: 'preview',
                          child: Text('Preview'),
                        ),
                      const PopupMenuItem(
                        value: 'rename',
                        child: Text('Rename'),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
        if (loading && query.trim().isNotEmpty) const LinearProgressIndicator(),
        if (searchError != null && query.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Some accounts could not be searched: $searchError',
              style: const TextStyle(color: Colors.amber),
            ),
          ),
      ],
    );
  }
}

Future<int> _copyFolderTree(
  CloudAccount source,
  CloudAccount destination,
  String sourceFolderId,
  String destinationFolderId,
) async {
  final sourceService = ProviderRegistry.serviceFor(source.provider);
  final destinationService = ProviderRegistry.serviceFor(destination.provider);
  final children = await sourceService.listFiles(source, sourceFolderId);
  var totalBytes = 0;
  for (final child in children) {
    if (child.kind == CloudFileKind.folder) {
      final childFolderId = await destinationService.createFolder(
        destination,
        child.name,
        destinationFolderId,
      );
      if (childFolderId == null) {
        throw StateError('Could not create folder ${child.name}');
      }
      totalBytes += await _copyFolderTree(
        source,
        destination,
        child.id,
        childFolderId,
      );
      continue;
    }
    final localPath = await sourceService.downloadUrl(source, child.id);
    if (localPath == null) throw StateError('Could not download ${child.name}');
    final size = await File(localPath).length();
    final uploadedId = await destinationService.uploadFile(
      destination,
      localPath,
      destinationFolderId,
    );
    if (uploadedId == null) throw StateError('Could not upload ${child.name}');
    final targetFiles = await destinationService.listFiles(
      destination,
      destinationFolderId,
    );
    final targetSize = targetFiles
        .where((item) => item.id == uploadedId)
        .map((item) => item.size)
        .firstOrNull;
    if (targetSize != size) {
      throw StateError('Verification failed for ${child.name}');
    }
    totalBytes += size;
  }
  return totalBytes;
}

class _RescuePage extends StatefulWidget {
  const _RescuePage({required this.accounts, required this.database});
  final List<CloudAccount> accounts;
  final DatabaseService database;

  @override
  State<_RescuePage> createState() => _RescuePageState();
}

class _RescuePageState extends State<_RescuePage> {
  bool scanning = false;
  bool copying = false;
  bool offerGmailRemoval = false;
  String? result;
  List<GmailAttachment> attachments = [];
  String attachmentSearch = '';
  bool attachmentsBySize = true;

  Future<void> _scanGmail() async {
    setState(() {
      scanning = true;
      result = null;
    });
    try {
      final service = GoogleDriveService();
      final summary = await service.gmailStorageSummary();
      final foundAttachments = await service.listGmailAttachments();
      if (!mounted) return;
      setState(() {
        attachments = foundAttachments;
        result = summary.$1 == 0
            ? 'No Gmail messages found or authorization was not granted.'
            : '${summary.$1} messages found, approximately ${_formatBytes(summary.$2)}; ${foundAttachments.length} attachment(s) found (${_formatBytes(foundAttachments.fold<int>(0, (sum, item) => sum + item.size))}).';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => result = 'Gmail scan failed: $error');
    } finally {
      if (mounted) setState(() => scanning = false);
    }
  }

  Future<void> _copyAttachment(GmailAttachment attachment) async {
    final destinations = widget.accounts.where(
      (account) => account.provider == CloudProvider.googleDrive,
    );
    if (destinations.isEmpty) {
      setState(() => result = 'Connect a Google Drive destination first.');
      return;
    }
    final destination = await showDialog<CloudAccount>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Copy attachment to Drive'),
        children: destinations
            .map(
              (account) => SimpleDialogOption(
                onPressed: () => Navigator.pop(context, account),
                child: ListTile(
                  title: Text(account.displayName),
                  subtitle: Text(account.email),
                ),
              ),
            )
            .toList(),
      ),
    );
    if (destination == null) return;
    setState(() {
      copying = true;
      result = 'Copying ${attachment.fileName}…';
    });
    String? uploadedId;
    try {
      final bytes = await GoogleDriveService().downloadGmailAttachment(
        attachment,
      );
      if (bytes == null) throw StateError('Gmail attachment download failed');
      final safeName = attachment.fileName.replaceAll(
        RegExp(r'[\\/:*?"<>|]'),
        '_',
      );
      final local = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}cloudpool-${DateTime.now().microsecondsSinceEpoch}-$safeName',
      );
      await local.writeAsBytes(bytes, flush: true);
      uploadedId = await ProviderRegistry.serviceFor(destination.provider)
          .uploadFile(destination, local.path, null);
      if (uploadedId == null) throw StateError('Drive upload failed');
      final destinationSize = await GoogleDriveService().fileSize(
        destination,
        uploadedId,
      );
      final verified = destinationSize == bytes.length;
      await widget.database.saveMigration(
        migrations.MigrationItem(
          id: 'gmail-${DateTime.now().microsecondsSinceEpoch}',
          sourceAccountId: 'gmail:${attachment.sender ?? 'authorized-account'}',
          destinationAccountId: destination.id,
          sourcePath: attachment.id,
          destinationPath: uploadedId,
          fileName: attachment.fileName,
          fileSize: bytes.length,
          status: verified
              ? migrations.MigrationStatus.completed
              : migrations.MigrationStatus.failed,
          verification: verified
              ? migrations.VerificationStatus.providerVerified
              : migrations.VerificationStatus.failed,
          createdAt: DateTime.now(),
          error: verified ? null : 'Drive copy size verification failed',
        ),
      );
      if (!verified) {
        throw StateError('Drive copy size verification failed');
      }
      if (mounted) {
        setState(
          () => result =
              '${attachment.fileName} copied and verified in ${destination.email}.',
        );
      }
      if (offerGmailRemoval && mounted) {
        final approved = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Remove original Gmail message?'),
            content: const Text(
              'The verified Drive copy is ready. Deleting this Gmail message removes the entire email, including its other attachments. Gmail will request separate modify access.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Keep message'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Authorize and delete message'),
              ),
            ],
          ),
        );
        if (approved == true) {
          var deleted = false;
          try {
            deleted = await GoogleDriveService().deleteGmailMessage(
              attachment.messageId,
            );
          } catch (_) {
            deleted = false;
          }
          await widget.database.saveOperation(
            AuditEvent(
              id: 'gmail-delete-${DateTime.now().microsecondsSinceEpoch}',
              operation: deleted
                  ? 'Gmail message removed after verified copy'
                  : 'Gmail message removal failed or was not authorized',
              status: deleted ? AuditStatus.completed : AuditStatus.failed,
              verification: deleted
                  ? VerificationStatus.verified
                  : VerificationStatus.notStarted,
              createdAt: DateTime.now(),
              source: attachment.sender,
              destination: destination.email,
              fileName: attachment.fileName,
              fileSize: attachment.size,
            ),
          );
          if (mounted) {
            setState(
              () => result = deleted
                  ? 'Drive copy verified and original Gmail message removed.'
                  : 'Drive copy verified; Gmail removal was not authorized.',
            );
          }
        }
      }
    } catch (error) {
      if (mounted) setState(() => result = 'Attachment copy failed: $error');
    } finally {
      if (mounted) setState(() => copying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visibleAttachments =
        attachments.where((attachment) {
          final query = attachmentSearch.trim().toLowerCase();
          return query.isEmpty ||
              attachment.fileName.toLowerCase().contains(query) ||
              (attachment.subject ?? '').toLowerCase().contains(query) ||
              (attachment.sender ?? '').toLowerCase().contains(query);
        }).toList()..sort(
          (a, b) => attachmentsBySize
              ? b.size.compareTo(a.size)
              : b.receivedAt.compareTo(a.receivedAt),
        );
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          'Gmail Storage Rescue',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 16),
        const _EmptyCard(
          icon: Icons.emergency_outlined,
          title: 'Gmail storage review',
          subtitle: 'Read-only scan estimates message storage. Deletion remains separately approved.',
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: scanning ? null : _scanGmail,
          icon: scanning
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.search),
          label: const Text('Scan Gmail storage'),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: offerGmailRemoval,
          onChanged: copying
              ? null
              : (value) => setState(() => offerGmailRemoval = value),
          title: const Text('Offer Gmail cleanup after verified copy'),
          subtitle: const Text(
            'Each message requires confirmation and a separate Gmail modify authorization.',
          ),
        ),
        if (attachments.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Attachments',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
              TextButton.icon(
                onPressed: () =>
                    setState(() => attachmentsBySize = !attachmentsBySize),
                icon: const Icon(Icons.sort),
                label: Text(attachmentsBySize ? 'Largest' : 'Newest'),
              ),
            ],
          ),
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Filter by filename, sender, or subject',
            ),
            onChanged: (value) => setState(() => attachmentSearch = value),
          ),
          ...visibleAttachments.map(
            (attachment) => Card(
              color: surface,
              child: ListTile(
                leading: const Icon(Icons.attach_file, color: green),
                title: Text(attachment.fileName),
                subtitle: Text(
                  '${_formatBytes(attachment.size)} · ${attachment.mimeType}\n${attachment.sender ?? ''} · ${attachment.receivedAt.toLocal()}\n${attachment.subject ?? ''}',
                ),
                isThreeLine: true,
                trailing: PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'preview') {
                      showDialog<void>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: Text(attachment.fileName),
                          content: Text(
                            'Type: ${attachment.mimeType}\nSize: ${_formatBytes(attachment.size)}\nFrom: ${attachment.sender ?? 'Unknown'}\nSubject: ${attachment.subject ?? 'No subject'}\nReceived: ${attachment.receivedAt.toLocal()}',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('Close'),
                            ),
                          ],
                        ),
                      );
                    } else if (value == 'copy') {
                      _copyAttachment(attachment);
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: 'preview',
                      child: Text('Preview details'),
                    ),
                    PopupMenuItem(value: 'copy', child: Text('Copy to Drive')),
                  ],
                ),
              ),
            ),
          ),
        ],
        if (result != null) ...[
          const SizedBox(height: 12),
          Text(result!, style: const TextStyle(color: Colors.white70)),
        ],
      ],
    );
  }
}

class _MorePage extends StatelessWidget {
  const _MorePage({
    required this.accounts,
    required this.operations,
    required this.database,
  });

  final List<CloudAccount> accounts;
  final List<AuditEvent> operations;
  final DatabaseService database;

  @override
  Widget build(BuildContext context) {
    final items = [
      ('Transfers', Icons.swap_horiz, 'Provider-to-provider migration'),
      ('Backup', Icons.backup_outlined, 'Phone photo and video backup'),
      ('Activity', Icons.history, 'Transfer history and status'),
      ('Settings', Icons.settings_outlined, 'Account sync and upload routing'),
    ];
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          'More',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        ...items.map(
          (item) => Card(
            color: surface,
            child: ListTile(
              leading: Icon(item.$2, color: green),
              title: Text(item.$1),
              subtitle: Text(
                item.$3,
                style: const TextStyle(color: Colors.white54),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _FeaturePage(
                    title: item.$1,
                    accounts: accounts,
                    operations: operations,
                    database: database,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _FeaturePage extends StatefulWidget {
  const _FeaturePage({
    required this.title,
    required this.accounts,
    required this.operations,
    required this.database,
  });

  final String title;
  final List<CloudAccount> accounts;
  final List<AuditEvent> operations;
  final DatabaseService database;

  @override
  State<_FeaturePage> createState() => _FeaturePageState();
}

class _FeaturePageState extends State<_FeaturePage> {
  bool photos = true;
  bool videos = true;
  bool wifiOnly = true;
  bool mobileDataAllowed = false;
  bool chargingOnly = false;
  bool organizeByDate = false;
  bool organizeByAlbum = false;
  bool automaticBackup = false;
  String? backupDestinationId;
  List<String> selectedAlbums = [];
  int scheduleMinutes = 60;
  RoutingStrategy routing = RoutingStrategy.maximumAvailable;
  bool busy = false;
  String? message;
  List<migrations.MigrationItem> migrationHistory = [];
  final identity = IdentityService();

  @override
  void dispose() {
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (widget.title == 'Settings') {
      widget.database.setting('routing_strategy').then((value) {
        if (!mounted || value == null) return;
        for (final strategy in RoutingStrategy.values) {
          if (strategy.name == value) {
            setState(() => routing = strategy);
            break;
          }
        }
      });
    }
    if (widget.title == 'Transfers') {
      widget.database.migrations().then((items) {
        if (mounted) setState(() => migrationHistory = items);
      });
    }
    if (widget.title == 'Backup') {
      backupDestinationId = widget.accounts
          .where((account) => account.connected)
          .firstOrNull
          ?.id;
      widget.database.setting('backup_rule').then((savedRule) {
        if (!mounted || savedRule == null) return;
        try {
          final rule = BackupRule.fromMap(
            Map<String, Object?>.from(jsonDecode(savedRule) as Map),
          );
          setState(() {
            backupDestinationId = rule.destinationAccountId;
            photos = rule.photos;
            videos = rule.videos;
            wifiOnly = rule.wifiOnly;
            chargingOnly = rule.chargingOnly;
            mobileDataAllowed = rule.mobileDataAllowed;
            scheduleMinutes = rule.scheduleMinutes;
            automaticBackup = rule.automatic;
            organizeByDate = rule.organizeByDate;
            organizeByAlbum = rule.organizeByAlbum;
            selectedAlbums = rule.albumNames;
          });
        } catch (_) {}
      });
    }
  }

  Future<void> _retryMigration(migrations.MigrationItem item) async {
    final sourceMatches = widget.accounts.where(
      (account) => account.id == item.sourceAccountId,
    );
    final destinationMatches = widget.accounts.where(
      (account) => account.id == item.destinationAccountId,
    );
    if (sourceMatches.isEmpty || destinationMatches.isEmpty) {
      setState(
        () => message =
            'Reconnect both source and destination accounts before retrying.',
      );
      return;
    }
    setState(() {
      busy = true;
      message = 'Resuming ${item.fileName}…';
    });
    final source = sourceMatches.first;
    final destination = destinationMatches.first;
    try {
      String? uploaded;
      late int size;
      late bool verified;
      if (item.isFolder) {
        final destinationService = ProviderRegistry.serviceFor(
          destination.provider,
        );
        uploaded = await destinationService.createFolder(
          destination,
          item.fileName,
          null,
        );
        if (uploaded == null) {
          throw StateError('Destination folder creation failed');
        }
        size = await _copyFolderTree(
          source,
          destination,
          item.sourcePath,
          uploaded,
        );
        final root = await destinationService.listFiles(destination, null);
        verified = root.any(
          (file) => file.id == uploaded && file.kind == CloudFileKind.folder,
        );
      } else {
        final localPath = await ProviderRegistry.serviceFor(source.provider)
            .downloadUrl(source, item.sourcePath);
        if (localPath == null) throw StateError('Source download failed');
        size = await File(localPath).length();
        uploaded = await ProviderRegistry.serviceFor(destination.provider)
            .uploadFile(destination, localPath, null);
        if (uploaded == null) throw StateError('Destination upload failed');
        final items = await ProviderRegistry.serviceFor(destination.provider)
            .listFiles(destination, null);
        final destinationSize = items
            .where((file) => file.id == uploaded)
            .map((file) => file.size)
            .firstOrNull;
        verified = destinationSize == size;
      }
      await widget.database.saveMigration(
        migrations.MigrationItem(
          id: item.id,
          sourceAccountId: item.sourceAccountId,
          destinationAccountId: item.destinationAccountId,
          sourcePath: item.sourcePath,
          destinationPath: uploaded,
          fileName: item.fileName,
          fileSize: size,
          status: verified
              ? migrations.MigrationStatus.completed
              : migrations.MigrationStatus.failed,
          verification: verified
              ? migrations.VerificationStatus.providerVerified
              : migrations.VerificationStatus.failed,
          createdAt: item.createdAt,
          error: verified
              ? null
              : 'Destination size verification failed during retry.',
          isFolder: item.isFolder,
        ),
      );
      if (!verified) {
        throw StateError('Destination size verification failed');
      }
      if (mounted) {
        setState(() => message = '${item.fileName} resumed and verified.');
      }
    } catch (error) {
      await widget.database.saveMigration(
        migrations.MigrationItem(
          id: item.id,
          sourceAccountId: item.sourceAccountId,
          destinationAccountId: item.destinationAccountId,
          sourcePath: item.sourcePath,
          destinationPath: item.destinationPath,
          fileName: item.fileName,
          fileSize: item.fileSize,
          status: migrations.MigrationStatus.failed,
          verification: migrations.VerificationStatus.failed,
          createdAt: item.createdAt,
          error: error.toString(),
          isFolder: item.isFolder,
        ),
      );
      if (mounted) setState(() => message = 'Resume failed: $error');
    } finally {
      final updated = await widget.database.migrations();
      if (mounted) {
        setState(() {
          busy = false;
          migrationHistory = updated;
        });
      }
    }
  }

  Future<void> _scanMedia() async {
    final destination =
        widget.accounts
            .where(
              (account) =>
                  account.connected && account.id == backupDestinationId,
            )
            .firstOrNull ??
        widget.accounts.where((account) => account.connected).firstOrNull;
    if (destination == null) {
      setState(() => message = 'Connect and select a destination account.');
      return;
    }
    final destinationService = ProviderRegistry.serviceFor(
      destination.provider,
    );
    setState(() => busy = true);
    final rule = BackupRule(
      destinationAccountId: destination.id,
      photos: photos,
      videos: videos,
      wifiOnly: wifiOnly,
      chargingOnly: chargingOnly,
      mobileDataAllowed: mobileDataAllowed,
      scheduleMinutes: scheduleMinutes,
      automatic: automaticBackup,
      organizeByDate: organizeByDate,
      organizeByAlbum: organizeByAlbum,
      albumNames: selectedAlbums,
    );
    await widget.database.saveSetting('backup_rule', jsonEncode(rule.toMap()));
    if (automaticBackup) {
      await Workmanager().registerPeriodicTask(
        'cloudpool.periodic.backup',
        cloudPoolBackupTask,
        frequency: Duration(
          minutes: scheduleMinutes < 15 ? 15 : scheduleMinutes,
        ),
        inputData: {
          'destinationAccountId': rule.destinationAccountId,
          'photos': rule.photos,
          'videos': rule.videos,
          'wifiOnly': rule.wifiOnly,
          'chargingOnly': rule.chargingOnly,
          'mobileDataAllowed': rule.mobileDataAllowed,
          'scheduleMinutes': rule.scheduleMinutes,
          'organizeByDate': rule.organizeByDate,
          'organizeByAlbum': rule.organizeByAlbum,
          'albumNames': rule.albumNames.join('|'),
        },
      );
    } else {
      await Workmanager().cancelByUniqueName('cloudpool.periodic.backup');
    }
    final jobs = await BackupService().discoverMedia(rule);
    final completedIds = (await widget.database.backupJobs())
        .where((job) => job.status == BackupStatus.completed)
        .map((job) => job.id)
        .toSet();
    final pendingJobs = jobs.where((job) => !completedIds.contains(job.id));
    for (final job in pendingJobs) {
      final allowed = await BackupService().networkAllowed(rule);
      if (!allowed) {
        await widget.database.saveBackupJob(job);
        continue;
      }
      final parentId = await _backupFolderForJob(
        destinationService,
        destination,
        job,
        rule,
      );
      final uploadedId = await destinationService.uploadFile(
        destination,
        job.localUri,
        parentId,
      );
      final completed = BackupJob(
        id: job.id,
        localUri: job.localUri,
        fileName: job.fileName,
        fileSize: job.fileSize,
        destinationAccountId: job.destinationAccountId,
        status: uploadedId == null
            ? BackupStatus.failed
            : BackupStatus.completed,
        attempt: 1,
        createdAt: job.createdAt,
        error: uploadedId == null ? 'Google Drive upload failed' : null,
        albumName: job.albumName,
      );
      await widget.database.saveBackupJob(completed);
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      message = pendingJobs.isEmpty
          ? 'No media found or media permission was not granted.'
          : '${pendingJobs.length} new media item(s) processed for backup; prior completed items were skipped.';
    });
  }

  Future<void> _chooseAlbums() async {
    final names = await BackupService().albumNames(
      photos: photos,
      videos: videos,
    );
    if (!mounted) return;
    final selection = Set<String>.from(selectedAlbums);
    final chosen = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Choose media albums'),
          content: SizedBox(
            width: 420,
            child: ListView(
              shrinkWrap: true,
              children: names
                  .map(
                    (name) => CheckboxListTile(
                      value: selection.contains(name),
                      title: Text(name),
                      onChanged: (value) => setDialogState(() {
                        if (value == true) {
                          selection.add(name);
                        } else {
                          selection.remove(name);
                        }
                      }),
                    ),
                  )
                  .toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, selection.toList()),
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    if (chosen != null) setState(() => selectedAlbums = chosen);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (widget.title == 'Transfers') ...[
            const SizedBox(height: 20),
            const Text(
              'Transfer queue and history',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            if (migrationHistory.isEmpty)
              const _EmptyCard(
                icon: Icons.swap_horiz,
                title: 'No transfers yet',
                subtitle:
                    'Paused and failed transfers will be saved here for retry.',
              )
            else
              ...migrationHistory.map(
                (item) => Card(
                  color: surface,
                  child: ListTile(
                    leading: Icon(
                      item.status == migrations.MigrationStatus.completed
                          ? Icons.check_circle_outline
                          : Icons.sync_problem_outlined,
                      color: item.status == migrations.MigrationStatus.completed
                          ? green
                          : Colors.amber,
                    ),
                    title: Text(item.fileName),
                    subtitle: Text(
                      '${item.status.name} · ${item.verification.name}${item.error == null ? '' : '\n${item.error}'}',
                    ),
                    isThreeLine: item.error != null,
                    trailing:
                        item.status == migrations.MigrationStatus.paused ||
                            item.status == migrations.MigrationStatus.failed
                        ? IconButton(
                            tooltip: 'Resume transfer',
                            onPressed: busy
                                ? null
                                : () => _retryMigration(item),
                            icon: const Icon(Icons.play_arrow),
                          )
                        : null,
                  ),
                ),
              ),
          ],
          if (widget.title == 'Backup') ...[
            DropdownButtonFormField<String>(
              initialValue: backupDestinationId,
              decoration: const InputDecoration(
                labelText: 'Destination cloud account',
                filled: true,
                fillColor: surface,
                border: OutlineInputBorder(),
              ),
              items: widget.accounts
                  .where((account) => account.connected)
                  .map(
                    (account) => DropdownMenuItem(
                      value: account.id,
                      child: Text('${account.provider.name}: ${account.email}'),
                    ),
                  )
                  .toList(),
              onChanged: (value) => setState(() => backupDestinationId = value),
            ),
            SwitchListTile(
              value: automaticBackup,
              onChanged: (value) async {
                setState(() => automaticBackup = value);
                if (!value) {
                  await Workmanager().cancelByUniqueName(
                    'cloudpool.periodic.backup',
                  );
                }
              },
              title: const Text('Enable automatic backup'),
              subtitle: const Text(
                'Runs in the background using the selected schedule.',
              ),
            ),
            SwitchListTile(
              value: photos,
              onChanged: (value) => setState(() => photos = value),
              title: const Text('Photos'),
            ),
            SwitchListTile(
              value: videos,
              onChanged: (value) => setState(() => videos = value),
              title: const Text('Videos'),
            ),
            SwitchListTile(
              value: organizeByAlbum,
              onChanged: (value) => setState(() => organizeByAlbum = value),
              title: const Text('Organize backup by album'),
            ),
            if (organizeByAlbum) ...[
              OutlinedButton.icon(
                onPressed: _chooseAlbums,
                icon: const Icon(Icons.collections_outlined),
                label: Text(
                  selectedAlbums.isEmpty
                      ? 'All albums'
                      : '${selectedAlbums.length} album(s) selected',
                ),
              ),
              const SizedBox(height: 8),
            ],
            SwitchListTile(
              value: organizeByDate,
              onChanged: (value) => setState(() => organizeByDate = value),
              title: const Text('Organize backup by year and month'),
              subtitle: const Text('Uses each media item’s capture date.'),
            ),
            SwitchListTile(
              value: wifiOnly,
              onChanged: (value) => setState(() => wifiOnly = value),
              title: const Text('Wi-Fi only'),
            ),
            SwitchListTile(
              value: mobileDataAllowed,
              onChanged: wifiOnly
                  ? null
                  : (value) => setState(() => mobileDataAllowed = value),
              title: const Text('Allow mobile data'),
            ),
            DropdownButtonFormField<int>(
              initialValue: scheduleMinutes,
              decoration: const InputDecoration(
                labelText: 'Backup frequency',
                filled: true,
                fillColor: surface,
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 60, child: Text('Every hour')),
                DropdownMenuItem(value: 360, child: Text('Every 6 hours')),
                DropdownMenuItem(value: 720, child: Text('Every 12 hours')),
                DropdownMenuItem(value: 1440, child: Text('Every 24 hours')),
              ],
              onChanged: (value) {
                if (value != null) setState(() => scheduleMinutes = value);
              },
            ),
            FilledButton.icon(
              onPressed: busy ? null : _scanMedia,
              icon: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.photo_library_outlined),
              label: Text(
                automaticBackup
                    ? 'Save backup settings and scan'
                    : 'Back up selected media now',
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 12),
              Text(message!, style: const TextStyle(color: Colors.white70)),
            ],
            const SizedBox(height: 20),
            const Text(
              'Backup history',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            FutureBuilder<List<BackupJob>>(
              future: widget.database.backupJobs(),
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator();
                }
                final jobs = snapshot.data ?? const <BackupJob>[];
                if (jobs.isEmpty) return const Text('No backups yet.');
                return Column(
                  children: jobs
                      .take(20)
                      .map(
                        (job) => ListTile(
                          leading: Icon(
                            job.status == BackupStatus.completed
                                ? Icons.check_circle_outline
                                : job.status == BackupStatus.failed
                                ? Icons.error_outline
                                : Icons.pending_outlined,
                            color: job.status == BackupStatus.failed
                                ? Colors.amber
                                : green,
                          ),
                          title: Text(job.fileName),
                          subtitle: Text(
                            '${job.status.name} · ${_formatBytes(job.fileSize)} · ${job.createdAt.toLocal()}',
                          ),
                        ),
                      )
                      .toList(),
                );
              },
            ),
          ],
          if (widget.title == 'Activity') ...[
            if (widget.operations.isEmpty)
              const _EmptyCard(
                icon: Icons.history,
                title: 'No activity recorded',
                subtitle: 'Account and upload operations appear here.',
              )
            else
              ...widget.operations.map(
                (event) => Card(
                  color: surface,
                  child: ListTile(
                    leading: Icon(
                      event.status == AuditStatus.completed
                          ? Icons.check_circle_outline
                          : Icons.pending_outlined,
                      color: green,
                    ),
                    title: Text(event.operation),
                    subtitle: Text(
                      event.fileName ??
                          event.destination ??
                          event.createdAt.toLocal().toString(),
                    ),
                  ),
                ),
              ),
          ],
          if (widget.title == 'Settings') ...[
            const Text(
              'Upload routing',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<RoutingStrategy>(
              initialValue: routing,
              decoration: const InputDecoration(
                filled: true,
                fillColor: surface,
                border: OutlineInputBorder(),
              ),
              items: RoutingStrategy.values
                  .map(
                    (strategy) => DropdownMenuItem(
                      value: strategy,
                      child: Text(strategy.name),
                    ),
                  )
                  .toList(),
              onChanged: (value) {
                if (value != null) {
                  setState(() => routing = value);
                  widget.database.saveSetting('routing_strategy', value.name);
                }
              },
            ),
            const SizedBox(height: 16),
            const _EmptyCard(
              icon: Icons.shield_outlined,
              title: 'Provider security',
              subtitle: 'Account credentials are managed through the platform provider. Original deletion always requires destination verification.',
            ),
            const SizedBox(height: 12),
            _IdentitySettingsCard(
              identity: identity,
              database: widget.database,
              googleDrive: GoogleDriveService(),
            ),
            const SizedBox(height: 12),
            ...ProviderRegistry.providers.map(
              (provider) => Card(
                color: surface,
                child: ListTile(
                  leading: Icon(
                    provider.supported
                        ? Icons.check_circle_outline
                        : Icons.block_outlined,
                    color: provider.supported ? green : Colors.amber,
                  ),
                  title: Text(provider.displayName),
                  subtitle: Text(provider.reason),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _IdentitySettingsCard extends StatefulWidget {
  const _IdentitySettingsCard({
    required this.identity,
    required this.database,
    required this.googleDrive,
  });
  final IdentityService identity;
  final DatabaseService database;
  final GoogleDriveService googleDrive;

  @override
  State<_IdentitySettingsCard> createState() => _IdentitySettingsCardState();
}

class _IdentitySettingsCardState extends State<_IdentitySettingsCard> {
  bool busy = false;
  String? message;

  Future<void> _syncCloudPoolData() async {
    setState(() => busy = true);
    try {
      final remote = await widget.identity.fetchSyncSnapshot('core-v1');
      final remoteAccounts = (remote?['accounts'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => CloudAccount.fromMap(Map<String, Object?>.from(row)));
      for (final account in remoteAccounts) {
        await widget.database.saveAccount(account);
      }
      final remoteOperations = (remote?['operations'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => AuditEvent.fromMap(Map<String, Object?>.from(row)));
      for (final event in remoteOperations) {
        await widget.database.saveOperation(event);
      }
      final remoteMigrations = (remote?['migrations'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (row) => migrations.MigrationItem.fromMap(
              Map<String, Object?>.from(row),
            ),
          );
      for (final item in remoteMigrations) {
        await widget.database.saveMigration(item);
      }
      final localBackupJobs = await widget.database.backupJobs();
      final localBackupIds = localBackupJobs.map((job) => job.id).toSet();
      final remoteBackupJobs = (remote?['backupJobs'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => BackupJob.fromSyncMap(Map<String, Object?>.from(row)));
      for (final job in remoteBackupJobs) {
        if (!localBackupIds.contains(job.id)) {
          await widget.database.saveBackupJob(job);
        }
      }
      final remoteSettings = remote?['settings'];
      if (remoteSettings is Map) {
        for (final entry in remoteSettings.entries) {
          if (entry.key is String && entry.value is String) {
            await widget.database.saveSetting(
              entry.key as String,
              entry.value as String,
            );
          }
        }
      }
      final accounts = await widget.database.accounts();
      final operations = await widget.database.operations();
      final migrationsList = await widget.database.migrations();
      final backupJobs = await widget.database.backupJobs();
      final settings = await widget.database.settings();
      await widget.identity.saveSyncSnapshot('core-v1', {
        'accounts': accounts.map((item) => item.toMap()).toList(),
        'operations': operations.map((item) => item.toMap()).toList(),
        'migrations': migrationsList.map((item) => item.toMap()).toList(),
        'backupJobs': backupJobs.map((item) => item.toSyncMap()).toList(),
        'settings': settings,
      });
      if (mounted) {
        setState(
          () => message = 'Accounts, transfer and backup history, and preferences synced. Reconnect cloud accounts on a new phone.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => message = 'Sync failed: $error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _authenticate(bool register) async {
    if (!widget.identity.configured) {
      setState(
        () => message = 'Configure SUPABASE_URL and SUPABASE_ANON_KEY to enable CloudPool login.',
      );
      return;
    }
    final email = TextEditingController();
    final password = TextEditingController();
    final values = await showDialog<(String, String)>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          register ? 'Create CloudPool account' : 'Sign in to CloudPool',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email'),
            ),
            TextField(
              controller: password,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, (email.text.trim(), password.text)),
            child: Text(register ? 'Register' : 'Sign in'),
          ),
        ],
      ),
    );
    email.dispose();
    password.dispose();
    if (values == null) return;
    setState(() => busy = true);
    try {
      final response = register
          ? await widget.identity.signUp(values.$1, values.$2)
          : await widget.identity.signIn(values.$1, values.$2);
      if (mounted) {
        setState(
          () => message = response?.user == null
              ? 'Check your email to finish account registration.'
              : 'Signed in as ${response!.user!.email}.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => message = 'Account request failed: $error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = widget.identity.currentUser;
    return Card(
      color: surface,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              user == null ? 'CloudPool account' : 'Signed in: ${user.email}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  message!,
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            const SizedBox(height: 8),
            if (user == null)
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: busy ? null : () => _authenticate(false),
                    child: const Text('Sign in'),
                  ),
                  FilledButton(
                    onPressed: busy ? null : () => _authenticate(true),
                    child: const Text('Register'),
                  ),
                ],
              )
            else
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: busy ? null : _syncCloudPoolData,
                    child: const Text('Sync CloudPool data'),
                  ),
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () async {
                            setState(() => busy = true);
                            String? googleSignOutError;
                            try {
                              await widget.googleDrive.signOut();
                            } catch (error, stackTrace) {
                              googleSignOutError = error.toString();
                              debugPrint(
                                '[CloudPool.GoogleSignIn] Sign-out failed: $error\n$stackTrace',
                              );
                            }
                            try {
                              await widget.identity.signOut();
                            } finally {
                              if (mounted) {
                                setState(() {
                                  busy = false;
                                  message = googleSignOutError == null
                                      ? 'Signed out of CloudPool and Google.'
                                      : 'CloudPool signed out, but Google could not be cleared: $googleSignOutError';
                                });
                              }
                            }
                          },
                    child: const Text('Sign out'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: 82,
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white10),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: green),
            const SizedBox(height: 7),
            Text(title, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: green),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, height: 1.35),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _providerLabel(CloudProvider provider) => switch (provider) {
  CloudProvider.googleDrive => 'Google Drive',
  CloudProvider.oneDrive => 'Microsoft OneDrive',
  CloudProvider.dropbox => 'Dropbox',
};

String? _fileMimeType(CloudFileItem file) {
  if (file.mimeType?.isNotEmpty == true) return file.mimeType;
  final extension = file.name.contains('.')
      ? file.name.split('.').last.toLowerCase()
      : '';
  return switch (extension) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'heic' => 'image/heic',
    'mp4' || 'm4v' => 'video/mp4',
    'mov' => 'video/quicktime',
    'mp3' => 'audio/mpeg',
    'm4a' => 'audio/mp4',
    'wav' => 'audio/wav',
    'pdf' => 'application/pdf',
    'txt' || 'md' || 'csv' || 'json' || 'xml' => 'text/plain',
    'doc' || 'docx' => 'application/msword',
    'xls' || 'xlsx' => 'application/vnd.ms-excel',
    'ppt' || 'pptx' => 'application/vnd.ms-powerpoint',
    _ => null,
  };
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 10 ? 0 : 1)} ${units[unit]}';
}
