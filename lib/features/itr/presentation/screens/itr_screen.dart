import 'package:material_ui/material_ui.dart';

import '../../../../core/widgets/empty_state_widget.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../data/models/itr_model.dart';
import '../../data/repositories/itr_repository_provider.dart';
import '../../data/services/itr_service.dart';
import '../../../../screens/student/notification_screen.dart';
import 'itr_details_screen.dart';

class ItrListScreen extends StatefulWidget {
  const ItrListScreen({super.key});

  @override
  State<ItrListScreen> createState() => _ItrListScreenState();
}

class _ItrListScreenState extends State<ItrListScreen> {
  late final ItrService _itrService;
  late Future<List<ItrModel>> _itrFuture;

  @override
  void initState() {
    super.initState();

    _itrService = ItrService(itrRepository);
    _itrFuture = _itrService.getItrs();
  }

  Future<void> _refreshItrs() async {
    setState(() {
      _itrFuture = _itrService.getItrs();
    });

    await _itrFuture;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('My ITRs'),
        actions: const [
          NotificationBell(),
        ],
      ),
      body: FutureBuilder<List<ItrModel>>(
        future: _itrFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(
              child: EmptyStateWidget(
                title: 'Unable to Load ITRs',
                message: snapshot.error.toString(),
                icon: Icons.error_outline,
                onRetry: _refreshItrs,
              ),
            );
          }

          final itrList = snapshot.data ?? [];

          if (itrList.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refreshItrs,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [
                  SizedBox(height: 120),
                  EmptyStateWidget(
                    title: 'No ITRs Available Yet',
                    message: 'Your internship training records will appear here once registered.',
                    icon: Icons.description_outlined,
                  ),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: _refreshItrs,
            child: ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: itrList.length,
              itemBuilder: (context, index) {
                final itr = itrList[index];

                return Card(
                  margin: const EdgeInsets.only(bottom: 14),
                  child: ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.description)),
                    title: Text(
                      itr.internshipTitle,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 6),
                        Text(itr.companyName),
                        const SizedBox(height: 10),
                        StatusChip(status: itr.status),
                      ],
                    ),
                    isThreeLine: true,
                    trailing: const Icon(Icons.arrow_forward_ios, size: 18),
                    onTap: () async {
                      final result = await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => ItrDetailsScreen(
                            itr: itr,
                            itrService: _itrService,
                          ),
                        ),
                      );

                      if (result == true) {
                        await _refreshItrs();
                      }
                    },
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
