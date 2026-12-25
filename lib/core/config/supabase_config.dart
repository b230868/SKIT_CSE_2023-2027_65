import 'package:flutter_dotenv/flutter_dotenv.dart';

class SupabaseConfig {
  static String get url {
    if (dotenv.isInitialized) {
      final value = dotenv.env['SUPABASE_URL'];
      if (value != null && value.isNotEmpty) return value;
    }
    return const String.fromEnvironment('SUPABASE_URL');
  }

  static String get publishableKey {
    if (dotenv.isInitialized) {
      final value =
          dotenv.env['SUPABASE_PUBLISHABLE_KEY'] ??
          dotenv.env['SUPABASE_ANON_KEY'];
      if (value != null && value.isNotEmpty) return value;
    }
    return const String.fromEnvironment(
      'SUPABASE_PUBLISHABLE_KEY',
      defaultValue: String.fromEnvironment('SUPABASE_ANON_KEY'),
    );
  }
}
