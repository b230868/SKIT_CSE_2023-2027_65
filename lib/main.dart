import 'dart:ui' show PlatformDispatcher;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/auth_gate.dart';
import 'core/config/supabase_config.dart';
import 'core/storage/cache_service.dart';
import 'core/theme.dart';
import 'features/geo_progress/services/geo_progress_queue.dart';
import 'features/geo_progress/services/offline_sync_coordinator.dart';

void _installGlobalErrorHandlers() {
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    debugPrint('[Prashikshan FlutterError] ${details.exceptionAsString()}');
    if (details.stack != null) {
      debugPrint(details.stack.toString());
    }
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    debugPrint('[Prashikshan UncaughtError] $error');
    debugPrint(stack.toString());
    return true;
  };

  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Material(
      color: const Color(0xFFFFF7ED),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline,
                  color: Color(0xFFC2410C),
                  size: 44,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Something went wrong while rendering this screen',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  details.exceptionAsString(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF7C2D12),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  };
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _installGlobalErrorHandlers();
  await Hive.initFlutter();
  await Hive.openBox<Map>(GeoProgressQueue.boxName);
  await CacheService.init();

  try {
    await dotenv.load(fileName: '.env');
  } catch (_) {
    // Graceful fallback: on web or environments where .env asset isn't bundled,
    // configuration will be loaded from dart-define or defaults.
  }

  final supabaseUrl = SupabaseConfig.url;
  final supabaseKey = SupabaseConfig.publishableKey;

  if (supabaseUrl.isEmpty || supabaseKey.isEmpty) {
    final msg =
        'Provide SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY in .env file '
        'or via --dart-define-from-file=.env.json before starting the app.';
    runApp(_StartupErrorApp(message: msg));
    throw StateError(msg);
  }

  try {
    await Supabase.initialize(url: supabaseUrl, publishableKey: supabaseKey);
    OfflineSyncCoordinator().start();
    runApp(const PrashikshanApp());
  } catch (error, stack) {
    debugPrint('[Prashikshan StartupError] $error\n$stack');
    runApp(_StartupErrorApp(message: error.toString()));
  }
}

class _StartupErrorApp extends StatelessWidget {
  final String message;

  const _StartupErrorApp({required this.message});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Prashikshan — Startup Error',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.cloud_off_outlined,
                    size: 48,
                    color: Colors.redAccent,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Prashikshan failed to start',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(message, textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PrashikshanApp extends StatelessWidget {
  final Widget home;

  const PrashikshanApp({super.key, this.home = const AuthGate()});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Prashikshan',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: home,
    );
  }
}
