import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models/itr_model.dart';
import '../../data/services/itr_service.dart';

class ItrSubmissionScreen extends StatefulWidget {
  final ItrModel itr;
  final ItrService itrService;

  const ItrSubmissionScreen({
    super.key,
    required this.itr,
    required this.itrService,
  });

  @override
  State<ItrSubmissionScreen> createState() => _ItrSubmissionScreenState();
}

class _ItrSubmissionScreenState extends State<ItrSubmissionScreen> {
  late final TextEditingController _contentController;
  late final TextEditingController _workDoneController;
  late final TextEditingController _technologiesController;
  late final TextEditingController _learningsController;
  late final TextEditingController _challengesController;

  PlatformFile? _projectZipFile;
  PlatformFile? _presentationFile;
  PlatformFile? _certificateFile;

  Uint8List? _projectZipBytes;
  Uint8List? _presentationBytes;
  Uint8List? _certificateBytes;

  bool _submitting = false;

  @override
  void initState() {
    super.initState();

    _contentController = TextEditingController(text: widget.itr.content ?? '');
    _workDoneController = TextEditingController(
      text: widget.itr.workDone ?? '',
    );
    _technologiesController = TextEditingController(
      text: widget.itr.technologiesUsed ?? '',
    );
    _learningsController = TextEditingController(
      text: widget.itr.keyLearnings ?? '',
    );
    _challengesController = TextEditingController(
      text: widget.itr.challengesFaced ?? '',
    );
  }

  @override
  void dispose() {
    _contentController.dispose();
    _workDoneController.dispose();
    _technologiesController.dispose();
    _learningsController.dispose();
    _challengesController.dispose();
    super.dispose();
  }

  static const int _maxZipBytes = 50 * 1024 * 1024; // 50 MB
  static const int _maxPptBytes = 25 * 1024 * 1024; // 25 MB
  static const int _maxCertBytes = 15 * 1024 * 1024; // 15 MB

  Future<void> _pickProjectZip() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );

      if (result.isEmpty) return;

      final file = result.single;
      final Uint8List bytes = await file.readAsBytes();

      if (bytes.lengthInBytes > _maxZipBytes) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'ZIP file exceeds the maximum allowed size of 50 MB.',
            ),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      if (!mounted) return;

      setState(() {
        _projectZipFile = file;
        _projectZipBytes = bytes;
      });
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Unable to select ZIP file: $e')));
    }
  }

  Future<void> _pickPresentation() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['ppt', 'pptx'],
      );

      if (result.isEmpty) return;

      final file = result.single;
      final Uint8List bytes = await file.readAsBytes();

      if (bytes.lengthInBytes > _maxPptBytes) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Presentation exceeds the maximum allowed size of 25 MB.',
            ),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      if (!mounted) return;

      setState(() {
        _presentationFile = file;
        _presentationBytes = bytes;
      });
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to select presentation: $e')),
      );
    }
  }

  Future<void> _pickCertificate() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'png', 'jpg', 'jpeg'],
      );

      if (result.isEmpty) return;

      final file = result.single;
      final Uint8List bytes = await file.readAsBytes();

      if (bytes.lengthInBytes > _maxCertBytes) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Certificate exceeds the maximum allowed size of 15 MB.',
            ),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      if (!mounted) return;

      setState(() {
        _certificateFile = file;
        _certificateBytes = bytes;
      });
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to select certificate: $e')),
      );
    }
  }

  Future<void> _submitItr() async {
    final summaryText = _contentController.text.trim();
    final workDoneText = _workDoneController.text.trim();
    final effectiveText = workDoneText.isNotEmpty ? workDoneText : summaryText;

    if (effectiveText.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter your internship work details.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (effectiveText.length < 20) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Work details must be at least 20 characters in length.',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_projectZipFile == null && widget.itr.projectZipPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please upload your project ZIP file (.zip).'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_presentationFile == null && widget.itr.presentationPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please upload your project presentation (.ppt, .pptx).',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    // Verify file extensions
    if (_projectZipFile != null &&
        !_projectZipFile!.name.toLowerCase().endsWith('.zip')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Project file must be a .zip archive.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_presentationFile != null) {
      final name = _presentationFile!.name.toLowerCase();
      if (!name.endsWith('.ppt') && !name.endsWith('.pptx')) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Presentation file must be in .ppt or .pptx format.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
    }

    if (_certificateFile != null) {
      final name = _certificateFile!.name.toLowerCase();
      final valid = ['.pdf', '.png', '.jpg', '.jpeg'].any(
        (ext) => name.endsWith(ext),
      );
      if (!valid) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Certificate must be a PDF or image (.pdf, .png, .jpg, .jpeg).',
            ),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
    }

    setState(() {
      _submitting = true;
    });

    try {
      String? projectZipPath = widget.itr.projectZipPath;
      String? presentationPath = widget.itr.presentationPath;
      String? certificateUrl = widget.itr.certificateUrl;

      if (_projectZipFile != null && _projectZipBytes != null) {
        projectZipPath = await widget.itrService.uploadProjectZip(
          itrId: widget.itr.id,
          fileName: _projectZipFile!.name,
          fileBytes: _projectZipBytes!,
        );
      }

      if (_presentationFile != null && _presentationBytes != null) {
        presentationPath = await widget.itrService.uploadProjectPresentation(
          itrId: widget.itr.id,
          fileName: _presentationFile!.name,
          fileBytes: _presentationBytes!,
        );
      }

      if (_certificateFile != null && _certificateBytes != null) {
        certificateUrl = await widget.itrService.uploadCertificate(
          itrId: widget.itr.id,
          fileName: _certificateFile!.name,
          fileBytes: _certificateBytes!,
        );
      }

      final updatedItr = ItrModel(
        id: widget.itr.id,
        internshipId: widget.itr.internshipId,
        studentId: widget.itr.studentId,
        studentName: widget.itr.studentName,
        internshipTitle: widget.itr.internshipTitle,
        companyName: widget.itr.companyName,
        status: 'submitted',
        content: summaryText.isNotEmpty ? summaryText : workDoneText,
        workDone: workDoneText.isNotEmpty ? workDoneText : summaryText,
        technologiesUsed: _technologiesController.text.trim().isNotEmpty
            ? _technologiesController.text.trim()
            : widget.itr.technologiesUsed,
        keyLearnings: _learningsController.text.trim().isNotEmpty
            ? _learningsController.text.trim()
            : widget.itr.keyLearnings,
        challengesFaced: _challengesController.text.trim().isNotEmpty
            ? _challengesController.text.trim()
            : widget.itr.challengesFaced,
        documentPath: widget.itr.documentPath,
        projectZipPath: projectZipPath,
        presentationPath: presentationPath,
        submittedAt: DateTime.now(),
        reviewerName: widget.itr.reviewerName,
        remarks: widget.itr.remarks,
        certificateStatus: certificateUrl != null
            ? (widget.itr.certificateStatus ?? 'pending')
            : widget.itr.certificateStatus,
        certificateUrl: certificateUrl,
        evaluationScore: widget.itr.evaluationScore,
        evaluationGrade: widget.itr.evaluationGrade,
      );

      await widget.itrService.submitItr(updatedItr);

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ITR submitted successfully.')),
      );

      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Unable to submit ITR: $e')));
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
        });
      }
    }
  }

  Widget _buildFileCard({
    required String title,
    required String description,
    required IconData icon,
    required String? fileName,
    required VoidCallback onPick,
    required VoidCallback? onRemove,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Icon(icon, size: 40),

            const SizedBox(height: 12),

            Text(
              title,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 6),

            Text(description, textAlign: TextAlign.center),

            const SizedBox(height: 12),

            if (fileName != null)
              Row(
                children: [
                  const Icon(Icons.attach_file),

                  const SizedBox(width: 8),

                  Expanded(
                    child: Text(fileName, overflow: TextOverflow.ellipsis),
                  ),

                  if (onRemove != null)
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: onRemove,
                    ),
                ],
              )
            else
              OutlinedButton.icon(
                onPressed: onPick,
                icon: const Icon(Icons.upload_file),
                label: const Text('Choose File'),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final projectFileName =
        _projectZipFile?.name ??
        (widget.itr.projectZipPath != null
            ? 'Previously uploaded project'
            : null);

    final presentationFileName =
        _presentationFile?.name ??
        (widget.itr.presentationPath != null
            ? 'Previously uploaded presentation'
            : null);

    final certificateFileName =
        _certificateFile?.name ??
        (widget.itr.certificateUrl != null
            ? 'Previously uploaded certificate'
            : null);

    return Scaffold(
      appBar: AppBar(title: const Text('Submit ITR')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.itr.internshipTitle,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),

              const SizedBox(height: 6),

              Text(
                widget.itr.companyName,
                style: TextStyle(fontSize: 16, color: Colors.grey.shade700),
              ),

              const SizedBox(height: 24),

              const Text(
                'Work Done During Internship',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),

              const SizedBox(height: 10),

              TextField(
                controller: _contentController,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Internship Work Details / Summary *',
                  hintText: 'Describe the work you completed, technologies used, features developed, learning outcomes, and your contribution...',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
              ),

              const SizedBox(height: 14),

              TextField(
                controller: _workDoneController,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Work Completed (Deliverables & Modules)',
                  hintText: 'Key tasks, modules, or deliverables completed...',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
              ),

              const SizedBox(height: 14),

              TextField(
                controller: _technologiesController,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Technologies & Tools Used',
                  hintText: 'e.g., Flutter, Dart, Supabase, PostgreSQL, Git...',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
              ),

              const SizedBox(height: 14),

              TextField(
                controller: _learningsController,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Key Learnings',
                  hintText: 'Skills and domain knowledge gained...',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
              ),

              const SizedBox(height: 14),

              TextField(
                controller: _challengesController,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Challenges Faced & Solutions',
                  hintText: 'Technical or workflow challenges and how you solved them...',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
              ),

              const SizedBox(height: 24),

              const Text(
                'Project Submission',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),

              const SizedBox(height: 12),

              _buildFileCard(
                title: 'Project ZIP File',
                description:
                    'Upload the complete project source code in a ZIP file.',
                icon: Icons.folder_zip,
                fileName: projectFileName,
                onPick: _pickProjectZip,
                onRemove: _projectZipFile != null
                    ? () {
                        setState(() {
                          _projectZipFile = null;
                          _projectZipBytes = null;
                        });
                      }
                    : null,
              ),

              const SizedBox(height: 12),

              _buildFileCard(
                title: 'Project Presentation',
                description: 'Upload your project PPT or PPTX presentation.',
                icon: Icons.slideshow,
                fileName: presentationFileName,
                onPick: _pickPresentation,
                onRemove: _presentationFile != null
                    ? () {
                        setState(() {
                          _presentationFile = null;
                          _presentationBytes = null;
                        });
                      }
                    : null,
              ),

              const SizedBox(height: 12),

              _buildFileCard(
                title: 'Internship Certificate',
                description: 'Upload your completion certificate (PDF or Image).',
                icon: Icons.verified,
                fileName: certificateFileName,
                onPick: _pickCertificate,
                onRemove: _certificateFile != null
                    ? () {
                        setState(() {
                          _certificateFile = null;
                          _certificateBytes = null;
                        });
                      }
                    : null,
              ),

              const SizedBox(height: 24),

              SizedBox(
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: _submitting ? null : _submitItr,
                  icon: _submitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send),
                  label: Text(_submitting ? 'Submitting...' : 'Submit ITR'),
                ),
              ),

              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }
}
