enum AuditStatus { pending, completed, failed, cancelled }
enum VerificationStatus { notStarted, verified, failed }

class AuditEvent {
  const AuditEvent({
    required this.id,
    required this.operation,
    required this.status,
    required this.verification,
    required this.createdAt,
    this.source,
    this.destination,
    this.fileName,
    this.fileSize,
    this.error,
  });

  final String id;
  final String operation;
  final AuditStatus status;
  final VerificationStatus verification;
  final DateTime createdAt;
  final String? source;
  final String? destination;
  final String? fileName;
  final int? fileSize;
  final String? error;

  Map<String, Object?> toMap() => {
        'id': id,
        'operation': operation,
        'status': status.name,
        'verification': verification.name,
        'createdAt': createdAt.toIso8601String(),
        'source': source,
        'destination': destination,
        'fileName': fileName,
        'fileSize': fileSize,
        'error': error,
      };

  factory AuditEvent.fromMap(Map<String, Object?> map) => AuditEvent(
        id: map['id'] as String,
        operation: map['operation'] as String,
        status: AuditStatus.values.byName(map['status'] as String),
        verification: VerificationStatus.values
            .byName(map['verification'] as String),
        createdAt: DateTime.parse(map['createdAt'] as String),
        source: map['source'] as String?,
        destination: map['destination'] as String?,
        fileName: map['fileName'] as String?,
        fileSize: map['fileSize'] as int?,
        error: map['error'] as String?,
      );
}
