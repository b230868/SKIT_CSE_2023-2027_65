import 'dart:typed_data';

import 'package:prashikshan/features/industry/data/models/evaluation_model.dart';

import '../models/itr_model.dart';
import '../repositories/itr_repository.dart';
import '../repositories/itr_repository_provider.dart';
import '../validators/itr_validator.dart';

class ItrService {
  final ItrRepository repository;

  ItrService([ItrRepository? repo]) : repository = repo ?? itrRepository;

  Future<List<ItrModel>> getItrs() {
    return repository.getItrs();
  }

  Future<ItrModel?> getItrById(String id) async {
    if (id.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier cannot be empty.');
    }
    return repository.getItrById(id.trim());
  }

  Future<void> submitItr(ItrModel itr) async {
    ItrValidator.validateSubmission(itr);
    return repository.submitItr(itr);
  }

  Future<void> updateItrStatus(String id, String status) async {
    if (id.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier cannot be empty.');
    }
    final normalized = ItrValidator.normalizeStatus(status);
    if (!ItrValidator.allStatuses.contains(normalized)) {
      throw ItrValidationException('Invalid ITR status "$status".');
    }
    return repository.updateItrStatus(id.trim(), normalized);
  }

  Future<String> uploadProjectZip({
    required String itrId,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    ItrValidator.validateFileUpload(
      itrId: itrId,
      fileName: fileName,
      fileBytes: fileBytes,
      allowedExtensions: const ['.zip'],
      maxBytes: ItrValidator.maxZipBytes,
      label: 'Project archive',
    );
    return repository.uploadProjectZip(
      itrId: itrId,
      fileName: fileName,
      fileBytes: fileBytes,
    );
  }

  Future<String> uploadProjectPresentation({
    required String itrId,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    ItrValidator.validateFileUpload(
      itrId: itrId,
      fileName: fileName,
      fileBytes: fileBytes,
      allowedExtensions: const ['.ppt', '.pptx'],
      maxBytes: ItrValidator.maxPresentationBytes,
      label: 'Presentation',
    );
    return repository.uploadProjectPresentation(
      itrId: itrId,
      fileName: fileName,
      fileBytes: fileBytes,
    );
  }

  Future<String> uploadCertificate({
    required String itrId,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    ItrValidator.validateFileUpload(
      itrId: itrId,
      fileName: fileName,
      fileBytes: fileBytes,
      allowedExtensions: const ['.pdf', '.png', '.jpg', '.jpeg'],
      maxBytes: ItrValidator.maxCertificateBytes,
      label: 'Certificate',
    );
    return repository.uploadCertificate(
      itrId: itrId,
      fileName: fileName,
      fileBytes: fileBytes,
    );
  }

  Future<String?> getFileUrl(String filePath) async {
    if (filePath.trim().isEmpty) {
      throw const ItrValidationException('File path cannot be empty.');
    }
    return repository.getFileUrl(filePath);
  }

  Future<void> deleteFile(String filePath) async {
    if (filePath.trim().isEmpty) {
      throw const ItrValidationException('File path cannot be empty.');
    }
    return repository.deleteFile(filePath);
  }

  Future<List<ItrModel>> getIndustryItrs() {
    return repository.getIndustryItrs();
  }

  Future<ItrModel?> getItrByInternshipId(String internshipId) async {
    if (internshipId.trim().isEmpty) {
      throw const ItrValidationException('Internship identifier cannot be empty.');
    }
    return repository.getItrByInternshipId(internshipId.trim());
  }

  Future<void> reviewItr({
    required String itrId,
    required String status,
    required String remarks,
    String? reviewerName,
  }) async {
    if (itrId.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier is required for review.');
    }
    ItrValidator.validateReview(targetStatus: status, remarks: remarks);
    return repository.reviewItr(
      itrId: itrId.trim(),
      status: ItrValidator.normalizeStatus(status),
      remarks: remarks.trim(),
      reviewerName: reviewerName?.trim(),
    );
  }

  Future<void> saveEvaluation(EvaluationModel evaluation) async {
    ItrValidator.validateEvaluation(evaluation);
    return repository.saveEvaluation(evaluation);
  }

  Future<EvaluationModel?> getEvaluationByItrId(String itrId) async {
    if (itrId.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier cannot be empty.');
    }
    return repository.getEvaluationByItrId(itrId.trim());
  }

  Future<void> updateCertificateStatus({
    required String itrId,
    required String status,
    String? certificateUrl,
  }) async {
    if (itrId.trim().isEmpty) {
      throw const ItrValidationException('ITR identifier cannot be empty.');
    }
    ItrValidator.validateCertificateStatus(
      status,
      certificateUrl: certificateUrl,
    );
    return repository.updateCertificateStatus(
      itrId: itrId.trim(),
      status: ItrValidator.normalizeStatus(status),
      certificateUrl: certificateUrl?.trim(),
    );
  }
}
