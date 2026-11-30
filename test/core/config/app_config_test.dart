// Unit tests for the deployment configuration checks.
// Run with:  flutter test test/core/config/app_config_test.dart
//
// If your lints complain about relative lib imports, replace the import with
// package:<your_package_name>/core/config/app_config.dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:prashikshan/core/config/app_config.dart';

String _jwt(String role) {
  String enc(Map<String, dynamic> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'role': role})}.signature';
}

void main() {
  const url = 'https://example.supabase.co';

  test('a correct configuration has no problems', () {
    expect(
      AppConfig.validate(url: url, anonKey: _jwt('anon'), env: 'prod'),
      isEmpty,
    );
  });

  test('missing values are reported', () {
    final problems = AppConfig.validate(url: '', anonKey: '');
    expect(problems.length, 2);
  });

  test('a service_role JWT is rejected', () {
    final problems =
        AppConfig.validate(url: url, anonKey: _jwt('service_role'));
    expect(problems.single, contains('secret'));
  });

  test('a new-style secret key is rejected', () {
    expect(AppConfig.looksLikeSecretKey('sb_secret_abc123'), isTrue);
    expect(AppConfig.looksLikeSecretKey('sb_publishable_abc123'), isFalse);
  });

  test('the anon JWT and random text are not treated as secret', () {
    expect(AppConfig.looksLikeSecretKey(_jwt('anon')), isFalse);
    expect(AppConfig.looksLikeSecretKey('not-a-jwt'), isFalse);
  });

  test('production requires https', () {
    final problems = AppConfig.validate(
        url: 'http://example.supabase.co', anonKey: _jwt('anon'), env: 'prod');
    expect(problems.single, contains('https'));
  });

  test('an unknown environment name is reported', () {
    final problems =
        AppConfig.validate(url: url, anonKey: _jwt('anon'), env: 'production');
    expect(problems.single, contains('APP_ENV'));
  });

  test('an invalid URL is reported', () {
    final problems = AppConfig.validate(url: 'not a url', anonKey: _jwt('anon'));
    expect(problems.single, contains('valid URL'));
  });
}
