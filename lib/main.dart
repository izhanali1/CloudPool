import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:workmanager/workmanager.dart';

import 'dart:io';

import 'models/audit_event.dart';
import 'models/cloud_account.dart';
import 'models/backup_models.dart';
import 'models/cloud_file.dart';
import 'models/migration_models.dart' as migrations;
import 'services/database_service.dart';
import 'services/deletion_approval.dart';
import 'services/google_drive_service.dart';
import 'services/storage_service.dart';
import 'services/identity_service.dart';
import 'services/backup_service.dart';
import 'services/analytics_service.dart';
import 'services/provider_registry.dart';
import 'services/oauth_provider_service.dart';

const cloudPoolBackupTask = 'cloudpool.backup';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    if (taskName == cloudPoolBackupTask) {
      final destinationId = inputData?['destinationAccountId'] as String?;
      if (destinationId == null) return false;
      final database = DatabaseService();
      final googleDrive = GoogleDriveService();
      await googleDrive.initialize();
      final accounts = await database.accounts();
      final destinationMatches = accounts.where(
        (account) =>
            account.id == destinationId &&
            account.provider == CloudProvider.googleDrive,
      );
      if (destinationMatches.isEmpty) return false;
      final destination = destinationMatches.first;

      final rule = BackupRule(
        destinationAccountId: destinationId,
        photos: inputData?['photos'] as bool? ?? true,
        videos: inputData?['videos'] as bool? ?? true,
        wifiOnly: inputData?['wifiOnly'] as bool? ?? true,
        chargingOnly: inputData?['chargingOnly'] as bool? ?? false,
        mobileDataAllowed: inputData?['mobileDataAllowed'] as bool? ?? false,
        scheduleMinutes: inputData?['scheduleMinutes'] as int? ?? 60,
      );
      if (!await BackupService().networkAllowed(rule)) return true;

      final jobs = await BackupService().discoverMedia(rule);
      for (final job in jobs) {
        final uploadedId = await googleDrive.uploadFile(
          destination,
          job.localUri,
          null,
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
            error: uploadedId == null ? 'Google Drive upload failed' : null,
          ),
        );
      }
      return true;
    }
    return false;
  });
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
    try {
      loadedAccounts = await database.accounts();
      loadedOperations = await database.operations();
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
    } catch (error) {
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
        accounts.removeWhere((item) => item.provider == provider);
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
          'Disconnect ${account.email}? Existing migration and audit records stay available.',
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
    await database.removeAccount(account.id);
    setState(() => accounts.removeWhere((item) => item.id == account.id));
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
    final destination = storageService.selectDestination(
      accounts,
      fileSize,
      strategy,
    );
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
      uploadedId = await googleDrive.uploadFile(destination, file.path!, null);
      if (uploadedId == null) throw Exception('Google rejected the upload');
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
        storageService: storageService,
        onUpload: _pickAndRouteUpload,
        onAddAccount: _chooseProviderAccount,
        onRescue: () => setState(() => selectedIndex = 3),
      ),
      _AccountsPage(
        accounts: accounts,
        onAdd: _chooseProviderAccount,
        onDisconnect: _disconnectAccount,
      ),
      _FilesPage(
        accounts: accounts,
        googleDrive: googleDrive,
        onUpload: _pickAndRouteUpload,
      ),
      const _RescuePage(),
      _MorePage(
        accounts: accounts,
        operations: operations,
        database: database,
        onAddAccount: _chooseProviderAccount,
      ),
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
    required this.storageService,
    required this.onUpload,
    required this.onAddAccount,
    required this.onRescue,
  });

  final List<CloudAccount> accounts;
  final List<AuditEvent> operations;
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
  });

  final List<CloudAccount> accounts;
  final VoidCallback onAdd;
  final ValueChanged<CloudAccount> onDisconnect;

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
                        IconButton(
                          tooltip: 'Disconnect',
                          onPressed: () => onDisconnect(account),
                          icon: const Icon(Icons.link_off),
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
    required this.onUpload,
  });

  final List<CloudAccount> accounts;
  final GoogleDriveService googleDrive;
  final VoidCallback onUpload;

  @override
  State<_FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<_FilesPage> {
  String query = '';
  CloudAccount? selectedAccount;
  String? parentId;
  List<CloudFileItem> remoteFiles = [];
  bool loading = false;

  Future<void> _browse(CloudAccount account, [String? folderId]) async {
    setState(() {
      selectedAccount = account;
      parentId = folderId;
      loading = true;
      remoteFiles = [];
    });
    try {
      final files = await widget.googleDrive.listFiles(account, folderId);
      if (!mounted) return;
      setState(() {
        remoteFiles = files;
        loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to browse Google Drive: $error')),
      );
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
    await widget.googleDrive.createFolder(selectedAccount!, name, parentId);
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
    await widget.googleDrive.renameItem(selectedAccount!, file.id, name);
    await _browse(selectedAccount!, parentId);
  }

  Future<void> _delete(CloudFileItem file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete item'),
        content: Text('Delete ${file.name} from Google Drive?'),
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
    await widget.googleDrive.deleteItem(selectedAccount!, file.id);
    await _browse(selectedAccount!, parentId);
  }

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = query.trim().toLowerCase();
    final matches = widget.accounts
        .where(
          (account) =>
              normalizedQuery.isEmpty ||
              account.displayName.toLowerCase().contains(normalizedQuery) ||
              account.email.toLowerCase().contains(normalizedQuery),
        )
        .toList();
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
            hintText: 'Search connected accounts',
            prefixIcon: const Icon(Icons.search),
            filled: true,
            fillColor: surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
          onChanged: (value) => setState(() => query = value),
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
        if (selectedAccount != null) ...[
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${selectedAccount!.displayName} files',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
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
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (remoteFiles.isEmpty)
            const _EmptyCard(
              icon: Icons.folder_open,
              title: 'This folder is empty',
              subtitle: 'Create a folder or upload a local file.',
            )
          else
            ...remoteFiles.map(
              (file) => Card(
                color: surface,
                child: ListTile(
                  leading: Icon(
                    file.kind == CloudFileKind.folder
                        ? Icons.folder
                        : Icons.insert_drive_file_outlined,
                    color: green,
                  ),
                  title: Text(file.name),
                  subtitle: Text(
                    file.kind == CloudFileKind.folder
                        ? 'Folder'
                        : _formatBytes(file.size),
                  ),
                  onTap: file.kind == CloudFileKind.folder
                      ? () => _browse(selectedAccount!, file.id)
                      : null,
                  trailing: PopupMenuButton<String>(
                    onSelected: (value) async {
                      if (value == 'rename') {
                        await _rename(file);
                      } else if (value == 'delete') {
                        await _delete(file);
                      } else if (value == 'download') {
                        final path = await widget.googleDrive.downloadUrl(
                          selectedAccount!,
                          file.id,
                        );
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
                      }
                    },
                    itemBuilder: (context) => [
                      if (file.kind == CloudFileKind.file)
                        const PopupMenuItem(
                          value: 'download',
                          child: Text('Download'),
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
      ],
    );
  }
}

class _RescuePage extends StatefulWidget {
  const _RescuePage();

  @override
  State<_RescuePage> createState() => _RescuePageState();
}

class _RescuePageState extends State<_RescuePage> {
  bool scanning = false;
  String? result;

  Future<void> _scanGmail() async {
    setState(() {
      scanning = true;
      result = null;
    });
    try {
      final summary = await GoogleDriveService().gmailStorageSummary();
      if (!mounted) return;
      setState(() {
        result = summary.$1 == 0
            ? 'No Gmail messages found or authorization was not granted.'
            : '${summary.$1} messages found, approximately ${_formatBytes(summary.$2)}.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => result = 'Gmail scan failed: $error');
    } finally {
      if (mounted) setState(() => scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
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
        if (result != null) ...[
          const SizedBox(height: 12),
          Text(result!, style: const TextStyle(color: Colors.white70)),
        ],
        const SizedBox(height: 16),
        FilledButton.tonal(
          onPressed: () => _openApprovalDemo(context),
          child: const Text('Review deletion safety workflow'),
        ),
      ],
    );
  }

  void _openApprovalDemo(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => const _DeletionApprovalDialog(),
    );
  }
}

class _DeletionApprovalDialog extends StatefulWidget {
  const _DeletionApprovalDialog();

  @override
  State<_DeletionApprovalDialog> createState() =>
      _DeletionApprovalDialogState();
}

class _DeletionApprovalDialogState extends State<_DeletionApprovalDialog> {
  bool destinationExists = false;
  bool destinationVerified = false;

  @override
  Widget build(BuildContext context) {
    final approved = DeletionApproval.canApprove(
      destinationExists: destinationExists,
      destinationVerified: destinationVerified,
    );
    return AlertDialog(
      title: const Text('Approve original deletion'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'This workflow deletes only one explicitly approved item.',
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Destination copy exists'),
            value: destinationExists,
            onChanged: (value) => setState(() => destinationExists = value),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Destination copy verified'),
            value: destinationVerified,
            onChanged: destinationExists
                ? (value) => setState(() => destinationVerified = value)
                : null,
          ),
          if (!approved)
            const Text(
              'Deletion remains disabled until both checks pass.',
              style: TextStyle(color: Colors.amber),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: approved
              ? () {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'No deletion executed. Connect provider API for live operation.',
                      ),
                    ),
                  );
                }
              : null,
          child: const Text('Approve one item'),
        ),
      ],
    );
  }
}

class _MorePage extends StatelessWidget {
  const _MorePage({
    required this.accounts,
    required this.operations,
    required this.database,
    required this.onAddAccount,
  });

  final List<CloudAccount> accounts;
  final List<AuditEvent> operations;
  final DatabaseService database;
  final VoidCallback onAddAccount;

  @override
  Widget build(BuildContext context) {
    final items = [
      ('Transfers', Icons.swap_horiz, 'Provider-to-provider migration'),
      ('Backup', Icons.backup_outlined, 'Phone photo and video backup'),
      ('Analytics', Icons.analytics_outlined, 'Usage and cleanup analysis'),
      ('Activity', Icons.history, 'Migration and audit center'),
      ('Settings', Icons.settings_outlined, 'Routing and security'),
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
  bool deleteSourceAfterTransfer = false;
  int scheduleMinutes = 60;
  RoutingStrategy routing = RoutingStrategy.maximumAvailable;
  bool busy = false;
  String? message;
  CloudAccount? transferSource;
  CloudAccount? transferDestination;
  final transferFileId = TextEditingController();
  final googleDrive = GoogleDriveService();

  @override
  void dispose() {
    transferFileId.dispose();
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
  }

  Future<void> _scanMedia() async {
    final destinationMatches = widget.accounts.where(
      (account) => account.provider == CloudProvider.googleDrive,
    );
    if (destinationMatches.isEmpty) {
      setState(() => message = 'Connect a destination account first.');
      return;
    }
    final destination = destinationMatches.first;
    setState(() => busy = true);
    final rule = BackupRule(
      destinationAccountId: destination.id,
      photos: photos,
      videos: videos,
      wifiOnly: wifiOnly,
      chargingOnly: chargingOnly,
      mobileDataAllowed: mobileDataAllowed,
      scheduleMinutes: scheduleMinutes,
    );
    await Workmanager().registerPeriodicTask(
      'cloudpool.periodic.backup',
      cloudPoolBackupTask,
      frequency: Duration(minutes: scheduleMinutes < 15 ? 15 : scheduleMinutes),
      inputData: {
        'destinationAccountId': rule.destinationAccountId,
        'photos': rule.photos,
        'videos': rule.videos,
        'wifiOnly': rule.wifiOnly,
        'chargingOnly': rule.chargingOnly,
        'mobileDataAllowed': rule.mobileDataAllowed,
        'scheduleMinutes': rule.scheduleMinutes,
      },
    );
    final jobs = await BackupService().discoverMedia(rule);
    for (final job in jobs) {
      final allowed = await BackupService().networkAllowed(rule);
      if (!allowed) {
        await widget.database.saveBackupJob(job);
        continue;
      }
      final uploadedId = await googleDrive.uploadFile(
        destination,
        job.localUri,
        null,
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
      );
      await widget.database.saveBackupJob(completed);
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      message = jobs.isEmpty
          ? 'No media found or media permission was not granted.'
          : '${jobs.length} media item(s) processed for backup.';
    });
  }

  Future<void> _runTransfer() async {
    final source = transferSource;
    final destination = transferDestination;
    final fileId = transferFileId.text.trim();
    if (source == null || destination == null || fileId.isEmpty) {
      setState(
        () => message = 'Select source, destination, and enter a file ID.',
      );
      return;
    }
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final localPath = await googleDrive.downloadUrl(source, fileId);
      if (localPath == null) {
        throw Exception('Source file could not be downloaded');
      }
      final uploadedId = await googleDrive.uploadFile(
        destination,
        localPath,
        null,
      );
      if (uploadedId == null) throw Exception('Destination upload failed');
      final localSize = await File(localPath).length();
      final destinationSize = await googleDrive.fileSize(
        destination,
        uploadedId,
      );
      final verification = localSize == destinationSize
          ? migrations.VerificationStatus.providerVerified
          : migrations.VerificationStatus.failed;
      if (verification != migrations.VerificationStatus.providerVerified) {
        throw Exception(
          'Destination verification failed: source and destination sizes differ.',
        );
      }
      if (deleteSourceAfterTransfer) {
        if (!mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Delete original?'),
            content: const Text(
              'The copy exists and size verification passed. Delete only this source file?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Keep original'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Delete original'),
              ),
            ],
          ),
        );
        if (confirmed == true) {
          await googleDrive.deleteItem(source, fileId);
        }
      }
      final item = migrations.MigrationItem(
        id: 'migration-${DateTime.now().microsecondsSinceEpoch}',
        sourceAccountId: source.id,
        destinationAccountId: destination.id,
        sourcePath: fileId,
        destinationPath: uploadedId,
        fileName: localPath.split(Platform.pathSeparator).last,
        fileSize: localSize,
        status: migrations.MigrationStatus.completed,
        verification: verification,
        createdAt: DateTime.now(),
      );
      await widget.database.saveMigration(item);
      if (!mounted) return;
      setState(() {
        busy = false;
        message = 'Transfer completed and destination copy verified.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        busy = false;
        message = 'Transfer failed: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (widget.title == 'Transfers') ...[
            const _EmptyCard(
              icon: Icons.swap_horiz,
              title: 'Provider transfer',
              subtitle: 'Choose a destination account, then migrate individual files with verification before deletion.',
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<CloudAccount>(
              initialValue: transferSource,
              decoration: const InputDecoration(
                labelText: 'Source Google account',
                filled: true,
                fillColor: surface,
                border: OutlineInputBorder(),
              ),
              items: widget.accounts
                  .map(
                    (account) => DropdownMenuItem(
                      value: account,
                      child: Text(account.email),
                    ),
                  )
                  .toList(),
              onChanged: (value) => setState(() => transferSource = value),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<CloudAccount>(
              initialValue: transferDestination,
              decoration: const InputDecoration(
                labelText: 'Destination Google account',
                filled: true,
                fillColor: surface,
                border: OutlineInputBorder(),
              ),
              items: widget.accounts
                  .map(
                    (account) => DropdownMenuItem(
                      value: account,
                      child: Text(account.email),
                    ),
                  )
                  .toList(),
              onChanged: (value) => setState(() => transferDestination = value),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: transferFileId,
              decoration: const InputDecoration(
                labelText: 'Source file ID',
                hintText: 'Copy the file ID from Google Drive',
                filled: true,
                fillColor: surface,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: deleteSourceAfterTransfer,
              onChanged: (value) =>
                  setState(() => deleteSourceAfterTransfer = value),
              title: const Text('Delete original after verification'),
              subtitle: const Text(
                'Requires a confirmation dialog before source deletion.',
              ),
            ),
            FilledButton.icon(
              onPressed: busy ? null : _runTransfer,
              icon: const Icon(Icons.file_copy_outlined),
              label: const Text('Transfer file'),
            ),
            if (message != null) ...[
              const SizedBox(height: 12),
              Text(message!, style: const TextStyle(color: Colors.white70)),
            ],
          ],
          if (widget.title == 'Backup') ...[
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
              label: const Text('Scan and queue media'),
            ),
            if (message != null) ...[
              const SizedBox(height: 12),
              Text(message!, style: const TextStyle(color: Colors.white70)),
            ],
          ],
          if (widget.title == 'Analytics') ...[
            _AnalyticsContent(accounts: widget.accounts),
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

class _AnalyticsContent extends StatelessWidget {
  const _AnalyticsContent({required this.accounts});

  final List<CloudAccount> accounts;

  @override
  Widget build(BuildContext context) {
    final analytics = AnalyticsService();
    final totals = analytics.sizeByProvider(accounts);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _EmptyCard(
          icon: Icons.analytics_outlined,
          title: 'Storage overview',
          subtitle: 'Provider usage is calculated from connected account storage quotas.',
        ),
        const SizedBox(height: 12),
        if (totals.isEmpty)
          const Text('No provider usage data available.')
        else
          ...totals.entries.map(
            (entry) => Card(
              color: surface,
              child: ListTile(
                title: Text(entry.key),
                trailing: Text(_formatBytes(entry.value)),
              ),
            ),
          ),
      ],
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
