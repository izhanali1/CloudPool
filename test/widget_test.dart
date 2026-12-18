import 'package:flutter_test/flutter_test.dart';
import 'package:cloudpool/main.dart';
import 'package:cloudpool/models/cloud_account.dart';
import 'package:cloudpool/services/storage_service.dart';
import 'package:cloudpool/models/migration_models.dart';
import 'package:cloudpool/services/migration_service.dart';

void main() {
  testWidgets('CloudPool dashboard loads', (WidgetTester tester) async {
    await tester.pumpWidget(const CloudPoolApp());
    await tester.pumpAndSettle();

    expect(find.text('CloudPool'), findsOneWidget);
    expect(find.text('TOTAL STORAGE'), findsOneWidget);
  });

  test('routing selects account with most available space', () {
    const small = CloudAccount(
      id: 'small',
      provider: CloudProvider.googleDrive,
      email: 'small@example.com',
      displayName: 'Small',
      usedBytes: 80,
      totalBytes: 100,
      connected: true,
    );
    const large = CloudAccount(
      id: 'large',
      provider: CloudProvider.googleDrive,
      email: 'large@example.com',
      displayName: 'Large',
      usedBytes: 20,
      totalBytes: 100,
      connected: true,
    );

    final selected = StorageService().selectDestination(
      const [small, large],
      10,
      RoutingStrategy.maximumAvailable,
    );

    expect(selected?.id, 'large');
  });

  test('storage totals remain independent per account', () {
    const accounts = [
      CloudAccount(
        id: 'a',
        provider: CloudProvider.googleDrive,
        email: 'a@example.com',
        displayName: 'A',
        usedBytes: 25,
        totalBytes: 100,
        connected: true,
      ),
      CloudAccount(
        id: 'b',
        provider: CloudProvider.googleDrive,
        email: 'b@example.com',
        displayName: 'B',
        usedBytes: 40,
        totalBytes: 200,
        connected: true,
      ),
    ];

    final service = StorageService();
    expect(service.totalUsed(accounts), 65);
    expect(service.totalCapacity(accounts), 300);
  });

  test('migration verification rejects size mismatch', () {
    final result = MigrationService().verify(
      sourceSize: 100,
      destinationSize: 99,
      sourceSha256: null,
      destinationSha256: null,
    );
    expect(result, VerificationStatus.failed);
  });

  test('migration verification accepts matching provider metadata', () {
    final result = MigrationService().verify(
      sourceSize: 100,
      destinationSize: 100,
      sourceSha256: null,
      destinationSha256: null,
    );
    expect(result, VerificationStatus.providerVerified);
  });
}
