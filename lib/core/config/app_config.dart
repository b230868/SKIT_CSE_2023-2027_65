import 'dart:convert';

/// Build-time configuration. Values are passed with
///   flutter run   --dart-define-from-file=config/dev.json
///   flutter build web --dart-define-from-file=config/prod.json
/// and are never hard-coded in the source or committed to GitHub.
class AppConfig {
  AppConfig._();

  static const String supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String supabaseAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY');
  static const String environment =
      String.fromEnvironment('APP_ENV', defaultValue: 'dev');

  static bool get isProduction => environment == 'prod';

  /// Checks a configuration and returns the problems found (empty list = OK).
  /// Pure function, so it can be unit-tested.
  static List<String> validate({
    required String url,
    required String anonKey,
    String env = 'dev',
  }) {
    final problems = <String>[];

    if (!const ['dev', 'staging', 'prod'].contains(env)) {
      problems.add('APP_ENV must be dev, staging or prod (got "$env").');
    }

    if (url.isEmpty) {
      problems.add('SUPABASE_URL is missing.');
    } else {
      final uri = Uri.tryParse(url);
      if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
        problems.add('SUPABASE_URL is not a valid URL.');
      } else if (env == 'prod' && uri.scheme != 'https') {
        problems.add('SUPABASE_URL must use https in production.');
      }
    }

    if (anonKey.isEmpty) {
      problems.add('SUPABASE_ANON_KEY is missing.');
    } else if (looksLikeSecretKey(anonKey)) {
      problems.add(
          'SUPABASE_ANON_KEY looks like a secret / service_role key. Never put it '
          'in the app: use the anon (publishable) key.');
    }

    return problems;
  }

  /// Call at the start of main(), before Supabase.initialize().
  static void assertValid() {
    final problems = validate(
      url: supabaseUrl,
      anonKey: supabaseAnonKey,
      env: environment,
    );
    if (problems.isNotEmpty) {
      throw StateError('Invalid app configuration:\n- ${problems.join('\n- ')}');
    }
  }

  /// True for new-style secret keys (sb_secret_...) and for legacy JWT keys whose
  /// role claim is service_role.
  static bool looksLikeSecretKey(String key) {
    if (key.startsWith('sb_secret_')) return true;

    final parts = key.split('.');
    if (parts.length != 3) return false;
    try {
      final payload =
          utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
      final data = jsonDecode(payload);
      return data is Map && data['role'] == 'service_role';
    } catch (_) {
      return false;
    }
  }
}
