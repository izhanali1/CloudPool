class DeletionApproval {
  static bool canApprove({
    required bool destinationExists,
    required bool destinationVerified,
  }) =>
      destinationExists &&
      destinationVerified;
}
