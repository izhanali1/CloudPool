class GmailAttachment {
  const GmailAttachment({
    required this.id,
    required this.messageId,
    required this.attachmentId,
    required this.fileName,
    required this.mimeType,
    required this.size,
    required this.receivedAt,
    this.subject,
    this.sender,
  });

  final String id;
  final String messageId;
  final String attachmentId;
  final String fileName;
  final String mimeType;
  final int size;
  final DateTime receivedAt;
  final String? subject;
  final String? sender;
}
