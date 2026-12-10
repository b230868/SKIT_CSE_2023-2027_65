import 'dart:typed_data';

import 'package:prashikshan/features/industry/data/models/evaluation_model.dart';

import '../models/itr_model.dart';

class ItrValidationException implements Exception {
  final String message;
  const ItrValidationException(this.message);

  @override
  String toString() => 'ItrValidationException: $message';
}

class ItrStateException implements Exception {
  final String message;
  const ItrStateException(this.message);

  @override
  String toString() => 'ItrStateException: $message';
}

class ItrAuthorizationException implements Exception {
  final String message;
  const ItrAuthorizationException(this.message);

  @override
  String toString() => 'ItrAuthorizationException: $message';
}

class ItrValidator {
  ItrValidator._();

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static const int minWorkDescriptionLength = 20;
  static const int maxTextFieldLength = 10000;
  static const int maxZipBytes = 50 * 1024 * 1024;
  static const int maxPresentationBytes = 25 * 1024 * 1024;
  static const int maxCertificateBytes = 15 * 1024 * 1024;

  static const Set<String> allStatuses = {
    'draft',
    'submitted',
    'under_review',
    'changes_requested',
    'approved',
    'rejected',
    'verified',
  };

  static const Set<String> submittableStatuses = {
    'draft',
    'changes_requested',
    'rejected',
  };

  static const Set<String> finalizedStatuses = {
    'approved',
    'verified',
  };

  static const Set<String> reviewTargetStatuses = {
    'under_review',
    'changes_requested',
    'approved',
    'rejected',
    'verified',
  };

  static const Set<String> remarksRequiredStatuses = {
    'changes_requested',
    'rejected',
  };

  static const Set<String> validCertificateStatuses = {
    'pending',
    'uploaded',
    'verified',
    'rejected',
    'draft',
  };

  static const Map<String, Set<String>> _allowedTransitions = {
    'draft': {'draft', 'submitted'},
    'submitted': {
      'submitted',
      'under_review',
      'changes_requested',
      'approved',
      'rejected',
    },
    'under_review': {
      'under_review',
      'changes_requested',
      'approved',
      'rejected',
    },
    'changes_requested': {
      'changes_requested',
      'submitted',
      'under_review',
      'approved',
      'rejected',
    },
    'rejected': {
      'rejected',
      'submitted',
      'under_review',
      'changes_requested',
      'approved',
    },
    'approved': {'approved', 'verified'},
    'verified': {'verified'},
  };

  static bool isValidUuid(String? value) {
    if (value == null) return false;
    return _uuidRegex.hasMatch(value.trim());
  }

  static void requireUuid(String? value, String fieldName) {
    if (!isValidUuid(value)) {
      throw ItrValidationException('Invalid $fieldName identifier.');
    }
  }

  static String normalizeStatus(String status) => status.trim().toLowerCase();

  static void _validateSafePath(String path, String label) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      throw ItrValidationException('$label path cannot be empty.');
    }
    if (trimmed.contains('..') || trimmed.contains('\u0000')) {
      throw ItrValidationException('Invalid $label file path.');
    }
  }

  static String _stripQuery(String path) => path.split('?').first.trim().toLowerCase();

  static void validateFileExtension({
    required String fileName,
    required List<String> allowedExtensions,
    required String label,
  }) {
    _validateSafePath(fileName, label);
    final clean = _stripQuery(fileName);
    final matches = allowedExtensions.any(clean.endsWith);
    if (!matches) {
      throw ItrValidationException(
        '$label must have one of the following formats: ${allowedExtensions.join(', ')}.',
      );
    }
  }

  static void validateFileUpload({
    required String itrId,
    required String fileName,
    required Uint8List fileBytes,
    required List<String> allowedExtensions,
    required int maxBytes,
    required String label,
  }) {
    if (itrId.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier is required for file upload.');
    }
    validateFileExtension(
      fileName: fileName,
      allowedExtensions: allowedExtensions,
      label: label,
    );
    if (fileBytes.isEmpty) {
      throw ItrValidationException('$label file cannot be empty.');
    }
    if (fileBytes.lengthInBytes > maxBytes) {
      final maxMb = (maxBytes / (1024 * 1024)).round();
      throw ItrValidationException(
        '$label file exceeds maximum allowed size of $maxMb MB.',
      );
    }
  }

  static void validateSubmission(
    ItrModel itr, {
    bool requireDocuments = false,
  }) {
    if (itr.id.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier is required.');
    }
    if (itr.internshipId.trim().isEmpty) {
      throw const ItrValidationException('Associated internship identifier is required.');
    }
    if (itr.studentId.trim().isEmpty) {
      throw const ItrValidationException('Student identifier is required.');
    }

    final workDone = itr.workDone?.trim() ?? '';
    final content = itr.content?.trim() ?? '';
    final effectiveWork = workDone.isNotEmpty ? workDone : content;

    if (effectiveWork.isEmpty) {
      throw const ItrValidationException(
        'Work done description is required for ITR submission.',
      );
    }
    if (effectiveWork.length < minWorkDescriptionLength) {
      throw const ItrValidationException(
        'Work details must be at least 20 characters in length.',
      );
    }
    if (effectiveWork.length > maxTextFieldLength ||
        content.length > maxTextFieldLength ||
        (itr.keyLearnings?.length ?? 0) > maxTextFieldLength ||
        (itr.challengesFaced?.length ?? 0) > maxTextFieldLength) {
      throw const ItrValidationException(
        'Submitted ITR text exceeds maximum allowed length.',
      );
    }

    final zip = itr.projectZipPath?.trim();
    if (zip != null && zip.isNotEmpty) {
      validateFileExtension(
        fileName: zip,
        allowedExtensions: const ['.zip'],
        label: 'Project archive',
      );
    } else if (requireDocuments) {
      throw const ItrValidationException(
        'Project ZIP archive reference is required for ITR submission.',
      );
    }

    final ppt = itr.presentationPath?.trim();
    if (ppt != null && ppt.isNotEmpty) {
      validateFileExtension(
        fileName: ppt,
        allowedExtensions: const ['.ppt', '.pptx'],
        label: 'Presentation',
      );
    } else if (requireDocuments) {
      throw const ItrValidationException(
        'Project presentation (.ppt or .pptx) reference is required for ITR submission.',
      );
    }

    final cert = itr.certificateUrl?.trim();
    if (cert != null && cert.isNotEmpty) {
      validateFileExtension(
        fileName: cert,
        allowedExtensions: const ['.pdf', '.png', '.jpg', '.jpeg'],
        label: 'Certificate',
      );
    }

    final docPath = itr.documentPath?.trim();
    if (docPath != null && docPath.isNotEmpty) {
      _validateSafePath(docPath, 'Document');
    }
  }

  static void validateCanSubmitStatus(String currentStatus) {
    final normalized = normalizeStatus(currentStatus);
    if (normalized == 'submitted' || normalized == 'under_review') {
      throw const ItrStateException(
        'Duplicate submission blocked: this ITR has already been submitted and is awaiting review.',
      );
    }
    if (finalizedStatuses.contains(normalized)) {
      throw const ItrStateException(
        'Finalized ITR protection: approved or verified ITR submissions cannot be modified or resubmitted.',
      );
    }
    if (!submittableStatuses.contains(normalized)) {
      throw ItrStateException(
        'ITR cannot be submitted from current status "$currentStatus".',
      );
    }
  }

  static void validateStatusTransition({
    required String currentStatus,
    required String nextStatus,
  }) {
    final current = normalizeStatus(currentStatus);
    final next = normalizeStatus(nextStatus);

    if (!allStatuses.contains(current)) {
      throw ItrStateException('Unrecognized current ITR status "$currentStatus".');
    }
    if (!allStatuses.contains(next)) {
      throw ItrValidationException('Invalid target ITR status "$nextStatus".');
    }

    if (finalizedStatuses.contains(current) && !finalizedStatuses.contains(next)) {
      throw ItrStateException(
        'Approved or verified ITRs are finalized and cannot transition back to "$nextStatus".',
      );
    }

    final allowed = _allowedTransitions[current] ?? const <String>{};
    if (!allowed.contains(next)) {
      throw ItrStateException(
        'Invalid ITR status transition from "$currentStatus" to "$nextStatus".',
      );
    }
  }

  static void validateReview({
    required String targetStatus,
    required String remarks,
    String? currentStatus,
  }) {
    final target = normalizeStatus(targetStatus);
    if (!reviewTargetStatuses.contains(target)) {
      throw ItrValidationException(
        'Invalid review status "$targetStatus". Allowed values: ${reviewTargetStatuses.join(', ')}.',
      );
    }
    if (remarksRequiredStatuses.contains(target) && remarks.trim().isEmpty) {
      throw const ItrValidationException(
        'Reviewer remarks are mandatory when rejecting an ITR or requesting changes.',
      );
    }
    if (remarks.length > 2000) {
      throw const ItrValidationException(
        'Reviewer remarks cannot exceed 2000 characters.',
      );
    }
    if (currentStatus != null) {
      validateStatusTransition(currentStatus: currentStatus, nextStatus: target);
    }
  }

  static void validateCertificateStatus(
    String status, {
    String? certificateUrl,
  }) {
    final normalized = normalizeStatus(status);
    if (!validCertificateStatuses.contains(normalized)) {
      throw ItrValidationException(
        'Invalid certificate status "$status".',
      );
    }
    if (certificateUrl != null && certificateUrl.trim().isNotEmpty) {
      validateFileExtension(
        fileName: certificateUrl,
        allowedExtensions: const ['.pdf', '.png', '.jpg', '.jpeg'],
        label: 'Certificate',
      );
    }
  }

  static void validateEvaluation(EvaluationModel evaluation) {
    if (evaluation.itrId.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier is required for evaluation.');
    }
    if (evaluation.internshipId.trim().isEmpty) {
      throw const ItrValidationException('Internship identifier is required for evaluation.');
    }
    if (evaluation.studentId.trim().isEmpty) {
      throw const ItrValidationException('Student identifier is required for evaluation.');
    }

    void checkScore(double score, String label) {
      if (score.isNaN || score < 0 || score > 25) {
        throw ItrValidationException('$label must be between 0 and 25.');
      }
    }

    checkScore(evaluation.technicalScore, 'Technical score');
    checkScore(evaluation.workQualityScore, 'Work quality score');
    checkScore(evaluation.punctualityScore, 'Punctuality score');
    checkScore(evaluation.presentationScore, 'Presentation score');

    validateCertificateStatus(evaluation.certificateStatus);
  }
}
